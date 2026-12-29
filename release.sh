#!/bin/bash
# Builds GuitarX for Apple Silicon and Intel, signs both with a Developer ID, notarizes and staples them.
#
#   ./release.sh 1.0.1        → build/release-1.0.1/GuitarX-{arm64,x86_64}.{zip,dmg}
#
# Needs a "Developer ID Application" certificate (override with SIGN_ID=...) and a notarytool
# keychain profile (default "notary", override with NOTARY_PROFILE=...), created once with:
#   xcrun notarytool store-credentials notary --apple-id <apple id> --team-id <team id>
set -euo pipefail
cd "$(dirname "$0")"

VERSION="${1:-}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "usage: $0 <version, e.g. 1.0.1>" >&2; exit 1; }
BUILD_NUMBER="$(git rev-list --count HEAD)"
NOTARY_PROFILE="${NOTARY_PROFILE:-notary}"
SIGN_ID="${SIGN_ID:-$(security find-identity -v -p codesigning | awk '/Developer ID Application/ {print $2; exit}')}"
[ -n "$SIGN_ID" ] || { echo "error: no Developer ID Application certificate found" >&2; exit 1; }

OUT="build/release-$VERSION"
rm -rf "$OUT"
mkdir -p "$OUT"

echo "▸ Generating icon…"
ICONSET="$OUT/AppIcon.iconset"
mkdir -p "$ICONSET"
swift Scripts/make-icon.swift "$OUT/icon_1024.png"
for s in 16 32 128 256 512; do
  d=$((s * 2))
  sips -z $s $s "$OUT/icon_1024.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $d $d "$OUT/icon_1024.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$OUT/AppIcon.icns"

for ARCH in arm64 x86_64; do
  case $ARCH in
    arm64)  LABEL="Apple Silicon" ;;
    x86_64) LABEL="Intel" ;;
  esac

  echo "▸ Compiling $ARCH ($LABEL)…"
  SCRATCH=".build/release-$ARCH"
  swift build -c release --arch "$ARCH" --scratch-path "$SCRATCH"
  BIN="$(swift build -c release --arch "$ARCH" --scratch-path "$SCRATCH" --show-bin-path)/GuitarX"
  [ "$(lipo -archs "$BIN")" = "$ARCH" ] || { echo "error: $BIN is not $ARCH" >&2; exit 1; }

  APP="$OUT/$ARCH/GuitarX.app"
  mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
  cp "$BIN" "$APP/Contents/MacOS/GuitarX"
  cp "$OUT/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
  cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>               <string>GuitarX</string>
  <key>CFBundleDisplayName</key>        <string>GuitarX</string>
  <key>CFBundleIdentifier</key>         <string>com.guitarx.fretboard</string>
  <key>CFBundleExecutable</key>         <string>GuitarX</string>
  <key>CFBundleIconFile</key>           <string>AppIcon</string>
  <key>CFBundlePackageType</key>        <string>APPL</string>
  <key>CFBundleShortVersionString</key> <string>$VERSION</string>
  <key>CFBundleVersion</key>            <string>$BUILD_NUMBER</string>
  <key>LSMinimumSystemVersion</key>     <string>14.0</string>
  <key>LSArchitecturePriority</key>     <array><string>$ARCH</string></array>
  <key>LSApplicationCategoryType</key>  <string>public.app-category.music</string>
  <key>NSHighResolutionCapable</key>    <true/>
  <key>NSPrincipalClass</key>           <string>NSApplication</string>
</dict>
</plist>
PLIST

  echo "▸ Signing $ARCH…"
  xattr -cr "$APP"
  codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$APP"
  codesign --verify --strict "$APP"

  echo "▸ Notarizing $ARCH…"
  ZIP="$OUT/GuitarX-$ARCH.zip"
  ditto -c -k --keepParent "$APP" "$ZIP"
  RESULT="$(xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1)" || true
  echo "$RESULT"
  if ! grep -q "status: Accepted" <<<"$RESULT"; then
    ID="$(awk '/^ *id:/ {print $2; exit}' <<<"$RESULT")"
    [ -n "$ID" ] && xcrun notarytool log "$ID" --keychain-profile "$NOTARY_PROFILE" >&2 || true
    echo "error: notarization of $ARCH failed" >&2
    exit 1
  fi

  # The ticket is attached to the app, so zip it again after stapling.
  xcrun stapler staple "$APP"
  spctl --assess --type execute --verbose=2 "$APP"
  rm "$ZIP"
  ditto -c -k --keepParent "$APP" "$ZIP"
done

rm -rf "$ICONSET" "$OUT/icon_1024.png" "$OUT/AppIcon.icns"

SIGN_ID="$SIGN_ID" NOTARY_PROFILE="$NOTARY_PROFILE" ./make-dmg.sh "$VERSION"

echo "✓ Notarized apps for GuitarX $VERSION (build $BUILD_NUMBER):"
shasum -a 256 "$OUT"/*.zip "$OUT"/*.dmg
