#!/bin/bash
# Compile Plumeau et assemble dist/Plumeau.app (universel : Apple Silicon et Intel).
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="$(cat VERSION)"
APP=dist/Plumeau.app
folders=()
for arch in arm64 x86_64; do
  options=(-c release --triple "$arch-apple-macosx14.0" --scratch-path ".build/$arch")
  swift build "${options[@]}" --product Plumeau
  swift build "${options[@]}" --product PlumeauCLI
  folders+=("$(swift build "${options[@]}" --show-bin-path)")
done
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers"
lipo -create "${folders[@]/%//Plumeau}" -output "$APP/Contents/MacOS/Plumeau"
lipo -create "${folders[@]/%//PlumeauCLI}" -output "$APP/Contents/Helpers/plumeau"
ICONS=.build/Plumeau.iconset
rm -rf "$ICONS"
mkdir -p "$ICONS"
for size in 16 32 128 256 512; do
  sips -z $size $size Resources/icone.png --out "$ICONS/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) Resources/icone.png --out "$ICONS/icon_${size}x${size}@2x.png" >/dev/null
done
# Avec ces deux tailles, macOS 27 pose l'icône sur une plaque grise quand l'écran n'est pas Retina.
rm "$ICONS/icon_16x16.png" "$ICONS/icon_32x32.png"
iconutil -c icns "$ICONS" -o "$APP/Contents/Resources/Plumeau.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>digital.melior.plumeau</string>
  <key>CFBundleName</key><string>Plumeau</string>
  <key>CFBundleExecutable</key><string>Plumeau</string>
  <key>CFBundleIconFile</key><string>Plumeau</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>CFBundleDevelopmentRegion</key><string>fr</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSDesktopFolderUsageDescription</key><string>Pour chercher les gros fichiers et mesurer la place occupée.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>Pour chercher les gros fichiers et mesurer la place occupée.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>Pour chercher les gros fichiers et mesurer la place occupée.</string>
  <key>NSLocalNetworkUsageDescription</key><string>Plumeau mesure le temps de réponse de votre routeur. Il ne contacte aucun autre appareil de votre réseau.</string>
  <key>NSLocationUsageDescription</key><string>macOS l'exige pour afficher le nom de votre Wi-Fi. Plumeau ne lit pas votre position.</string>
  <key>NSLocationWhenInUseUsageDescription</key><string>macOS l'exige pour afficher le nom de votre Wi-Fi. Plumeau ne lit pas votre position.</string>
</dict></plist>
PLIST
plutil -lint "$APP/Contents/Info.plist"
codesign --force --sign - "$APP/Contents/Helpers/plumeau"
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
ditto -c -k --keepParent "$APP" "dist/Plumeau-$VERSION.zip"
echo "dist/Plumeau-$VERSION.zip"
