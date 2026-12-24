#!/usr/bin/env bash
set -euo pipefail

: "${SUPABASE_URL:?set SUPABASE_URL}"
: "${RDS_URL:?set RDS_URL}"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
dump="revoshop-$(date +%Y%m%d-%H%M%S).dump"
umask 077

tables_sql="SELECT quote_ident(tablename) FROM pg_tables WHERE schemaname = 'public' ORDER BY 1"

count_rows() {
  local url=$1 tables table
  tables=$(psql "$url" -XAtq -v ON_ERROR_STOP=1 -c "$tables_sql")
  for table in $tables; do
    printf '%s %s\n' "$table" "$(psql "$url" -XAtq -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM public.$table")"
  done
}

existing=$(psql "$RDS_URL" -XAtq -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pg_tables WHERE schemaname = 'public'")
if [ "$existing" != "0" ]; then
  echo "Stopped: the target database already has $existing tables. Nothing was changed." >&2
  exit 1
fi

count_rows "$SUPABASE_URL" > "$work/source.txt"
if [ ! -s "$work/source.txt" ]; then
  echo "Stopped: no tables found in the Supabase public schema. Nothing was changed." >&2
  exit 1
fi

echo "Dumping Supabase to $dump"
pg_dump "$SUPABASE_URL" --format=custom --schema=public --no-owner --no-privileges --file="$dump"

pg_restore --list "$dump" \
  | grep -vE ' (SCHEMA - public|COMMENT - SCHEMA public|POLICY public|ROW SECURITY public|PUBLICATION TABLE) ?' \
  > "$work/list.txt"
pg_restore --use-list="$work/list.txt" --no-owner --no-privileges --file="$work/restore.sql" "$dump"
sed -i '/^SET transaction_timeout = 0;$/d' "$work/restore.sql"

echo "Restoring into RDS"
psql "$RDS_URL" -Xq -v ON_ERROR_STOP=1 --single-transaction --file="$work/restore.sql" > /dev/null

count_rows "$RDS_URL" > "$work/target.txt"
if diff "$work/source.txt" "$work/target.txt"; then
  column -t "$work/target.txt" 2>/dev/null || cat "$work/target.txt"
  echo "OK: every table has the same row count. Backup kept in $dump"
else
  echo "MISMATCH: row counts differ (< Supabase, > RDS). Do not switch the app yet." >&2
  exit 1
fi
