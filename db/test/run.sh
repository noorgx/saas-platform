#!/usr/bin/env bash
# Seeds two tenants and runs the RLS isolation test, all inside the postgres container (no host psql).
set -euo pipefail
cd "$(dirname "$0")/../.."
Q() { docker compose exec -T postgres psql -U postgres -d saas -v ON_ERROR_STOP=1 -tAc "$1"; }
A=$(Q "SELECT provision_tenant('acme','Acme','pro')")
B=$(Q "SELECT provision_tenant('globex','Globex','free')")
Q "SET app.tenant_id='$A'; INSERT INTO app_user (tenant_id,email,role) VALUES ('$A','owner@acme.test','owner');
   INSERT INTO event (tenant_id,type) VALUES ('$A','signup'),('$A','api_call');" >/dev/null
Q "SET app.tenant_id='$B'; INSERT INTO app_user (tenant_id,email,role) VALUES ('$B','owner@globex.test','owner');
   INSERT INTO event (tenant_id,type) VALUES ('$B','signup');" >/dev/null
MSYS_NO_PATHCONV=1 docker compose exec -T postgres psql -U postgres -d saas -v ON_ERROR_STOP=1 \
  -c "SET test.a='$A'; SET test.b='$B';" -f /dev/stdin < db/test/rls_test.sql 2>&1 | grep -E "ISOLATION_OK|ERROR|EXCEPTION"
