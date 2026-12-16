#!/bin/sh
# Mirrors upstream run.sh without the venv. Upstream hardcodes these three paths in the
# repo root, so they are symlinked into a persistent volume (/srv/spirit-state).
set -eu
cd /srv/spirit
STATE=/srv/spirit-state

for f in server.crt server.key ptcgo_server.db; do
    ln -sf "$STATE/$f" "/srv/spirit/$f"
done

# Regenerate the pair if either half is missing (partial earlier run).
if [ ! -f "$STATE/server.crt" ] || [ ! -f "$STATE/server.key" ]; then
    echo "[setup] Generating self-signed TLS certificate..."
    rm -f "$STATE/server.crt" "$STATE/server.key"
    (cd "$STATE" && python /srv/spirit/spirit/network/generate_cert.py)
fi

# DB setup writes to the symlinked path; a marker file is written only after success,
# so a half-finished setup is wiped and redone on the next start.
if [ ! -f "$STATE/.db-initialized" ]; then
    echo "[setup] Initializing database (test account: brandon / password)..."
    rm -f "$STATE/ptcgo_server.db"
    python spirit/database/setup_db.py
    touch "$STATE/.db-initialized"
fi

echo "[run] Starting SpiritPTCGO..."
exec python -m spirit.main
