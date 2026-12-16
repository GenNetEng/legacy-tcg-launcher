# Local PTCGO test server (Docker)

Verification target for the launcher POC. Runs [Spirit-PTCGO](https://github.com/Bratah123/Spirit-PTCGO)
(GPL-3.0, third-party) pinned to one commit. Not part of the launcher.

```sh
./fetch-assets.sh          # once: ~1.8 GB card art to ~/ptcgo-test-server/spirit-assets
docker compose up -d --build
docker compose logs -f     # first start generates bundles; can take several minutes
docker compose down        # stop; add -v to also wipe DB, cert, and bundle cache
```

Game `cake.cfg` for this server (test account `brandon` / `password`):

```
hostname=127.0.0.1
versionURL=http://127.0.0.1:8000/
assetURL=http://127.0.0.1:8000/
```
Keep your existing four AppSecret lines. Do not add the generated cert to the macOS trust store.

Ports 8000 (HTTP) and 39389 (TCP) are published on 127.0.0.1 only.
