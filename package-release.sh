#!/usr/bin/env bash
# Package dist/PTCGOLauncher.app into a verified release zip + sha256 under dist/release/.
#   ./package-release.sh                build with build-app.sh, package, verify
#   ./package-release.sh --skip-build   package the existing dist/PTCGOLauncher.app
#   ./package-release.sh --verify ZIP   only verify an existing zip
# Never uploads anything; prints the gh command to run by hand.
set -euo pipefail

# Resolve a --verify path against the caller's directory before changing into the repo.
if [ "${1:-}" = "--verify" ] && [ $# -eq 2 ]; then
    case "$2" in /*) ;; *) set -- "$1" "$PWD/$2" ;; esac
fi
cd "$(dirname "$0")"

APP_NAME="PTCGOLauncher"

# Extract ZIP with both unzip and ditto; the signature must verify after each, no AppleDouble
# (._*) entries may be present, and the binary must be arm64. Prints the app's version.
verify_zip() {
    local zip="$1" listing
    [ -f "$zip" ] || { echo "no such file: $zip" >&2; return 1; }
    # List first so a corrupt zip fails hard (set -e); grep -q in a pipe could hide that via SIGPIPE.
    listing="$(unzip -Z1 "$zip")"
    if grep -qE '(^|/)\._|__MACOSX' <<<"$listing"; then
        echo "FAIL: $zip contains AppleDouble entries (._* or __MACOSX)" >&2
        return 1
    fi
    tmp="$(mktemp -d "${TMPDIR:-/tmp}/ptcgo-verify.XXXXXX")"
    trap '[ -z "${tmp:-}" ] || rm -rf "$tmp"' EXIT
    mkdir "$tmp/unzip" "$tmp/ditto"
    unzip -q "$zip" -d "$tmp/unzip"
    ditto -x -k "$zip" "$tmp/ditto"
    local method
    for method in unzip ditto; do
        local app="$tmp/$method/$APP_NAME.app"
        [ -d "$app" ] || { echo "FAIL: $method extract has no $APP_NAME.app" >&2; return 1; }
        if ! codesign --verify --strict "$app"; then
            echo "FAIL: signature invalid after $method extract" >&2
            return 1
        fi
    done
    local app="$tmp/ditto/$APP_NAME.app"
    local archs
    archs="$(lipo -archs "$app/Contents/MacOS/$APP_NAME")"
    [ "$archs" = "arm64" ] || { echo "FAIL: expected arm64, got '$archs'" >&2; return 1; }
    VERIFIED_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
}

if [ "${1:-}" = "--verify" ]; then
    [ $# -eq 2 ] || { echo "usage: $0 --verify ZIP" >&2; exit 2; }
    verify_zip "$2"
    echo "OK: $2 (version $VERIFIED_VERSION, signature valid via unzip and ditto, arm64, no ._ entries)"
    exit 0
fi

[ $# -le 1 ] || { echo "usage: $0 [--skip-build | --verify ZIP]" >&2; exit 2; }
SKIP_BUILD=0
case "${1:-}" in
    "") ;;
    --skip-build) SKIP_BUILD=1 ;;
    *) echo "usage: $0 [--skip-build | --verify ZIP]" >&2; exit 2 ;;
esac

APP="dist/$APP_NAME.app"
if [ "$SKIP_BUILD" -eq 0 ]; then
    # Remove the old app first so the fallback below can never pick up a stale build.
    rm -rf "$APP"
    # In a File Provider folder (e.g. ~/Documents) macOS can re-add FinderInfo right after the build,
    # so build-app.sh's last verify fails. Accept that only if the signature is fine once stripped.
    if ! ./build-app.sh; then
        [ -d "$APP" ] || { echo "build failed" >&2; exit 1; }
        xattr -cr "$APP"
        codesign --verify --strict "$APP" || { echo "build failed: signature invalid" >&2; exit 1; }
        echo "note: build-app.sh verify failed only on extended attributes; stripped and re-verified"
    fi
fi
[ -d "$APP" ] || { echo "missing $APP (run ./build-app.sh)" >&2; exit 1; }
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
ZIP="dist/release/$APP_NAME-$VERSION-macos-arm64.zip"

mkdir -p dist/release
rm -f "$ZIP" "$ZIP.sha256"
# --norsrc/--noextattr/--noqtn: no AppleDouble files, which break the ad-hoc signature under plain unzip.
ditto -c -k --keepParent --norsrc --noextattr --noqtn "$APP" "$ZIP"
verify_zip "$ZIP"
[ "$VERIFIED_VERSION" = "$VERSION" ] || { echo "FAIL: zip version $VERIFIED_VERSION != app version $VERSION" >&2; exit 1; }
(cd dist/release && shasum -a 256 "$(basename "$ZIP")" > "$(basename "$ZIP").sha256")

echo "Packaged and verified: $ZIP"
cat "$ZIP.sha256"
echo "Publish by hand, e.g.: gh release create v$VERSION --prerelease --notes-file <notes.md> $ZIP $ZIP.sha256"
