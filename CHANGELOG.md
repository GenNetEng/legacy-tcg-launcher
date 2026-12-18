# Changelog

All notable changes to this project are documented here. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versions follow [SemVer](https://semver.org/); each MVP is a minor version.

## [0.3.0] - 2026-12-18

### Added
- Client version warning: the probe reads `LatestMacClientVersion` from the server's `/patch/manifest.json` and compares it with the installed game's build (`CFBundleVersion`). On a mismatch the Play tab shows an amber "Client version mismatch" card. Advisory only; Play stays enabled. Unreadable data means no card.
- `ClientVersion` helpers (strict manifest and bundle-version parsing, comparison).
- Manual Refresh is skipped while a refresh or poll is already running.

### Changed
- Import: the "name taken" hint now comes from the import result, not a hostname comparison; bidirectional formatting characters are stripped from suggested names.
- Probe bookkeeping: finished edit-triggered probe tasks are removed; no edit probes run while the window is inactive (the poll catches up on return).
- Stale "checking" marks are no longer cleared by a cancelled run when a newer refresh has started.
- `CoreChecks` grows from 309 to 396 checks.

### Known limitations
- Packaged `.app` with the new card, VoiceOver, card contrast, and the import hint and Refresh button in the packaged app are not hand-verified.
- Follow-ups tracked in issues #22, #23, #27, #33.

## [0.2.0] - 2026-12-17

### Added
- `ServerProbe`: read-only health check plus TCP connect to the game port, with latency and the server's message of the day (name suggestion). 2 s timeout, 64 KB cap, no cross-host redirects, https only except loopback.
- Status polling for all saved profiles at launch and every 30 s while the window is active, plus manual Refresh.
- Import a profile from a pasted or chosen `cake.cfg` (masked preview, swaps-server-and-secrets warning, name suggestion with duplicate handling).
- New launcher UI: dark sparklab-style theme (`DESIGN.md`), status dot per server with a distinct shape per state, read-only Play tab with a status hero, Edit tab with Save and Cancel, per-state status text and failure reason.
- `ServerStatusPresentation`: plain-value status text, symbols and accessibility labels.

### Changed
- Editing is now a draft saved with Save; the live autosave and its 600 ms debounce are gone. Play, navigation, duplicate, delete and import are blocked while editing.
- Window default size 900x600 (minimum 760x520), dark appearance only.
- `CoreChecks` grows from 127 to 309 checks.

### Known limitations
- Interactive UI flows were not hand-verified at the time of writing; see the Open Issues in `docs/PROJECT_STATE.md`.
- Follow-ups tracked in issues #22, #23, #27 (plus older #6, #10, #12, #14).

## [0.1.0] - 2026-12-16 (POC)

### Added
- SwiftPM package `LauncherCore` with `CakeConfig`: strict, byte-exact parse/serialize of the 7-key `cake.cfg`.
- `Profile` and `ProfileStore`: named server profiles in `~/Library/Application Support/PTCGOLauncher/profiles.json` (mode 0600, atomic writes, corrupt file left untouched).
- `BundleLocator` and `CfgWriter`: validate the game bundle, back up `cake.cfg` once as `cake.cfg.orig`, write the profile atomically, refuse while the game runs.
- `GameLauncher`: write cfg, then launch the bundle via `NSWorkspace`.
- SwiftUI app `PTCGOLauncher`: profile sidebar, 7-field editor with masked secrets, global bundle picker, Play, status line, App Management Settings shortcut.
- `build-app.sh`: assembles an ad-hoc signed `dist/PTCGOLauncher.app` for local use.
- `test-server/`: Docker test server for Spirit-PTCGO (pinned upstream commit, loopback-only), a verification target only.
- `CoreChecks` executable test harness (no Xcode needed): 127 checks.

### Known limitations
- Not verified against the real `/Applications` game install (a bundle copy was tested). `cake.cfg.orig` backup exists.
- Not signed with a developer identity or notarized; local build only.
- Open low-severity follow-ups tracked in issues #6, #10, #12, #14; profile auto-import is backlog (#16).
