#!/usr/bin/env bash
# Test helper (not shipped): checks the installer package against the real packaging output and
# against deliberately broken packages derived from it. Plan: docs/superpowers/plans/2026-12-20-mvp-0.9.0-installer.md
#   tools/check-installer.sh               package the existing dist/PTCGOLauncher.app, run all checks
# Needs dist/PTCGOLauncher.app (run ./build-app.sh first). Never uploads anything.
# Every negative check asserts the specific FAIL message, so a missing --verify-pkg mode cannot pass by failing.
set -uo pipefail
cd "$(dirname "$0")/.."

APP_NAME="PTCGOLauncher"
APP="dist/$APP_NAME.app"
[ -d "$APP" ] || { echo "missing $APP (run ./build-app.sh)" >&2; exit 2; }
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
PKG="dist/release/$APP_NAME-$VERSION-macos-arm64.pkg"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ptcgo-check-installer.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "PASS  $1"; }
bad() { fail=$((fail + 1)); echo "FAIL  $1${2:+ -- $2}"; }

# expect_verify_fails NAME PKG MARKER: --verify-pkg must exit nonzero and print MARKER.
expect_verify_fails() {
    local name="$1" pkg="$2" marker="$3" out rc
    out="$(./package-release.sh --verify-pkg "$pkg" 2>&1)"; rc=$?
    if [ "$rc" -ne 0 ] && grep -qF -- "$marker" <<<"$out"; then ok "$name"
    else bad "$name" "rc=$rc, wanted marker '$marker', got: $(tail -n 1 <<<"$out")"; fi
}

# --- 1. packaging produces the pkg and its sha256 ---------------------------------------------
out="$(./package-release.sh --skip-build 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && [ -f "$PKG" ] && [ -f "$PKG.sha256" ] \
   && (cd dist/release && shasum -a 256 -c "$(basename "$PKG").sha256" >/dev/null 2>&1); then
    ok "1  packaging produces $(basename "$PKG") and a matching .sha256"
else
    bad "1  packaging produces $(basename "$PKG") and a matching .sha256" "rc=$rc, pkg present: $([ -f "$PKG" ] && echo yes || echo no)"
fi

# --- 2. --verify-pkg passes on the real package -----------------------------------------------
out="$(./package-release.sh --verify-pkg "$PKG" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q '^OK:' <<<"$out"; then ok "2  --verify-pkg passes on the real package"
else bad "2  --verify-pkg passes on the real package" "rc=$rc, $(tail -n 1 <<<"$out")"; fi

# --- derive broken packages from the real one -------------------------------------------------
# rebuild NAME OUTPKG [options via env]: expand the real pkg, rebuild its component from a mutated
# staging root, flatten again. Distribution and resources are inherited from the real package.
#   M_APP_HOOK   function run with the staged app path (mutates the app)
#   M_ROOT_HOOK  function run with the staging root (adds files beside the app)
#   M_LOCATION   install location (default /Applications)
#   M_OWNERSHIP  recommended (default, root-owned) or preserve (current user)
#   M_PKG_VERSION  package version (default: the app version)
#   M_DUP_COMPONENT  set to add a second component package
#   M_SCRIPTS    directory passed to pkgbuild --scripts
rebuild() {
    local out="$2" dir="$WORK/rb-$1" root comp
    rm -rf "$dir"; mkdir -p "$dir/root"
    root="$dir/root"
    ditto --norsrc --noextattr --noqtn "$APP" "$root/$APP_NAME.app"
    [ -z "${M_APP_HOOK:-}" ] || "$M_APP_HOOK" "$root/$APP_NAME.app" || return 1
    [ -z "${M_ROOT_HOOK:-}" ] || "$M_ROOT_HOOK" "$root" || return 1
    pkgutil --expand "$PKG" "$dir/x" 2>/dev/null || return 1
    comp="$(find "$dir/x" -maxdepth 1 -name '*.pkg' | head -n 1)"
    [ -n "$comp" ] || return 1
    local id version args
    id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist").pkg"
    args=(--root "$root" --component-plist tools/installer/component.plist --identifier "$id" --version "${M_PKG_VERSION:-$VERSION}" --install-location "${M_LOCATION:-/Applications}" --ownership "${M_OWNERSHIP:-recommended}")
    [ -z "${M_SCRIPTS:-}" ] || args+=(--scripts "$M_SCRIPTS")
    pkgbuild "${args[@]}" "$dir/comp.pkg" >/dev/null 2>&1 || return 1
    rm -rf "$comp"
    pkgutil --expand "$dir/comp.pkg" "$comp" || return 1
    [ -z "${M_DUP_COMPONENT:-}" ] || cp -R "$comp" "$dir/x/second.pkg"
    pkgutil --flatten "$dir/x" "$out" >/dev/null 2>&1
}

make_intel() {
    printf 'int main(void){return 0;}\n' > "$WORK/stub.c"
    clang -arch x86_64 -o "$1/Contents/MacOS/$APP_NAME" "$WORK/stub.c" && codesign --force --sign - "$1"
}
break_signature() { printf 'tamper' >> "$1/Contents/Resources/AppIcon.icns"; }
add_appledouble() { : > "$1/._x"; }

case_pkg() { # name filename-version
    echo "$WORK/$APP_NAME-$2-macos-arm64.pkg"
}

# 3. version differs from filename (package version also differs)
p="$(case_pkg ver 9.9.9)"
if rebuild ver "$p"; then expect_verify_fails "3  fails when versions differ from filename" "$p" "FAIL: version mismatch"
else bad "3  fails when versions differ from filename" "could not derive broken package (real package missing?)"; fi

# 3a. package version equals filename but the app version differs: the app-version check alone must catch it
p="$(case_pkg appver 9.9.9)"
if M_PKG_VERSION=9.9.9 rebuild appver "$p"; then expect_verify_fails "3a fails when only the app version differs" "$p" "FAIL: version mismatch (app version"
else bad "3a fails when only the app version differs" "could not derive broken package (real package missing?)"; fi

# 3b. second component package
p="$(case_pkg dup "$VERSION")"
if M_DUP_COMPONENT=1 rebuild dup "$p"; then expect_verify_fails "3b fails on a second component package" "$p" "FAIL: package must contain exactly one component"
else bad "3b fails on a second component package" "could not derive broken package (real package missing?)"; fi

# 4. Intel-only app
p="$(case_pkg intel "$VERSION")"
if M_APP_HOOK=make_intel rebuild intel "$p"; then expect_verify_fails "4  fails on an Intel-only app" "$p" "FAIL: expected arm64"
else bad "4  fails on an Intel-only app" "could not derive broken package (real package missing?)"; fi

# 5. broken signature
p="$(case_pkg sig "$VERSION")"
if M_APP_HOOK=break_signature rebuild sig "$p"; then expect_verify_fails "5  fails on a broken app signature" "$p" "FAIL: signature invalid"
else bad "5  fails on a broken app signature" "could not derive broken package (real package missing?)"; fi

# 6. wrong install location
p="$(case_pkg path "$VERSION")"
if M_LOCATION=/Users/Shared rebuild path "$p"; then expect_verify_fails "6  fails when installing outside /Applications" "$p" "FAIL: install location"
else bad "6  fails when installing outside /Applications" "could not derive broken package (real package missing?)"; fi

# 7. extra payload file
p="$(case_pkg extra "$VERSION")"
if M_ROOT_HOOK=add_appledouble rebuild extra "$p"; then expect_verify_fails "7  fails on an extra payload file" "$p" "FAIL: unexpected payload entry (payload must be only"
else bad "7  fails on an extra payload file" "could not derive broken package (real package missing?)"; fi

# 7b. allowed: a ._NAME entry whose NAME is in the payload (xattr carrier, e.g. com.apple.provenance)
add_paired_appledouble() { : > "$1/keep"; : > "$1/._keep"; }
p="$(case_pkg paired "$VERSION")"
if M_ROOT_HOOK=add_paired_appledouble rebuild paired "$p"; then
    out="$(./package-release.sh --verify-pkg "$p" 2>&1)"; rc=$?
    # keep/._keep sit beside the app, so the payload check must still reject the stray "keep" file itself
    if [ "$rc" -ne 0 ] && grep -qF "FAIL: unexpected payload entry (payload must be only" <<<"$out"; then ok "7b stray file beside the app still fails even with a paired ._ entry"
    else bad "7b stray file beside the app still fails even with a paired ._ entry" "rc=$rc, $(tail -n 1 <<<"$out")"; fi
else bad "7b stray file beside the app still fails even with a paired ._ entry" "could not derive broken package"; fi
# 7c. allowed: paired ._NAME inside the app is accepted
add_inner_pair() { xattr -w com.example.check 1 "$1/Contents/Resources/AppIcon.icns" && codesign --force --sign - "$1"; } # pkgbuild stores the xattr as a paired ._AppIcon.icns
p="$(case_pkg inner "$VERSION")"
if M_APP_HOOK=add_inner_pair rebuild inner "$p"; then
    out="$(./package-release.sh --verify-pkg "$p" 2>&1)"; rc=$?
    if [ "$rc" -eq 0 ]; then ok "7c a ._NAME entry (xattr carrier) paired with NAME inside the app is accepted"
    else bad "7c a ._NAME entry (xattr carrier) paired with NAME inside the app is accepted" "rc=$rc, $(tail -n 1 <<<"$out")"; fi
else bad "7c a ._NAME entry (xattr carrier) paired with NAME inside the app is accepted" "could not derive broken package"; fi

# 8. payload owner not root
p="$(case_pkg owner "$VERSION")"
if M_OWNERSHIP=preserve rebuild owner "$p"; then expect_verify_fails "8  fails when payload owner is not root" "$p" "FAIL: payload owner"
else bad "8  fails when payload owner is not root" "could not derive broken package (real package missing?)"; fi

# 8b. unexpected scripts directory (item 3b not shipped)
mkdir -p "$WORK/scripts"; printf '#!/bin/sh\nexit 0\n' > "$WORK/scripts/postinstall"; chmod +x "$WORK/scripts/postinstall"
p="$(case_pkg scripts "$VERSION")"
if M_SCRIPTS="$WORK/scripts" rebuild scripts "$p"; then expect_verify_fails "8b fails on an unexpected scripts directory" "$p" "FAIL: unexpected scripts"
else bad "8b fails on an unexpected scripts directory" "could not derive broken package (real package missing?)"; fi

# --- 9. distribution requirements read back from the built package ----------------------------
if pkgutil --expand "$PKG" "$WORK/real" 2>/dev/null; then
    dist="$WORK/real/Distribution"
    if grep -q 'hostArchitectures="arm64"' "$dist" && grep -Eq 'os-version[^>]*min="14(\.0)?"' "$dist"; then
        ok "9  package requires arm64 and macOS 14"
    else bad "9  package requires arm64 and macOS 14" "Distribution lacks hostArchitectures=\"arm64\" or os-version min=\"14.0\""; fi
    # --- 9a. Welcome screen carries the unsigned and pre-release wording ---------------------
    welcome="$(find "$WORK/real/Resources" -iname 'welcome.html' 2>/dev/null | head -n 1)"
    if [ -n "$welcome" ] && grep -qi 'unsigned' "$welcome" && grep -qi 'pre-release' "$welcome"; then
        ok "9a package has a Welcome screen mentioning unsigned and pre-release"
    else bad "9a package has a Welcome screen mentioning unsigned and pre-release" "welcome.html: ${welcome:-missing}"; fi
else
    bad "9  package requires arm64 and macOS 14" "real package missing or unreadable"
    bad "9a package has a Welcome screen mentioning unsigned and pre-release" "real package missing or unreadable"
fi

echo "---- $pass passed, $fail failed"
[ "$fail" -eq 0 ]
