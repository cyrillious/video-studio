#!/bin/zsh
# Builds "Clip Lab.app" and installs it to ~/Applications.
set -e
cd "${0:A:h}"
APP="build/Clip Lab.app"
LUTS="../luts"

swift build -c release
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/LUTs"
cp .build/release/ClipLab "$APP/Contents/MacOS/ClipLab"
cp "$LUTS"/*.cube "$APP/Contents/Resources/LUTs/"

# icon
if [ ! -f build/AppIcon.icns ]; then
  swiftc -O tools/icon.swift -o build/icon-gen
  build/icon-gen build/icon_1024.png
  ICONSET=build/AppIcon.iconset; rm -rf $ICONSET; mkdir -p $ICONSET
  for s in 16 32 128 256 512; do
    sips -z $s $s build/icon_1024.png --out $ICONSET/icon_${s}x${s}.png >/dev/null
    sips -z $((s*2)) $((s*2)) build/icon_1024.png --out $ICONSET/icon_${s}x${s}@2x.png >/dev/null
  done
  iconutil -c icns $ICONSET -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Clip Lab</string>
  <key>CFBundleDisplayName</key><string>Clip Lab</string>
  <key>CFBundleIdentifier</key><string>local.cliplab.app</string>
  <key>CFBundleExecutable</key><string>ClipLab</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.video</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSRemovableVolumesUsageDescription</key><string>Clip Lab liest deine Clips von der SD-Karte.</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP"
mkdir -p ~/Applications
rm -rf ~/Applications/"Clip Lab.app"
cp -R "$APP" ~/Applications/
echo "Installed: ~/Applications/Clip Lab.app"
