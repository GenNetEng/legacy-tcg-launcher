# ptcgo-launcher
macOS launcher with switchable server profiles for PTCGO cake.cfg

## Build the app

```
./build-app.sh        # -> dist/PTCGOLauncher.app (release, ad-hoc signed)
open dist/PTCGOLauncher.app
```

First Play may prompt for System Settings > Privacy & Security > App Management (needed to edit the game bundle's `cake.cfg`).

Note: in a File Provider folder (e.g. `~/Documents`) macOS re-adds a `com.apple.FinderInfo` attribute to `dist/PTCGOLauncher.app` after the build, so a later `codesign --verify --strict` fails. The build verifies before this happens and the app still launches. Strip it with `xattr -d com.apple.FinderInfo dist/PTCGOLauncher.app`.
