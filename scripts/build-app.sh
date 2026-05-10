#!/usr/bin/env bash
# Build a minimal .app bundle around the swift-built executable so that
# Input Monitoring (TCC) attaches cleanly to a stable bundle identifier.
set -euo pipefail

cd "$(dirname "$0")/.."

CONFIG="${1:-debug}"
APP="VirtualTexture.app"
BUNDLE_ID="com.virtualtexture.prototype"

echo "[build-app] swift build -c $CONFIG"
swift build -c "$CONFIG"

BIN_PATH="$(swift build -c "$CONFIG" --show-bin-path)"
EXEC="$BIN_PATH/VirtualTexture"

if [[ ! -x "$EXEC" ]]; then
  echo "executable not found at $EXEC" >&2
  exit 1
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"

cp "$EXEC" "$APP/Contents/MacOS/VirtualTexture"

# Bundle the project's Images/ directory so the app can find them after launch
if [[ -d "Images" ]]; then
  cp -R "Images" "$APP/Contents/Resources/Images"
fi

# Bundle any frameworks the executable depends on (OpenMultitouchSupportXCF, etc.)
shopt -s nullglob
for fwk in "$BIN_PATH"/*.framework; do
  cp -R "$fwk" "$APP/Contents/Frameworks/"
done
shopt -u nullglob

# Set rpath so the bundled frameworks are found at runtime
install_name_tool -add_rpath "@executable_path/../Frameworks" \
  "$APP/Contents/MacOS/VirtualTexture" 2>/dev/null || true

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>            <string>VirtualTexture</string>
    <key>CFBundleIdentifier</key>            <string>$BUNDLE_ID</string>
    <key>CFBundleName</key>                  <string>VirtualTexture</string>
    <key>CFBundleVersion</key>               <string>0.1</string>
    <key>CFBundleShortVersionString</key>    <string>0.1</string>
    <key>CFBundlePackageType</key>           <string>APPL</string>
    <key>LSMinimumSystemVersion</key>        <string>13.0</string>
    <key>NSHighResolutionCapable</key>       <true/>
    <key>NSPrincipalClass</key>              <string>NSApplication</string>
</dict>
</plist>
PLIST

codesign --sign - --force --deep "$APP" >/dev/null 2>&1 || true

echo "[build-app] built $APP"
echo "[build-app] run with:  open $APP   or   ./$APP/Contents/MacOS/VirtualTexture"
