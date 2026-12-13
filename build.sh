#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

# Stage bundle contents without an .app suffix so app search cannot offer a duplicate.
app=work/bundle
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" work/swift-module-cache work/DockStay.iconset
cache=work/swift-module-cache
marker=work/.module-cache-marker
touch "$marker"
sleep 1  # access times have one-second resolution
# Keep the bundled --self-test assertions active in the optimised binary.
xcrun swiftc -O -assert-config Debug -module-cache-path "$cache" DockStay.swift -o "$app/Contents/MacOS/DockStay"

# Keep only the cache entries this build read; older compiler or SDK contexts are dropped.
used=()
unused=()
for entry in "$cache"/*; do
    [ "$(basename "$entry")" = modules.timestamp ] && continue
    if [ -n "$(find "$entry" -anewer "$marker" -print -quit)" ]; then
        used+=("$entry")
    else
        unused+=("$entry")
    fi
done
# If nothing registers as read (e.g. a volume without access times), prune nothing.
if [ "${#used[@]}" -gt 0 ] && [ "${#unused[@]}" -gt 0 ]; then
    rm -rf "${unused[@]}"
fi
rm -f "$marker"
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
