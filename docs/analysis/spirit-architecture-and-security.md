# Spirit-PTCGO: architecture and security notes

- Source: `Spirit-PTCGO` @ commit `633f5e0` (owner's fork, unmodified). Date: 2026-12-18.
- Derived by reading code with read-only research agents; spot-checked by the main session (password hashing, `Host` header use, nginx limits, TLS fallback, file sizes). No server was run.
- Citations are `file:line` relative to the Spirit repo. Companion: `spirit-http-api.md` (endpoint reference).
- Purpose: context for a possible launcher registration handshake (#16, #19). Analysis only, not a decision.

## 1. Topology
- One Python process (`python -m spirit.main`): asyncio TCP game server (port 39389, `spirit/server/server.py`) plus an HTTP server in a daemon thread (port 8000, `spirit/server/http_server.py:805-818`). Same memory, same DB (SQLite default, MySQL/MariaDB via `SPIRIT_DATABASE_URL`, `spirit/database/connection.py`).
- Optional nginx on a VPS (`deploy/nginx-spirit.conf`): public 8000 proxies to Python on 8001. The TCP port is not proxied.
- The game client (Unity) is not in the repo. It uses HTTP for manifests, config, MOTD, login and assets, and the TCP "Warg" protocol for gameplay.

## 2. API versus frontend
- Admin dashboard: one static file, `spirit/server/admin/dashboard.html` (2,281 lines, inline CSS and vanilla JS, no build step). It calls `fetch('/admin/api/...')` and is not server-rendered. Clean UI/API split, but served by the same process and port.
- It cannot be hosted on another origin without changes: cookie `spirit_admin; Path=/admin; HttpOnly; SameSite=Lax` (no `Secure`), no CORS headers anywhere, in-memory sessions (`spirit/server/admin_auth.py`).
- Admin endpoints call DB and data modules directly (no service layer) and are a hand-written if/else chain (`admin_api.py:242+`). No OpenAPI, no versioned REST path.
- Game protocol: 12-byte header (length, request id, flags) then a body (`spirit/network/protocol.py:28-54`); bodies mostly JSON, some protobuf (`spirit/protobuf/dwd/Protobuf/`); routed by message name to 12 handler classes (`spirit/packets/router.py`, `@handle` decorator). No written spec and no versioning beyond the README targeting client 2.95.0.5815.

## 3. Game engine
- Not a separate rules engine. Rules are layered inside one engine:
  - `spirit/game/session/game_session.py` (5,692 lines): `GameSession`, match state, turn loop, checkup, KO and prizes, win conditions, every action executor, and the network sends.
  - `session/effects.py` (2,711): `EffectContext`, the API card scripts call. `passives.py`: damage math. `legal_actions.py`: `TurnState` and legal-action computation.
  - `models/board.py`: `BoardState`. `card_effects/` (~5.5k lines): shared effect code. `scripts/cards/<SET>/*.py`: 3,080 hand-coded card files (22 sets), loaded by `ScriptLoader`.
- Coupling: effect code builds and queues wire messages (`effects.py:41` imports `OutboundMsg`), and `game_session.py` imports DB modules to record results. A no-network headless harness exists (`spirit/tools/engine_selftest.py`, `effect_smoke.py`).
- Cards without scripts deal printed damage (`README.md:142-146`). Stub count unknown (`spirit/tools/effect_coverage.py` not run).
- Tests: `tests/` has 5 files, none for rules or HTTP routes. `spirit/tools/rules_selftest.py` imports modules that do not exist (stale).

## 4. Secrets and `cake.cfg`
- Keys: `hostname`, `versionURL`, `assetURL` (server-specific, the only three the README tells players to edit, `README.md:33-41`) and `IOSAppSecret`, `AndroidAppSecret`, `WindowsAppSecret`, `MacAppSecret`.
- The four `*AppSecret` values are per-platform constants in the game build ("Leave the AppSecrets", `README.md:40`). Spirit never references, generates or validates them, and their values are not in the repo. Their purpose on the client side is unknown (would need client analysis).
- Consequence: a Spirit route cannot return them unless the operator supplies them. A launcher could instead reuse the values from the installed bundle's own `cake.cfg`, if all servers accept the stock values (unverified).

## 5. Authentication and crypto
- TCP game port: TLS via `server.crt` and `server.key` (`server.py:17-29`); falls back to raw TCP with a warning if files are missing. `generate_cert.py` makes a self-signed RSA-2048 cert, CN `127.0.0.1`, 10 years. README says not to trust-store it. The client accepts it without pinning; whether it checks hostnames is unknown.
- HTTP port: no TLS. All generated URLs are `http://`. nginx config has no `ssl`. `https://host:port/` requires a TLS reverse proxy today.
- Handshake and auth (`spirit/packets/handlers/handshake.py`, `auth.py`): no signing or HMAC. `AUTH_GAS_TOKEN` sends username and token in plaintext inside TLS. CAS path: `/sso/login` issues a one-time `ST-<uuid>` ticket (TTL 600 s). Device, guest and mobile auth force-succeed with fixed passwords.
- Accounts auto-register on first login (TCP and `/sso/login`). Passwords are unsalted SHA-256 (`spirit/database/accounts.py:8-9`) compared with `==`.
- Admin: first valid admin login is auto-promoted while no admin exists (`spirit/database/admin_data.py:23-41`); `SPIRIT_ADMIN_USERS` can preset admins; setup seeds a default account (README). Session token is `secrets.token_hex(32)`, 12 h, in memory.
- Limits: TCP has a connection cap (default unlimited), per-connection packet token bucket and a 60 s pre-auth timeout (`spirit/config.py:27-51`). No per-IP or per-account login throttling on `/sso/login` or `/admin/api/login`. No server password, join password, allowlist or invite concept (friend invites only).

## 6. Threat notes
- Plain HTTP on 8000: passwords, tickets and admin login are sniffable.
- `handle_config` trusts the `Host` header and overwrites `state.SERVER_HOST` (`http_server.py:684-687`). A new route should use `PUBLIC_HOST` (`spirit/config.py:8`).
- `do_POST` reads `Content-Length` bytes with no cap (`http_server.py:435-436`); only nginx limits it (`client_max_body_size 4m`).
- nginx logs the full request line including query string by default: put any password in a body or header, never the URL. nginx caches `.txt`, `.png`, `.jpg` for 7 days: a new route must not end in those.
- Unknown paths return 200 `{}`: clients must validate response shape.

## 7. Handshake design options (not a decision)
Goal: from a single `https://host:port/` plus an optional password, give the launcher the server's `cake.cfg` without exposing secrets.

| Option | Spirit change | Over plain http | Risk if intercepted |
|---|---|---|---|
| (a) Public static GET | ~15 lines (+ operator-supplied secrets) | works | secrets readable |
| (b) Password-gated POST | route, env var, constant-time compare, throttle | works but password and secrets in clear | both leak |
| (c) Challenge-response | nonce state, HMAC | password hidden, response still readable | secrets readable |
| (d) One-time invite token | token store, admin mint endpoint | works, replayable until used | single use limits damage |
| (e) Pinned self-signed cert (TOFU) | TLS on HTTP, expose fingerprint | no | strongest, most work |

Notes:
- Launcher rule today: https only, http only for loopback. Spirit speaks only http, so any https target is a reverse proxy (nginx, Caddy) in front.
- Smallest secure shape: the handshake returns only the three server-specific keys; the launcher takes the four secrets from the installed bundle (or a server-supplied override when the operator configures one). Then nothing secret crosses the wire, and an optional password in a POST body over https is enough for access control. Spirit still needs a throttle for it.
- Any Spirit change is a third-party change (hard stop in the owner's workflow) and needs its own plan and approval.

## 8. Not determined
- What the client does with the AppSecrets; whether other servers use different values.
- Whether the client verifies TLS certs or hostnames, and whether it accepts https `versionURL` and `assetURL`.
- Matchmaking session construction, win-condition coverage, number of stubbed cards, whether the selftests pass.
- Full admin endpoint list and shapes beyond login, session, metrics and overview.
