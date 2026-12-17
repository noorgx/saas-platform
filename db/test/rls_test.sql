-- Proves tenant isolation under RLS. Run as saas_app (non-superuser, FORCE RLS applies).
-- Any failure raises an exception, so a clean run with ISOLATION_OK is the pass.
\set ON_ERROR_STOP on
SET ROLE saas_app;

-- saas_app must not be able to bypass RLS.
DO $$ BEGIN
  IF (SELECT rolbypassrls FROM pg_roles WHERE rolname = 'saas_app') THEN
    RAISE EXCEPTION 'saas_app has BYPASSRLS; isolation is not enforced';
  END IF;
END $$;

-- With no tenant set, tenant-scoped tables show nothing.
DO $$ BEGIN
  PERFORM set_config('app.tenant_id', '', false);
  IF (SELECT count(*) FROM event) <> 0 THEN RAISE EXCEPTION 'rows visible with no tenant set'; END IF;
END $$;

-- Tenant A sees only A.
DO $$
DECLARE a uuid; b uuid; n int;
BEGIN
  a := current_setting('test.a')::uuid;
  b := current_setting('test.b')::uuid;

  PERFORM set_config('app.tenant_id', a::text, false);
  SELECT count(*) INTO n FROM event;
  IF n <> 2 THEN RAISE EXCEPTION 'tenant A expected 2 events, saw %', n; END IF;
  IF EXISTS (SELECT 1 FROM event WHERE tenant_id = b) THEN RAISE EXCEPTION 'tenant A can see tenant B events'; END IF;
  IF (SELECT count(*) FROM app_user) <> 1 THEN RAISE EXCEPTION 'tenant A user count wrong'; END IF;
  IF (SELECT count(*) FROM tenant) <> 1 THEN RAISE EXCEPTION 'tenant A sees other tenant rows'; END IF;

  -- Tenant B sees only B.
  PERFORM set_config('app.tenant_id', b::text, false);
  SELECT count(*) INTO n FROM event;
  IF n <> 1 THEN RAISE EXCEPTION 'tenant B expected 1 event, saw %', n; END IF;

  -- Writing another tenant's id is refused by the WITH CHECK, even while set to A.
  PERFORM set_config('app.tenant_id', a::text, false);
  BEGIN
    INSERT INTO event (tenant_id, type) VALUES (b, 'forged');
    RAISE EXCEPTION 'cross-tenant insert was allowed';
  EXCEPTION WHEN insufficient_privilege OR check_violation THEN NULL; -- expected
  END;

  -- Updating/deleting another tenant's rows affects nothing (they are invisible).
  UPDATE event SET type = 'tampered' WHERE tenant_id = b;
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n <> 0 THEN RAISE EXCEPTION 'tenant A updated % tenant B rows', n; END IF;
  DELETE FROM event WHERE tenant_id = b;
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n <> 0 THEN RAISE EXCEPTION 'tenant A deleted % tenant B rows', n; END IF;

  RAISE NOTICE 'ISOLATION_OK';
END $$;
