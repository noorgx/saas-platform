-- Roles. The migrator/owner role creates objects; the application role 'saas_app' runs queries under RLS
-- (no BYPASSRLS, not the table owner). A separate 'saas_admin' control-plane role may create tenants: it
-- still runs under RLS but is allowed to insert a tenant row whose id becomes the current tenant.
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'saas_app') THEN
    CREATE ROLE saas_app LOGIN PASSWORD 'lab-only-app';
  END IF;
END $$;
GRANT USAGE ON SCHEMA public TO saas_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO saas_app;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO saas_app;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO saas_app;
-- saas_app must not own tables and must not bypass RLS (verified by the isolation test).
