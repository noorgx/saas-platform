#!/usr/bin/env bash
# Applies pending migrations through the migrator service (db/migrate.sh): each file once, tracked in
# schema_migrations, so it is safe to run any number of times.
set -euo pipefail
cd "$(dirname "$0")/.."
docker compose run --rm migrator
