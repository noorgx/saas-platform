# Multi-tenant SaaS platform: reference architecture

Showcase project. A production-shaped SaaS core: tenants sign up, send events through a high-throughput Rust API, see metered usage and an audit log, and pay per use. Postgres row-level security isolates tenants; the outbox pattern makes events reliable; CQRS builds the read models.

- **ingest (Rust, axum + sqlx):** the hot path. API-key auth from an in-memory cache, then quota, idempotent insert and outbox in one `ingest_event()` call: one database round trip.
- **worker (Rust):** outbox relay to Redpanda (`FOR UPDATE SKIP LOCKED`) and the CQRS projector (usage and audit read models, exactly once).
- **control-plane (TypeScript, Fastify):** tenants, API keys, usage, audit, Stripe metered billing (test mode).
- **web (Next.js + Auth.js):** the dashboard, Keycloak OIDC sign-in.
- **Postgres:** one schema, isolation by RLS; services connect as `saas_app` (RLS enforced, no bypass).

![Tenant dashboard](docs/screenshots/03-dashboard.png)

## Results

| What | Result |
|---|---|
| Ingest hot path, 3 back-to-back 30 s runs at 3,000 events/s | **0 failed** of 269,960; p95 **0.57 to 0.73 ms**, p99 **0.76 to 1.07 ms** (k6, laptop Docker) |
| After the last-used change, one more 30 s run | 0 failed of 89,793; p95 0.65 ms, p99 1.57 ms |
| Read model freshness under that load | usage counter equals events (100%) within 3 s of each run ending |
| Outbox relay | **134,000 events/s** (140,538 published in 1.05 s); was 200/s |
| Tenant isolation (RLS) | proven: no-bypass role, per-tenant visibility, cross-tenant insert, update and delete blocked |
| Exactly once | redelivered messages are claimed once (`projection_applied`); idempotent `idempotency_key` counted once |
| Quota | enforced on the hot path: 202s then 429 at the limit, counter capped |
| Tests | Rust unit tests (ingest auth, worker routing and batch aggregation), RLS isolation, data-plane and control-plane scripts, TS typecheck, Terraform validates |

## What testing found

1. **Tail latency collapsed when the read model fell behind.** Back-to-back load runs went from p95 1.01 ms to 138 ms. The relay awaited Redpanda once per event (200/s) and the projector applied one message per transaction (530/s), so a 3,000/s hot path left a backlog the database kept churning on. The relay now queues the whole batch and awaits acknowledgements together (134,000/s); the projector applies batches in one transaction with usage summed per tenant and period. Back-to-back runs now hold p95 under 0.75 ms.
2. **A fresh `docker compose up` crashed ingest and worker** with "password authentication failed for saas_app": they started before the migrator created the role. They now wait for the migrator to complete.
3. **Migrations failed on a second run** ("relation plan already exists"), so restarting the stack broke. They are now tracked in `schema_migrations`, one transaction per file; a re-run applies 0 and skips 7.
4. **The signup form never worked.** It posted a form body through a proxy that labelled every body as JSON, and Fastify returned 400. Signup is now a Server Action that posts JSON and lands on the dashboard; the first API key travels in a short-lived httpOnly cookie (never the URL) and is shown once.
5. **The dashboard showed the wrong user** ("test" for `demo@acme.test`): the dev token was split on every dot, including the email's. The control-plane test now asserts the email; it failed before the fix.
6. **Sign-out sent the browser to the container's hostname.** Auth.js had no public URL; `AUTH_URL` now comes from `WEB_PUBLIC_URL`.
7. **"Last used" on API keys was never written.** Ingest now records use in memory and writes all keys in one call every 5 seconds through a narrow `SECURITY DEFINER` function, so the hot path adds no write.
8. **From the first build:** the hot path started at about 195 events/s (six round trips per request); one server-side function, a key cache and `synchronous_commit=off` took it to 3,000/s. A superuser bypasses RLS even with `FORCE`, so the app role must not own the tables. `SET LOCAL` keeps a pooled connection from leaking one tenant's setting into the next request.

## How it works

- Every tenant table has `tenant_id` and an RLS policy `USING (tenant_id = current_tenant())` with the same `WITH CHECK`; `FORCE ROW LEVEL SECURITY` applies it to the owner too. Each request sets `app.tenant_id` with `SET LOCAL` inside its transaction.
- Work that happens before a tenant is known (resolve a key or user, provision a tenant, record key use) goes through small `SECURITY DEFINER` functions, the only escape hatches.
- The event and its outbox row commit together, so nothing is lost between the database and Redpanda. The projector claims each outbox id once, so at-least-once delivery gives an exactly-once effect.

## Screenshots

<!-- gallery:screenshots:start -->
5 screenshots from local runs (showcase, not client data).

<table>
<tr><td width="50%" valign="top"><a href="docs/screenshots/01-signup-workspace.png"><img src="docs/screenshots/01-signup-workspace.png" alt="Signup: a signed-in user with no tenant creates a workspace"></a><br><sub>Signup: a signed-in user with no tenant creates a workspace</sub></td><td width="50%" valign="top"><a href="docs/screenshots/02-first-api-key.png"><img src="docs/screenshots/02-first-api-key.png" alt="First API key shown once after signup (carried in a short-lived httpOnly cookie, never the URL)"></a><br><sub>First API key shown once after signup (carried in a short-lived httpOnly cookie, never the URL)</sub></td></tr>
<tr><td width="50%" valign="top"><a href="docs/screenshots/03-dashboard.png"><img src="docs/screenshots/03-dashboard.png" alt="Tenant dashboard: 1,260 events metered against the free quota, the key's last use, and the audit log built from the outbox"></a><br><sub>Tenant dashboard: 1,260 events metered against the free quota, the key's last use, and the audit log built from the outbox</sub></td><td width="50%" valign="top"><a href="docs/screenshots/04-tests.png"><img src="docs/screenshots/04-tests.png" alt="RLS isolation, data-plane (idempotency, quota, outbox, CQRS) and control-plane (signup, keys, audit, isolation) tests passing"></a><br><sub>RLS isolation, data-plane (idempotency, quota, outbox, CQRS) and control-plane (signup, keys, audit, isolation) tests passing</sub></td></tr>
<tr><td width="50%" valign="top"><a href="docs/screenshots/05-load-test.png"><img src="docs/screenshots/05-load-test.png" alt="k6 at 3,000 events/s: 90,001 requests, 0 failed, p95 0.57 ms, read model fully caught up"></a><br><sub>k6 at 3,000 events/s: 90,001 requests, 0 failed, p95 0.57 ms, read model fully caught up</sub></td></tr>
</table>
<!-- gallery:screenshots:end -->

## Architecture

<!-- gallery:architecture:start -->
Nine draw.io diagrams; source in `docs/diagrams/architecture.drawio`. Click for full size.

<table>
<tr><td width="33%" valign="top"><a href="docs/diagrams/1-context.png"><img src="docs/diagrams/1-context.png" alt="1. System context"></a><br><sub>1. System context</sub></td><td width="33%" valign="top"><a href="docs/diagrams/2-containers.png"><img src="docs/diagrams/2-containers.png" alt="2. Containers"></a><br><sub>2. Containers</sub></td><td width="33%" valign="top"><a href="docs/diagrams/3-deployment.png"><img src="docs/diagrams/3-deployment.png" alt="3. Deployment"></a><br><sub>3. Deployment</sub></td></tr>
<tr><td width="33%" valign="top"><a href="docs/diagrams/4-data-flow.png"><img src="docs/diagrams/4-data-flow.png" alt="4. Data flow"></a><br><sub>4. Data flow</sub></td><td width="33%" valign="top"><a href="docs/diagrams/5-sequence.png"><img src="docs/diagrams/5-sequence.png" alt="5. Sequence"></a><br><sub>5. Sequence</sub></td><td width="33%" valign="top"><a href="docs/diagrams/6-use-cases.png"><img src="docs/diagrams/6-use-cases.png" alt="6. Use cases"></a><br><sub>6. Use cases</sub></td></tr>
<tr><td width="33%" valign="top"><a href="docs/diagrams/7-modules.png"><img src="docs/diagrams/7-modules.png" alt="7. Modules"></a><br><sub>7. Modules</sub></td><td width="33%" valign="top"><a href="docs/diagrams/8-data-model.png"><img src="docs/diagrams/8-data-model.png" alt="8. Data model"></a><br><sub>8. Data model</sub></td><td width="33%" valign="top"><a href="docs/diagrams/9-state-machines.png"><img src="docs/diagrams/9-state-machines.png" alt="9. State machines"></a><br><sub>9. State machines</sub></td></tr>
</table>
<!-- gallery:architecture:end -->

## Run it

Needs Docker.

```bash
cp .env.example .env
docker compose up -d --build        # migrator runs first; postgres, redpanda, ingest, worker, control-plane, web, keycloak
bash db/test/run.sh                 # RLS tenant isolation
bash scripts/dataplane_test.sh      # ingest, outbox, CQRS, idempotency, quota
bash scripts/controlplane_test.sh   # signup, keys, audit, isolation
bash scripts/loadtest.sh 3000 30s   # k6 on the hot path
```

- Dashboard: http://localhost:3000 (Keycloak, or dev login with `DEV_AUTH=1`, which `.env.example` sets)
- Keycloak admin: http://localhost:8083 (realm `saas` imported)
- Billing needs Stripe test keys in `.env`; without them the billing endpoints return 503 and the rest runs.

## Cloud version

`infra/aws` (Terraform, validates): Fargate services behind an ALB (ingest and control-plane scale separately), RDS Postgres Multi-AZ, MSK Serverless, Secrets Manager. About USD 700/month at the minimum sizes (RDS r6g.large Multi-AZ is the largest line); not applied.

## Decisions

<!-- gallery:decisions:start -->
- [0001. One shared database, tenant isolation by Postgres row-level security](docs/adr/0001-rls-tenancy.md)
- [0002. Outbox for reliable events, CQRS read models for reporting](docs/adr/0002-outbox-cqrs.md)
- [0003. Rust on the hot path, the control plane in TypeScript](docs/adr/0003-rust-hot-path.md)
- [0004. Keycloak for users, hashed API keys for machines, Stripe for billing](docs/adr/0004-auth-billing.md)
<!-- gallery:decisions:end -->

## Limits

- One Docker host; numbers are laptop numbers.
- `synchronous_commit=off` trades a small durability window for throughput; the outbox makes events recoverable. Production would tune it per workload.
- "Last used" is accurate to about 5 seconds by design.
- Stripe billing needs test keys to run end to end.
- CI is committed but not run (GitHub Actions billing).
