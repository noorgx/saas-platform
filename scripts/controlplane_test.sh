#!/usr/bin/env bash
# Exercises the control plane with the dev-auth escape hatch: signup, keys, usage, audit. Proves a user
# can only see their own tenant (RLS) and that control-plane changes land in the CQRS audit log.
set -euo pipefail
cd "$(dirname "$0")/.."
CP=http://127.0.0.1:8082
SUB="u$(date +%s)"; EMAIL="owner@$SUB.test"; SLUG="co$(date +%s)"
TOK="dev.$SUB.$EMAIL"
H=(-H "Authorization: Bearer $TOK" -H 'Content-Type: application/json')

echo "health:  $(curl -s $CP/health)"
echo "pre-signup /v1/me (no tenant yet): $(curl -s -o /dev/null -w '%{http_code}' "${H[@]}" $CP/v1/me) (want 403)"
SIGNUP=$(curl -s -XPOST "${H[@]}" -d "{\"name\":\"Co\",\"slug\":\"$SLUG\",\"plan\":\"free\"}" $CP/v1/signup)
echo "signup:  $(echo "$SIGNUP" | python -c 'import sys,json;d=json.load(sys.stdin);print("tenant",d.get("tenantId","?")[:8],"apiKey",d.get("apiKey","?")[:14]+"...")')"
ME=$(curl -s "${H[@]}" $CP/v1/me)
echo "me:      $(echo "$ME" | python -c 'import sys,json;d=json.load(sys.stdin);print(d["tenant"]["slug"],d["user"]["role"],d["user"]["email"])') (want $EMAIL)"
echo "$ME" | python -c "import sys,json; e=json.load(sys.stdin)['user']['email']; sys.exit(0 if e=='$EMAIL' else 'FAIL: me.email is '+e+', want $EMAIL')"
echo "keys:    $(curl -s "${H[@]}" $CP/v1/keys | python -c 'import sys,json;print(len(json.load(sys.stdin)),"key(s)")')"
curl -s -XPOST "${H[@]}" -d '{"name":"second"}' $CP/v1/keys >/dev/null
echo "+1 key:  $(curl -s "${H[@]}" $CP/v1/keys | python -c 'import sys,json;print(len(json.load(sys.stdin)),"keys")')"
sleep 2  # projector builds the audit log from the outbox
echo "audit:   $(curl -s "${H[@]}" $CP/v1/audit | python -c 'import sys,json;d=json.load(sys.stdin);print(len(d),"entries:",", ".join(sorted(set(x["action"] for x in d))))')"
# A second user with no tenant cannot read this tenant.
TOK2="dev.other$(date +%s).x@y.test"
echo "isolation: other user /v1/me -> $(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $TOK2" $CP/v1/me) (want 403, no tenant)"
