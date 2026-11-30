#!/usr/bin/env bash
set -euo pipefail

export PGPOOL_INSTALL_DIR="${PGPOOL_INSTALL_DIR:-/opt/pgpool-II}"
CONF="${PGPOOL_INSTALL_DIR}/etc/pgpool.conf"
PCP="${PGPOOL_INSTALL_DIR}/etc/pcp.conf"
HBA="${PGPOOL_INSTALL_DIR}/etc/pool_hba.conf"
KEY="${PGPOOL_INSTALL_DIR}/etc/.pgpoolkey"

mkdir -p /var/run/pgpool "${PGPOOL_INSTALL_DIR}/etc"
cp -f "${PGPOOL_INSTALL_DIR}/etc/pgpool.conf.sample" "$CONF" 2>/dev/null || : > "$CONF"
: > "$PCP"
: > "$HBA"
: > "${PGPOOL_INSTALL_DIR}/etc/pool_passwd"
if [[ ! -s "$KEY" ]]; then
    openssl rand -hex 16 > "$KEY"
fi
chmod 0600 "$KEY" "${PGPOOL_INSTALL_DIR}/etc/pool_passwd" "$PCP"

# Defaults required for pgpool-II
export PGPOOL_PARAMS_PORT="${PGPOOL_PARAMS_PORT:-5432}"
export PGPOOL_PARAMS_LISTEN_ADDRESSES="${PGPOOL_PARAMS_LISTEN_ADDRESSES:-*}"
export PGPOOL_PARAMS_SOCKET_DIR="${PGPOOL_PARAMS_SOCKET_DIR:-/var/run/pgpool}"
export PGPOOL_PARAMS_PCP_SOCKET_DIR="${PGPOOL_PARAMS_PCP_SOCKET_DIR:-/var/run/pgpool}"
export PGPOOL_PARAMS_WD_IPC_SOCKET_DIR="${PGPOOL_PARAMS_WD_IPC_SOCKET_DIR:-/var/run/pgpool}"
export PGPOOL_PARAMS_PID_FILE_NAME="/var/run/pgpool/pgpool.pid"
export PGPOOL_PARAMS_POOL_PASSWD="${PGPOOL_INSTALL_DIR}/etc/pool_passwd"

# Apply all PGPOOL_PARAMS_* env vars cleanly into pgpool.conf
while IFS='=' read -r k v; do
    [[ "$k" == PGPOOL_PARAMS_* ]] || continue
    param="$(echo "${k#PGPOOL_PARAMS_}" | tr '[:upper:]' '[:lower:]')"
    # Remove any existing line for this parameter and append new value
    sed -i "/^${param}[[:space:]]*=/d" "$CONF"
    if [[ "$v" =~ ^[0-9]+$ ]] || [[ "$v" =~ ^(on|off|true|false)$ ]]; then
        echo "${param} = ${v}" >> "$CONF"
    else
        echo "${param} = '${v}'" >> "$CONF"
    fi
done < <(env | sort)

# Generate pool_passwd for *_USERNAME / *_PASSWORD pairs
METHOD="${PGPOOL_PASSWORD_ENCRYPTION_METHOD:-scram-sha-256}"
sed -i "/^enable_pool_hba[[:space:]]*=/d" "$CONF"
echo "enable_pool_hba = on" >> "$CONF"
if [[ "${PGPOOL_ENABLE_POOL_PASSWD:-true}" =~ ^(yes|true|on)$ ]]; then
    while IFS='=' read -r k username; do
        [[ "$k" == *_USERNAME ]] || continue
        prefix="${k%_USERNAME}"
        pw_var="${prefix}_PASSWORD"
        password="${!pw_var:-}"
        if [[ -n "$username" && -n "$password" ]]; then
            if [[ "$METHOD" == "md5" ]]; then
                "${PGPOOL_INSTALL_DIR}/bin/pg_md5" -m -f "$CONF" -u "$username" "$password" >/dev/null
            else
                "${PGPOOL_INSTALL_DIR}/bin/pg_enc" -m -k "$KEY" -f "$CONF" -u "$username" "$password" >/dev/null
            fi
        fi
    done < <(env | grep -E '^[A-Za-z0-9_]+_USERNAME=')
fi

# Generate pcp.conf
if [[ -n "${PGPOOL_PCP_USER:-}" && -n "${PGPOOL_PCP_PASSWORD:-}" ]]; then
    md5_pw="$("${PGPOOL_INSTALL_DIR}/bin/pg_md5" "${PGPOOL_PCP_PASSWORD}")"
    echo "${PGPOOL_PCP_USER}:${md5_pw}" > "$PCP"
fi

# Configure pool_hba.conf
HBA_METHOD="scram-sha-256"
[[ "$METHOD" == "md5" ]] && HBA_METHOD="md5"
cat > "$HBA" <<HBAEOF
local all all ${HBA_METHOD}
host  all all 0.0.0.0/0 ${HBA_METHOD}
host  all all ::/0 ${HBA_METHOD}
HBAEOF

# Enable auto_failback so a standby that finishes pg_basebackup slightly after
# pgpool starts (or recovers from a brief restart) automatically re-attaches.
sed -i "/^auto_failback[[:space:]]*=/d" "$CONF"
echo "auto_failback = on" >> "$CONF"

# Wait briefly for pg-0 and pg-1 to accept connections on fresh cluster init so
# pgpool does not mark pg-1 down while pg_basebackup is still running.
for _h in "${PGPOOL_PARAMS_BACKEND_HOSTNAME0:-pg-0}" "${PGPOOL_PARAMS_BACKEND_HOSTNAME1:-pg-1}"; do
    for _i in $(seq 1 30); do
        if pg_isready -h "$_h" -p 5432 >/dev/null 2>&1; then
            break
        fi
        sleep 1
    done
done

exec "${PGPOOL_INSTALL_DIR}/bin/pgpool" -n -D -f "$CONF" -F "$PCP" -a "$HBA" -k "$KEY"
