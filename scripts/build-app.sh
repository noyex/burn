#!/bin/zsh
# Builds build/Burn.app.
#   --universal  arm64 + x86_64 binary (used for releases)
#   --install    copies it to /Applications and (re)launches it
set -euo pipefail
cd "${0:A:h}/.."

ARCHS=()
INSTALL=0
for arg in "$@"; do
  case $arg in
    --universal) ARCHS=(--arch arm64 --arch x86_64) ;;
    --install) INSTALL=1 ;;
    *) echo "Unknown option: $arg" >&2; exit 1 ;;
  esac
done

swift build -c release $ARCHS
BIN="$(swift build -c release $ARCHS --show-bin-path)/Burn"
APP=build/Burn.app

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Burn"
# Liquid Glass icon (Assets.car) for macOS 26+, plus the AppIcon.icns fallback for older systems.
xcrun actool assets/AppIcon.icon --compile "$APP/Contents/Resources" --platform macosx \
  --minimum-deployment-target 14.0 --app-icon AppIcon \
  --output-partial-info-plist "$(mktemp)" --output-format human-readable-text --errors --warnings
cp -R assets/Fonts "$APP/Contents/Resources/Fonts"
cp -R assets/Themes "$APP/Contents/Resources/Themes"
# The theme guide Burn puts in the user's themes folder.
cp docs/themes.md "$APP/Contents/Resources/themes.md"

# 1.2.0 from the latest v1.2.0 tag; the build number is the commit count.
VERSION="$(git describe --tags --abbrev=0 --match 'v*' 2>/dev/null || echo v0.0.0)"
VERSION="${VERSION#v}"
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.mikolaj.burn</string>
  <key>CFBundleName</key><string>Burn</string>
  <key>CFBundleDisplayName</key><string>Burn</string>
  <key>CFBundleExecutable</key><string>Burn</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Burn Portable File</string>
      <key>CFBundleTypeRole</key><string>Editor</string>
      <key>LSHandlerRank</key><string>Owner</string>
      <key>LSItemContentTypes</key>
      <array>
        <string>app.burn.portable</string>
      </array>
    </dict>
  </array>
  <key>UTExportedTypeDeclarations</key>
  <array>
    <dict>
      <key>UTTypeIdentifier</key><string>app.burn.portable</string>
      <key>UTTypeDescription</key><string>Burn Portable File</string>
      <key>UTTypeConformsTo</key>
      <array>
        <string>public.json</string>
      </array>
      <key>UTTypeTagSpecification</key>
      <dict>
        <key>public.filename-extension</key>
        <array>
          <string>burn</string>
        </array>
        <key>public.mime-type</key>
        <array>
          <string>application/vnd.burn+json</string>
        </array>
      </dict>
    </dict>
  </array>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"
echo "Built $APP"

if (( INSTALL )); then
  pkill -x Burn || true
  for _ in {1..30}; do pgrep -x Burn >/dev/null || break; sleep 0.1; done
  rm -rf /Applications/Burn.app
  cp -R "$APP" /Applications/Burn.app
  open /Applications/Burn.app
  echo "Installed /Applications/Burn.app"
fi
