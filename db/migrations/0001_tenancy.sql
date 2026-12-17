-- Multi-tenant core with Postgres row-level security. Every tenant-scoped table carries tenant_id and a
-- policy that only shows rows for the tenant set on the connection (SET LOCAL app.tenant_id). FORCE ROW
-- LEVEL SECURITY makes the policy apply to the table owner too, and the application connects as a role
-- that is neither the owner nor BYPASSRLS, so isolation cannot be sidestepped from the app.

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- Global config (no tenant scope): the billing plans.
CREATE TABLE plan (
  id            text PRIMARY KEY,                 -- 'free', 'pro', 'scale'
  name          text NOT NULL,
  monthly_quota bigint NOT NULL CHECK (monthly_quota >= 0),
  stripe_price_id text,
  created_at    timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE tenant (
  id                     uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  slug                   text NOT NULL UNIQUE CHECK (slug ~ '^[a-z][a-z0-9-]{1,38}[a-z0-9]$'),
  name                   text NOT NULL,
  plan_id                text NOT NULL REFERENCES plan(id),
  status                 text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'suspended', 'cancelled')),
  stripe_customer_id     text UNIQUE,
  stripe_subscription_id text UNIQUE,
  created_at             timestamptz NOT NULL DEFAULT now()
);

-- Helper: the current tenant for this connection, or NULL when unset (then tenant-scoped tables show nothing).
CREATE FUNCTION current_tenant() RETURNS uuid LANGUAGE sql STABLE AS $$
  SELECT nullif(current_setting('app.tenant_id', true), '')::uuid
$$;

-- One macro-like block below per tenant-scoped table: add tenant_id, enable + force RLS, add the policy.

CREATE TABLE app_user (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id    uuid NOT NULL REFERENCES tenant(id) ON DELETE CASCADE,
  email        text NOT NULL,
  keycloak_sub text,
  role         text NOT NULL DEFAULT 'member' CHECK (role IN ('owner', 'admin', 'member')),
  created_at   timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, email)
);

CREATE TABLE api_key (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id    uuid NOT NULL REFERENCES tenant(id) ON DELETE CASCADE,
  prefix       text NOT NULL,                     -- shown in the UI, e.g. 'sk_ab12cd34'
  hash         text NOT NULL,                     -- sha256 of the full secret; the secret is shown once
  name         text NOT NULL,
  last_used_at timestamptz,
  revoked_at   timestamptz,
  created_at   timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX api_key_prefix ON api_key (prefix);

-- The hot-path table: ingested events. idempotency_key makes a retried send a no-op per tenant.
CREATE TABLE event (
  id              bigint GENERATED ALWAYS AS IDENTITY,
  tenant_id       uuid NOT NULL REFERENCES tenant(id) ON DELETE CASCADE,
  type            text NOT NULL,
  payload         jsonb NOT NULL DEFAULT '{}',
  idempotency_key text,
  received_at     timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, id)
);
CREATE UNIQUE INDEX event_idem ON event (tenant_id, idempotency_key) WHERE idempotency_key IS NOT NULL;

-- Outbox: domain events written in the same transaction as the state change, relayed to Redpanda once.
CREATE TABLE outbox (
  id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tenant_id    uuid NOT NULL REFERENCES tenant(id) ON DELETE CASCADE,
  aggregate    text NOT NULL,
  event_type   text NOT NULL,
  payload      jsonb NOT NULL,
  created_at   timestamptz NOT NULL DEFAULT now(),
  published_at timestamptz
);
CREATE INDEX outbox_unpublished ON outbox (id) WHERE published_at IS NULL;

-- CQRS read model: usage per tenant per UTC month, built by the projector from events.
CREATE TABLE usage_counter (
  tenant_id uuid NOT NULL REFERENCES tenant(id) ON DELETE CASCADE,
  period    text NOT NULL,                        -- 'YYYY-MM'
  count     bigint NOT NULL DEFAULT 0,
  PRIMARY KEY (tenant_id, period)
);

-- Quota state checked on the hot path (updated by the projector; the hot path reads it).
CREATE TABLE quota_state (
  tenant_id   uuid PRIMARY KEY REFERENCES tenant(id) ON DELETE CASCADE,
  period      text NOT NULL,
  used        bigint NOT NULL DEFAULT 0,
  quota_limit bigint NOT NULL
);

-- CQRS read model: the audit log, built from outbox events.
CREATE TABLE audit_log (
  id        bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tenant_id uuid NOT NULL REFERENCES tenant(id) ON DELETE CASCADE,
  actor     text NOT NULL,
  action    text NOT NULL,
  target    text,
  metadata  jsonb NOT NULL DEFAULT '{}',
  at        timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX audit_tenant_at ON audit_log (tenant_id, at DESC);

-- Apply RLS to every tenant-scoped table uniformly.
DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['tenant', 'app_user', 'api_key', 'event', 'outbox', 'usage_counter', 'quota_state', 'audit_log']
  LOOP
    EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('ALTER TABLE %I FORCE ROW LEVEL SECURITY', t);
    IF t = 'tenant' THEN
      -- The tenant row itself is visible when it is the current tenant.
      EXECUTE 'CREATE POLICY tenant_isolation ON tenant USING (id = current_tenant()) WITH CHECK (id = current_tenant())';
    ELSE
      EXECUTE format(
        'CREATE POLICY tenant_isolation ON %I USING (tenant_id = current_tenant()) WITH CHECK (tenant_id = current_tenant())', t);
    END IF;
  END LOOP;
END $$;

INSERT INTO plan (id, name, monthly_quota) VALUES
  ('free', 'Free', 10000),
  ('pro', 'Pro', 1000000),
  ('scale', 'Scale', 50000000);
