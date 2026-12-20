# Releasing

1. In the release PR, bump `VERSION` in `build-app.sh` **and** the entry for `VERSION`'s channel in `latest.json` to the same version (an rc build updates `rc`, a dev build `dev`, a final release `stable`; the other channels keep naming their own releases, so `latest.json` as a whole does not always equal `VERSION`) (the link is `https://github.com/GenNetEng/legacy-tcg-launcher/releases/tag/v<version>`). Update `CHANGELOG.md`. A check fails if that entry and `VERSION` disagree. (A script to do both is planned.)
2. Merge the release PR, then right away: `./build-app.sh && ./package-release.sh`, tag `v<version>` and publish the release with the zip and its `.sha256`.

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
