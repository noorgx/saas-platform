//! Ingest: the high-throughput hot path. Authenticates an API key, enforces the tenant's monthly quota,
//! and writes the event plus an outbox record in one transaction, all under row-level security.
//!
//! Per request: resolve the key (a SECURITY DEFINER lookup, since no tenant is set yet), verify the hash,
//! then open a transaction, SET LOCAL app.tenant_id, and do everything RLS-scoped to that tenant. The
//! outbox record is written in the same transaction as the event, so the relay to Redpanda is exactly
//! once (no event without its outbox message, no message without its event).
mod auth;

use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use anyhow::Result;
use axum::body::Bytes;
use axum::extract::State;
use axum::http::{HeaderMap, StatusCode};
use axum::response::IntoResponse;
use axum::routing::{get, post};
use axum::{Json, Router};
use chrono::{DateTime, Utc};
use moka::future::Cache;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sqlx::PgPool;
use sqlx::postgres::PgPoolOptions;
use uuid::Uuid;

struct App {
    pool: PgPool,
    /// API key prefix -> (tenant_id, stored hash), cached briefly so most requests skip the DB lookup.
    key_cache: Cache<String, (Uuid, String)>,
    /// API key prefix -> last successful use, flushed to the database every few seconds (never per request).
    last_used: Mutex<HashMap<String, DateTime<Utc>>>,
}
type S = State<Arc<App>>;

#[derive(Deserialize)]
struct EventIn {
    #[serde(rename = "type")]
    kind: String,
    #[serde(default)]
    payload: Value,
    #[serde(default)]
    idempotency_key: Option<String>,
}

#[derive(Serialize)]
struct Accepted {
    id: i64,
    duplicate: bool,
}

fn bearer(headers: &HeaderMap) -> Option<&str> {
    headers
        .get("authorization")?
        .to_str()
        .ok()?
        .strip_prefix("Bearer ")
}

/// Look up and verify the API key, returning the tenant id. Done before any tenant context exists.
async fn authenticate(app: &App, key: &str) -> Result<Option<Uuid>, StatusCode> {
    let parsed = auth::parse(key).ok_or(StatusCode::UNAUTHORIZED)?;
    // Cache the key -> (tenant, hash) mapping briefly so most requests skip the DB lookup.
    let row: Option<(Uuid, String)> = match app.key_cache.get(parsed.prefix).await {
        Some(hit) => Some(hit),
        None => {
            let fetched: Option<(Uuid, String)> =
                sqlx::query_as("SELECT tenant_id, hash FROM resolve_api_key($1)")
                    .bind(parsed.prefix)
                    .fetch_optional(&app.pool)
                    .await
                    .map_err(|e| {
                        tracing::error!(error = %e, "resolve_api_key failed");
                        StatusCode::SERVICE_UNAVAILABLE
                    })?;
            if let Some(v) = &fetched {
                app.key_cache
                    .insert(parsed.prefix.to_string(), v.clone())
                    .await;
            }
            fetched
        }
    };
    match row {
        Some((tenant_id, hash)) if auth::verify(parsed.full, &hash) => {
            if let Ok(mut m) = app.last_used.lock() {
                m.insert(parsed.prefix.to_string(), Utc::now());
            }
            Ok(Some(tenant_id))
        }
        _ => Ok(None),
    }
}

async fn ingest(State(app): S, headers: HeaderMap, body: Bytes) -> impl IntoResponse {
    let Some(key) = bearer(&headers) else {
        return (StatusCode::UNAUTHORIZED, "missing bearer api key").into_response();
    };
    let tenant_id = match authenticate(&app, key).await {
        Ok(Some(t)) => t,
        Ok(None) => return (StatusCode::UNAUTHORIZED, "invalid api key").into_response(),
        Err(code) => return (code, "auth unavailable").into_response(),
    };
    let ev: EventIn = match serde_json::from_slice(&body) {
        Ok(ev) => ev,
        Err(_) => return (StatusCode::BAD_REQUEST, "expected {\"type\": ...}").into_response(),
    };
    match write_event(&app, tenant_id, &ev).await {
        Ok(Some(accepted)) => (StatusCode::ACCEPTED, Json(accepted)).into_response(),
        Ok(None) => (
            StatusCode::TOO_MANY_REQUESTS,
            Json(json!({"error": "monthly quota exceeded"})),
        )
            .into_response(),
        Err(e) => {
            tracing::error!(error = %e, "ingest failed");
            (StatusCode::SERVICE_UNAVAILABLE, "try again").into_response()
        }
    }
}

/// One database round trip: the server-side ingest_event function sets the tenant, enforces the quota
/// atomically, inserts the event idempotently and writes the outbox record, all under RLS. Returns None
/// when the tenant is over quota (nothing is written).
async fn write_event(app: &App, tenant_id: Uuid, ev: &EventIn) -> Result<Option<Accepted>> {
    let period = Utc::now().format("%Y-%m").to_string();
    let (event_id, duplicate, over_quota): (Option<i64>, bool, bool) = sqlx::query_as(
        "SELECT event_id, duplicate, over_quota FROM ingest_event($1, $2, $3, $4, $5)",
    )
    .bind(tenant_id)
    .bind(&ev.kind)
    .bind(&ev.payload)
    .bind(&ev.idempotency_key)
    .bind(&period)
    .fetch_one(&app.pool)
    .await?;
    if over_quota {
        return Ok(None);
    }
    Ok(Some(Accepted {
        id: event_id.unwrap_or_default(),
        duplicate,
    }))
}

/// Writes the batched "last used" times in one call. A failed flush puts the batch back for the next try.
async fn flush_last_used(app: Arc<App>) {
    let mut tick = tokio::time::interval(Duration::from_secs(5));
    loop {
        tick.tick().await;
        let batch = match app.last_used.lock() {
            Ok(mut m) if !m.is_empty() => std::mem::take(&mut *m),
            _ => continue,
        };
        let (prefixes, times): (Vec<String>, Vec<DateTime<Utc>>) = batch.clone().into_iter().unzip();
        let res = sqlx::query("SELECT touch_api_keys($1, $2)")
            .bind(&prefixes)
            .bind(&times)
            .execute(&app.pool)
            .await;
        if let Err(e) = res {
            tracing::warn!(error = %e, keys = prefixes.len(), "last_used flush failed, will retry");
            if let Ok(mut m) = app.last_used.lock() {
                for (k, t) in batch {
                    m.entry(k).and_modify(|cur| *cur = (*cur).max(t)).or_insert(t);
                }
            }
        }
    }
}

async fn health(State(app): S) -> impl IntoResponse {
    match sqlx::query("SELECT 1").execute(&app.pool).await {
        Ok(_) => (StatusCode::OK, "ok"),
        Err(_) => (StatusCode::SERVICE_UNAVAILABLE, "db down"),
    }
}

#[tokio::main]
async fn main() -> Result<()> {
    tracing_subscriber::fmt()
        .with_env_filter(std::env::var("RUST_LOG").unwrap_or_else(|_| "info".into()))
        .init();
    // Connects as saas_app: RLS is enforced, there is no bypass.
    let pool = PgPoolOptions::new()
        .max_connections(40)
        .connect(&std::env::var("DATABASE_URL")?)
        .await?;
    let app = Arc::new(App {
        pool,
        key_cache: Cache::builder()
            .max_capacity(50_000)
            .time_to_live(Duration::from_secs(30))
            .build(),
        last_used: Mutex::new(HashMap::new()),
    });
    tokio::spawn(flush_last_used(app.clone()));
    let router = Router::new()
        .route("/v1/events", post(ingest))
        .route("/health", get(health))
        .with_state(app);
    let port = std::env::var("PORT").unwrap_or_else(|_| "8080".into());
    let listener = tokio::net::TcpListener::bind(format!("0.0.0.0:{port}")).await?;
    tracing::info!(%port, "ingest listening");
    axum::serve(listener, router)
        .with_graceful_shutdown(async {
            tokio::signal::ctrl_c().await.ok();
        })
        .await?;
    Ok(())
}
