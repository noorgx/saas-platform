# Multi-tenant SaaS platform: reference architecture

Showcase project. A production-shaped SaaS core: tenants sign up, send events through a high-throughput
Rust API, see metered usage and an audit log, and pay per use. Tenant isolation is enforced by Postgres
row-level security; events are reliable via the outbox pattern; read models are built with CQRS.

![Dashboard](docs/screenshots/01-dashboard.png)

## Results

| What | Result |
|---|---|
| Ingest hot path (Rust), sustained | **3,000 events/s, p95 1.25 ms, p99 18 ms, 0 failures** (k6, laptop Docker) |
| Tenant isolation (RLS) | proven: no-bypass role, per-tenant visibility, cross-tenant insert/update/delete all blocked |
| Outbox + CQRS consistency | after 3,001 events: usage read model = 3,001, 0 outbox rows unpublished, one projection per event (exactly once) |
| Idempotency | a repeated `idempotency_key` is counted once (quota refunded, no second outbox event) |
| Quota | enforced synchronously on the hot path: 202s then 429 at the limit, counter capped |
| Control plane | signup, keys, usage, audit, Stripe billing (test mode); every view RLS-scoped |
| Tests | Rust: 3 unit + integration via the data-plane test; TS typecheck + key test; RLS isolation test; Terraform validates |

## Architecture at a glance

- **ingest (Rust, axum + sqlx):** the hot path. API-key auth with an in-memory cache, then the whole write
  (quota, idempotent event insert, outbox) in one server-side `ingest_event()` call: one DB round trip.
- **worker (Rust):** the outbox relay (claims rows with `FOR UPDATE SKIP LOCKED`, publishes to Redpanda,
  marks published) and the CQRS projector (builds `usage_counter` and `audit_log`, exactly once).
- **control-plane (TypeScript, Fastify):** tenants, API keys, usage, audit, Stripe billing. Low rate,
  rich logic.
- **web (Next.js):** the dashboard, authenticated through Keycloak (OIDC).
- **Postgres:** one schema, tenant isolation by RLS. Services connect as `saas_app` (RLS enforced, no
  bypass); workers connect as `saas_worker` (trusted infrastructure).

![Containers](docs/diagrams/2-containers.png)

### Tenant isolation (the core)

Every tenant-scoped table has `tenant_id` and an RLS policy `USING (tenant_id = current_tenant())` with the
same `WITH CHECK`. `FORCE ROW LEVEL SECURITY` applies it to the table owner too; the app role is neither the
owner nor `BYPASSRLS`. Each request runs in a transaction that sets `app.tenant_id` first. The three
operations that happen before a tenant context exists (resolve an API key, resolve a user, provision a
tenant) are small `SECURITY DEFINER` functions, the only escape hatches. `db/test` proves the isolation.

### Outbox and CQRS

The event and its outbox record are written in one transaction, so the relay to Redpanda is reliable. The
projector applies each outbox id at most once (`projection_applied`), so a redelivery cannot double-count:
at-least-once delivery + idempotent apply = exactly-once effect. The hot path never waits on the projector;
quota is enforced synchronously (`quota_state`) while the usage read model is eventually consistent.

## What building it taught

- **The hot path started at ~195 events/s.** It made six DB round trips per request (auth lookup plus a
  five-statement transaction) and saturated the pool with multi-second latency. Collapsing the write into
  one `ingest_event()` function (one round trip), caching API-key resolution, and turning off synchronous
  commit (safe here: the outbox makes a lost event recoverable) took it to 3,000/s at sub-ms median.
- **RLS is only safe with the right role.** A superuser bypasses RLS even with `FORCE`; the app must connect
  as a non-owner, non-`BYPASSRLS` role. The isolation test asserts exactly that.
- **`SET LOCAL` per transaction, not per connection.** A pooled connection must not leak one tenant's
  setting to the next request; `SET LOCAL` ties it to the transaction.
- **The relay's throughput in this single-node lab is limited** (a few hundred events/s per replica) and
  scales horizontally via `SKIP LOCKED`; because the hot path is decoupled by the outbox, ingest latency is
  unaffected by relay lag.

## Diagrams

| | |
|---|---|
| ![Context](docs/diagrams/1-context.png) | ![Deployment](docs/diagrams/3-deployment.png) |
| ![Data flow](docs/diagrams/4-data-flow.png) | ![Sequence](docs/diagrams/5-sequence.png) |
| ![Use cases](docs/diagrams/6-use-cases.png) | ![Modules](docs/diagrams/7-modules.png) |
| ![Data model](docs/diagrams/8-data-model.png) | ![State machines](docs/diagrams/9-state-machines.png) |

Decisions in `docs/adr/`: RLS tenancy, outbox + CQRS, Rust hot path, auth and billing.

## Run it

Needs Docker.

```bash
cp .env.example .env
docker compose up -d --build        # postgres, redpanda, ingest, worker, control-plane, web, keycloak
bash scripts/migrate.sh             # apply migrations (also run by the migrator service)
bash db/test/run.sh                 # prove RLS tenant isolation
bash scripts/dataplane_test.sh      # ingest -> outbox -> CQRS, idempotency, quota
DEV_AUTH=1 docker compose up -d web  # dashboard at http://localhost:3000 (dev login)
bash scripts/loadtest.sh 3000 30s   # load the hot path
```

- Dashboard: http://localhost:3000 (Keycloak login, or dev login with `DEV_AUTH=1`)
- Keycloak admin: http://localhost:8083 (realm `saas` imported)
- Billing needs Stripe test keys in `.env`; without them the billing endpoints return 503 and the rest runs.

## Cloud version

`infra/aws` (Terraform, validates): Fargate services behind an ALB (ingest and control-plane autoscale
separately), RDS Postgres Multi-AZ (the RLS database), MSK Serverless for the event bus, Secrets Manager.
About **USD 700/month** at the minimum sizes (RDS r6g.large Multi-AZ is the largest line). Not applied.

## Limits

- One Docker host; the relay throughput is a single-node lab number (scales out via `SKIP LOCKED`).
- `synchronous_commit=off` trades a small durability window for throughput; acceptable here because the
  outbox makes events recoverable. A production deployment would tune this per workload.
- Stripe billing is wired for test mode and needs test keys to exercise end to end.
- CI is committed but has not run (GitHub Actions billing).
