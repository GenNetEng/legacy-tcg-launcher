# Changelog

All notable changes to this project are documented here. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versions follow [SemVer](https://semver.org/); each MVP is a minor version.

## [1.0.0] - 2026-12-20

First full release. No change to what the app does since 0.13.0.

### Added
- `BumpVersion dev --major` starts the next major version from a stable release (0.13.0 to 1.0.0-dev.1) (#202).

### Changed
- The installer Welcome screen, the README install section and the installer package check no longer call the launcher pre-release or beta. The installer is still unsigned and not notarized, and the Welcome screen says so.
- `docs/releasing.md`: a full release is published without `--prerelease`.
- `CoreChecks` goes from 1518 to 1530 checks.

### Hand-test
- The owner ran `docs/hand-test.md` on the installed 0.13.0 on macOS 26.6.2: 39 of 40 checks pass, check 29 (quitting the launcher mid-swap) was not tested by hand, none failed.

### Known limitations
- Tested on macOS 26.6.2 only; the app requires macOS 14 or newer. Apple silicon only. Unsigned and not notarized.
- `package-release.sh` still prints `--prerelease` in its example publish command (leave it out for a full release).

## [0.13.0] - 2026-12-20

### Added
- Help > Report an Issue opens the repository's issue form (`bug_report.yml`) with the app version and macOS version prefilled; nothing else is put in the URL and the app sends nothing itself (#190).
- `BumpVersion <dev|rc|stable> --skip-feed` bumps `build-app.sh` only, and `BumpVersion feed <version> [--dry-run]` updates only `latest.json` after the release is published. `feed` refuses a version that is not above the channel's entry, a version above `VERSION`, and a non-canonical version (#189, #195, #196).

### Changed
- Release order: release PR with `--skip-feed`, build and publish, then a small feed PR. The repo check now requires the feed entry for `VERSION`'s channel to be not above `VERSION` (it may lag). `docs/releasing.md` is rewritten. A release workflow (#115) is closed won't fix.
- The config writer's file opens share one inode-verified helper; no behavior change (#187).
- The game-port check holds a loopback-only socket (#183); delete and inactive-window cancels of an edit probe are covered (#184); the test server's healthcheck covers port 39389 as well as 8000 (#75).
- `CoreChecks` goes from 1461 to 1518 checks.

### Known limitations
- A real release through the new order has not run yet; this release is its first test. `feed` does not check that the release page exists.
- The issue form's rendering and the Help menu click were not checked in the running app. Nothing was hand-tested in the packaged app.

## [0.12.0] - 2026-12-20

### Fixed
- Config writer (#66, #67, #68, #69): the new `cake.cfg` is flushed with a full disk flush and the folder is synced after the rename (#67); the old file's extended attributes and ACL are copied over, best effort (#68); a `cake.cfg` swapped for another file during Play is refused, and the first backup is read from the file that was checked (#66). Two Play applies racing refuse the loser with an I/O error.
- Probe (#160, #56, #51): a version URL ending in `index.php`, `version.yaml`, `app.js` and similar is read as a file (more extensions; one trailing dot ignored; dotted directories such as `spirit.v2` stay directories) (#160). A cancelled edit probe no longer clears a newer probe's checking mark (#56).
- `settings.json` is written with mode 0600 like `profiles.json`; an older 0644 file is tightened on the next save (#62).
- Bundle errors are cleared by a typed flag instead of matching the status text (#60). Launch errors starting "cake.cfg" are no longer cleared when the bundle changes.

### Changed
- New checks: failed profile save leaves no temp file (#71), selection change during Play keeps the last applied profile (#63), version parsing of a non-string or dotless build (#53), a probe body cap (#52), an observation check for the refreshing state (#161), and writer and locator gaps (#69). The game-port check runs its own listener instead of depending on port 39389 (#51); it skips when the port is taken. Real-time sleeps in the model checks wait on the launch probe instead (#55).
- Imported names already lose invisible format characters and keep emoji joiners; pinned by checks, no code change (#59).
- `CoreChecks` goes from 1405 to 1461 checks.
- Not changed by owner decision: the not-found profile error keeps its id (#70, won't fix).

### Known limitations
- The game-port listener check can pass while another loopback-only process holds the port (#183). No check covers a delete or inactive-window cancel of an edit probe (#184).
- Nothing was hand-tested in the packaged app.

## [0.11.0] - 2026-12-20

### Fixed
- Client patch follow-ups (#168, #145, #148, #137, #139), from the 0.10.0 review:
  - A patch file deleted from the game under a matching marker is recreated and reinstalled on Play instead of failing with a generic error (#168).
  - Checking for a changed patch downloads at most the approved zip's size plus 1 MiB (about 3 MB for the Revival patch) instead of up to 50 MiB; a longer answer reads as changed (#145).
  - The restore sheet shows no file count when the stored record is missing, instead of "5" (#148).
  - The ZIP reader's CRC is about four times faster in debug builds (#137) and entries whose data overlaps or lies past the central directory are rejected (#139).

### Changed
- The swap test hooks are no longer public (#136). New checks: unreadable journal at Play level, restore mode of every patch file, a behavioral game-starts-after-staging check, mid-swap failure and oversize or bad-checksum offers in the model, the ZIP reader's expansion and total-bytes limits, and an env-gated real-zip check (#141, #142, #143, #146, #147, #138, #140, #144).
- User guide: Play stays blocked, with a specific message, when the original game files were not saved (#133, won't fix).
- `CoreChecks` goes from 1353 to 1405 checks.

### Known limitations
- A failed reinstall of a deleted patch file can leave an empty file in its place; the next Play repairs it.
- Play still hashes every patch file at each launch (#169, won't fix; about 4 ms for the real patch).
- The real-bundle check needs a real game copy and patch zip and was not run. Nothing was hand-tested in the packaged app.

## [0.10.0] - 2026-12-20

### Fixed
- Client swap safety (#125 to #132, #134, #149), from the review of client patching:
  - Two launcher instances can no longer change the game files at once; the second shows "another launcher is changing the game files" (#125). Leftover marker temp files and undo folders from a crash are swept (#129, #128).
  - Play checks the patch files against the marker instead of trusting it; a changed file is reinstalled, intact files launch without the stored zip (#130). Switching variants with unknown originals, and saving patched files as stock, are refused (#131, #132).
  - The folder walk uses `openat(O_NOFOLLOW)` and renames through held folder handles; a symlinked folder inside the game is refused (#127). The game-running check repeats before each file and rolls back if the game started (#126).
  - A manifest response from another origin is refused, like the zip's (#134). A failed Apply no longer leaves its variant in the store (#149).

### Changed
- User guide: the build shown for a patch is the server's own label and the SHA-256 identifies the patch (#135, won't fix); one remaining window, a game starting mid-swap, is named.
- `CoreChecks` goes from 1298 to 1353 checks.

### Known limitations
- A game started during the few file renames cannot be stopped.
- The real-bundle check (test 18) needs a real game copy and patch zip and was not run. Nothing was hand-tested in the packaged app.
- Open: a deleted patch file under a matching marker fails Play with a generic error (#168); Play hashes every patch file on each launch (#169); the install blocks Play when original files are unknown (#133).

## [0.9.0] - 2026-12-20

### Added
- macOS installer package (#150): `package-release.sh` now builds and verifies `PTCGOLauncher-<version>-macos-arm64.pkg` (with a `.sha256`) next to the zip. It installs `PTCGOLauncher.app` to `/Applications`, requires Apple silicon and macOS 14, and shows a Welcome screen saying it is unsigned and pre-release. `--verify-pkg PKG` checks an existing package; `tools/check-installer.sh` runs 15 checks against real and deliberately broken packages. The README, user guide and `docs/releasing.md` lead with the package and cover upgrade, uninstall (needs an admin password; the installed app is root-owned), the data folder and the Open Anyway step.
- Server status "Not checked" (#154): a server whose URL is plain http (not loopback) is no longer shown as Offline with "Blocked URL". The launcher does not probe it, says so, and Play still works. The probe's http policy is unchanged.

### Fixed
- A URL whose last path segment has a dot but no file extension (for example `https://host/spirit.v2`) is read as a directory (#58).
- Refresh works again after a cancelled refresh, and the button is disabled while a refresh runs (#57).
- Play no longer overwrites "Game is running" with "Launched" when the game starts while Play is still opening it (#61).
- The first-launch hint is shown only when Play switches the game to a different server config, not on every launch (#64).
- Checked, no change needed (#65): the game exiting a few seconds after launch against an unreachable server leaves the status at "Ready", never an error.

### Changed
- `CoreChecks` goes from 1268 to 1298 checks.

### Known limitations
- No postinstall script is needed: an app installed from a quarantined package carries no quarantine attribute (tested on macOS 26). The Open Anyway wording on macOS 14 and 15 is unchecked.
- Still unsigned and not notarized (decision #151). Package follow-ups: #155, #156.
- `latest.json` changes in the release PR and goes live on merge, so publish the release right after merging (tag workflow: #115). No minimum supported version yet (#114).
- Client swap safety bugs (#125 and others) are not fixed; they are the next milestone.

## [0.8.0] - 2026-12-20

### Added
- Update check (#109). At every launch the launcher reads `latest.json` from this repository (`raw.githubusercontent.com`, one read-only request, 5 s timeout, 256 KB cap, no redirects, nothing from your profiles or servers sent) and, if a newer release exists for your channel, shows a slim green banner: "Update available: SparkLab vX (you have vY)" with **View release** (opens the release page in your browser), **Later** (hides it for this session; the next launch or a manual check that finds an update shows it again) and **Why am I seeing this?** (a popover with a close button and a link to the full explanation in the user guide). It never blocks Play and never downloads or installs anything.
- **Check for Updates…** in the app menu, under About. Always works; a failed manual check says why, an automatic one is silent.
- Channels in `latest.json`: `stable`, `rc` and `dev`. A build follows its own channel and every more settled one; the highest version wins. A development build with no version never checks.
- `swift run BumpVersion <dev|rc|stable> [--dry-run]` (#113): bumps `VERSION` in `build-app.sh` and the matching `latest.json` entry together, prints the tag, refuses to go backwards and changes nothing on a refusal.
- `docs/releasing.md` (release steps, channels), a user guide "Updates" section and a README paragraph, including how to block the host.

### Changed
- `CoreChecks` goes from 1099 to 1268 checks.

### Known limitations
- Not verified by hand in the packaged app: the Check for Updates… menu item and its alerts, the popover close button and docs link, **Later** and **View release**, and the up-to-date path against the live file. The banner itself was verified from a temporary 0.0.1 build against the feed.
- `latest.json` changes in the release PR and goes live on `main` on merge, so a release must be published right after the merge (a tag workflow is #115).
- No minimum supported version yet (#114). Review follow-ups for the bump tool are #119 to #123.
- Still ad-hoc signed and not notarized; Apple silicon, macOS 14 or newer.

## [0.7.1] - 2026-12-19

### Fixed
- The launcher no longer probes every saved server every 30 seconds. Each status check is three HTTP requests plus a TCP connect, and servers log them, so a quiet server's log filled with launcher entries (#106). The launcher now checks every profile once when the window is first active, again when you press Refresh, and for one profile when you save a changed server URL or hostname. Switching windows does not check. The status and latency shown are as old as the last check; the Play tab shows when it ran.

### Added
- `docs/server-requests.md`: every request the launcher makes to a server and when, for server operators. Linked from the README and the user guide.

### Changed
- `CoreChecks` goes from 1101 to 1099 checks: the timer checks are replaced by launch-probe checks.
- Docs (merged after 0.7.0): client patching in the README and user guide; the README disclaimer now says patching replaces a few game files with consent and restore; "Related projects" (Spirit-PTCGO, libre-tcg-online-launcher, ptcgotop.com); a note that the macOS Desktop-folder prompt was seen with the game on the Desktop.

### Known limitations
- Latency is still the time of the whole HTTPS health request (DNS, TCP, TLS, request, body), not a network round trip. Measuring a TCP connect to the game port is a possible later change.
- Everything listed as unverified under 0.7.0 still applies. The new probe behavior is covered by automated checks only; it was not run by hand against a real server before this release.
- Still ad-hoc signed and not notarized; Apple silicon, macOS 14 or newer.

## [0.7.0] - 2026-12-19

### Added
- Client patching: some servers (for example PTCGO Revival, build 5840) expect a modified game client, and the game's own updater cannot fetch it ("Error during update."). A server can publish the modified files as a small zip; the launcher downloads it over https from the profile's own host only (50 MiB cap), verifies every path against the zip's own file list, and stores it.
- Per-profile card on the Play tab with Review and Restore. Review shows the host, URL, build, SHA-256 and file list before anything is applied; consent is per profile and saved as a client binding (build and hash), never imported with a profile. A changed patch needs a new confirmation.
- Play swaps the five patch files into the one game bundle atomically, with a recovery journal and a marker file, and restores the stock files for a profile that is not bound. If a swap fails nothing is launched. Play is blocked while a patch is being applied or restored, and restore is refused while the game is running.
- `LauncherCore` client engine: bounded ZIP reader, patch verifier and fetcher, variant store, bundle marker, swap with recovery, profile binding, planner, staleness check (once per profile per session) and approval service.
- `docs/client-patching-for-windows-launchers.md` (what the patch changes and how to apply it elsewhere) and a client patching section in the user guide.

### Changed
- `CoreChecks` grows from 719 to 1101 checks, including env-gated checks against a copy of the real installed game and the real patch zip.

### Known limitations
- Verified live on a copy of the game against PTCGO Revival: offer, consent, apply, Play on 5840, restore refused while running, restore after quit, and a round trip back to stock 5815 that deleted no files. Not verified in the real app: the "changed" card, a mid-swap failure, too-large and hash errors in the UI, and the macOS Desktop-folder prompt for an app in /Applications.
- Which of the patch's changes skips the dead official update host is not proven. The staleness check downloads the whole zip (expected about 2 MB) once per profile per session.
- Deferred review items are in issues #99 and #102.
- Still ad-hoc signed and not notarized; Apple silicon, macOS 14 or newer.

## [0.6.0] - 2026-12-18

### Added
- About panel (version, "Built by SparkLab", the game's developer and publisher, the unofficial disclaimer) and a Help menu: User guide, Server listing format, Report an issue, Disclaimer, and a static How It Works sheet.
- App icon (`Resources/AppIcon.icns`, wired through `build-app.sh` and `Info.plist`), the SparkLab mark in the sidebar header and empty states, and a faint watermark in the Play hero that scales with the hero.
- `docs/user-guide.md` and screenshots under `docs/images/`; README rewritten with install, first-run (quarantine, App Management), build and package steps. `CoreChecks` verifies doc links, screenshots and that the guide lists every server status and shape.
- `AppInfo`, `HelpLinks` and `WatermarkLayout` in `LauncherCore`.

### Changed
- The app is named "SparkLab's Legacy TCG Launcher" (window title, About, `CFBundleDisplayName`, README).
- Listings: stored URLs that fail validation are dropped on the next write and no longer count toward the 20-listing cap; removing a listing reports a failed write and keeps the listing; a zero-width joiner is kept between emoji in names, with a 300-scalar cap (#83, #84, #85). A TCP connect to listed hostnames, LAN included, is documented as accepted (#86).
- `CoreChecks` grows from 647 to 719 checks.

### Known limitations
- The packaged app has not been hand-checked for the icon, watermark proportions, About and Help menu; user-guide screenshots are older offscreen renders.
- Still ad-hoc signed and not notarized; Apple silicon, macOS 14 or newer.

## [0.5.0] - 2026-12-18

### Added
- Directory view: a Servers | Directory switch at the top of the sidebar. Add a listing by URL (a small JSON file someone hosts with a `name` and a `servers` list of `name`, `hostname`, `versionURL`, `assetURL`), open it to see its servers with live status and latency, and Add one as a normal profile through the import preview. One-time trust warning when adding a listing; failed listings show one short reason and Retry.
- Listings are fetched live each time they are opened, never cached, with no polling. Each listed server is probed once (read-only, 2 s, at most 8 at a time); Refresh probes again. Limits: 64 KB, 100 servers, 20 saved listings, https only (plain http for loopback), redirects refused, one bad entry fails the whole listing. Listing URLs are saved in `settings.json` (an older launcher ignores the new key). Format and hosting notes: `docs/listing-format.md`.
- `ServerListing`, `ListingFetcher`, `ListingBrowser` and listing settings in `LauncherCore`.

### Changed
- Import: a `cake.cfg` that omits `hostname` now imports with the host of its `versionURL`, and the preview labels it "Hostname (from versionURL)". An explicit hostname always wins; the strict parser is unchanged (#46).
- `CoreChecks` grows from 478 to 647 checks.

### Known limitations
- The Directory UI is verified in offscreen renders only; the packaged app has not been hand-checked.
- No built-in or public listing exists; a listing can point the game at any server, so only add ones you trust. Listings are untested against a real third-party host.
- Deferred review items are in issue #78.

## [0.4.1] - 2026-12-18

### Changed
- URL import: a response that looks like JSON or a web page (first character `{`, `[` or `<`) now shows "That URL didn't return a cake.cfg (it looks like JSON or a web page)." instead of "Line 1: expected key = value". Plain text with a bad line keeps the line-number error. `CoreChecks` grows from 469 to 478 checks.

## [0.4.0] - 2026-12-18

### Added
- Import a profile from a server URL: a third source in the import sheet. https only (plain http for loopback), no userinfo, 10 s timeout, 64 KB cap, HTTP 200 required, redirects refused. The response is parsed as data and nothing from any profile is sent. Same preview and warning as paste and file.
- `ProfileFetcher` and URL import session state in `LauncherCore`.

### Changed
- The four app secrets (`IOSAppSecret`, `AndroidAppSecret`, `WindowsAppSecret`, `MacAppSecret`) are removed from `CakeConfig`, stored profiles, the written `cake.cfg`, the edit form, the import preview and the delete confirmation. Imports accept a 3-line snippet and still accept a 7-line file, discarding the secrets. Play writes exactly three lines.
- Existing `profiles.json` files load with the secrets ignored; the next store write removes them. `cake.cfg.orig` backups keep the original file.
- Import warning now reads "This replaces the server this profile connects to. Only import from someone you trust."
- `CoreChecks` grows from 396 to 469 checks.

### Known limitations
- Only the GLC community server and local Spirit are known to work without the secrets; restore `cake.cfg.orig` if another server needs them.
- URL import checked live on loopback only; third-party https hosts and the packaged app UI are not hand-verified.
- Hostname defaulting from `versionURL` is deferred to issue #46.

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
