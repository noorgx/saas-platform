-- Two operations happen before a tenant context exists, so they are SECURITY DEFINER functions owned by
-- the migrator (which bypasses RLS). They are the only RLS escape hatches, each tiny and auditable.

-- Provision a tenant atomically. Returns the new tenant id; the caller then SETs app.tenant_id to it and
-- creates the owner user, API key and quota under normal RLS.
CREATE FUNCTION provision_tenant(p_slug text, p_name text, p_plan text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE new_id uuid;
BEGIN
  INSERT INTO tenant (slug, name, plan_id) VALUES (p_slug, p_name, p_plan) RETURNING id INTO new_id;
  INSERT INTO quota_state (tenant_id, period, used, quota_limit)
    VALUES (new_id, to_char(now(), 'YYYY-MM'), 0, (SELECT monthly_quota FROM plan WHERE id = p_plan));
  RETURN new_id;
END $$;

-- Resolve an API key prefix to its tenant and hash. The hot path verifies the hash itself, then SETs
-- app.tenant_id. Returns nothing for an unknown or revoked key.
CREATE FUNCTION resolve_api_key(p_prefix text)
RETURNS TABLE (tenant_id uuid, hash text) LANGUAGE sql SECURITY DEFINER SET search_path = public AS $$
  SELECT tenant_id, hash FROM api_key WHERE prefix = p_prefix AND revoked_at IS NULL
$$;

REVOKE ALL ON FUNCTION provision_tenant(text, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION resolve_api_key(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION provision_tenant(text, text, text) TO saas_app;
GRANT EXECUTE ON FUNCTION resolve_api_key(text) TO saas_app;
