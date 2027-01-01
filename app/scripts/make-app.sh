#!/bin/bash
# Builds SuperGrid with xcodebuild and wraps it in a double-clickable SuperGrid.app.
#
#   ./scripts/make-app.sh            # Debug build (dev) -> build/SuperGrid.app
#   ./scripts/make-app.sh Release    # for distribution: token goes in the Keychain
#
# Needs Xcode's Metal Toolchain (once): xcodebuild -downloadComponent MetalToolchain
# Extra xcodebuild settings can be passed via XCODEBUILD_EXTRA, e.g.
#   XCODEBUILD_EXTRA='EXCLUDED_SOURCE_FILE_NAMES=*.metal'  (UI-only build: compiles without
#   the Metal Toolchain, network chat works, local inference will not)
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-Debug}"
DERIVED=".build/xcode"
OUT="build/SuperGrid.app"

# shellcheck disable=SC2086
xcodebuild -scheme SuperGrid -configuration "$CONFIG" -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$DERIVED" -skipMacroValidation ${XCODEBUILD_EXTRA:-} build | grep -E "error:|BUILD" || true

PRODUCTS="$DERIVED/Build/Products/$CONFIG"
[ -x "$PRODUCTS/SuperGrid" ] || { echo "Build failed (see xcodebuild output above)"; exit 1; }

rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
cp "$PRODUCTS/SuperGrid" "$OUT/Contents/MacOS/SuperGrid"
# SwiftPM resource bundles (MLX's compiled Metal shaders live in mlx-swift_Cmlx.bundle)
for bundle in "$PRODUCTS"/*.bundle; do
  [ -e "$bundle" ] && cp -R "$bundle" "$OUT/Contents/Resources/"
done

cat > "$OUT/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>SuperGrid</string>
  <key>CFBundleDisplayName</key><string>SuperGrid</string>
  <key>CFBundleIdentifier</key><string>app.supergrid</string>
  <key>CFBundleExecutable</key><string>SuperGrid</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSLocalNetworkUsageDescription</key><string>SuperGrid connects to a coordinator to share this Mac and chat with the network.</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$OUT" >/dev/null 2>&1 || true  # ad-hoc; use a Developer ID for distribution
echo "Built $OUT"
