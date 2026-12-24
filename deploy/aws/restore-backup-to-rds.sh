#!/usr/bin/env bash
set -euo pipefail

: "${RDS_URL:?set RDS_URL}"
dump=${1:?usage: restore-backup-to-rds.sh FILE.dump}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
umask 077

tables_sql="SELECT quote_ident(tablename) FROM pg_tables WHERE schemaname = 'public' ORDER BY 1"

existing=$(psql "$RDS_URL" -XAtq -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pg_tables WHERE schemaname = 'public'")
if [ "$existing" != "0" ]; then
  echo "Stopped: the target database already has $existing tables. Nothing was changed." >&2
  exit 1
fi

pg_restore --list "$dump" \
  | grep -E '^[0-9]+; [0-9]+ [0-9]+ [A-Z ]+ public ' \
  | grep -vE ' (POLICY|ROW SECURITY|PUBLICATION TABLE|ACL|DEFAULT ACL) public ' \
  > "$work/list.txt"
if ! grep -q ' TABLE DATA public ' "$work/list.txt"; then
  echo "Stopped: no public tables found in $dump. Nothing was changed." >&2
  exit 1
fi

pg_restore --use-list="$work/list.txt" --no-owner --no-privileges --file="$work/restore.sql" "$dump"
sed -i '/^SET transaction_timeout = 0;$/d' "$work/restore.sql"

awk '/^COPY public\./ {t = $2; sub(/^public\./, "", t); n = 0; c = 1; next}
     c && /^\\\.$/ {print t, n; c = 0; next}
     c {n++}' "$work/restore.sql" | sort > "$work/source.txt"

echo "Restoring $dump into RDS"
psql "$RDS_URL" -Xq -v ON_ERROR_STOP=1 --single-transaction --file="$work/restore.sql" > /dev/null

for table in $(psql "$RDS_URL" -XAtq -v ON_ERROR_STOP=1 -c "$tables_sql"); do
  printf '%s %s\n' "$table" "$(psql "$RDS_URL" -XAtq -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM public.$table")"
done | sort > "$work/target.txt"

if diff "$work/source.txt" "$work/target.txt"; then
  cat "$work/target.txt"
  echo "OK: every table has the same row count as the backup."
else
  echo "MISMATCH: row counts differ (< backup, > RDS). Do not start the app yet." >&2
  exit 1
fi
