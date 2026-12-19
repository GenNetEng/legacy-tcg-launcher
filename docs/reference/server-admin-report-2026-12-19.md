# Client patching and the dead update host (report for PTCGO Revival)

Written for: the PTCGO Revival server maintainers. Findings from 2026-12-18 and 2026-12-19, Mac client build 5815 against server build 5840. A third-party launcher (the SparkLab PTCGO Launcher) now installs your client patch for players; this is what we saw and where you could help.

## Summary

The stock Mac client cannot get past its update step because the host it asks, a CloudFront distribution, no longer exists. Your `mac-repair.zip` is what gets players through, and the launcher now installs and restores it safely. Nothing on your side can bring the old host back, so the useful help is to make the patch easy to rely on: stable URLs and hashes, cheap change detection, and a short document for launcher authors, with a Windows equivalent.

## The root cause

When Play is pressed the game starts its Refresher with `-s 5815#en_US`. The Refresher requests `https://dfsqwbwcu8r1a.cloudfront.net/patch/manifest.json`. That name does not resolve, so the Refresher ends in "Error during update." It ignores `cake.cfg`, so a server cannot redirect it from the config.

`dfsqwbwcu8r1a.cloudfront.net` is a name AWS assigned to a distribution that is gone. Nobody else can recreate it, so this cannot be fixed server-side. The client patch is the mitigation.

## What your patch changes (our reading)

Compared with stock 5815, read only. The meaning is inferred; we had no decompiler.

- `core.dll`: 4 bytes. One `newobj` becomes `ldnull`.
- `pie-src.dll`: rebuilt; carries `2.95.0.5840`, the Refresher path and "PTCGO Revival mod (".
- `FreeTypeInterop.dll`: rebuilt.
- Main executable and `CodeResources`: re-signed ad hoc instead of the original Developer ID signature.

We do not know which of these skips the dead host. If you can tell us in one sentence, we will put it in our docs.

## Findings on assets.93013302.xyz (2026-12-18)

| File | Result | Impact |
|---|---|---|
| `patch/5840/mac-repair.zip` | 200, 2.2 MB, SHA-256 `f6638fe6e963e190e47bb0659378f52254b784d54082030d207cf4129e72222e` | Works: five files plus `PATCHDATA.M2H`. |
| `refresher.zip` | Returns `{}` (not a zip) | Nothing usable. |
| `client-repair.zip` | 404 | Nothing to download. |
| `notes-5840.txt` | 404 | Release notes not shown. |

## What would help

1. **Stable URL, stable bytes.** Keep `mac-repair.zip` on the same host as the manifest; our launcher only accepts a link on the manifest's own host. If you replace the zip for the same build, change the build number or the file name. Launchers that approve a patch by hash will otherwise ask players to approve it again.
2. **Cheap change detection.** Send `ETag` or `Last-Modified` and answer `HEAD` on the patch URL, so a launcher can see a change without downloading 2 MB, or add the zip's SHA-256 to `manifest.json` (for example `MacClientDownloadSHA256`).
3. **A short doc for launcher authors**: the manifest keys, what the patch replaces, and the player's undo route. We have your suggestion of Settings, Mods, "reset client update", then changing `cake.cfg`. Does a plain restore of the original files also let the game join other servers, or is the in-game reset always needed? We cannot test that without running the game.
4. **A Windows patch and its manifest key**, so Windows launchers can do the same. We are sharing our notes with the Windows launcher author.
5. **Tidy the broken links.** Serve a valid `refresher.zip` or drop the link; publish `client-repair.zip` and `notes-5840.txt` or stop referencing them.

## What the launcher does, so you know what players see

The launcher shows a "client patching" consent dialog (server, URL, build, SHA-256, file list; Cancel is the default), verifies the zip before touching the game (HTTPS, same host, path limits, size cap), saves the stock files first, swaps with a journal that rolls back on failure, and puts the stock files back when the player picks another server or presses Restore. Full notes: `docs/client-patching-for-windows-launchers.md` in the launcher repo.

## Contact

Add your preferred contact line before sending.
