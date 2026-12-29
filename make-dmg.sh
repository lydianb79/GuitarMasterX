#!/bin/bash
# Packages the apps built by release.sh as signed, notarized and stapled disk images.
#
#   ./make-dmg.sh 1.0.1       → build/release-1.0.1/GuitarX-arm64.dmg and GuitarX-x86_64.dmg
#
# release.sh runs this automatically. SIGN_ID and NOTARY_PROFILE work as described there.
set -euo pipefail
cd "$(dirname "$0")"

VERSION="${1:-}"
OUT="build/release-$VERSION"
[ -n "$VERSION" ] && [ -d "$OUT" ] || { echo "usage: $0 <version built by release.sh>" >&2; exit 1; }
NOTARY_PROFILE="${NOTARY_PROFILE:-notary}"
SIGN_ID="${SIGN_ID:-$(security find-identity -v -p codesigning | awk '/Developer ID Application/ {print $2; exit}')}"
[ -n "$SIGN_ID" ] || { echo "error: no Developer ID Application certificate found" >&2; exit 1; }

notarize() {      # $1 = disk image
  local result id
  result="$(xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1)" || true
  if ! grep -q "status: Accepted" <<<"$result"; then
    echo "$result" >&2
    id="$(awk '/^ *id:/ {print $2; exit}' <<<"$result")"
    [ -n "$id" ] && xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" >&2 || true
    echo "error: notarization of $1 failed" >&2
    return 1
  fi
  echo "  $1: accepted"
}

for ARCH in arm64 x86_64; do
  echo "▸ Creating $ARCH disk image…"
  APP="$OUT/$ARCH/GuitarX.app"
  DMG="$OUT/GuitarX-$ARCH.dmg"
  STAGE="$OUT/dmg-$ARCH"
  xcrun stapler validate -q "$APP"
  rm -rf "$STAGE" "$DMG"
  mkdir "$STAGE"
  ditto "$APP" "$STAGE/GuitarX.app"
  ln -s /Applications "$STAGE/Applications"
  hdiutil create -quiet -volname GuitarX -srcfolder "$STAGE" -fs HFS+ -format UDZO "$DMG"
  rm -rf "$STAGE"
  codesign --force --timestamp --sign "$SIGN_ID" "$DMG"
done

echo "▸ Notarizing both disk images…"
notarize "$OUT/GuitarX-arm64.dmg" & ARM_PID=$!
notarize "$OUT/GuitarX-x86_64.dmg" & X86_PID=$!
FAILED=0
wait $ARM_PID || FAILED=1
wait $X86_PID || FAILED=1
[ $FAILED = 0 ] || exit 1

for ARCH in arm64 x86_64; do
  DMG="$OUT/GuitarX-$ARCH.dmg"
  xcrun stapler staple -q "$DMG"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
done
