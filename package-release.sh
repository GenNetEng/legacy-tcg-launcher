#!/usr/bin/env bash
# Package dist/PTCGOLauncher.app into a verified release zip + sha256 under dist/release/.
#   ./package-release.sh                build with build-app.sh, package, verify
#   ./package-release.sh --skip-build   package the existing dist/PTCGOLauncher.app
#   ./package-release.sh --verify ZIP   only verify an existing zip
#   ./package-release.sh --verify-pkg PKG   only verify an existing installer package
# Never uploads anything; prints the gh command to run by hand.
set -euo pipefail

# Resolve a --verify/--verify-pkg path against the caller's directory before changing into the repo.
if { [ "${1:-}" = "--verify" ] || [ "${1:-}" = "--verify-pkg" ]; } && [ $# -eq 2 ]; then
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

# Verify an installer package: it expands, installs only the app to /Applications as root, the app
# is arm64 with a valid signature and a version equal to the package filename and package version,
# the distribution requires Apple silicon and macOS 14 and carries the Welcome screen, and there is
# no scripts directory (a postinstall ships only after the owner's experiment, plan item 3b).
verify_pkg() {
    local pkg="$1" name fver comp info app archs v bom
    [ -f "$pkg" ] || { echo "no such file: $pkg" >&2; return 1; }
    name="$(basename "$pkg")"
    case "$name" in
        "$APP_NAME"-*-macos-arm64.pkg) fver="${name#"$APP_NAME"-}"; fver="${fver%-macos-arm64.pkg}" ;;
        *) echo "FAIL: unexpected package filename $name" >&2; return 1 ;;
    esac
    pkgtmp="$(mktemp -d "${TMPDIR:-/tmp}/ptcgo-verify-pkg.XXXXXX")"
    trap '[ -z "${pkgtmp:-}" ] || rm -rf "$pkgtmp"; [ -z "${tmp:-}" ] || rm -rf "$tmp"' EXIT
    pkgutil --expand-full "$pkg" "$pkgtmp/x" >/dev/null || { echo "FAIL: package does not expand" >&2; return 1; }
    grep -q 'hostArchitectures="arm64"' "$pkgtmp/x/Distribution" || { echo "FAIL: distribution does not require arm64" >&2; return 1; }
    grep -Eq 'os-version[^>]*min="14(\.0)?"' "$pkgtmp/x/Distribution" || { echo "FAIL: distribution does not require macOS 14" >&2; return 1; }
    [ -f "$pkgtmp/x/Resources/welcome.html" ] || { echo "FAIL: package has no Welcome screen" >&2; return 1; }
    [ "$(find "$pkgtmp/x" -maxdepth 1 -name '*.pkg' | wc -l | tr -d ' ')" = "1" ] \
        || { echo "FAIL: package must contain exactly one component" >&2; return 1; }
    comp="$(find "$pkgtmp/x" -maxdepth 1 -name '*.pkg')"
    [ ! -e "$comp/Scripts" ] || { echo "FAIL: unexpected scripts directory in package" >&2; return 1; }
    info="$comp/PackageInfo"
    [ "$(xmllint --xpath 'string(/pkg-info/@install-location)' "$info")" = "/Applications" ] \
        || { echo "FAIL: install location is not /Applications" >&2; return 1; }
    [ "$(xmllint --xpath 'string(/pkg-info/@relocatable)' "$info")" = "false" ] \
        && [ -z "$(xmllint --xpath '/pkg-info/relocate/*' "$info" 2>/dev/null)" ] \
        || { echo "FAIL: component is relocatable" >&2; return 1; }
    v="$(xmllint --xpath 'string(/pkg-info/@version)' "$info")"
    [ "$v" = "$fver" ] || { echo "FAIL: version mismatch (package version $v, filename $fver)" >&2; return 1; }
    # The BOM lists every payload entry (pkgbuild may leave ._* files out of the extracted payload but
    # still record them), so judge the payload by it: only the app. pkgbuild stores a file's extended
    # attributes (e.g. com.apple.provenance, which macOS adds and a process cannot always remove) as
    # a ._NAME entry; that is allowed only when NAME itself is in the payload. Any other ._ entry fails.
    bom="$(lsbom -s "$comp/Bom")" || { echo "FAIL: payload Bom unreadable" >&2; return 1; }
    [ -n "$bom" ] || { echo "FAIL: payload Bom empty" >&2; return 1; }
    if awk -v app="./$APP_NAME.app" '
        { path[NR] = $0; seen[$0] = 1 }
        END {
            for (i = 1; i <= NR; i++) {
                p = path[i]; n = split(p, parts, "/"); base = parts[n]
                dir = substr(p, 1, length(p) - length(base))
                if (base ~ /^\._/) { if (!((dir substr(base, 3)) in seen)) bad = 1; continue }
                if (p != "." && p != app && index(p, app "/") != 1) bad = 1
            }
            exit !bad
        }' <<<"$bom"; then
        echo "FAIL: unexpected payload entry (payload must be only $APP_NAME.app)" >&2; return 1
    fi
    if [ "$(find "$comp/Payload" -mindepth 1 -maxdepth 1 ! -name '._*' | wc -l | tr -d ' ')" != "1" ]; then
        echo "FAIL: unexpected payload entry (extracted payload must be only $APP_NAME.app)" >&2; return 1
    fi
    [ -d "$comp/Payload/$APP_NAME.app" ] || { echo "FAIL: payload has no $APP_NAME.app" >&2; return 1; }
    # Owner root (uid 0); group root or admin (80).
    bom="$(lsbom -p fug "$comp/Bom")" || { echo "FAIL: payload Bom unreadable" >&2; return 1; }
    if awk -F'\t' '($2 != 0) || ($3 != 0 && $3 != 80) {bad=1} END {exit !bad}' <<<"$bom"; then
        echo "FAIL: payload owner is not root" >&2; return 1
    fi
    app="$comp/Payload/$APP_NAME.app"
    codesign --verify --strict "$app" || { echo "FAIL: signature invalid in package payload" >&2; return 1; }
    archs="$(lipo -archs "$app/Contents/MacOS/$APP_NAME")"
    [ "$archs" = "arm64" ] || { echo "FAIL: expected arm64, got '$archs'" >&2; return 1; }
    VERIFIED_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
    [ "$VERIFIED_VERSION" = "$fver" ] || { echo "FAIL: version mismatch (app version $VERIFIED_VERSION, filename $fver)" >&2; return 1; }
}

# Build the installer package from $1 (an app bundle) at $2, in a staging dir.
build_pkg() {
    local app="$1" out="$2" id version stage
    id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist").pkg"
    version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
    case "$id$version" in *[!A-Za-z0-9.-]*) echo "FAIL: bundle id or version has unexpected characters" >&2; return 1 ;; esac
    stage="$(mktemp -d "${TMPDIR:-/tmp}/ptcgo-pkg.XXXXXX")"
    trap 'rm -rf "$stage"' RETURN
    mkdir "$stage/root" "$stage/pkgs"
    ditto --norsrc --noextattr --noqtn "$app" "$stage/root/$APP_NAME.app"
    pkgbuild --root "$stage/root" --component-plist tools/installer/component.plist \
        --identifier "$id" --version "$version" --install-location /Applications \
        --ownership recommended "$stage/pkgs/component.pkg" >/dev/null
    sed -e "s|@PKG_ID@|$id|g" -e "s|@VERSION@|$version|g" tools/installer/distribution.xml > "$stage/distribution.xml"
    rm -f "$out"
    productbuild --distribution "$stage/distribution.xml" --resources tools/installer/resources \
        --package-path "$stage/pkgs" "$out" >/dev/null
}

if [ "${1:-}" = "--verify-pkg" ]; then
    [ $# -eq 2 ] || { echo "usage: $0 --verify-pkg PKG" >&2; exit 2; }
    verify_pkg "$2"
    echo "OK: $2 (version $VERIFIED_VERSION, installs $APP_NAME.app to /Applications as root, signature valid, arm64, requires arm64 and macOS 14, no scripts)"
    exit 0
fi

if [ "${1:-}" = "--verify" ]; then
    [ $# -eq 2 ] || { echo "usage: $0 --verify ZIP" >&2; exit 2; }
    verify_zip "$2"
    echo "OK: $2 (version $VERIFIED_VERSION, signature valid via unzip and ditto, arm64, no ._ entries)"
    exit 0
fi

[ $# -le 1 ] || { echo "usage: $0 [--skip-build | --verify ZIP | --verify-pkg PKG]" >&2; exit 2; }
SKIP_BUILD=0
case "${1:-}" in
    "") ;;
    --skip-build) SKIP_BUILD=1 ;;
    *) echo "usage: $0 [--skip-build | --verify ZIP | --verify-pkg PKG]" >&2; exit 2 ;;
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

PKG="dist/release/$APP_NAME-$VERSION-macos-arm64.pkg"
rm -f "$PKG" "$PKG.sha256"
build_pkg "$APP" "$PKG"
verify_pkg "$PKG"
(cd dist/release && shasum -a 256 "$(basename "$PKG")" > "$(basename "$PKG").sha256")

echo "Packaged and verified: $ZIP"
cat "$ZIP.sha256"
echo "Packaged and verified: $PKG"
cat "$PKG.sha256"
echo "Publish by hand, e.g.: gh release create v$VERSION --prerelease --notes-file <notes.md> $ZIP $ZIP.sha256 $PKG $PKG.sha256"
