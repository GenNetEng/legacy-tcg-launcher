# SparkLab's Legacy TCG Launcher

An unofficial macOS launcher with switchable server profiles for the `cake.cfg` of the legacy Pokémon Trading Card Game Online client (2.95.0.5815, and 5840 through a server's client patch).

Save several servers as profiles, see which are online, and press Play to point the game at one. Browse community servers through listings. If a server expects a modified client, the launcher can apply the server's published client patch, only after showing you what it is and getting your OK, and restore the original files afterwards. Requires Apple silicon and macOS 14 or newer, and your own copy of the game.

**Using it:** see the [user guide](docs/user-guide.md). Hosting a server directory: [listing format](docs/listing-format.md). Running a server: [what the launcher sends to a server](docs/server-requests.md).

## Disclaimer

Pokémon Trading Card Game Online was developed by Dire Wolf Digital and published by The Pokémon Company International.

This is an unofficial, fan-made launcher for macOS only. It is not affiliated with, endorsed by, or sponsored by The Pokémon Company International, The Pokémon Company, Nintendo, Creatures Inc., or GAME FREAK. Pokémon and Pokémon Trading Card Game Online are trademarks of their respective owners. This project does not include or distribute the game client. It changes your own installation in two ways only: the server settings in `cake.cfg`, and, if you choose to apply a server's published client patch, the few game files that patch replaces (the originals are saved and can be restored). You must supply your own copy of the game.

## Related projects

This launcher builds on community work. If you want to run a server, use Windows or Linux, or find more servers, start here:

- [Spirit-PTCGO](https://github.com/Bratah123/Spirit-PTCGO): the open-source server emulator for the 2.95.0.5815 client.
- [libre-tcg-online-launcher](https://github.com/LibreSoldier/libre-tcg-online-launcher): the launcher for Windows and Linux.
- [ptcgotop.com](https://ptcgotop.com): a community-ranked list of PTCGO private servers, with votes, reviews and filters. It links out to each server rather than listing addresses. This launcher has been tested with two servers listed there, PTCGO Revival and GLC PTCGO.

## Install from a release

Releases are beta builds for testers: expect rough edges and report problems as GitHub issues.

Download `PTCGOLauncher-<version>-macos-arm64.zip` from the repository's Releases page and unzip it. Requires Apple silicon and macOS 14 or newer. The app is ad-hoc signed and not notarized, so macOS blocks the first launch: right-click the app and choose Open, or run:

```
xattr -dr com.apple.quarantine PTCGOLauncher.app
```

On first Play macOS may ask for System Settings > Privacy & Security > App Management, which the launcher needs to edit the game's `cake.cfg`. Allow it, then press Play again.

Check the download against the `.sha256` file on the release page: `shasum -a 256 PTCGOLauncher-<version>-macos-arm64.zip`.

**Update check.** At every launch the app makes one read-only request to `raw.githubusercontent.com` for this repository's `latest.json` (the newest published version) and shows a banner if a newer release exists. Nothing about you or your servers is sent, and it never downloads or installs anything: **View release** opens the release page in your browser. Details: [user guide, Updates](docs/user-guide.md#updates).

## Build the app

```
./build-app.sh        # -> dist/PTCGOLauncher.app (release, ad-hoc signed)
open dist/PTCGOLauncher.app
```

First Play may prompt for System Settings > Privacy & Security > App Management (needed to edit the game bundle's `cake.cfg`).

Note: in a File Provider folder (e.g. `~/Documents`) macOS re-adds a `com.apple.FinderInfo` attribute to `dist/PTCGOLauncher.app` after the build, so a later `codesign --verify --strict` fails. The build verifies before this happens and the app still launches. Strip it with `xattr -d com.apple.FinderInfo dist/PTCGOLauncher.app`.

## Package a release

```
./package-release.sh                 # build, zip, verify, write dist/release/*.zip and .sha256
./package-release.sh --verify ZIP    # check an existing zip
```

`--skip-build` packages the existing `dist/PTCGOLauncher.app`. The script never uploads. It checks that the signature survives extraction with both `unzip` and `ditto`, that the zip has no `._*` entries, that the binary is arm64, and that the zip's version matches the app's. Publish by hand with `gh release create`.
