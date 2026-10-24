#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

# Stage bundle contents without an .app suffix so app search cannot offer a duplicate.
app=work/bundle
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" work/swift-module-cache work/DockStay.iconset
xcrun swiftc -module-cache-path work/swift-module-cache DockStay.swift -o "$app/Contents/MacOS/DockStay"
"$app/Contents/MacOS/DockStay" --self-test
cp Info.plist "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" Assets/DockStay.png --out "work/DockStay.iconset/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" Assets/DockStay.png --out "work/DockStay.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns work/DockStay.iconset -o "$app/Contents/Resources/DockStay.icns"
codesign --force --sign "DockStay Local Signing" --identifier local.richard.DockStay "$app"
codesign --verify --deep --strict "$app"
echo "Built and verified $app"
