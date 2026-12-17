#!/usr/bin/env bash
# Applies every migration in order inside the postgres container (idempotent re-runs will error on
# existing objects; for a clean apply run `docker compose down -v` first).
set -euo pipefail
cd "$(dirname "$0")/.."
for f in db/migrations/*.sql; do
  echo "-- $(basename "$f")"
  MSYS_NO_PATHCONV=1 docker compose exec -T postgres psql -U postgres -d saas -q -v ON_ERROR_STOP=1 -f "/migrations/$(basename "$f")"
done
echo "migrations applied"
