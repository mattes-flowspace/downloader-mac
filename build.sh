#!/bin/zsh
# Builds Downloader.app (universal: Apple Silicon + Intel).
#
#   zsh build.sh            → installs to ~/Applications/Downloader.app
#   zsh build.sh <dir>      → builds into <dir>/Downloader.app instead
#
# Note: if the project sits in a synced folder that drops the executable bit
# (e.g. pCloud Drive), keep the default output location.
set -e
cd "$(dirname "$0")"

VERSION=$(tr -d '[:space:]' < VERSION)
REPO=$(tr -d '[:space:]' < REPOSITORY)
OUT_DIR=${1:-"$HOME/Applications"}
APP="$OUT_DIR/Downloader.app"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$OUT_DIR"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# Compile for both architectures and merge
for arch in arm64 x86_64; do
  swiftc -O -parse-as-library -swift-version 5 -target "$arch-apple-macos14.0" \
    Sources/main.swift Sources/Updater.swift -o "$TMP/Downloader-$arch"
done
lipo -create "$TMP/Downloader-arm64" "$TMP/Downloader-x86_64" -output "$APP/Contents/MacOS/Downloader"

# App icon: render with Core Graphics, then pack into .icns
swift Sources/icon.swift "$TMP/icon.png" >/dev/null
mkdir "$TMP/AppIcon.iconset"
for sz in 16 32 128 256 512; do
  sips -z $sz $sz "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${sz}x${sz}.png" >/dev/null
  sips -z $((sz*2)) $((sz*2)) "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${sz}x${sz}@2x.png" >/dev/null
done
iconutil -c icns "$TMP/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Downloader</string>
  <key>CFBundleDisplayName</key><string>Downloader</string>
  <key>CFBundleIdentifier</key><string>io.github.${REPO%%/*}.downloader</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleExecutable</key><string>Downloader</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>DownloaderRepository</key><string>$REPO</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
EOF

codesign --force --sign - "$APP"
touch "$APP"  # refresh Finder/Dock icon cache
echo "Built $APP ($VERSION, universal)"
