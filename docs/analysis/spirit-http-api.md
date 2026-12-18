# Spirit-PTCGO HTTP API (usable today)

- Source: `Spirit-PTCGO` @ commit `633f5e0` (clean fork). Date: 2026-12-18.
- Derived by READING code only. No server was run and no live endpoint was called. Example curls are untested.
- Citations are `file:line` relative to the Spirit repo. `http_server.py` = `spirit/server/http_server.py`.
- Base for examples: `http://127.0.0.1:8000` (default `HTTP_PORT` 8000, `spirit/config.py:10`).

## 1. Summary table

| Method | Path / match rule | Auth | Response | Purpose | Launcher today? |
|---|---|---|---|---|---|
| GET | `/health` (exact) | public | JSON | liveness/readiness | yes |
| GET | ends with `manifest.json` | public | JSON | patcher/client version info | yes (caveat: Host-derived links) |
| GET | ends with `messaging/manifest.json` | public | JSON | tournament messaging stub | no (client internal) |
| GET | ends with `manifest.version` | public | integer as text (`application/json` header) | asset manifest content version | caveat (opaque number) |
| GET | ends with `.manifest` | public | gzip | full asset manifest | no |
| GET | ends with `config.json` or `dynamic_config.json` | public | JSON | client dynamic config | caveat: has side effect |
| GET | ends with `motd.json` | public | JSON | message of the day | yes |
| GET/POST | ends with `sso/login` | public | HTML / 302 | CAS login mock | no (auto-registers accounts) |
| GET | ends with `placeholder.png` | public | PNG | 1x1 transparent | no |
| GET | ends with `eula/en_us_agreement_pc.txt`, `privacypolicy/en_us_privacy_policy_pc.txt` | public | text | EULA/privacy | no |
| GET | ends with `.unity3d` | public | binary | asset bundles | no |
| GET/HEAD | ends with `.obb` | public | binary | Android OBB | no |
| GET | anything else | public | `{}` | fallback | no |
| GET | `/admin` | public | HTML | dashboard page | no |
| GET/POST | `/admin/api/*` | admin session cookie | JSON | admin API | caveat (needs operator creds) |

## 2. Public endpoint detail

Dispatch: `do_GET` at `http_server.py:290`, `do_POST` at `:434`. Every GET increments the `http_requests` counter (`:292`). Query strings are ignored (`:295`).

### GET /health  (`:297`, `_serve_health` `:393-405`)
- 200 `{"status":"ok","ready":true}` once `data_sync.CARDS_DB` is non-empty; otherwise 503 `{"status":"loading","ready":false}` (also on import error) (`:395-402`).
- Both fields dynamic, from card DB load state. No caching headers, no params.
- `curl -i http://127.0.0.1:8000/health`

### GET .../manifest.json  (`:314`, `handle_patch_manifest` `:464-475`)
```json
{"LatestWindowsPatcherVersion":240,"LatestMacPatcherVersion":240,
 "LatestWindowsClientVersion":5815,"LatestMacClientVersion":5815,
 "WindowsPatcherDownloadLink":"http://<host>/refresher.zip",
 "MacPatcherDownloadLink":"http://<host>/refresher.zip"}
```
- The four version numbers are HARDCODED (`:468-471`). The two links use the request `Host` header, falling back to `state.SERVER_HOST` (`:466`). 200 always. Does not write state.
- `/refresher.zip` is not a route: it would hit the product-image block then fallback `{}` (see section 5), so the link is not downloadable from this code. (Inference; no refresher.zip handler found in http_server.py.)
- `curl http://127.0.0.1:8000/manifest.json`

### GET .../messaging/manifest.json  (`:313`, `:477-480`)
- `{"cdn_url":"http://<host>/","messaging":[]}`. `cdn_url` from Host header; `messaging` hardcoded empty.

### GET .../manifest.version  (`:315`, `:485-494`)
- Body is a bare integer string (e.g. `123456`), header says `application/json`. Value is `manifest_manager.version_for(android)` (`manifest_manager.py:366`); it is `content_version(crc32 of bundle descriptors)` (`:337`), so it changes only when asset content changes. Starts at 0 until a manifest is generated (`:23`). Android variant if `/android/` is anywhere in the lowercase path (`:482-483`).
- `curl http://127.0.0.1:8000/android/manifest.version`

### GET .../.manifest  (`:316`, `:496-505`)
- gzip body (`application/x-gzip`) of JSON `{platform,version,bundles,preloadBundles,forceloadBundles}` (`manifest_manager.py:339-345`). Regenerates the manifest on every call (`:499`), so it can be expensive. `/android/` in path selects the Android manifest.

### GET .../config.json and .../dynamic_config.json  (`:317-318`, `handle_config` `:683-700`)
```json
{"hostName":"http://<host>/cas","AssetURL":"http://<host>/",
 "collectorURL":"http://<host>/collector/","helpButtonDestination":"http://<host>/help/",
 "localizedSignup":"http://<host>/signup/","serviceID":"pokemon_tcgo",
 "bacgroundRelease":"lobby"}
```
- URL fields all from the `Host` header (default `state.SERVER_HOST`); `serviceID`, `bacgroundRelease` (sic) hardcoded.
- SIDE EFFECT: writes `state.SERVER_HOST = host` (`:687`) from an unauthenticated request. A launcher calling this with a different Host header changes what later requests without Host fall back to. Avoid calling it from a probe.
- Initial `SERVER_HOST` = `PUBLIC_HOST:HTTP_PORT` (`state.py:36`); `PUBLIC_HOST` from env `SPIRIT_PUBLIC_HOST`, default `127.0.0.1` (`config.py:8`).

### GET .../motd.json  (`:319`, `handle_motd` `:702-714`)
```json
{"message":{"en":"...","en_US":"...","en_UK":"..."},"urgency":"High","date":<epoch_ms>}
```
- Message text is HARDCODED to "Welcome to Brandon's PTCGO Private Server!" in all three locales (`:707-709`), `urgency` hardcoded `"High"`, `date` = current time in ms (changes every call). Not operator-configurable without code edits.

### GET/POST .../sso/login  (`:320`, `:446`, `handle_cas_login` `:716-794`)
- GET: HTML form with mock `lt`/`execution` tokens (200).
- POST (form-encoded `username`,`password`): unknown username is AUTO-REGISTERED (`:763-766`); on success 302 to `http://<host>/cas/sso/login?ticket=ST-<uuid>` and issues a ticket (TTL 600 s, `state.py:11`); on failure 200 "Authentication Failed..." (`:786-794`). A launcher must not call this: it would create accounts and issue tickets.

### Static / binary
- `placeholder.png`: 1x1 PNG (`:424-432`). EULA/privacy: read `assets/eula/*.txt`, fall back to `{}` if missing (`:385-422`).
- `.unity3d`: `handle_cdn_asset` (`:507`), fuzzy filename matching, large bundles. `.obb`: `OBB_DIR/<basename>`, 404 if absent, `x-amz-meta-s3cmd-attrs: md5:...` header, supports HEAD (`:366-383`).

### Fallback  (`handle_default` `:797-804`)
- 200 `application/json` body `{}` for ANY unmatched path (also non-routed POST, `:453`).

## 3. Admin API  (`admin_api.py`, `admin_auth.py`)

Auth flow (`admin_api.py:183-239`, `admin_auth.py`):
1. `POST /admin/api/login` with JSON `{"username","password"}` -> 200 `{"ok":true,"username":...}` and `Set-Cookie: spirit_admin=<64-hex token>; Path=/admin; HttpOnly; SameSite=Lax; Max-Age=43200` (`admin_auth.py:5-6,52-56`). Failure: 401 `{"ok":false,"error":...}`.
2. Send the cookie on later requests (`Cookie: spirit_admin=...`, parsed at `admin_auth.py:41-49`). Sessions are in-memory, 12 h TTL, lost on server restart. No bearer token or token file exists.
3. `GET /admin/api/session` -> `{"ok":true,"authenticated":bool,"username"?}` (no auth needed). `POST /admin/api/logout` clears it.
4. Everything else without a valid session -> 401 `{"ok":false,"error":"authentication required"}` (`:232-233`).
- Credentials: must be a game account with `is_admin`. Bootstrap: if NO admin exists, the first valid account login is auto-promoted (`spirit/database/admin_data.py:24-39`). README (line 223) documents a seeded admin account; see it there (not reproduced here). The operator must supply the admin username/password to the launcher.
- Response envelope: `{"ok":true,...}` / `{"ok":false,"error":...}` (`:39-48`). Bad JSON body -> 400.

Endpoints behind the session (line refs in `_dispatch`, `admin_api.py`):
- GET `metrics` (244): `{"ts", "counters":{...}, "gauges":{...}, "event_loop_lag":{count,p50_ms,p95_ms,p99_ms,max_ms}}` (`metrics.py:43-56`). Gauges registered: `connections` (open TCP clients, `server.py:41`), `authenticated` (logged-in accounts, `:42`), `outbound_pending_bytes`, `active_matches`, `matchmaking_queued`, `pending_pairings` (`manager.py:54-57`). Counters seen: `http_requests`, `cas_tickets_issued`. Candidate for "players online" = `gauges.authenticated`. Note: the response here is NOT wrapped in `{"ok":true}` (`:245`).
- GET `overview` (248): counts of accounts, codes, shop items, pages, trades, plus eligible sets.
- GET `products` (259), `accounts` (262; lists accounts, likely PII), `trades` (295), `cards/search` (298), POST `cards/search` (301), POST `cards/lookup` (325), GET `card-image/*` (339).
- POST `accounts/grant-all-cards` (265), `accounts/grant-all-products` (276), `accounts/set-admin` (287).
- `versus-seasons` (350), `formats` (368), `tournaments` (387), POST `tournaments/toggle` (405), `tournaments/delete` (416), GET `tournaments/standings/*` (422), `codes` (430), `codes/update` (448), `codes/delete` (459), `shop` (465), `shop/toggle` (488), `shop/delete` (501), `pages` (559), `pages/toggle` (592), `pages/delete` (612), `pages/assets` (508), `pages/assets/refresh` (511), `pages/assets/custom` (522), `pages/assets/thumb/*` (545), `pages/assets/preview/*` (552). Methods for the unqualified ones are not checked in the dispatch line; read the handlers before use.
- Launcher-usable: only `session`, `login`, `metrics`, and maybe `overview` (read-only). The rest mutate game data; do not use.

## 4. Matching rules and pitfalls
- Order in `do_GET`: `/health`, `/admin*`, `.unity3d`, `.obb`, product-image block, then `routes` dict in insertion order using `endswith` (`:297-356`). `messaging/manifest.json` is listed before `manifest.json` so it wins (`:313-314`). Any path ending e.g. `x/manifest.json` or `/android/anything/config.json` matches; path prefix is ignored.
- Product-image block (`:328-350`): runs when the path contains `/products/` OR does not end in `.unity3d/.json/.txt`. It looks up `basename(path).lower()` in `assets/products/*` dirs and returns a PNG if a file exists, BEFORE the routes. So `/sso/login`, `.manifest`, `manifest.version` paths run a filesystem lookup first; a same-named product file would shadow them.
- Unknown path: 200 `{}` (`:797`). Never rely on status codes to detect absence of an endpoint; validate body shape.
- HEAD: only `.obb` handled; everything else (including `/health`) returns 404 with length 0 (`:358-364`). Use GET for probing.
- No other verbs implemented (PUT/DELETE would hit the base class and 501; not verified).
- HTTP/1.1 keep-alive, 60 s idle timeout (`:255-256`).
- nginx (`deploy/nginx-spirit.conf`): public :8000 -> Python 127.0.0.1:8001 (`:6,25,30`); Host preserved with `$http_host` (`:44`). `.unity3d` cached 365 d (`:51-54`). `~ \.(png|jpg|txt)$` cached 7 d (`:70-73`). Everything else uncached (`:80-83`). Note `.json` is not cached, so `motd.json` and `config.json` are fresh. Anything ending `.txt` or `.png`, even an unknown path, is cached 7 d. `/health` goes through uncached.
- Deployed topology differs from local: with nginx, the launcher talks to :8000; direct Python run uses `SPIRIT_HTTP_PORT` (default 8000).

## 5. Launcher use
Already used by the launcher (per brief; I did not re-read the launcher repo's probe, so confirm in `LauncherCore`'s `ServerProbe`): `/health`, `motd.json`, `manifest.json`.

| Need | Source today | Notes |
|---|---|---|
| Reachable / ready | `GET /health` | 503 means still loading, not down |
| Banner text | `motd.json` -> `message.en` | text is hardcoded server-side; `date` is "now", not a post time |
| Client version | `manifest.json` -> `LatestWindowsClientVersion` / `LatestMacClientVersion` | hardcoded 5815; patcher 240 |
| Content-changed check | `manifest.version` | opaque CRC-derived int |
| Player count | admin `metrics.gauges.authenticated` / `connections` | needs admin cookie; no public endpoint |
| Server name | NOT AVAILABLE | no field in any public response; motd text is the nearest thing |
| cake.cfg | NOT AVAILABLE | no route serves it; README says users hand-edit it (`README.md:33-40`) |
| Public player count | NOT AVAILABLE | only via admin API |
| Host / asset URLs | `config.json` | reflects whatever Host you sent, plus a side effect |

Gaps: server name, public player count, cake.cfg, per-server version string, and a refresher download are all absent. Adding a `launcher/cake.cfg` route would be a server code change (the coordinator noted ~15 lines in the `routes` dict).

## 6. Not verified
- Anything about runtime behavior (no server run). Content-type/gzip of `.manifest` output and exact `manifest.version` values.
- `content_version()` semantics (not read). Whether `/refresher.zip` exists anywhere (only the link is generated).
- Methods and request/response shapes of admin endpoints other than login/logout/session/metrics/overview.
- Exact seeded admin credentials/mechanism (README mentions one; `db` seed code not read).
- Whether the launcher's `ServerProbe` reads exactly these fields (launcher repo not read for this).
- PUT/DELETE/OPTIONS behavior; behavior behind other proxies; TLS (none in the HTTP server; the cert generator is for the TCP side per README).
