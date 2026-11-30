#!/usr/bin/env bash
# Runs migrations + permission tests against a throwaway local PostgreSQL 16 cluster
# with pgvector. Requires: postgresql-16 and postgresql-16-pgvector installed.
# Usage: backend/supabase/tests/run.sh
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
MIGRATIONS="$HERE/../migrations"
PGBIN="${PGBIN:-$(ls -d /usr/lib/postgresql/*/bin 2>/dev/null | sort -V | tail -1)}"
WORK="$(mktemp -d)"
PORT="${PGPORT_TEST:-54329}"

cleanup() { "$PGBIN/pg_ctl" -D "$WORK/data" stop -m immediate >/dev/null 2>&1 || true; rm -rf "$WORK"; }
trap cleanup EXIT

# Copy SQL into the work dir so the postgres OS user can read it regardless of repo permissions.
mkdir -p "$WORK/sql/migrations"
cp "$HERE"/*.sql "$WORK/sql/"
cp "$MIGRATIONS"/*.sql "$WORK/sql/migrations/"
HERE="$WORK/sql"
MIGRATIONS="$WORK/sql/migrations"

RUNAS=()
if [ "$(id -u)" = "0" ]; then
  chown -R postgres "$WORK" 2>/dev/null || true
  RUNAS=(runuser -u postgres --)
fi

"${RUNAS[@]}" "$PGBIN/initdb" -D "$WORK/data" -U postgres -A trust >/dev/null
"${RUNAS[@]}" "$PGBIN/pg_ctl" -D "$WORK/data" -o "-p $PORT -k $WORK -c listen_addresses=''" -l "$WORK/log" start >/dev/null

PSQL=("${RUNAS[@]}" "$PGBIN/psql" -h "$WORK" -p "$PORT" -U postgres -v ON_ERROR_STOP=1 -q)
"${PSQL[@]}" -c "create database hvacmind_test" >/dev/null
PSQL+=(-d hvacmind_test)

"${PSQL[@]}" -f "$HERE/supabase_stub.sql"
for f in "$MIGRATIONS"/*.sql; do
  case "$f" in *_storage.sql) echo "skip (Supabase-only): $(basename "$f")"; continue;; esac
  echo "apply: $(basename "$f")"
  "${PSQL[@]}" -f "$f"
done
"${PSQL[@]}" -o /dev/null -f "$HERE/rls_test.sql" 2>&1 | sed 's/^psql:[^ ]* NOTICE:  //'
