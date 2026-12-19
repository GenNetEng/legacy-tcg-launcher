# Client variants: switching between server-patched game clients (#97, MVP 0.7.0)

Status: design approved by the owner 2026-12-18. Hard stop in force: this feature runs and installs code fetched from a third-party server and rewrites files in the game bundle. Nothing is built until the plan is approved.

## Problem

A server (PTCGO Revival, `assets.93013302.xyz`) expects client build 5840. The installed game is 5815. On Play the game starts its Refresher, which fetches its manifest from `https://dfsqwbwcu8r1a.cloudfront.net/patch/manifest.json`. That host no longer resolves, so the Refresher ends in "Error during update." (verified 2026-12-18 from `~/Library/Logs/Unity/Player.log`).

- The game starts the Refresher with only `--args -s 5815#en_US`. The Refresher chooses its own manifest URL; `cake.cfg`, `versionURL` and the launcher cannot redirect it.
- The server's own `refresher.zip` returns `{}`. `client-repair.zip` and `notes-5840.txt` return 404. `mac-repair.zip` works.
- `mac-repair.zip` (2.2 MB, SHA-256 `f6638fe6…2222e` on 2026-12-18) holds 5 files plus `PATCHDATA.M2H`: `core.dll`, `pie-src.dll`, `FreeTypeInterop.dll`, the main executable and `_CodeSignature/CodeResources`, all under `Pokemon Trading Card Game Online.app/Contents/`.
- **Verified by hand:** overlaying those files on a copy of the bundle and launching the copy goes past the update check (owner test, 2026-12-18).
- The server has no `ETag` or `Last-Modified`, answers HEAD with 404 and ignores Range. A changed zip can only be seen by downloading it.
- After patching, `Info.plist` still reads 5815, so the existing version card cannot tell a patched bundle from an unpatched one.

The launcher uses one bundle for all profiles and rewrites `cake.cfg` on each Play. A patched bundle must not break servers that expect 5815.

## Design

1. **Variant store.** `~/Library/Application Support/PTCGOLauncher/clients/<build>/` holds `patch/` (the verified files from the server zip), `originals/` (the same files from the bundle before the first overlay) and `variant.json` (build, zip SHA-256, source URL, file list, date).
2. **Bundle marker.** The launcher writes `Contents/Resources/.sparklab-client` with the installed build and hash. The version card reads the marker first and falls back to `Info.plist`.
3. **Fetch and verify.** Download the manifest's `MacClientDownloadLink`, HTTPS only, size cap 50 MB. Accept only paths listed in `PATCHDATA.M2H` that stay inside `Contents/` (no `..`, no symlinks, no absolute paths). Show the owner the server, URL, build, SHA-256 and file list.
4. **Consent.** The first apply of any new hash needs explicit confirmation. Later swaps of an already-approved hash are silent.
5. **Profile binding.** A profile records the client variant it needs: `clientBuild` and the approved patch SHA-256, saved when the owner approves a patch for that profile's server. Choosing a profile and pressing Play is enough: the launcher resolves the variant from the profile first and uses the server manifest only to detect a newer build or a changed hash. This also works when the server's manifest is unreachable (offline). A profile with no binding is treated as "stock client". Two profiles on the same server share one variant record; the approval is per profile.
6. **Swap on Play.** In `GameLauncher.play`, before the cfg write: if the marker differs from the build the server needs, stage the swap in a temp folder, move the files in, verify, and keep the previous set until the check passes. A crash mid-swap leaves a journal so the next launch can recover or roll back. Blocked while the game is running (as the cfg write already is).
7. **Staleness.** Compare the manifest build with the variant's build. On launch of a profile that needs a patch, also download the zip (about 2 MB) and compare its hash. A changed hash with the same build asks for confirmation before applying.
8. **Fallbacks.** No patch published, a download failure or a verify failure: Play still works unpatched, the card says what failed, and nothing is modified.
9. **UI.** The amber mismatch card gains "Apply server patch" and "Restore original" actions. A mockup is approved before any UI code (UI gate).

## Player data

Player data lives outside the bundle (`~/Library/Application Support/unity.The Pokémon Company International.Pokemon Trading Card Game Online/` and the matching plists) and is keyed by the bundle identifier, which every copy and build shares. Nothing is transferred or isolated between variants. The goal is to keep each profile paired with the right server and client, not to separate data. Not verified: whether a 5840 client leaves the shared cache and databases readable by 5815; the owner will back up the data folder and test a round trip before the engine PR is merged. Per-variant snapshots are out unless that test shows a problem.

## Cases

| Server build vs bundle marker | Action |
|---|---|
| Equal | Launch as is. |
| Profile has a binding, manifest unreachable | Swap to the profile's bound variant; launch. |
| Server higher, variant stored | Swap in the stored variant (silent if its hash is approved). |
| Server higher, no variant | Offer to fetch, verify and store it. |
| Same build, zip hash changed | Ask before applying the changed patch. |
| Server lower or no patch published | Swap back to `originals/`, or leave unpatched with the existing card. |

## Plan shape (two PRs)

1. Engine, no UI: variant store, zip verification, marker, swap and rollback, staleness check. Unit and integration tests, red first.
2. UI: card actions and consent dialog, after the mockup is approved.

## Tests (to be listed in the plan)

Zip path validation (traversal, absolute, symlink, oversize, paths not in `PATCHDATA.M2H`); marker and version resolution; swap and rollback with a crash injected mid-way; hash-change detection; consent gating; a profile without a patch leaves the bundle untouched; refusal while the game runs.

## Out of scope for 0.7.0

Servers that do not publish `mac-repair.zip`, Windows patches, and any edit of the original bundle beyond the files listed in the patch. A report to the server admin about the broken `refresher.zip`, `client-repair.zip` and `notes-5840.txt` is separate and not blocked by this work.

## Open items for the plan

- Where the bundle's original 5 files are captured (first apply only) and how a bundle that already carries the patch is handled (marker missing, files already 5840).
- Whether the swap must preserve file modes and the code-signature seal. The original bundle already fails `codesign -v`, and the game runs regardless.
