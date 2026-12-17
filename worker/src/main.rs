//! Worker: the outbox relay and the CQRS projector, as a trusted infrastructure service (saas_worker,
//! which bypasses RLS to work across tenants).
//!
//! relay: every row written to the outbox in the same transaction as a state change is published to
//! Redpanda exactly once (claim unpublished rows FOR UPDATE SKIP LOCKED, publish, mark published).
//!
//! projector: consumes those messages and builds the read models (usage_counter, audit_log). Each outbox
//! id is applied at most once (projection_applied), so a Redpanda redelivery cannot double-count.
mod route;

use std::time::Duration;

use anyhow::{Context, Result};
use rdkafka::Message;
use rdkafka::config::ClientConfig;
use rdkafka::consumer::{CommitMode, Consumer, StreamConsumer};
use rdkafka::producer::{FutureProducer, FutureRecord};
use serde_json::Value;
use sqlx::PgPool;
use sqlx::postgres::PgPoolOptions;
use uuid::Uuid;

const TOPIC: &str = "events";

async fn relay(pool: PgPool, producer: FutureProducer) -> Result<()> {
    loop {
        // Claim a batch of unpublished rows; SKIP LOCKED lets several relay replicas share the work.
        let mut tx = pool.begin().await?;
        let rows: Vec<(i64, Uuid, String, Value)> = sqlx::query_as(
            "SELECT id, tenant_id, event_type, payload FROM outbox
             WHERE published_at IS NULL ORDER BY id FOR UPDATE SKIP LOCKED LIMIT 2000",
        )
        .fetch_all(&mut *tx)
        .await?;
        if rows.is_empty() {
            tx.rollback().await.ok();
            tokio::time::sleep(Duration::from_millis(250)).await;
            continue;
        }
        // Enqueue the whole batch first, then wait for every acknowledgement together. Awaiting each send in
        // turn cost one broker round trip per event and capped the relay at about 200 events/s.
        let mut pending = Vec::with_capacity(rows.len());
        for (id, tenant_id, event_type, payload) in &rows {
            let msg = serde_json::to_string(&serde_json::json!({
                "outbox_id": id, "tenant_id": tenant_id, "event_type": event_type, "payload": payload
            }))?;
            let key = id.to_string();
            // send_result queues into librdkafka now (send() is lazy and would only queue when awaited).
            let delivery = producer
                .send_result(FutureRecord::to(TOPIC).key(&key).payload(&msg))
                .map_err(|(e, _)| anyhow::anyhow!("queue outbox {id}: {e}"))?;
            pending.push((*id, delivery));
        }
        // Only rows Redpanda accepted are marked published; any failure rolls the batch back for a retry (the
        // projector is idempotent, so a re-sent row cannot double-count).
        let mut ids = Vec::with_capacity(pending.len());
        for (id, delivery) in pending {
            delivery
                .await
                .map_err(|_| anyhow::anyhow!("publish outbox {id}: delivery canceled"))?
                .map_err(|(e, _)| anyhow::anyhow!("publish outbox {id}: {e}"))?;
            ids.push(id);
        }
        sqlx::query("UPDATE outbox SET published_at = now() WHERE id = ANY($1)")
            .bind(&ids)
            .execute(&mut *tx)
            .await?;
        tx.commit().await?;
        tracing::info!(published = ids.len(), "relay batch");
    }
}

async fn projector(pool: PgPool, brokers: String) -> Result<()> {
    let consumer: StreamConsumer = ClientConfig::new()
        .set("bootstrap.servers", &brokers)
        .set("group.id", "cqrs-projector")
        .set("enable.auto.commit", "false")
        .set("auto.offset.reset", "earliest")
        .create()?;
    consumer.subscribe(&[TOPIC])?;
    tracing::info!("projector subscribed");
    loop {
        // Gather a batch: wait for one message, then take whatever else arrives within 20 ms (up to 2,000).
        // One transaction per batch instead of per message: applying one at a time capped the projector at
        // about 530 messages/s, far behind a 3,000 events/s hot path.
        let mut batch: Vec<Value> = Vec::new();
        match consumer.recv().await {
            Ok(m) => batch.extend(m.payload().map(serde_json::from_slice::<Value>).transpose()?),
            Err(e) => {
                tracing::warn!(error = %e, "kafka recv");
                tokio::time::sleep(Duration::from_secs(1)).await;
                continue;
            }
        }
        while batch.len() < 2000 {
            match tokio::time::timeout(Duration::from_millis(20), consumer.recv()).await {
                Ok(Ok(m)) => batch.extend(m.payload().map(serde_json::from_slice::<Value>).transpose()?),
                _ => break,
            }
        }
        // Retry the database until it accepts; offsets are committed only after the batch is applied.
        loop {
            match apply_batch(&pool, &batch).await {
                Ok(n) => {
                    tracing::debug!(applied = n, batch = batch.len(), "projector batch");
                    break;
                }
                Err(e) => {
                    tracing::warn!(error = %e, "apply failed, retrying");
                    tokio::time::sleep(Duration::from_millis(500)).await;
                }
            }
        }
        consumer.commit_consumer_state(CommitMode::Async)?;
    }
}

/// Idempotent batch apply: claim the outbox ids in one statement, then change the read models only for the
/// ids this call claimed. A redelivered message is already claimed, so it cannot double-count.
async fn apply_batch(pool: &PgPool, batch: &[Value]) -> Result<usize> {
    let ids: Vec<i64> = batch.iter().filter_map(|e| e["outbox_id"].as_i64()).collect();
    let mut tx = pool.begin().await?;
    let claimed: Vec<i64> = sqlx::query_scalar(
        "INSERT INTO projection_applied (outbox_id) SELECT unnest($1::bigint[])
         ON CONFLICT DO NOTHING RETURNING outbox_id",
    )
    .bind(&ids)
    .fetch_all(&mut *tx)
    .await?;
    let claimed: std::collections::HashSet<i64> = claimed.into_iter().collect();
    let mut envs = Vec::new();
    let mut routed = Vec::new();
    for env in batch {
        let Some(id) = env["outbox_id"].as_i64() else { continue };
        if !claimed.contains(&id) {
            continue; // already projected
        }
        let tenant: Uuid = env["tenant_id"].as_str().context("tenant_id")?.parse()?;
        routed.push((tenant, route::route(env["event_type"].as_str().unwrap_or(""), &env["payload"])));
        envs.push(env);
    }
    let (usage, audit) = route::aggregate(&routed);
    if !usage.is_empty() {
        let (t, p, n): (Vec<Uuid>, Vec<String>, Vec<i64>) =
            usage.into_iter().fold((vec![], vec![], vec![]), |(mut t, mut p, mut n), (a, b, c)| {
                t.push(a);
                p.push(b);
                n.push(c);
                (t, p, n)
            });
        sqlx::query(
            "INSERT INTO usage_counter (tenant_id, period, count)
             SELECT * FROM unnest($1::uuid[], $2::text[], $3::bigint[])
             ON CONFLICT (tenant_id, period) DO UPDATE SET count = usage_counter.count + EXCLUDED.count",
        )
        .bind(&t)
        .bind(&p)
        .bind(&n)
        .execute(&mut *tx)
        .await?;
    }
    for i in audit {
        let env = envs[i];
        sqlx::query(
            "INSERT INTO audit_log (tenant_id, actor, action, target, metadata) VALUES ($1, $2, $3, $4, $5)",
        )
        .bind(routed[i].0)
        .bind(env["payload"]["actor"].as_str().unwrap_or("system"))
        .bind(env["event_type"].as_str().unwrap_or(""))
        .bind(env["payload"]["target"].as_str())
        .bind(&env["payload"])
        .execute(&mut *tx)
        .await?;
    }
    tx.commit().await?;
    Ok(claimed.len())
}

#[tokio::main]
async fn main() -> Result<()> {
    tracing_subscriber::fmt()
        .with_env_filter(std::env::var("RUST_LOG").unwrap_or_else(|_| "info".into()))
        .init();
    let pool = PgPoolOptions::new()
        .max_connections(10)
        .connect(&std::env::var("DATABASE_URL")?)
        .await?;
    let brokers = std::env::var("KAFKA_BROKERS")?;
    let producer: FutureProducer = ClientConfig::new()
        .set("bootstrap.servers", &brokers)
        .set("acks", "all")
        .set("linger.ms", "5")
        .set("queue.buffering.max.messages", "200000")
        .create()?;
    let relay_task = tokio::spawn(relay(pool.clone(), producer));
    let proj_task = tokio::spawn(projector(pool, brokers));
    tracing::info!("worker up (relay + projector)");
    tokio::select! {
        r = relay_task => r??,
        p = proj_task => p??,
        _ = tokio::signal::ctrl_c() => {},
    }
    Ok(())
}
