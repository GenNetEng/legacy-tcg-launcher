# Releasing

1. Bump `VERSION` in `build-app.sh`, update `CHANGELOG.md`, merge the release PR.
2. Build and package: `./build-app.sh && ./package-release.sh`.
3. Tag and publish the release with the zip and its `.sha256` (the command `package-release.sh` prints).
4. **Then** update `latest.json` in the repo root to the published version and its release page, and merge that to `main`. The launcher reads this file to show the update banner, so it must only name a release that exists and whose assets are uploaded.

`latest.json` format (both fields required; the link must be exactly this repository's page for tag `v<version>`, anything else is ignored by the launcher):

```json
{ "version": "0.8.0", "url": "https://github.com/GenNetEng/legacy-tcg-launcher/releases/tag/v0.8.0" }
```

To pull a bad release, point `latest.json` back at the previous version. Clients on the pulled version then see nothing, and clients on the previous one are "up to date".
