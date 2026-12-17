#!/usr/bin/env bash
# End-to-end data-plane test: provision a tenant, mint an API key, send events to the Rust ingest hot path,
# then prove outbox -> Redpanda -> CQRS read models, idempotency, and quota enforcement.
set -euo pipefail
cd "$(dirname "$0")/.."
Q() { docker compose exec -T postgres psql -U postgres -d saas -tAqc "$1"; }
ING=http://127.0.0.1:8081
CT='Content-Type: application/json'

# Fresh tenant each run (unique slug), on a tiny quota so the quota test is quick.
SLUG="e2e$(date +%s)"
Q "INSERT INTO plan (id,name,monthly_quota) VALUES ('tiny','Tiny',5) ON CONFLICT (id) DO UPDATE SET monthly_quota=5;" >/dev/null
TID=$(Q "SELECT provision_tenant('$SLUG','E2E','tiny')")
PREFIX="sk_$(head -c6 /dev/urandom | od -An -tx1 | tr -d ' \n')"
SECRET="$(head -c16 /dev/urandom | od -An -tx1 | tr -d ' \n')"
KEY="$PREFIX.$SECRET"
HASH=$(printf '%s' "$KEY" | sha256sum | cut -d' ' -f1)
Q "SET app.tenant_id='$TID'; INSERT INTO api_key (tenant_id,prefix,hash,name) VALUES ('$TID','$PREFIX','$HASH','e2e');" >/dev/null

post() { curl -s -o /dev/null -w '%{http_code}' -XPOST "$ING/v1/events" -H "Authorization: Bearer $KEY" -H "$CT" -d "$1"; }

echo "auth bad key:   $(curl -s -o /dev/null -w '%{http_code}' -XPOST "$ING/v1/events" -H 'Authorization: Bearer sk_bad.key' -H "$CT" -d '{"type":"x"}') (want 401)"
echo -n "ingest 3:       "; for i in 1 2 3; do echo -n "$(post "{\"type\":\"api_call\",\"payload\":{\"n\":$i}}") "; done; echo "(want 202 202 202)"
echo "idempotent:     first $(post '{"type":"api_call","idempotency_key":"abc"}') repeat $(post '{"type":"api_call","idempotency_key":"abc"}') (want 202 202, counted once)"
sleep 3  # let relay + projector catch up

EVENTS=$(Q "SELECT count(*) FROM event WHERE tenant_id='$TID'")
OB_TOTAL=$(Q "SELECT count(*) FROM outbox WHERE tenant_id='$TID'")
OB_PUB=$(Q "SELECT count(*) FROM outbox WHERE tenant_id='$TID' AND published_at IS NOT NULL")
USAGE=$(Q "SELECT coalesce(count,0) FROM usage_counter WHERE tenant_id='$TID'")
echo "events in db:   $EVENTS (want 4: 3 + 1 idempotent)"
echo "outbox:         $OB_PUB/$OB_TOTAL published (want 4/4)"
echo "usage_counter:  $USAGE (CQRS read model, want 4)"

echo -n "quota (limit 5): "; CODES=""; for i in 1 2 3 4 5 6; do CODES="$CODES $(post "{\"type\":\"burst\",\"idempotency_key\":\"q$i\"}")"; done; echo "$CODES (want 202s then 429)"
USED=$(Q "SELECT used||'/'||quota_limit FROM quota_state WHERE tenant_id='$TID'")
echo "quota_state:    $USED (want 5/5, capped)"
