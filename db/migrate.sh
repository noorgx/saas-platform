#!/bin/sh
# Applies each db/migrations/*.sql once, in order, each in its own transaction, and records it in
# schema_migrations. Safe to re-run: applied files are skipped, so every `compose up` can run it.
# Env: PGHOST, PGUSER, PGDATABASE, PGPASSWORD. Arg 1: migrations dir (default /db/migrations).
set -eu
DIR=${1:-/db/migrations}
PSQL="psql -v ON_ERROR_STOP=1 -qtA"
$PSQL -c "CREATE TABLE IF NOT EXISTS schema_migrations (version text PRIMARY KEY, applied_at timestamptz NOT NULL DEFAULT now())"
applied=0; skipped=0
for f in "$DIR"/*.sql; do
  v=$(basename "$f" .sql)
  if [ "$($PSQL -c "SELECT 1 FROM schema_migrations WHERE version = '$v'")" = "1" ]; then
    skipped=$((skipped + 1)); continue
  fi
  echo "-- applying $v"
  $PSQL --single-transaction -f "$f" -c "INSERT INTO schema_migrations (version) VALUES ('$v')"
  applied=$((applied + 1))
done
echo "MIGRATIONS_DONE applied=$applied skipped=$skipped"
