# Releasing

1. In the release PR, bump `VERSION` in `build-app.sh` **and** `latest.json` to the same version (the link is `https://github.com/GenNetEng/legacy-tcg-launcher/releases/tag/v<version>`). Update `CHANGELOG.md`. A check fails if the two disagree.
2. Merge the release PR, then right away: `./build-app.sh && ./package-release.sh`, tag `v<version>` and publish the release with the zip and its `.sha256`.

`latest.json` is live on `main` the moment the PR merges, so until the release is published a launcher on the previous version shows the banner and **View release** leads to a page that does not exist yet. Publish promptly after the merge.

`latest.json` format (both fields required; the link must be exactly this repository's page for tag `v<version>`, anything else is ignored by the launcher):

```json
{ "version": "0.8.0", "url": "https://github.com/GenNetEng/legacy-tcg-launcher/releases/tag/v0.8.0" }
```

To pull a bad release, point `latest.json` back at the previous version. Clients on the pulled version then see nothing, and clients on the previous one are "up to date".
