# Project State: GenNetEng's Legacy TCG Launcher

Snapshot at the MVP 0.4.0 close (2026-12-18); last shipped is MVP 0.4.0 (patch 0.4.1), previous is MVP 0.3.0, then MVP 0.2.0 and POC 0.1.0. Self-contained for readers without repo access.

## Architecture
- macOS-only native app (Swift 6, SwiftPM, no Xcode; Command Line Tools only). Three targets: `LauncherCore` (library: config parsing, profile storage, bundle validation, cfg writing, launching, server status probing, client version comparison, profile import (paste, file, URL fetch), edit-session state, status presentation), `PTCGOLauncher` (SwiftUI app), `CoreChecks` (dependency-free test executable; XCTest is unavailable without Xcode).
- Game is Pokemon Trading Card Game Online 2.95.0.5815 (Unity, x86_64 under Rosetta). Server selection lives in the bundle's `Contents/Resources/cake.cfg`, `key=value` lines (three matter: `hostname`, `versionURL`, `assetURL`), read once at game startup.
- Profiles hold only those three values and are stored outside the repo in `~/Library/Application Support/PTCGOLauncher/` (profiles.json mode 0600, settings.json holds the global bundle path). The game bundle is edited in place; Play writes exactly three lines. A one-time `cake.cfg.orig` backup of the original file (mode 0600) is kept and is the rollback.
- Play = refuse if game running, write cfg atomically, open bundle through NSWorkspace. The client re-downloads shared state for each server on first launch after a switch (verified); no per-profile state swapping.
- The window model is UI-framework-free and observable; the SwiftUI layer is thin. Server status comes from a probe behind an injectable transport (system URLSession and Network only, no dependencies), so every behavior is covered by the dependency-free check executable with fake network and clock.
- `test-server/` runs Spirit-PTCGO (third-party, GPL-3.0) in Docker on loopback as a verification target. It is not part of the launcher.

## Business Requirements
- Switch between private PTCGO servers by picking a named profile and pressing Play, without hand-editing `cake.cfg`.
- See at a glance whether each saved server is up, starting, half-up or offline, with latency and the server's welcome message, before pressing Play.
- Be warned, without being blocked, when a server expects a different game client build than the one installed.
- Create a profile by importing a `cake.cfg` from a file, pasted text or a server URL instead of typing three fields. Imports accept the 3-line snippet servers hand out and still accept an older 7-line file (the four app secrets are discarded).
- User supplies their own game install; the launcher never downloads, patches or redistributes the client.
- Personal and small-group use. Releases are marked beta (pre-release) and are a GitHub release with a zip of the ad-hoc signed app, never notarized, and the repository is private, so only invited testers can download it. No game files are ever included. No concurrent multi-server play.

## Design
- Launcher-style dark window (sparklab palette, system fonts, grid-paper background). Left: server list, each row name plus one status dot with a distinct shape per state (circle online, half-filled starting, circle-with-cross offline, diamond no game port, hollow checking) so it works without color. Why: owner asked for a launcher feel and color-blind support.
- Two tabs per server. Play: read-only hero with status, latency, welcome message, host, game port, last checked and the failure reason, plus a large Play button. Edit: unlocks the form (name, server URL; Advanced holds hostname and asset URL) with Save and Cancel. Why: the owner did not want editable-looking fields on the everyday screen.
- Editing works on a draft; nothing is saved or re-probed until Save, and Cancel discards. Play, list navigation, duplicate, delete and import are blocked while editing; leaving with unsaved changes asks Save or Discard. A new profile opens straight in Edit. Why: replaces live autosave, owner choice.
- Play stays available when the server shows offline (status is advisory). Name gates Play and is unique case-insensitively. "Last applied" marker is in memory only.
- Import sheet: paste, choose a file, or fetch from a URL (64 KB cap). Read-only preview, a warning "This replaces the server this profile connects to. Only import from someone you trust." (plus the host being fetched for URL import), and only the name editable. Errors name the line or key, never a value. URL rules: https only (plain http for loopback), no userinfo, 10 s timeout, status must be 200, redirects refused, body parsed as data and never executed, nothing from any profile sent; one Fetch at a time, closing the sheet cancels it. Why: the file replaces the server the game connects to.
- App secrets are gone: servers tested so far (GLC community server and local Spirit) work with the 3-line cfg and the client does not write secrets back. Old profiles load with the secrets ignored and are scrubbed on the next store write. Risk accepted: an untested server might still need them; restore `cake.cfg.orig` to roll back.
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
- MVP 0.4.0: done, tagged v0.4.0 and released (URL import plus dropping the four app secrets). Patch 0.4.1 adds a clearer URL import error..
- MVP 0.5.0 (plan approved 2026-12-18, building; `docs/superpowers/plans/2026-12-18-mvp-0.5.0-server-directory.md`): a Directory view where the user adds listing URLs (a small JSON file listing servers), browses a listing's servers with live status and adds one as a normal profile (#49), plus default hostname from versionURL on import (#46). No built-in listing; each listing is fetched live and never cached; adding always goes through the import preview and warning.
- Not scheduled: slice 2, player count and a real declared server name, which needs a new public route on the test server's upstream software (a third-party change and a hard stop).

## Change Log
- 0.4.1 (2026-12-18): URL import shows a clear "didn't return a cake.cfg" message for JSON or HTML responses. 478 checks.
- 0.4.0 (2026-12-18): import a profile from a server URL (third source in the import sheet), and the four app secrets are removed from profiles, the written cfg, the edit form and the import preview. Play now writes a 3-line cfg. 469 automated checks pass. Verified live on loopback against a local web server: 3- and 7-line imports, 404, oversize and 302 refusals, and Play into a copy of the game bundle (3 lines written, original 7 lines kept in the backup). Not verified: third-party https servers and the packaged app UI.
- 0.3.0 (2026-12-18): client version warning. The Play tab shows an amber card when the server's latest client build differs from the installed game; Play is never blocked. Also fixed probe and polling edge cases (refresh overlap, probe bookkeeping, inactive-window probes, stale checking marks) and import polish (rename hint, bidi characters in names). 396 automated checks pass; the card was verified in an offscreen render only.
- 0.2.0 (2026-12-17): live server status, dark launcher window and import from a pasted or chosen `cake.cfg`. 309 checks.
- 0.1.0 (2026-12-16): first working launcher. Profiles, bundle choice, Play writes cfg and launches. 127 checks.

## Open Issues & Gap Flags
- Unverified: built 0.4.0 UI never rendered on screen (Edit tab, import preview, delete confirm, URL source); URL import against a real https host. Also: Play against the real `/Applications` install (only a copy tested); interactive UI (edit form, import sheet, version card, Refresh button, dialogs, pause when inactive, VoiceOver, card contrast) not hand-checked in the packaged app.
- Low-severity review follow-ups, grouped: probe and polling edge cases (poll task strong reference, tests that wait in real time, edit-probe cancel flicker, Refresh silent while a cancelled refresh drains, dotted directory names read as files, zero-width characters in import names); import sheet hint heuristic; Docker test server hardening (digest pinning, checksums, healthcheck); cfg writer durability edge cases and test gaps; game-launch hint always shown and generic error mapping; packaging (double `swift build`, non-atomic swap).
- Backlog: hostname defaulting on import (#46); slice 2 server endpoint (player count, real server name).
- Known quirk: in File Provider folders (e.g. ~/Documents) macOS re-adds an attribute after build, so strict signature verification fails later; the app still launches.
