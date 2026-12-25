#!/bin/sh
# update-mac.sh SRC OUT : the update path end to end, as a user's copy sees it. Builds an older Hushprint
# (1.0.0, build 2) from this source, signs it with the same Developer ID, and lets it check the live feed
# (SUFeedURL): Sparkle must find the newer release, download it, check its EdDSA signature and code
# signature, and install it over the old copy. Then the updated copy checks again and must find nothing.
# Run in a GUI session on a Mac.
set -u
SRC=${1:?src}; OUT=${2:?out}
# signing identity: SIGN_ID, or the first Developer ID Application identity in the keychain
ID=${SIGN_ID:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -n 1)}
die() { echo "FAIL: $*"; defaults delete tech.troid.hushprint SUAutomaticallyUpdate 2>/dev/null; exit 1; }
[ -n "$ID" ] || die "no Developer ID Application identity in the keychain (set SIGN_ID)"
mkdir -p "$OUT"; cd "$SRC" || die cd
make clean >/dev/null; make app VERSION=1.0.0 BUILD=2 2>&1 | grep -E 'error|FAILED'
sh scripts/sign-app.sh build/Hushprint.app "$ID" || die sign
T="$OUT/old"; rm -rf "$T"; mkdir -p "$T"; ditto build/Hushprint.app "$T/Hushprint.app"
v() { /usr/libexec/PlistBuddy -c "Print :$1" "$T/Hushprint.app/Contents/Info.plist"; }
echo "before: $(v CFBundleShortVersionString) build $(v CFBundleVersion)"
run() {   # run the copy's update check, at most 240 s
  "$T/Hushprint.app/Contents/MacOS/Hushprint" --hp-update-check --hp-quit > "$OUT/$1.log" 2>&1 &
  p=$!; n=0; while kill -0 $p 2>/dev/null; do sleep 1; n=$((n+1)); [ $n -gt 240 ] && { kill -9 $p; echo "TIMEOUT $1"; }; done
  grep 'hushprint:' "$OUT/$1.log" | grep -v 'step --hp'
}
run check1
# Sparkle's installer replaces the bundle after the app has quit
n=0; while [ "$(v CFBundleVersion)" = 2 ] && [ $n -lt 90 ]; do sleep 2; n=$((n+1)); done
echo "after: $(v CFBundleShortVersionString) build $(v CFBundleVersion)"
[ "$(v CFBundleVersion)" != 2 ] || die "not updated"
codesign --verify --deep --strict -vv "$T/Hushprint.app" 2>&1 | tail -2
spctl -a -vv "$T/Hushprint.app" 2>&1
xcrun stapler validate "$T/Hushprint.app" 2>&1 | tail -1
sleep 3; run check2
grep -q 'no update' "$OUT/check2.log" || die "updated copy still sees an update"
defaults delete tech.troid.hushprint SUAutomaticallyUpdate 2>/dev/null
echo "UPDATE OK"
