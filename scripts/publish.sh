#!/bin/sh
# publish.sh VERSION OUT : publish a release made by tests/release-mac.sh, as Neutron's release.sh does:
# the update archive, new deltas and appcast.xml to the rolling "updates" release of the feed repo
# (what the app's SUFeedURL points at), and the dmg to release vVERSION. Needs gh with access to FEED_REPO.
#   publish.sh fetch DIR   download the newest archives and appcast.xml of the feed into DIR (for deltas)
set -eu
FEED_REPO=${FEED_REPO:-yuki-yamonoka/hushprint}
if [ "$1" = fetch ]; then
  D=${2:?dir}; mkdir -p "$D"
  gh release view updates --repo "$FEED_REPO" >/dev/null 2>&1 || { echo "no feed yet"; exit 0; }
  for a in $(gh release view updates --repo "$FEED_REPO" --json assets --jq '.assets[].name' | grep '^Hushprint-.*\.zip$' | sort -t- -k3 -n | tail -3) appcast.xml; do
    gh release download updates --repo "$FEED_REPO" --dir "$D" --pattern "$a" --clobber
  done
  exit 0
fi
VER=${1:?version}; OUT=${2:?out}; U="$OUT/updates"
Z=$(ls "$U"/Hushprint-"$VER"-*.zip); D="$OUT/Hushprint-$VER.dmg"
[ -f "$Z" ] && [ -f "$D" ] && [ -f "$U/appcast.xml" ] || { echo "missing release files in $OUT" >&2; exit 1; }
gh release view updates --repo "$FEED_REPO" >/dev/null 2>&1 || \
  gh release create updates --repo "$FEED_REPO" --prerelease --title "Update feed" \
    --notes "Sparkle update feed for Hushprint.app. Download the app from the versioned releases."
NEW_DELTAS=$(find "$U" -name '*.delta' -newer "$D")
# shellcheck disable=SC2086
gh release upload updates --repo "$FEED_REPO" --clobber "$Z" $NEW_DELTAS "$U/appcast.xml"
gh release create "v$VER" --repo "$FEED_REPO" --title "Hushprint $VER" --notes "Hushprint $VER for macOS 12 or later (Apple silicon and Intel)." "$D"
echo "published Hushprint $VER"
