#!/bin/sh
# Mirrors upstream run.sh without the venv. Upstream hardcodes these three paths in the
# repo root, so they are symlinked into a persistent volume (/srv/spirit-state).
set -eu
cd /srv/spirit
STATE=/srv/spirit-state

for f in server.crt server.key ptcgo_server.db; do
    ln -sf "$STATE/$f" "/srv/spirit/$f"
done

if [ ! -f "$STATE/server.crt" ]; then
    echo "[setup] Generating self-signed TLS certificate..."
    (cd "$STATE" && python /srv/spirit/spirit/network/generate_cert.py)
fi

if [ ! -f "$STATE/ptcgo_server.db" ]; then
    echo "[setup] Initializing database (test account: brandon / password)..."
    python spirit/database/setup_db.py
fi

echo "[run] Starting SpiritPTCGO..."
exec python -m spirit.main
