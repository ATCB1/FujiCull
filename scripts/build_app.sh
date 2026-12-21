#!/usr/bin/env bash
set -euo pipefail

# Builds a native, signed macOS FujiCull.app bundle from the Release SPM executable.
# Usage:
#   ./scripts/build_app.sh            # Builds dist/FujiCull.app
#   ./scripts/build_app.sh --install  # Builds and installs to /Applications/FujiCull.app

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="FujiCull"
BUNDLE_ID="com.fujicull.app"
VERSION="3.5"
BUILD_NUM="8"
INSTALL=false

for arg in "$@"; do
  case "$arg" in
    --install|-i) INSTALL=true ;;
    *) echo "Unknown option: $arg"; exit 1 ;;
  esac
done

cd "$ROOT_DIR"

SWIFT_BUILD_EXTRA_ARGS=()
if [[ -n "${SWIFTPM_BUILD_ARGS:-}" ]]; then
  # shellcheck disable=SC2206
  SWIFT_BUILD_EXTRA_ARGS=(${SWIFTPM_BUILD_ARGS})
fi

echo "==> Building ${APP_NAME} (Release)…"
swift build -c release ${SWIFT_BUILD_EXTRA_ARGS[@]+"${SWIFT_BUILD_EXTRA_ARGS[@]}"}

BIN_DIR="$(swift build -c release ${SWIFT_BUILD_EXTRA_ARGS[@]+"${SWIFT_BUILD_EXTRA_ARGS[@]}"} --show-bin-path)"
EXECUTABLE="$BIN_DIR/$APP_NAME"
if [[ ! -f "$EXECUTABLE" ]]; then
  echo "Error: Release executable not found at $EXECUTABLE" >&2
  exit 1
fi

ICON_ICNS="$ROOT_DIR/Resources/AppIcon.icns"
if [[ ! -f "$ICON_ICNS" ]]; then
  echo "Error: Icon file not found at $ICON_ICNS" >&2
  exit 1
fi

DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"

echo "==> Assembling ${APP_BUNDLE}…"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$EXECUTABLE" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
# Debug symbols contain this Mac's folder paths, which have no place in a public download.
strip -S "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp "$ICON_ICNS" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP_BUNDLE/Contents/PkgInfo"

cat > "$APP_BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUM}</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.photography</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
    <key>NSRemovableVolumesUsageDescription</key>
    <string>FujiCull accesses removable SD cards and external SSDs to scan, import, and cull your RAW and JPEG photographs.</string>
</dict>
</plist>
PLIST

echo "==> Ad-hoc code signing ${APP_BUNDLE}…"
codesign --force --deep --sign - "$APP_BUNDLE"

echo "==> Built: $APP_BUNDLE"

if [[ "$INSTALL" == "true" ]]; then
  TARGET="/Applications/$APP_NAME.app"
  echo "==> Installing to ${TARGET}…"
  rm -rf "$TARGET"
  cp -R "$APP_BUNDLE" "$TARGET"
  # Touch bundle so Finder & Dock immediately pick up the fresh AppIcon.icns
  touch "$TARGET"
  echo "==> Installed! Launch $APP_NAME from Spotlight, Launchpad, or /Applications."
fi
