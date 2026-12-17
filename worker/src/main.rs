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
use route::Projection;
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
        let mut ids = Vec::with_capacity(rows.len());
        for (id, tenant_id, event_type, payload) in &rows {
            let msg = serde_json::to_string(&serde_json::json!({
                "outbox_id": id, "tenant_id": tenant_id, "event_type": event_type, "payload": payload
            }))?;
            let key = id.to_string();
            // Block until Redpanda accepts; only then do we mark it published.
            producer
                .send(
                    FutureRecord::to(TOPIC).key(&key).payload(&msg),
                    Duration::from_secs(10),
                )
                .await
                .map_err(|(e, _)| anyhow::anyhow!("publish outbox {id}: {e}"))?;
            ids.push(*id);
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
        let msg = match consumer.recv().await {
            Ok(m) => m,
            Err(e) => {
                tracing::warn!(error = %e, "kafka recv");
                tokio::time::sleep(Duration::from_secs(1)).await;
                continue;
            }
        };
        if let Some(payload) = msg.payload() {
            let env: Value = serde_json::from_slice(payload).context("decode message")?;
            // Retry the database until it accepts; never commit an offset for an unapplied message.
            loop {
                match apply(&pool, &env).await {
                    Ok(()) => break,
                    Err(e) => {
                        tracing::warn!(error = %e, "apply failed, retrying");
                        tokio::time::sleep(Duration::from_millis(500)).await;
                    }
                }
            }
        }
        consumer.commit_message(&msg, CommitMode::Async)?;
    }
}

/// Idempotent apply: claim the outbox id, and only then change the read model.
async fn apply(pool: &PgPool, env: &Value) -> Result<()> {
    let outbox_id = env["outbox_id"].as_i64().context("outbox_id")?;
    let tenant_id: Uuid = env["tenant_id"].as_str().context("tenant_id")?.parse()?;
    let event_type = env["event_type"].as_str().unwrap_or("");
    let mut tx = pool.begin().await?;
    let claimed = sqlx::query(
        "INSERT INTO projection_applied (outbox_id) VALUES ($1) ON CONFLICT DO NOTHING",
    )
    .bind(outbox_id)
    .execute(&mut *tx)
    .await?
    .rows_affected();
    if claimed == 0 {
        tx.rollback().await.ok(); // already projected
        return Ok(());
    }
    match route::route(event_type, &env["payload"]) {
        Projection::Usage { period } => {
            sqlx::query(
                "INSERT INTO usage_counter (tenant_id, period, count) VALUES ($1, $2, 1)
                 ON CONFLICT (tenant_id, period) DO UPDATE SET count = usage_counter.count + 1",
            )
            .bind(tenant_id)
            .bind(&period)
            .execute(&mut *tx)
            .await?;
        }
        Projection::Audit => {
            sqlx::query(
                "INSERT INTO audit_log (tenant_id, actor, action, target, metadata)
                 VALUES ($1, $2, $3, $4, $5)",
            )
            .bind(tenant_id)
            .bind(env["payload"]["actor"].as_str().unwrap_or("system"))
            .bind(event_type)
            .bind(env["payload"]["target"].as_str())
            .bind(&env["payload"])
            .execute(&mut *tx)
            .await?;
        }
        Projection::Ignore => {}
    }
    tx.commit().await?;
    Ok(())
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
