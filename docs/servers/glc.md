# GLC PTCGO server

Community server for Gym Leader Challenge. Unofficial fan project, free and non-commercial, not affiliated with The Pokemon Company, Nintendo, Creatures or GAME FREAK. Built on Spirit PTCGO, PTCGO Rebirth and CompletePTCGO; its maintainer says it is maintained with Claude AI. Notes below come from the server's Discord setup guide plus a read of this launcher's code. Nothing here was tested against the live server.

- Client: PTCGO 2.95.0.5815 only. A web client is also offered at https://glcptcgo.duckdns.org/play/ (not used by the launcher).
- Accounts: no sign-up page. The first login with a new username and password creates the account. Usernames are case-sensitive. Every account gets every GLC card.
- Deck rules (60 cards, singleton, one type, no rule-box or ACE SPEC cards) are enforced by the server, not the launcher.

## The profile

The guide has you edit only the first three lines of `cake.cfg`. The launcher's profile (`Sources/LauncherCore/Profile.swift`, `CakeConfig.swift`) holds all seven keys, so a GLC profile is:

| Key | Value |
|---|---|
| `hostname` | `167.233.237.46` or `glcptcgo.duckdns.org` |
| `versionURL` | `http://167.233.237.46:8000/` or `https://glcptcgo.duckdns.org/` |
| `assetURL` | same as `versionURL` |
| `IOSAppSecret`, `AndroidAppSecret`, `WindowsAppSecret`, `MacAppSecret` | copy from your installed `cake.cfg`, unchanged |

The four secrets are the shipped values; the guide never touches them. Simplest route: Duplicate any existing profile (its secrets come along), then change the three fields under Edit. "New profile" starts with all seven fields blank (`LauncherModel.addProfile`). The launcher rewrites `cake.cfg` on Play and keeps a one-time `cake.cfg.orig` backup (`CfgWriter.swift`).

## Import

Import (paste, file) will reject the guide's 3-line snippet. `ProfileImport.draft` runs `CakeConfig.parse`, which requires all seven keys and throws `missingKey("IOSAppSecret")` for a 3-line paste. The error names the key, not a value. Import works only if you paste a complete 7-line `cake.cfg`, for example your installed one with the three GLC lines swapped in. URL import is planned (`docs/superpowers/plans/2026-12-18-mvp-0.4.0-url-import.md`) and would expect the same full 7-line file.

## What the launcher replaces

- Replaces: hand-editing `cake.cfg` (Step 2). Selecting the profile and pressing Play does it. The file is written atomically.
- Replaces (probably): the macOS quarantine `xattr` step for the game. That step is about the game app; the launcher does not run it. Not verified either way. The launcher itself, when downloaded, may need right-click Open (`docs/PROJECT_STATE.md`).
- Does not replace: installing the client (the launcher never downloads or patches it), the Windows MSI workaround (the launcher is macOS only), logging in.
- Version check (0.3.0): reads `LatestMacClientVersion` from `<versionURL>patch/manifest.json` and compares with the installed build (`ClientVersion.swift`). If the GLC server serves that manifest, you get an amber warning when your build is not 5815. If it does not, nothing is shown. Whether GLC serves it is unknown.

## Login and identity

GLC has no external identity provider; accounts are per-server username and password, created on first login (observed in the guide, not verified). The launcher stores and sends no credentials. The client appears to keep its remembered login in shared preferences, not per server, so after switching servers you may need to re-enter credentials (observed, not yet verified). The launcher does not manage this; `PROJECT_STATE.md` notes only that the client re-downloads shared state on the first launch after a switch.

## Known gaps

- Paste/file import rejects the guide's 3-line snippet (needs all 7 keys).
- No "start from installed cake.cfg" or "clone secrets" shortcut besides Duplicate.
- Status probe allows plain `http` only for loopback (`ServerProbe.allowedBase`). The plain-IP variant (`http://167.233.237.46:8000/`) shows "blocked URL" / offline in the launcher, though Play still works. Use the HTTPS variant for working status, if the server serves `/health`, `/motd.json` and `/patch/manifest.json` (unverified).
- Credentials are not switched between servers (see above).
