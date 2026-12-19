# SparkLab's Legacy TCG Launcher

An unofficial macOS launcher with switchable server profiles for the `cake.cfg` of the legacy Pokémon Trading Card Game Online client (2.95.0.5815).

Save several servers as profiles, see which are online, and press Play to point the game at one. Browse community servers through listings. Requires Apple silicon and macOS 14 or newer, and your own copy of the game.

**Using it:** see the [user guide](docs/user-guide.md). Hosting a server directory: [listing format](docs/listing-format.md).

## Disclaimer

Pokémon Trading Card Game Online was developed by Dire Wolf Digital and published by The Pokémon Company International.

This is an unofficial, fan-made launcher for macOS only. It is not affiliated with, endorsed by, or sponsored by The Pokémon Company International, The Pokémon Company, Nintendo, Creatures Inc., or GAME FREAK. Pokémon and Pokémon Trading Card Game Online are trademarks of their respective owners. This project does not include, distribute, or modify the game client other than the server settings in `cake.cfg` of your own installation. You must supply your own copy of the game.

## Install from a release

Releases are beta builds for testers: expect rough edges and report problems as GitHub issues.

Download `PTCGOLauncher-<version>-macos-arm64.zip` from the repository's Releases page and unzip it. Requires Apple silicon and macOS 14 or newer. The app is ad-hoc signed and not notarized, so macOS blocks the first launch: right-click the app and choose Open, or run:

```
xattr -dr com.apple.quarantine PTCGOLauncher.app
```

On first Play macOS may ask for System Settings > Privacy & Security > App Management, which the launcher needs to edit the game's `cake.cfg`. Allow it, then press Play again.

Check the download against the `.sha256` file on the release page: `shasum -a 256 PTCGOLauncher-<version>-macos-arm64.zip`.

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
