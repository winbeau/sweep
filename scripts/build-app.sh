#!/usr/bin/env bash
# 编译通用二进制，打成 dist/Sweep.app（菜单栏应用，无 Dock 图标）和 dist/sweep，ad-hoc 签名。
#   VERSION=0.3.1 ./scripts/build-app.sh
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-$(git describe --tags --abbrev=0 --match 'v*' 2>/dev/null | sed 's/^v//' || true)}"
VERSION="${VERSION:-0.0.0}"
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
ARCH=(--arch arm64 --arch x86_64)
[ "${NATIVE:-}" = 1 ] && ARCH=()   # NATIVE=1：只编本机架构，快一些

swift build -c release ${ARCH[@]+"${ARCH[@]}"}
BIN="$(swift build -c release ${ARCH[@]+"${ARCH[@]}"} --show-bin-path)"

APP=dist/Sweep.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/SweepApp" "$APP/Contents/MacOS/SweepApp"
cp "$BIN/sweep" dist/sweep
cp -R "$BIN/Sweep_SweepApp.bundle" "$APP/Contents/Resources/"
cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
strip -x "$APP/Contents/MacOS/SweepApp" dist/sweep

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Sweep</string>
  <key>CFBundleDisplayName</key><string>Sweep</string>
  <key>CFBundleIdentifier</key><string>com.sweep.menubar</string>
  <key>CFBundleExecutable</key><string>SweepApp</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# designated requirement 只认 identifier：升级后「完全磁盘访问权限」不用重新给
codesign --force --sign - dist/sweep
codesign --force --deep --sign - -r='designated => identifier "com.sweep.menubar"' "$APP"
codesign --verify --strict "$APP"
echo "已生成 $APP 和 dist/sweep（版本 $VERSION）"
