#!/bin/bash
# Builds "Kid Mode.app" from main.swift.
set -euo pipefail
cd "$(dirname "$0")"

app="Kid Mode.app"
mkdir -p "$app/Contents/MacOS"
swiftc -O main.swift -o "$app/Contents/MacOS/KidMode"

# Icon: scale icon.png to the sizes macOS expects
set_dir="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$set_dir" "$app/Contents/Resources"
for size in 16 32 128 256 512; do
  sips -z $size $size icon.png --out "$set_dir/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) icon.png --out "$set_dir/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$set_dir" -o "$app/Contents/Resources/AppIcon.icns"

cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>KidMode</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIdentifier</key><string>local.kidmode</string>
  <key>CFBundleName</key><string>Kid Mode</string>
  <key>CFBundlePackageType</key><string>APPL</string>
</dict>
</plist>
PLIST

# A fixed certificate keeps the Accessibility permission across rebuilds.
if security find-certificate -c "Kid Mode Signing" >/dev/null 2>&1; then
  codesign --force --sign "Kid Mode Signing" "$app"
else
  echo "No 'Kid Mode Signing' certificate: permission must be re-granted after this build."
  codesign --force --sign - "$app"
fi
echo "Built $app"
