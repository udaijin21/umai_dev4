#!/usr/bin/env bash
set -euo pipefail

# Improved startup script for devcontainer PostgreSQL
# Logs to /tmp/start-postgres.log and tries to detect Debian-packaged cluster location
LOG=/tmp/start-postgres.log
exec > >(tee -a "$LOG") 2>&1

echo "=== start-postgres.sh starting at $(date -Is) ==="

# Determine data directory:
PGDATA_CANDIDATES=(/var/lib/postgresql/data)
if [ -d /var/lib/postgresql ]; then
  for verdir in /var/lib/postgresql/*; do
    # common Debian layout: /var/lib/postgresql/<version>/main
    if [ -d "$verdir/main" ]; then
      PGDATA_CANDIDATES+=("$verdir/main")
    fi
  done
fi

PGDATA=""
for d in "${PGDATA_CANDIDATES[@]}"; do
  if [ -d "$d" ]; then
    PGDATA="$d"
    break
  fi
done

if [ -z "$PGDATA" ]; then
  PGDATA=/var/lib/postgresql/data
fi

echo "Using PGDATA=$PGDATA"

# Ensure directory exists and owned by postgres
sudo mkdir -p "$PGDATA"
sudo chown -R postgres:postgres "$PGDATA"

# Initialize database if empty
if [ ! -s "$PGDATA/PG_VERSION" ]; then
  echo "Initializing PostgreSQL data directory at $PGDATA..."
  sudo -u postgres initdb -D "$PGDATA"
fi

# Ensure pg_hba.conf allows md5 auth from anywhere (development only)
if ! sudo -u postgres grep -q "host all all 0.0.0.0/0 md5" "$PGDATA/pg_hba.conf" 2>/dev/null; then
  echo "host all all 0.0.0.0/0 md5" | sudo tee -a "$PGDATA/pg_hba.conf" >/dev/null
fi

# Find postgres binaries (use full paths because sudo may reset PATH)
PGCTL_PATH=$(ls /usr/lib/postgresql/*/bin/pg_ctl 2>/dev/null | head -n1 || true)
PG_BIN_DIR=""
if [ -n "$PGCTL_PATH" ]; then
  PG_BIN_DIR=$(dirname "$PGCTL_PATH")
  INITDB="$PG_BIN_DIR/initdb"
  PG_CTL="$PG_BIN_DIR/pg_ctl"
  PSQL="$PG_BIN_DIR/psql"
  CREATEDB="$PG_BIN_DIR/createdb"
else
  # Fallback to names on PATH
  INITDB=$(command -v initdb || true)
  PG_CTL=$(command -v pg_ctl || true)
  PSQL=$(command -v psql || true)
  CREATEDB=$(command -v createdb || true)
fi

# Start postgres (if not already running)
if ! sudo -u postgres pg_isready -d postgres >/dev/null 2>&1; then
  echo "Starting PostgreSQL (pg_ctl -D $PGDATA)..."
  if [ -n "$PG_CTL" ]; then
    # If Debian/packaged config file exists, use it via -o config_file to ensure correct settings
    CONFIG_FILE=$(ls /etc/postgresql/*/main/postgresql.conf 2>/dev/null | head -n1 || true)
    if [ -n "$CONFIG_FILE" ]; then
      sudo -u postgres "$PG_CTL" -D "$PGDATA" -o "-c config_file='$CONFIG_FILE' -c listen_addresses='*'" -w start || {
        echo "pg_ctl failed; see $LOG and system state" >&2
        exit 1
      }
    else
      sudo -u postgres "$PG_CTL" -D "$PGDATA" -o "-c listen_addresses='*'" -w start || {
        echo "pg_ctl failed; see $LOG and system state" >&2
        exit 1
      }
    fi
  else
    echo "pg_ctl not found; cannot start PostgreSQL" >&2
    exit 1
  fi
fi
else
  echo "PostgreSQL already running"
fi

# Set postgres user password and create 'app' DB if missing
if [ -n "$PSQL" ]; then
  sudo -u postgres "$PSQL" -c "ALTER USER postgres WITH PASSWORD 'password';" || true
  sudo -u postgres "$PSQL" -tc "SELECT 1 FROM pg_database WHERE datname='app'" | grep -q 1 || sudo -u postgres "$CREATEDB" -O postgres app || true
else
  echo "psql not found; skipping user/password/db setup" >&2
fi

echo "PostgreSQL is ready and listening on port 5432"
echo "Log file: $LOG"
echo "=== start-postgres.sh finished at $(date -Is) ==="
