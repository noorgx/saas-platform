-- Maps an authenticated Keycloak subject to its tenant, before any tenant context is set. SECURITY
-- DEFINER, owned by the migrator (bypasses RLS). Returns nothing for an unknown user.
CREATE FUNCTION resolve_user(p_sub text)
RETURNS TABLE (tenant_id uuid, user_id uuid, role text, email text)
LANGUAGE sql SECURITY DEFINER SET search_path = public AS $$
  SELECT tenant_id, id, role, email FROM app_user WHERE keycloak_sub = p_sub
$$;
REVOKE ALL ON FUNCTION resolve_user(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION resolve_user(text) TO saas_app;
