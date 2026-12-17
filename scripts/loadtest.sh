#!/usr/bin/env bash
# Load the Rust ingest hot path. Provisions a tenant on a high quota, mints a key, runs k6 on the compose
# network. Usage: bash scripts/loadtest.sh [rate] [duration]
set -euo pipefail
cd "$(dirname "$0")/.."
RATE=${1:-2000}; DUR=${2:-60s}
Q() { docker compose exec -T postgres psql -U postgres -d saas -tAqc "$1"; }
Q "INSERT INTO plan (id,name,monthly_quota) VALUES ('load','Load',100000000) ON CONFLICT (id) DO UPDATE SET monthly_quota=100000000;" >/dev/null
TID=$(Q "SELECT provision_tenant('load$(date +%s)','Load','load')")
PREFIX="sk_$(head -c6 /dev/urandom | od -An -tx1 | tr -d ' \n')"
SECRET="$(head -c16 /dev/urandom | od -An -tx1 | tr -d ' \n')"
KEY="$PREFIX.$SECRET"
HASH=$(printf '%s' "$KEY" | sha256sum | cut -d' ' -f1)
Q "SET app.tenant_id='$TID'; INSERT INTO api_key (tenant_id,prefix,hash,name) VALUES ('$TID','$PREFIX','$HASH','load');" >/dev/null
mkdir -p results
MSYS_NO_PATHCONV=1 docker run --rm --network saas_default -v "$(cygpath -m "$PWD/load" 2>/dev/null || echo "$PWD/load"):/load" \
  -e INGEST=http://ingest:8080 -e API_KEY="$KEY" -e RATE="$RATE" -e DURATION="$DUR" \
  grafana/k6 run --summary-export /load/summary.json /load/ingest.js 2>&1 | grep -E "http_req_duration|http_req_failed|http_reqs|checks_succeeded|iterations\." || true
echo "--- tenant totals ---"
sleep 3
echo "events: $(Q "SELECT count(*) FROM event WHERE tenant_id='$TID'")  outbox published: $(Q "SELECT count(*) FROM outbox WHERE tenant_id='$TID' AND published_at IS NOT NULL")  usage_counter: $(Q "SELECT coalesce(count,0) FROM usage_counter WHERE tenant_id='$TID'")"
