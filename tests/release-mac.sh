#!/bin/sh
# release-mac.sh SRC OUT VERSION BUILD KEYFILE [PREVIOUS_UPDATES_DIR]
# Build Hushprint.app (universal2), sign with Developer ID (hardened runtime), notarize + staple the app,
# build an APFS dmg with an Applications link, sign, notarize + staple it, check a Finder-style copy out
# of the mounted dmg, then make the Sparkle update archive and appcast (as Neutron's release.sh does):
# OUT/updates holds Hushprint-VERSION-BUILD.zip, any deltas and appcast.xml, signed with the EdDSA key
# in KEYFILE. PREVIOUS_UPDATES_DIR: the newest archives and appcast.xml from the feed, for deltas and history.
# Run in a GUI session (keychain access). scripts/publish.sh uploads the result.
set -u
SRC=${1:?src}; OUT=${2:?out}; VER=${3:?version}; BUILD=${4:?build}; KEY=${5:?keyfile}; PREV=${6:-}
# signing identity: SIGN_ID, or the first Developer ID Application identity in the keychain
ID=${SIGN_ID:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -n 1)}
FEED_PREFIX="https://github.com/yuki-yamonoka/hushprint/releases/download/updates/"
die() { echo "FAIL: $*"; exit 1; }
[ -n "$ID" ] || die "no Developer ID Application identity in the keychain (set SIGN_ID)"
mkdir -p "$OUT"; cd "$SRC" || die cd
make clean >/dev/null; make app VERSION="$VER" BUILD="$BUILD" 2>&1 | grep -E 'error|warning:|Architectures|FAILED' ; [ -x build/Hushprint.app/Contents/MacOS/Hushprint ] || die build
make universal >/dev/null 2>&1 || die cli
A=build/Hushprint.app
[ -z "$(find $A | LC_ALL=C grep '[^ -~]')" ] || die "non-ASCII file names in the bundle"
sh scripts/sign-app.sh $A "$ID" || die sign
codesign --verify --deep --strict -vv $A || die verify
ditto -c -k --keepParent $A "$OUT/Hushprint-app.zip"
xcrun notarytool submit "$OUT/Hushprint-app.zip" --keychain-profile yuki-notary --wait --timeout 1h > "$OUT/notary-app.txt" 2>&1
grep -E '^\s*(id|status):' "$OUT/notary-app.txt" | head -2
grep -q 'status: Accepted' "$OUT/notary-app.txt" || { xcrun notarytool log "$(grep -m1 ' id:' "$OUT/notary-app.txt" | awk '{print $2}')" --keychain-profile yuki-notary; die "app notarization"; }
xcrun stapler staple $A || die "staple app"
rm -rf build/dmg && mkdir -p build/dmg && ditto $A build/dmg/Hushprint.app && ln -s /Applications build/dmg/Applications
D="$OUT/Hushprint-$VER.dmg"; rm -f "$D"
hdiutil create -fs APFS -volname Hushprint -srcfolder build/dmg -ov -format UDZO "$D" >/dev/null || die dmg
codesign --force --timestamp -s "$ID" "$D" || die "sign dmg"
xcrun notarytool submit "$D" --keychain-profile yuki-notary --wait --timeout 1h > "$OUT/notary-dmg.txt" 2>&1
grep -E '^\s*(id|status):' "$OUT/notary-dmg.txt" | head -2
grep -q 'status: Accepted' "$OUT/notary-dmg.txt" || die "dmg notarization"
xcrun stapler staple "$D" || die "staple dmg"
spctl -a -vv -t open --context context:primary-signature "$D" 2>&1
# quarantined download, mounted, Finder copy to a scratch "Applications" folder
Q="$OUT/q"; rm -rf "$Q"; mkdir -p "$Q/Apps"; cp "$D" "$Q/"
xattr -w com.apple.quarantine "0081;$(printf %x "$(date +%s)");Safari;" "$Q/Hushprint-$VER.dmg"
MP=$(hdiutil attach -nobrowse -readonly "$Q/Hushprint-$VER.dmg" | awk -F'\t' '/\/Volumes\//{print $NF}' | tail -1)
[ -d "$MP/Hushprint.app" ] || die "mount"
codesign --verify --deep --strict -vv "$MP/Hushprint.app" 2>&1 | tail -2
osascript -e "tell application \"Finder\" to duplicate (POSIX file \"$MP/Hushprint.app\" as alias) to (POSIX file \"$Q/Apps\" as alias)" >/dev/null || die "Finder copy"
hdiutil detach "$MP" >/dev/null
C="$Q/Apps/Hushprint.app"
codesign --verify --deep --strict -vv "$C" 2>&1 | tail -2 || die "copy signature"
spctl -a -vv "$C" 2>&1
syspolicy_check distribution "$C" 2>&1 | tail -3
xcrun stapler validate "$C" 2>&1 | tail -1
xattr -p com.apple.quarantine "$C" 2>/dev/null && echo "(copy is quarantined, as after a download)"
lipo -archs "$C/Contents/MacOS/Hushprint"
shasum -a 256 "$D"
# Sparkle update archive + appcast, from the stapled app
U="$OUT/updates"; rm -rf "$U"; mkdir -p "$U"
[ -n "$PREV" ] && [ -d "$PREV" ] && cp "$PREV"/* "$U/" 2>/dev/null
Z="$U/Hushprint-$VER-$BUILD.zip"
ditto -c -k --sequesterRsrc --keepParent $A "$Z" || die "update archive"
"$(make -s -f Makefile print-sparkle)/bin/generate_appcast" --ed-key-file "$KEY" --maximum-deltas 3 --download-url-prefix "$FEED_PREFIX" "$U" || die appcast
grep -q "sparkle:edSignature" "$U/appcast.xml" || die "appcast not signed"
grep -c '<item>' "$U/appcast.xml"
ls -l "$U"
echo "RELEASE OK $D"
