#!/usr/bin/env bash
set -euo pipefail

if [ $# -lt 2 ]; then
  echo "Usage: $0 <csv-path> <table-name> [db]"
  exit 1
fi

CSV_PATH="$1"
TABLE_NAME="$2"
DB_NAME="${3:-app}"

if [ ! -f "$CSV_PATH" ]; then
  echo "CSV file not found: $CSV_PATH" >&2
  exit 1
fi

echo "Importing '$CSV_PATH' into table '$TABLE_NAME' (db: $DB_NAME)" 

# Read header line
IFS= read -r HEADER_LINE < "$CSV_PATH"

# Choose a directory where the running user can create temp files.
# Prefer PostgreSQL data dirs (owned by postgres), then workspace, then /tmp.
TMP_SQL_FILE=""
for DIR in $(ls -d /var/lib/postgresql/*/main 2>/dev/null || true) "." "/tmp"; do
  if [ -d "$DIR" ] && touch "$DIR/.import_tmp_test" 2>/dev/null; then
    rm -f "$DIR/.import_tmp_test"
    TMP_SQL_FILE=$(mktemp "$DIR/create_table.XXXXXX.sql" 2>/dev/null) || true
    if [ -n "$TMP_SQL_FILE" ]; then
      break
    fi
  fi
done
if [ -z "$TMP_SQL_FILE" ]; then
  echo "Failed to create temporary SQL file in /var/lib/postgresql, workspace, or /tmp" >&2
  exit 1
fi


# Build CREATE TABLE SQL using awk (avoid python3 dependency)
echo "$HEADER_LINE" | awk -v tbl="$TABLE_NAME" 'BEGIN{FS=","}
{
  cols=""
  for(i=1;i<=NF;i++){
    g=$i
    sub(/\r$/,"",g)
    gsub(/^ +| +$/,"",g)
    if(g ~ /^".*"$/){ g=substr(g,2,length(g)-2) }
    gsub(/[^0-9A-Za-z_]/,"_",g)
    if(g=="") g="_col"
    if(g ~ /^[0-9]/) g="_" g
    cols = cols "\"" g "\" text"
    if(i<NF) cols = cols ", "
  }
  print "CREATE TABLE IF NOT EXISTS \"" tbl "\" (" cols ");"
}' | tr '[:upper:]' '[:lower:]' > "$TMP_SQL_FILE"

# Ensure postgres can read the temp SQL file
chmod 644 "$TMP_SQL_FILE" || true

echo "Creating table (if not exists)... (using $TMP_SQL_FILE)"
sudo -u postgres psql -d "$DB_NAME" -f "$TMP_SQL_FILE"

echo "Importing CSV using \copy (client-side) ..."
# Use psql \copy to import from file path inside the container
sudo -u postgres psql -d "$DB_NAME" -c "\\copy \"$TABLE_NAME\" FROM '$CSV_PATH' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')"

rm -f "$TMP_SQL_FILE" || true

echo "Import finished."
