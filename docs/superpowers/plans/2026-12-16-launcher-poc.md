# PTCGO Launcher POC — Plan (spec)

> Medium-size plan. This is the spec. Not approved until Open Questions are resolved.

## 1. Goal

A native macOS SwiftUI app that stores named server profiles (the 7 `cake.cfg` keys) and, on "Play", writes the selected profile into the PTCGO bundle's `Contents/Resources/cake.cfg` and launches the game. Switching servers = pick profile, press Play.

## 2. Non-goals

- Building or hosting a server.
- Windows/Linux/iOS/Android.
- Downloading, patching, or redistributing the PTCGO client. User points the launcher at their own bundle.
- Re-signing, notarizing, or distributing the launcher (local build only).
- Running two servers concurrently (needs per-profile bundle clones; deferred).
- Auto-discovering servers or fetching profile lists from the network.

## 3. Context declared up front

- Target: macOS 26 (Apple Silicon host, Rosetta present). Game binary is x86_64 Unity 2018.4.11, PTCGO 2.95.0.5815.
- Toolchain: Swift 6.3 via Command Line Tools only. **No Xcode installed**: no XCTest, no Swift Testing (both verified failing: `no such module`). SwiftPM builds work.
- `cake.cfg`: plain `key=value`, no trailing newline, 7 keys: `hostname`, `versionURL`, `assetURL`, `IOSAppSecret`, `AndroidAppSecret`, `WindowsAppSecret`, `MacAppSecret`.
- Bundle signature is already broken (`cake.cfg` modified) and the game runs; launcher launching it directly avoids quarantine.
- Game state outside the bundle, in `~/Library/Application Support/unity.The Pokémon Company International.Pokemon Trading Card Game Online/`: `AttributeDB.db`, `bundleCache/`, `cachedMessages/`, a per-hostname dir (`glcptcgo.duckdns.org/`), plus a shared prefs plist (`DeviceID`, per-user keys). Only the per-hostname dir is clearly server-scoped. Shared files may bleed between servers (see Task 0).
- The `app-bundle/` directory is the user's game copy: git-ignored, never committed. Profiles contain app secrets: stored in `~/Library/Application Support/PTCGOLauncher/profiles.json`, never in the repo.
- Owner decisions: Option 1 (rewrite cake.cfg in place), SwiftUI.

## 4. Plan items

### Task 0 — Runtime spike (manual, no code)
- Change: launch the game with the current cfg, then swap hostname to a second server, relaunch. Record: does it read `cake.cfg` only at startup; does it need the app-support state cleared between servers; does a running instance break if cfg changes.
- Acceptance check (manual checklist, layer: acceptance): written findings in the tracking issue answering the 3 questions. Outcome decides Task 4 scope.
- Tier: gated (launches third-party GUI app, owner present). Hard stops: none.

### Task 1 — Package scaffold + `CakeConfig` parse/serialize
- Change: SwiftPM package, `LauncherCore` library, `CakeConfig` struct (7 keys), `parse(_:)`, `serialize()`. Round-trip must reproduce the original file byte-for-byte (no trailing newline), preserve key order, reject missing/unknown-duplicate keys with typed errors.
- Acceptance: `CoreChecks` round-trips the real `cake.cfg` byte-identical; fails on missing key; fails on malformed line. Layer: unit.
- Tier: gated (new package manifest = build config). Hard stops: build files.

### Task 2 — `Profile` + `ProfileStore`
- Change: `Profile {id, name, config}`; JSON store at an injectable directory; create/update/delete/list; file mode 0600; atomic writes.
- Acceptance: temp-dir tests: persist and reload; delete; 0600 perms; corrupt JSON gives typed error, original file untouched. Layer: integration (real filesystem).
- Tier: 1. Hard stops: touches secrets storage (sensitive code) — gated review.

### Task 3 — `BundleLocator` + `CfgWriter`
- Change: validate a chosen `.app`/bundle path (has `Contents/Resources/cake.cfg` and `Contents/MacOS/*`); `apply(profile)` writes cfg atomically after saving a one-time `cake.cfg.orig` backup; refuses while the game process is running.
- Acceptance: temp fake bundle: write lands byte-exact; backup created once, not overwritten; invalid path rejected; running-process check injectable and tested both ways. Layer: integration.
- Tier: 1. Hard stops: none.

### Task 4 — `GameLauncher` (+ state handling per Task 0)
- Change: launch the bundle binary via `NSWorkspace`/`Process`, detect running state. Scope of state-isolation (clear caches / swap per-profile state dirs) set by Task 0 findings; default is cfg-only.
- Acceptance: launcher unit tests with injected process runner (correct executable, not launched when apply fails); real launch verified manually. Layer: integration + manual.
- Tier: 1. Hard stops: none unless state swap deletes files (destructive: gated; move to a backup dir, never delete).

### Task 5 — Layout approval (UI gate, no code)
- Change: ASCII/HTML mockup: profile list sidebar, detail editor (7 fields, secrets masked w/ reveal), bundle-path picker, Play button, status line. Owner approves before Task 6.
- Acceptance: owner approval recorded in the issue. Tier: gated.

### Task 6 — SwiftUI app
- Change: app target using Tasks 2–4; add/edit/duplicate/delete profile, pick bundle, Play. Plain system controls, native macOS look.
- Acceptance: screenshots reviewed by owner; manual checklist: create 2 profiles, Play each, confirm `cake.cfg` content and game connects; Play disabled with no bundle or while running. Layer: acceptance (manual + screenshots).
- Tier: 1 (inside approved layout). Hard stops: none.

### Task 7 — Local packaging
- Change: `build-app.sh` assembling `PTCGOLauncher.app` (Info.plist + binary, ad-hoc signed) for double-click use.
- Acceptance: app launches from Finder. Tier: gated. Hard stops: shell script, build files.

## 5. Open questions (spec not approved until resolved)

1. **Test harness.** Neither XCTest nor Swift Testing is available without Xcode. Options: (a) **recommended** — a `CoreChecks` executable target with a ~30-line assert helper, run via `swift run CoreChecks`, zero dependencies; (b) install Xcode (large, new tool = hard stop). Plan assumes (a): "unit/integration tests" above are `CoreChecks` cases, red-then-green captured from its output.
2. **State isolation scope** (decided after Task 0): cfg-only, or also per-profile app-support state. Recommend cfg-only first.
3. **Bundle location.** Launcher edits the user's bundle in place (recommended, simplest). Alternative: copy into the launcher's own support dir (disk cost ~700MB).
4. **Repo remote.** Create a private GitHub repo + milestone `POC — 0.1.0` + tracking issue? Recommend yes, private.

## 6. Rollback / exit

`cake.cfg.orig` backup restores the original cfg; deleting `~/Library/Application Support/PTCGOLauncher/` removes all launcher data. The game bundle is otherwise untouched. PRs: one per task (0 has none), tracking issue checklist.
