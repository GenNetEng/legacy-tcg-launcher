# Project State: GenNetEng's Legacy TCG Launcher

Snapshot after the MVP 0.3.0 release (2026-12-18); last shipped is MVP 0.3.0, previous is MVP 0.2.0, then POC 0.1.0. Self-contained for readers without repo access.

## Architecture
- macOS-only native app (Swift 6, SwiftPM, no Xcode; Command Line Tools only). Three targets: `LauncherCore` (library: config parsing, profile storage, bundle validation, cfg writing, launching, server status probing, client version comparison, profile import, edit-session state, status presentation), `PTCGOLauncher` (SwiftUI app), `CoreChecks` (dependency-free test executable; XCTest is unavailable without Xcode).
- Game is Pokemon Trading Card Game Online 2.95.0.5815 (Unity, x86_64 under Rosetta). Server selection lives in the bundle's `Contents/Resources/cake.cfg`, 7 `key=value` lines, read once at game startup.
- Profiles (including app secrets) are stored outside the repo in `~/Library/Application Support/PTCGOLauncher/` (profiles.json mode 0600, settings.json holds the global bundle path). The game bundle is edited in place; a one-time `cake.cfg.orig` backup is kept.
- Play = refuse if game running, write cfg atomically, open bundle through NSWorkspace. The client re-downloads shared state for each server on first launch after a switch (verified); no per-profile state swapping.
- The window model is UI-framework-free and observable; the SwiftUI layer is thin. Server status comes from a probe behind an injectable transport (system URLSession and Network only, no dependencies), so every behavior is covered by the dependency-free check executable with fake network and clock.
- `test-server/` runs Spirit-PTCGO (third-party, GPL-3.0) in Docker on loopback as a verification target. It is not part of the launcher.

## Business Requirements
- Switch between private PTCGO servers by picking a named profile and pressing Play, without hand-editing `cake.cfg`.
- See at a glance whether each saved server is up, starting, half-up or offline, with latency and the server's welcome message, before pressing Play.
- Be warned, without being blocked, when a server expects a different game client build than the one installed.
- Create a profile by importing a `cake.cfg` file or pasted text instead of typing seven fields.
- User supplies their own game install; the launcher never downloads, patches or redistributes the client.
- Personal and small-group use. Releases are marked beta (pre-release) and are a GitHub release with a zip of the ad-hoc signed app, never notarized, and the repository is private, so only invited testers can download it. No game files are ever included. No concurrent multi-server play.

## Design
- Launcher-style dark window (sparklab palette, system fonts, grid-paper background). Left: server list, each row name plus one status dot with a distinct shape per state (circle online, half-filled starting, circle-with-cross offline, diamond no game port, hollow checking) so it works without color. Why: owner asked for a launcher feel and color-blind support.
- Two tabs per server. Play: read-only hero with status, latency, welcome message, host, game port, last checked and the failure reason, plus a large Play button. Edit: unlocks the form (name, server URL; Advanced holds hostname, asset URL, four masked secrets) with Save and Cancel. Why: the owner did not want editable-looking fields on the everyday screen.
- Editing works on a draft; nothing is saved or re-probed until Save, and Cancel discards. Play, list navigation, duplicate, delete and import are blocked while editing; leaving with unsaved changes asks Save or Discard. A new profile opens straight in Edit. Why: replaces live autosave, owner choice.
- Play stays available when the server shows offline (status is advisory). Name gates Play and is unique case-insensitively. "Last applied" marker is in memory only.
- Import sheet: paste or choose a file (64 KB cap), read-only preview with secrets masked until Reveal, a warning that import replaces the server and its secrets, and only the name editable. Errors name the line or key, never a value.
- A new profile still carrying its default name takes the server's welcome-message name once, if free and not touched by the user.
- Values are opaque (no URL/IP/port validation), only required and single-line checks. Why: servers vary and the owner chose no validation.
- Version warning: the probe also reads the server's latest Mac client build from its patch manifest and compares it with the installed game's build number. Both known and different shows an amber card on the Play tab ("Server expects build X, you have Y"); anything unreadable shows nothing. Advisory only, Play stays enabled. Why: the owner wanted a heads-up, not a gate.
- Status probes: read-only GET with 2 s timeout, 64 KB cap, no cross-host redirects, https only except loopback; three GETs (health, welcome message, patch manifest) plus a TCP connect run in parallel; sends nothing from the profile; responses parsed as data only. Plain http to loopback was verified from a bundle with the real Info.plist, so no App Transport Security exception exists. Why: the launcher must not leak secrets or run fetched content.
- Status rule: online = health ready and game port open; starting = not ready; partial = health ok but port closed; offline = unreachable. Latency is the health round trip. All saved profiles are probed at launch and every 30 s while the window is active, plus manual Refresh (ignored while a refresh is already running). Edits trigger a probe only while the window is active.
- Local build is ad-hoc signed, not sandboxed, no entitlements; macOS App Management permission is required and the app links to the Settings pane when denied. The release zip is Apple silicon only; a downloaded copy is quarantined by macOS, so the first launch needs right-click Open or removing the quarantine attribute.

## Implementation Plan
- POC (MVP 0.1.0): done (core package, profile store, cfg writer, launcher, SwiftUI app, local packaging).
- MVP 0.2.0: done (server probe, polling, file/paste import, approved layout, SwiftUI wiring).
- MVP 0.3.0: done, tagged v0.3.0 and released as a GitHub release (client version warning plus probe, polling and import follow-ups). The owner's hand check of the packaged app is still outstanding.
- MVP 0.4.0 (in progress): import a profile from a server URL (shipped in PR #41, unreleased) and drop the four app secrets from profiles, written cfg, edit form and import preview (#42, plan amendment awaiting approval; `docs/superpowers/plans/2026-12-18-mvp-0.4.0-url-import.md`). The Design section above changes when #42 ships.
- Not scheduled: slice 2, player count and a real declared server name, which needs a new public route on the test server's upstream software (a third-party change and a hard stop).

## Change Log
- 0.3.0 (2026-12-18): client version warning. The Play tab shows an amber card when the server's latest client build differs from the installed game; Play is never blocked. Also fixed probe and polling edge cases (refresh overlap, probe bookkeeping, inactive-window probes, stale checking marks) and import polish (rename hint, bidi characters in names). 396 automated checks pass; the card was verified in an offscreen render only.
- 0.2.0 (2026-12-17): live server status and profile import. Per-server status with latency and welcome message, dark launcher window with read-only Play tab and Edit tab, import from a pasted or chosen `cake.cfg`. 309 checks.
- 0.1.0 (2026-12-16): first working launcher. Profiles, bundle choice, Play writes cfg and launches. 127 checks.

## Open Issues & Gap Flags
- Unverified: Play against the real `/Applications` install (only a copy tested); interactive UI (edit form, import sheet, version card, Refresh button, dialogs, pause when inactive, VoiceOver, card contrast) not hand-checked in the packaged app.
- Low-severity review follow-ups, grouped: probe and polling edge cases (poll task strong reference, tests that wait in real time, edit-probe cancel flicker, Refresh silent while a cancelled refresh drains, dotted directory names read as files, zero-width characters in import names); import sheet hint heuristic; Docker test server hardening (digest pinning, checksums, healthcheck); cfg writer durability edge cases and test gaps; game-launch hint always shown and generic error mapping; packaging (double `swift build`, non-atomic swap).
- Backlog: import from a server URL (needs network spec); slice 2 server endpoint (player count, real server name).
- Known quirk: in File Provider folders (e.g. ~/Documents) macOS re-adds an attribute after build, so strict signature verification fails later; the app still launches.
