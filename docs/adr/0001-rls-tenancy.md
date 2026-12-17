# 0001. One shared database, tenant isolation by Postgres row-level security

Date: 2026-12-17. Status: accepted.

## Context
A multi-tenant SaaS must keep each tenant's data private. The options are a database per tenant, a schema
per tenant, or a shared schema with a `tenant_id` column.

## Decision
Shared schema, isolation enforced by Postgres row-level security (RLS):
- Every tenant-scoped table has `tenant_id` and a policy `USING (tenant_id = current_tenant())` with the
  same `WITH CHECK`, so reads, inserts, updates and deletes are all confined to the current tenant.
- `FORCE ROW LEVEL SECURITY` makes the policy apply to the table owner too.
- The application connects as `saas_app`, a role that is neither the owner nor `BYPASSRLS`. Each request
  runs in a transaction that first sets `app.tenant_id` (`SET LOCAL`), so the policy knows the tenant.
- The three operations that happen before a tenant context exists (resolve an API key, resolve a user,
  provision a tenant) are small `SECURITY DEFINER` functions, the only RLS escape hatches.
- Background workers run as `saas_worker` (`BYPASSRLS`): trusted infrastructure that crosses tenants.

## Why not a database or schema per tenant
Thousands of tenants means thousands of databases or schemas to migrate, connect to and monitor. RLS keeps
one schema and one migration path, and the isolation is enforced by the database, not by every query.

## Consequences
- A missing `SET LOCAL app.tenant_id` shows nothing (fail-closed), not another tenant's data.
- The isolation is tested (`db/test`): `saas_app` has no bypass, an unset tenant sees nothing, each tenant
  sees only its own rows, and cross-tenant insert/update/delete are refused.
- A connection pool must reset the tenant per transaction; `SET LOCAL` ties it to the transaction, so it
  cannot leak to the next borrower of the connection.
