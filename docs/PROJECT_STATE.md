# Project State: GenNetEng's Legacy TCG Launcher

Snapshot at MVP 0.2.0 spec approval (2026-12-16); last shipped is POC 0.1.0. Self-contained for readers without repo access.

## Architecture
- macOS-only native app (Swift 6, SwiftPM, no Xcode; Command Line Tools only). Three targets: `LauncherCore` (library: config parsing, profile storage, bundle validation, cfg writing, launching, UI logic), `PTCGOLauncher` (SwiftUI app), `CoreChecks` (dependency-free test executable; XCTest is unavailable without Xcode).
- Game is Pokemon Trading Card Game Online 2.95.0.5815 (Unity, x86_64 under Rosetta). Server selection lives in the bundle's `Contents/Resources/cake.cfg`, 7 `key=value` lines, read once at game startup.
- Profiles (including app secrets) are stored outside the repo in `~/Library/Application Support/PTCGOLauncher/` (profiles.json mode 0600, settings.json holds the global bundle path). The game bundle is edited in place; a one-time `cake.cfg.orig` backup is kept.
- Play = refuse if game running, write cfg atomically, open bundle through NSWorkspace. The client re-downloads shared state for each server on first launch after a switch (verified); no per-profile state swapping.
- `test-server/` runs Spirit-PTCGO (third-party, GPL-3.0) in Docker on loopback as a verification target. It is not part of the launcher.

## Business Requirements
- Switch between private PTCGO servers by picking a named profile and pressing Play, without hand-editing `cake.cfg`.
- User supplies their own game install; the launcher never downloads, patches or redistributes the client.
- Local use only. No distribution, notarization, or concurrent multi-server play.

## Design
- Single window: profile sidebar, detail editor (secrets masked with reveal), one global bundle path, Play, one status line as the only message surface. Why: simplest model for a POC.
- Values are opaque (no URL/IP/port validation), only required and single-line checks; keys serialize in canonical order. Why: servers vary and the owner chose no validation.
- Name gates Play and is unique case-insensitively. "Last applied" marker is in memory only.
- Local build is ad-hoc signed, not sandboxed, no entitlements; macOS App Management permission is required and the app links to the Settings pane when denied. Verified from the built app against a bundle copy.
- Status probes (MVP 0.2.0): read-only GET with 2 s timeout, 64 KB cap, no cross-host redirects, https only except loopback; sends nothing from the profile; responses are parsed as data only. Why: the launcher must not become a way to leak secrets or run fetched content.
- Status rule: online = health ready and game port open; starting = not ready; partial = health ok but port closed; offline = unreachable. Latency is the health round trip. Why: owner choice, distinguishes a half-up server cheaply.

## Implementation Plan
- POC (MVP 0.1.0): done (core package, profile store, cfg writer, launcher, SwiftUI app, local packaging).
- MVP 0.2.0 (spec approved 2026-12-16, building): server status and profile import, slice 1, no server changes. Five items: a read-only server probe (health endpoint plus TCP connect to the game port, with latency and the server's message of the day as banner and suggested name); polling of all saved profiles at launch and every 30 s while the window is active, plus manual refresh; import of a profile from a chosen or pasted `cake.cfg` (no network); a layout mockup the owner must approve; then the SwiftUI wiring (status dot and latency in the sidebar, collapsed detail view with an Advanced disclosure, import sheet). Delivered as two PRs: core plus tests, then UI.
- Slice 2 (not scheduled): player count and a real declared server name need a new public route on the test server's upstream software, which is a third-party change and a hard stop. Other parked ideas: import from a server URL, warning when a server's client version differs from the installed game.

## Change Log
- 0.1.0 (2026-12-16): first working launcher. Create/edit/duplicate/delete profiles, choose bundle, Play writes cfg and launches; packaged by a local build script. 127 automated checks pass; owner confirmed the app and window manually, and App Management behavior from the built app.

## Open Issues & Gap Flags
- Unverified: Play against the real `/Applications` install (only a copy tested). Low risk, backup exists.
- Low-severity review follow-ups: Docker test server hardening (digest pinning, checksums, healthcheck); cfg writer durability edge cases and test gaps; game-launch hint always shown and generic error mapping; SwiftUI app polish (typed bundle-error flag, name trimming mismatch, autosave debounce); packaging (double `swift build`, non-atomic swap).
- Backlog: import from a server URL (needs network spec); slice 2 server endpoint; client-version mismatch warning.
- Known quirk: in File Provider folders (e.g. ~/Documents) macOS re-adds an attribute after build, so strict signature verification fails later; the app still launches.
