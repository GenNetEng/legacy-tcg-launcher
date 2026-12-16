# Changelog

All notable changes to this project are documented here. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versions follow [SemVer](https://semver.org/); each MVP is a minor version.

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
