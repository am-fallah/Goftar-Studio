#!/bin/bash
# Assembles the arm64 macOS application bundle for Goftar Studio from the SwiftPM build.
# Uses Apple Command Line Tools and the pinned media sources in ThirdParty.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
NATIVE="$ROOT/native"
RES="$NATIVE/Resources"
SRC_RES="$NATIVE/Sources/GoftarKit/Resources"
APP="$ROOT/build/phase4.1/Goftar Studio.app"
CONFIG="${GOFTAR_BUILD_CONFIG:-release}"
REVIEW="${GOFTAR_REVIEW:-1}"
if [ "$REVIEW" = 0 ]; then
  # Keep a check of the normal target separate from the owner's development app.
  APP="$ROOT/build/phase4.1/standard/Goftar Studio.app"
fi

LIB="$NATIVE/vendor/libtinyasr.a"
PATCH_HASH="$(shasum -a 256 < "$NATIVE/Patches/tinyasr-session.patch")"
if [ ! -s "$LIB" ] || [ ! -f "$LIB.patch-sha256" ] || [ "$(cat "$LIB.patch-sha256")" != "$PATCH_HASH" ]; then
  "$ROOT/scripts/phase2/build-tinyasr.sh"
fi

echo "==> Preparing the local media reader"
MEDIA="$ROOT/build/media-libraries"
RECIPE="$(shasum -a 256 < "$ROOT/scripts/phase4/build-media.sh")"
if [ ! -x "$MEDIA/GoftarMedia" ] || [ ! -f "$MEDIA/.goftar-build" ] || [ "$(cat "$MEDIA/.goftar-build")" != "$RECIPE" ]; then
  "$ROOT/scripts/phase4/build-media.sh"
else
  "$ROOT/scripts/phase4/link-media.sh"
fi

echo "==> Building GoftarStudio ($CONFIG)"
cd "$NATIVE"
if [ "$REVIEW" = 1 ]; then
  swift build -c "$CONFIG" --product GoftarStudio -Xswiftc -DGOFTAR_REVIEW
else
  swift build -c "$CONFIG" --product GoftarStudio
fi
BIN="$NATIVE/.build/$CONFIG/GoftarStudio"
[ -x "$BIN" ] || { echo "missing binary: $BIN" >&2; exit 1; }

echo "==> Assembling bundle"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Fonts" "$APP/Contents/Resources/legal" "$APP/Contents/Resources/Models"
EXECUTABLE="$APP/Contents/MacOS/GoftarStudio"
cp "$BIN" "$EXECUTABLE"

# SwiftPM can add its toolchain's runpath even when all load commands name
# system libraries. Remove it from the assembled copy. Leave SwiftPM's original
# binary and symbols in place for development and crash symbolication.
codesign --remove-signature "$EXECUTABLE"
otool -l "$EXECUTABLE" | awk '/cmd LC_RPATH/ {
  getline; getline; sub(/^[[:space:]]*path /, ""); sub(/ \(offset [0-9]+\)$/, ""); print
}' | while IFS= read -r runpath; do
  case "$runpath" in
    /usr/lib/swift|@loader_path) ;;
    /*/Developer/*|/Library/Developer/*|*.xctoolchain/*)
      install_name_tool -delete_rpath "$runpath" "$EXECUTABLE" ;;
    *) echo "Unexpected runtime search path: $runpath" >&2; exit 1 ;;
  esac
done
if [ "$CONFIG" = release ]; then strip -S -x "$EXECUTABLE"; fi

# Sign nested code before the outer bundle. No CLI, library directory or PATH lookup.
mkdir -p "$APP/Contents/Helpers"
cp "$MEDIA/GoftarMedia" "$APP/Contents/Helpers/"
codesign --verify --strict "$APP/Contents/Helpers/GoftarMedia"

# The assembled app reads only its main bundle. SwiftPM resources remain for the CLI.
cp "$SRC_RES/Localizable.json" "$APP/Contents/Resources/Localizable.json"
cp "$SRC_RES/catalog.json" "$APP/Contents/Resources/catalog.json"

# Only the approved bitmaps ship. Masters, preview, manifests and catalogues
# are design inputs and stay outside the bundle.
ART="$APP/Contents/Resources/GoftarArt"
mkdir -p "$ART"
cp "$RES/GoftarArt/"Goftar*.png "$ART/"
(cd "$ART" && test "$(ls -1 | wc -l | tr -d ' ')" = 32 && shasum -a 256 -c "$RES/GoftarArt.sha256" >/dev/null)

# Bundled fonts (Vazirmatn, SIL OFL 1.1)
cp "$RES/Fonts/"*.ttf "$APP/Contents/Resources/Fonts/"
cp "$RES/Fonts/Vazirmatn-OFL.txt" "$APP/Contents/Resources/Fonts/Vazirmatn-OFL.txt"

# Licence and attribution texts
cp "$RES/legal/"*.txt "$APP/Contents/Resources/legal/"

# Branding (approved Web 2.0 Graphite icon; symbol and colours unchanged)
cp "$RES/AppIcon.png" "$APP/Contents/Resources/AppIcon.png"
ICONSET="$ROOT/build/AppIcon.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  sips -z $size $size "$RES/AppIcon.png" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -z $double $double "$RES/AppIcon.png" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

# Engine assets shipped compressed: Persian v2 and English/Russian/Ukrainian packs plus helpers
MODELS="$ROOT/vendor/tinyasr-src/models"
for f in fa.tzf.gz en-ru-uk.tzf.gz silero_vad.onnx.gz tinylid.bin.gz tinypar.tpar.gz; do
  cp "$MODELS/$f" "$APP/Contents/Resources/Models/$f"
done

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>GoftarStudio</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>com.goftarstudio.mac</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Goftar Studio</string>
  <key>CFBundleDisplayName</key>
  <string>Goftar Studio</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSApplicationCategoryType</key>
  <string>public.app-category.productivity</string>
  <key>LSArchitecturePriority</key>
  <array>
    <string>arm64</string>
  </array>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
  <key>NSMicrophoneUsageDescription</key>
  <string>Goftar Studio uses the microphone to transcribe speech live on this Mac. Audio is processed locally and never leaves your Mac.</string>
  <key>NSHumanReadableCopyright</key>
  <string>Copyright © 2026 AmirMohammad Fallah. GPL-3.0-or-later.</string>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key>
      <string>Audio or Video</string>
      <key>CFBundleTypeRole</key>
      <string>Viewer</string>
      <key>LSHandlerRank</key>
      <string>Alternate</string>
      <key>LSItemContentTypes</key>
      <array>
        <string>public.audio</string>
        <string>public.movie</string>
      </array>
    </dict>
  </array>
</dict>
</plist>
PLIST

# SwiftUI can save scene geometry through cfprefsd independently of HOME,
# NSWindow frame autosaving and the app support folder. Give review windows
# their own defaults domain while keeping the ordinary product identity intact.
if [ "$REVIEW" = 1 ]; then
  plutil -replace CFBundleIdentifier -string com.goftarstudio.mac.review41 "$APP/Contents/Info.plist"
fi
plutil -lint "$APP/Contents/Info.plist" >/dev/null

echo "==> Signing (ad hoc, local distribution)"
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --deep --strict --verbose=2 "$APP" 2>&1 | tail -2

echo "==> Bundle ready: $APP"
du -sh "$APP"
du -sh "$APP/Contents/MacOS/GoftarStudio" "$APP/Contents/Resources/Models" "$APP/Contents/Resources/Fonts"
shasum -a 256 "$APP/Contents/MacOS/GoftarStudio"
