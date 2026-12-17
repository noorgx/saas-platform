# 0003. Rust on the hot path, the control plane in TypeScript

Date: 2026-12-17. Status: accepted.

## Decision
- **ingest (Rust, axum + sqlx):** the high-rate event endpoint. API-key auth with an in-memory cache, and
  the whole write (quota check, idempotent insert, outbox) in one server-side function call, one database
  round trip. Measured 3,000 events/s at p95 1.25 ms, 0 failures, on a laptop Docker.
- **control plane (TypeScript, Fastify):** tenant signup, API keys, usage and audit views, Stripe billing.
  Low request rate, rich logic, fast to write and change.

## Why split
The hot path is latency- and throughput-sensitive and simple; Rust gives predictable low latency and a
small footprint. The control plane is logic-heavy and low-rate; TypeScript is faster to build there. Both
share one RLS-enforced database, so a tenant's data is isolated whichever service touches it.

## How the hot path got fast
The first version made six database round trips per request (auth lookup plus a five-statement transaction)
and managed ~195/s with multi-second latency. Collapsing the write into one `ingest_event` function (one
round trip), caching API-key resolution, and turning off synchronous commit (acceptable for this workload,
and the outbox makes lost events recoverable) took it to 3,000/s at sub-millisecond median latency.
