# Releasing

A release has three steps, in this order, so `latest.json` never names a release page that does not exist yet.

1. **Release PR.** Run `swift run BumpVersion <dev|rc|stable> --skip-feed` from the repository root. It sets `VERSION` in `build-app.sh` only, leaves `latest.json` untouched, and prints the tag to create (add `--dry-run` to see the change without writing). Then update `CHANGELOG.md`. Merge the PR.
   - `dev`: from `X.Y.Z-dev.N` gives `-dev.(N+1)`; from a stable `X.Y.Z` it starts the next MVP at `X.(Y+1).0-dev.1`. Refused from an rc (a dev would sort below it).
   - `dev --major`: from a stable `X.Y.Z` starts the next major version at `(X+1).0.0-dev.1` (for example 0.13.0 to 1.0.0-dev.1). Refused from a pre-release; `--major` goes with `dev` only. Then `rc` and `stable` work as below.
   - `rc`: from `-dev.N` gives `-rc.1`; from `-rc.N` gives `-rc.(N+1)`. Refused from a stable release.
   - `stable`: from `-dev.N` or `-rc.N` drops the suffix. Refused from a stable release.
   - To go straight from one release to the next with no pre-release builds (for example 0.7.1 to 0.8.0), run `dev` and then `stable` with `--skip-feed` in the same PR.
   - A refusal changes nothing. By hand, if ever needed: edit `VERSION` in `build-app.sh`.
   - Without `--skip-feed` the tool also sets the entry for the new version's channel in `latest.json` (the old single-PR flow). Do not use that for a release: the feed would go live before the release page.
2. **Build and publish.** `./build-app.sh && ./package-release.sh`, tag `v<version>` and publish the release with both assets and a checksum for each: `PTCGOLauncher-<version>-macos-arm64.zip` and `PTCGOLauncher-<version>-macos-arm64.pkg`, plus `<file>.sha256` for each (`package-release.sh` builds and verifies both and prints the `gh release create` command).
   - The installer's Welcome screen (`tools/installer/resources/welcome.html`) says the installer is unsigned and not notarized. If the installer is ever signed and notarized, update that text in the release PR. A full release is published without `--prerelease`; `package-release.sh` still prints that flag in its example command, so leave it out.
3. **Feed PR.** Once the release page exists, open a small PR: `swift run BumpVersion feed <version>` (add `--dry-run` to preview). It sets only that version's channel entry in `latest.json` and never touches `build-app.sh`. For a stable version it also removes the `rc` and `dev` entries that are not above it. It refuses a version that is not above the channel's current entry, a version above `VERSION` in `build-app.sh` (merge the release PR first), and anything that is not a canonical `X.Y.Z`, `-dev.N` or `-rc.N` version. Merging this PR is what makes launchers show the update banner.

The repo check only requires that the entry for `VERSION`'s own channel is **not above** `VERSION`, so between steps 1 and 3 the feed may lag behind `VERSION`. A feed entry above `VERSION` fails the check.

## `latest.json` channels

One entry per channel, each optional. The channel is decided by the version: no suffix = `stable`, `-rc.N` = `rc`, anything else (`-dev.N`, alpha, beta) = `dev`. A version listed under the wrong channel is ignored. The link must be exactly this repository's page for tag `v<version>`.

```json
{
  "stable": { "version": "0.8.0",       "url": "https://github.com/GenNetEng/legacy-tcg-launcher/releases/tag/v0.8.0" },
  "rc":     { "version": "0.9.0-rc.1",  "url": "https://github.com/GenNetEng/legacy-tcg-launcher/releases/tag/v0.9.0-rc.1" },
  "dev":    { "version": "0.9.0-dev.4", "url": "https://github.com/GenNetEng/legacy-tcg-launcher/releases/tag/v0.9.0-dev.4" }
}
```

A launcher follows its own channel and every more settled one, and the highest version wins: a stable build sees `stable`; an rc build sees `rc` and `stable`; a dev build sees all three. So an rc tester is moved to the final release when it ships. Remove an `rc` or `dev` entry when it should say nothing (for example `dev` after the MVP ships). Never remove or break `stable`: a stable build with no valid `stable` entry reports "unexpected reply" on a manual check.

To pull a bad release, point its channel back at the previous version.
