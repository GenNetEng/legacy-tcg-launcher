# Releasing

1. In the release PR, run `swift run BumpVersion <dev|rc|stable>` from the repository root. It sets `VERSION` in `build-app.sh` **and** the entry for the new version's channel in `latest.json`, and prints the tag to create (`swift run BumpVersion <type> --dry-run` shows the change without writing). Then update `CHANGELOG.md`. `latest.json` as a whole does not always equal `VERSION`: the other channels keep naming their own releases, and a check fails only if the entry for `VERSION`'s channel and `VERSION` disagree.
   - `dev`: from `X.Y.Z-dev.N` gives `-dev.(N+1)`; from a stable `X.Y.Z` it starts the next MVP at `X.(Y+1).0-dev.1`. Refused from an rc (a dev would sort below it).
   - `rc`: from `-dev.N` gives `-rc.1`; from `-rc.N` gives `-rc.(N+1)`. Refused from a stable release.
   - `stable`: from `-dev.N` or `-rc.N` drops the suffix, and removes `rc` and `dev` entries that are not above the new release. Refused from a stable release.
   - To go straight from one release to the next with no pre-release builds (for example 0.7.1 to 0.8.0), run `dev` and then `stable` in the same PR: the result is `VERSION` 0.8.0, `stable` 0.8.0 and no leftover `dev` entry.
   - A refusal changes nothing. By hand, if ever needed: edit both files to the same version, link `https://github.com/GenNetEng/legacy-tcg-launcher/releases/tag/v<version>`.
2. Merge the release PR, then right away: `./build-app.sh && ./package-release.sh`, tag `v<version>` and publish the release with both assets and a checksum for each: `PTCGOLauncher-<version>-macos-arm64.zip` and `PTCGOLauncher-<version>-macos-arm64.pkg`, plus `<file>.sha256` for each (`package-release.sh` builds and verifies both and prints the `gh release create` command).
   - The installer's Welcome screen (`tools/installer/resources/welcome.html`) says the launcher is currently a pre-release (beta) version and that the installer is unsigned. When the project leaves pre-release, or the installer is signed and notarized, update that text in the same PR.

`latest.json` is live on `main` the moment the PR merges, so until the release is published a launcher on an older version shows the banner and **View release** leads to a page that does not exist yet. Publish promptly after the merge.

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
