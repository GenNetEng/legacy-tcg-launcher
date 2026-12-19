# Client patching: what the Mac launcher does (notes for the Windows launcher author)

Written for: the author of the Windows PTCGO launcher. Mac launcher 0.7.0 work, issue #97. Facts below were checked on 2026-12-18 and 2026-12-19 unless marked **not verified**.

## 1. The problem

The stock Mac client (2.95.0.5815) cannot start against a PTCGO Revival server that expects build 5840. On Play the game starts its Refresher with `-s 5815#en_US`. The Refresher requests `https://dfsqwbwcu8r1a.cloudfront.net/patch/manifest.json`. That host no longer resolves, so it ends in "Error during update." and the game never starts. The Refresher ignores `cake.cfg`, so a server operator cannot redirect it from the config. (Source: `~/Library/Logs/Unity/Player.log` on the Mac.)

The server's maintainer calls the workaround **client patching**: the server publishes a patched client, and the launcher installs it over the game files. Use that term in your UI.

## 2. What the server publishes

`GET https://<server>/patch/manifest.json` returns JSON with at least:

- `LatestMacClientVersion`: the build the server expects (5840).
- `MacClientDownloadLink`: the patch zip, `https://assets.93013302.xyz/patch/5840/mac-repair.zip` (same host as the manifest on 2026-12-18).

Other links on that host were broken on 2026-12-18 (`refresher.zip` returns `{}`, `client-repair.zip` and `notes-5840.txt` return 404). Only `mac-repair.zip` works. Windows: the manifest has no Windows link that we know of; ask the server maintainer for the Windows equivalent and its key name. **not verified**

## 3. What `mac-repair.zip` contains

2.2 MB, SHA-256 `f6638fe6e963e190e47bb0659378f52254b784d54082030d207cf4129e72222e` on 2026-12-19. A plain ZIP (stored or deflate) with `PATCHDATA.M2H` and five files under `Pokemon Trading Card Game Online.app/Contents/`.

`PATCHDATA.M2H` is text, one line per file: `N<path>`, where `N` means replace:

```
NPokemon Trading Card Game Online.app/Contents/Resources/Data/Managed/FreeTypeInterop.dll
NPokemon Trading Card Game Online.app/Contents/Resources/Data/Managed/pie-src.dll
NPokemon Trading Card Game Online.app/Contents/Resources/Data/Managed/core.dll
NPokemon Trading Card Game Online.app/Contents/_CodeSignature/CodeResources
NPokemon Trading Card Game Online.app/Contents/MacOS/Pokemon Trading Card Game Online
```

The Windows game has no `.app` layout and no macOS code signature, so expect a different file list (likely the same three managed DLLs plus the executable). **not verified**

## 4. What the patch changes (diff of stock 5815 against the patch)

Compared byte for byte with the stock bundle, read only. No decompiler was available, so the meaning of each change is inferred, not proven.

| File | Stock | Patch | Finding |
|---|---|---|---|
| `core.dll` | 1,520,128 B | 1,520,128 B | **4 bytes differ**, one spot: the IL `newobj <ctor 0x06001E37>` (`73 37 1E 00 06`) becomes `ldnull` plus no-ops (`14 00 00 00 00`), directly after `ldarg.0, ldarg.1`. One object construction is replaced by null. Which type was not resolved. |
| `pie-src.dll` | 3,888,128 B | 3,776,512 B | Rebuilt assembly (most bytes differ). New strings that the stock one lacks: `2.95.0.5840`, `/Resources/Refresher.app/Contents/MacOS/Refresher`, `PTCGO Revival mod (`, plus UI strings (deck manager, zoom, panel). The patched client carries the server's build number itself and references the Refresher path. |
| `FreeTypeInterop.dll` | 50,176 B | 50,688 B | Rebuilt; lost its `.pdb` reference, gained `LoadTextureOrGrey`, `SetPixels32`, `_grey`. Likely a side effect of the same rebuild tooling. |
| `MacOS/Pokemon Trading Card Game Online` | 28,496 B | 16,976 B | Same architecture (x86_64), same linked libraries, same entitlements. Re-signed **ad hoc** (no Team ID); stock is signed `Developer ID Application: Dire Wolf Digital LLC (3A7Q3KM447)`. The code itself was not compared beyond the header. |
| `_CodeSignature/CodeResources` | 248,004 B | 248,092 B | Regenerated for the re-signed bundle. |

Plain-language reading: the patch edits the game's own program (a one-object change in `core.dll`, a rebuilt `pie-src.dll` that knows build 5840 and the Refresher), and re-signs the Mac bundle so macOS still launches it. We cannot say from this diff exactly which change skips the dead CloudFront host. What we verified is behavior: with these five files in place the game goes past the update check (owner test, 2026-12-18).

On Windows there is no signing step, so only the managed DLL and executable changes should matter.

## 5. What the Mac launcher does

**Verify (before anything touches the game).** Download over HTTPS only; scheme, host and port must equal the profile's server URL, also after redirects; no userinfo in the URL; size cap 50 MB. Read the ZIP in-process with hard limits (entry count, sizes, CRC; no encryption, no ZIP64). Accept only paths listed in `PATCHDATA.M2H` that stay inside `Contents/`, sit under `MacOS/`, `Resources/Data/Managed/` or `_CodeSignature/`, and are plain regular files that already exist in the game. Reject `..`, absolute paths, symlinks, `cake.cfg`, `cake.cfg.orig` and the launcher's own files (compared case-insensitively, ASCII only).

**Consent.** The first time a given zip hash is applied the player sees a dialog: server, URL, build, SHA-256, file list, and a plain statement that the files come from the server operator and replace the game's program files. Cancel is the default button. Nothing is stored until the player confirms. Later swaps of an approved hash are silent. The approval is saved on the profile with the server's host, build and hash, and is dropped if the profile's server is edited.

**Swap (on Play, before the config write).**

1. Refuse while the game is running.
2. First time only, copy the stock versions of every file the patch replaces into the launcher's store, with their modes and hashes.
3. Stage every new file in a temp folder, write a journal, then for each file move the old one to an undo folder and the new one into place.
4. Re-read every file and compare to the expected bytes, write a marker file (`Contents/Resources/.sparklab-client`: build and zip hash), delete the journal. Deleting the journal is the commit point.
5. On any failure, or on the next launch after a crash, roll back from the journal: files and marker return together.

**Restore.** Put the saved stock files back and remove the marker. If the stock files were never captured (someone patched by hand first) restore is refused and the launcher says to reinstall the game. It never captures patched files as stock.

**Binding to servers.** The launcher uses one game install for all server profiles. Each profile records the patch it needs. On Play: a profile with a matching binding gets its patch; a profile for a different server (host or port) gets the stock files back before launch. So switching servers swaps the client automatically.

**Staleness.** The manifest build or the zip hash can change. The launcher then offers the new patch for review and never applies a changed hash silently, and Play is never blocked by it.

## 6. What was verified on a real bundle

Env-gated check in the Mac launcher's CoreChecks (`CORECHECKS_REAL_PATCH_ZIP`, `CORECHECKS_REAL_BUNDLE`). It works on a `ditto` copy of the installed 5815 game; the install is never touched. Result on 2026-12-19, 22 checks, all pass:

- The real zip verifies with five files; install writes exactly those five files plus the marker, byte-identical to the zip. `cake.cfg` untouched.
- Restore returns the whole bundle (every path, mode, hash) byte-identical to stock. Marker gone.
- Patch on server A, then Play on server B: stock restored; again on B: no change. Same host with a different port: patch removed.
- Crash drill: abandoning the swap after each of the 5 renames, and after the marker write, then recovering, always returns to the exact stock bytes.

**Not verified** (needs the game running, by hand):

- That the game launches and reaches the server on the patched copy through the launcher (verified once by hand with a manual overlay, not through the launcher swap).
- Whether restoring the files is enough to join another server again. The Revival maintainer says the in-game route is **Settings, Mods, "reset client update"**, then wait a few minutes and change `cake.cfg` to the other server, otherwise "you can't join other servers". The patched client may hold its own update state in the player data folder, outside the bundle. We have not tested patch, play, restore, other server.
- Whether a 5840 client leaves the shared player data (`~/Library/Application Support/unity.The Pokémon Company International.Pokemon Trading Card Game Online/`) readable by 5815. The launcher does not copy or separate player data.

## 7. Suggestions for Windows

1. Same pipeline: verify, consent, journaled swap, marker, restore. The journal and the capture-originals-first rule are what make restore safe.
2. Use the server's `MacClientDownloadLink` equivalent; get its name from the maintainer.
3. Skip the signing concerns; keep the path rules (no traversal, only listed regular files).
4. Tell the player in the UI: "client patching", from the server operator, replaces game files, can be restored, and the in-game reset route if they cannot join other servers.
