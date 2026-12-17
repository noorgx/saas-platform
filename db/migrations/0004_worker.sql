-- Background workers (the outbox relay and the CQRS projector) legitimately operate across all tenants,
-- so they run as a trusted infrastructure role with BYPASSRLS. Tenant-facing code still uses saas_app.
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'saas_worker') THEN
    CREATE ROLE saas_worker LOGIN PASSWORD 'lab-only-worker' BYPASSRLS;
  END IF;
END $$;
GRANT USAGE ON SCHEMA public TO saas_worker;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO saas_worker;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO saas_worker;

-- Exactly-once projection: an outbox id is applied to the read models at most once, even if Redpanda
-- redelivers the message. The projector inserts here first and only applies when the insert is new.
CREATE TABLE projection_applied (
  outbox_id  bigint PRIMARY KEY,
  applied_at timestamptz NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT ON projection_applied TO saas_worker;
