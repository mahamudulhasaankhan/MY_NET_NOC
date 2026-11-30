#!/usr/bin/env bash
set -euo pipefail

# Official postgres:19 (Debian) HA entrypoint for MY_NET NOC.
# Supports PG_REPL_MODE=master (primary) and PG_REPL_MODE=slave (streaming standby).

export PGDATA="${PGDATA:-/var/lib/postgresql/19/docker}"
REPL_MODE="${PG_REPL_MODE:-master}"
REPL_USER="${PG_REPL_USER:-replicator}"
REPL_PASS="${PG_REPL_PASSWORD:-}"
MASTER_HOST="${PG_MASTER_HOST:-pg-0}"
MASTER_PORT="${PG_MASTER_PORT:-5432}"

mkdir -p "$PGDATA"
chown -R postgres:postgres /var/lib/postgresql
chmod 700 "$PGDATA"

if [[ "$REPL_MODE" == "master" ]]; then
    # On fresh init, create replication role + pg_hba replication rule + scram-sha-256 auth.
    cat > /docker-entrypoint-initdb.d/00-ha-replication.sh <<INITEOF
#!/usr/bin/env bash
set -euo pipefail
psql -v ON_ERROR_STOP=1 --username "\$POSTGRES_USER" --dbname "\$POSTGRES_DB" <<-EOSQL
    SET password_encryption = 'scram-sha-256';
    DO \\\$\\\$
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = '${REPL_USER}') THEN
            CREATE ROLE "${REPL_USER}" WITH REPLICATION LOGIN PASSWORD '${REPL_PASS}';
        END IF;
    END
    \\\$\\\$;
    ALTER USER "\$POSTGRES_USER" WITH PASSWORD '\$POSTGRES_PASSWORD';
EOSQL
grep -q '^host replication ' "\$PGDATA/pg_hba.conf" || echo "host replication all 0.0.0.0/0 scram-sha-256" >> "\$PGDATA/pg_hba.conf"
grep -q '^host all all 0.0.0.0/0 scram-sha-256' "\$PGDATA/pg_hba.conf" || echo "host all all 0.0.0.0/0 scram-sha-256" >> "\$PGDATA/pg_hba.conf"
INITEOF
    chmod +x /docker-entrypoint-initdb.d/00-ha-replication.sh

    export POSTGRES_INITDB_ARGS="${POSTGRES_INITDB_ARGS:---auth-host=scram-sha-256 --auth-local=scram-sha-256}"
    exec docker-entrypoint.sh postgres \
        -c max_connections=500 \
        -c wal_level=replica \
        -c max_wal_senders=10 \
        -c max_replication_slots=10 \
        -c password_encryption=scram-sha-256 \
        -c listen_addresses='*'
fi

# Standby mode: basebackup from primary if PGDATA is empty.
if [[ ! -f "$PGDATA/PG_VERSION" ]]; then
    echo "[pg-ha] Standby waiting for primary ${MASTER_HOST}:${MASTER_PORT}..."
    until pg_isready -h "$MASTER_HOST" -p "$MASTER_PORT" -U "$REPL_USER" >/dev/null 2>&1; do
        sleep 2
    done
    echo "[pg-ha] Running pg_basebackup from ${MASTER_HOST}:${MASTER_PORT}..."
    rm -rf "${PGDATA:?}"/*
    PGPASSWORD="$REPL_PASS" gosu postgres pg_basebackup \
        -h "$MASTER_HOST" -p "$MASTER_PORT" -U "$REPL_USER" \
        -D "$PGDATA" -Fp -Xs -P -R
    chmod 700 "$PGDATA"
fi

exec gosu postgres postgres \
    -c max_connections=500 \
    -c wal_level=replica \
    -c hot_standby=on \
    -c password_encryption=scram-sha-256 \
    -c listen_addresses='*'
