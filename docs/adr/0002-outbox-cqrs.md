# 0002. Outbox for reliable events, CQRS read models for reporting

Date: 2026-12-17. Status: accepted.

## Decision
- **Outbox:** a state change and its domain event are written in one database transaction (the event row
  plus an `outbox` row). A relay publishes unpublished outbox rows to Redpanda and marks them published.
  There is no event without its state change and no state change without its event.
- **Relay:** claims rows with `FOR UPDATE SKIP LOCKED`, so several relay replicas share the work without
  double-publishing. A row is marked published only after the broker accepts it (at least once).
- **CQRS:** a projector consumes the events and builds read models separate from the write path: a usage
  counter per tenant per month (for the dashboard and metered billing) and an audit log. Each outbox id is
  applied at most once (`projection_applied`), so a redelivery cannot double-count. Delivery is at least
  once, the apply is idempotent, so the effect is exactly once.

## Why
- Dual writes (write the DB, then publish) lose events on a crash between the two. The outbox makes the
  event durable with the change.
- The hot path writes only its own tables and the outbox; it never waits on the projector, so ingest
  latency is independent of read-model lag. Quota is enforced synchronously on the hot path
  (`quota_state`); the usage read model is eventually consistent.

## Measured
End to end the read models converge exactly: after ingesting 3,001 events, `usage_counter` summed to 3,001
with no outbox rows left unpublished and one `projection_applied` row per event. The relay in this
single-node lab sustains a few hundred events/s per replica and scales horizontally via `SKIP LOCKED`; the
hot path is decoupled from it.
