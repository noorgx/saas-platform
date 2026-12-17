-- The whole hot path in one server-side call: set the tenant, enforce quota atomically, insert the event
-- idempotently, and write the outbox record. One database round trip per ingest instead of six. Runs as
-- the caller (saas_app), so RLS still applies with the tenant it sets.
CREATE FUNCTION ingest_event(p_tenant uuid, p_type text, p_payload jsonb, p_idem text, p_period text)
RETURNS TABLE (event_id bigint, duplicate boolean, over_quota boolean)
LANGUAGE plpgsql SECURITY INVOKER AS $$
DECLARE v_id bigint; v_used bigint;
BEGIN
  PERFORM set_config('app.tenant_id', p_tenant::text, true);

  -- Claim one unit of quota atomically; reset the counter on a new month.
  UPDATE quota_state
    SET used = CASE WHEN period = p_period THEN used + 1 ELSE 1 END, period = p_period
    WHERE tenant_id = p_tenant AND (period <> p_period OR used < quota_limit)
    RETURNING used INTO v_used;
  IF v_used IS NULL THEN
    RETURN QUERY SELECT NULL::bigint, false, true; -- over quota, nothing written
    RETURN;
  END IF;

  INSERT INTO event (tenant_id, type, payload, idempotency_key)
    VALUES (p_tenant, p_type, p_payload, p_idem)
    ON CONFLICT (tenant_id, idempotency_key) WHERE idempotency_key IS NOT NULL DO NOTHING
    RETURNING id INTO v_id;

  IF v_id IS NULL AND p_idem IS NOT NULL THEN
    -- Duplicate send: refund the quota unit and report the existing event.
    UPDATE quota_state SET used = used - 1 WHERE tenant_id = p_tenant AND period = p_period;
    SELECT id INTO v_id FROM event WHERE tenant_id = p_tenant AND idempotency_key = p_idem;
    RETURN QUERY SELECT v_id, true, false;
    RETURN;
  END IF;

  INSERT INTO outbox (tenant_id, aggregate, event_type, payload)
    VALUES (p_tenant, 'event', 'event.ingested',
            jsonb_build_object('event_id', v_id, 'type', p_type, 'period', p_period));
  RETURN QUERY SELECT v_id, false, false;
END $$;
GRANT EXECUTE ON FUNCTION ingest_event(uuid, text, jsonb, text, text) TO saas_app;
