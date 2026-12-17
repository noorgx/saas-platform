-- Records API key use off the hot path. Ingest keeps "last used" times in memory and flushes them here in
-- one call every few seconds. SECURITY DEFINER because a batch spans tenants and saas_app has no
-- cross-tenant write; it can only move last_used_at forward.
CREATE FUNCTION touch_api_keys(p_prefixes text[], p_used_at timestamptz[])
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = public AS $$
  UPDATE api_key k
     SET last_used_at = GREATEST(COALESCE(k.last_used_at, '-infinity'::timestamptz), u.used_at)
    FROM unnest(p_prefixes, p_used_at) AS u(prefix, used_at)
   WHERE k.prefix = u.prefix
$$;
REVOKE ALL ON FUNCTION touch_api_keys(text[], timestamptz[]) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION touch_api_keys(text[], timestamptz[]) TO saas_app;
