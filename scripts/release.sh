#!/usr/bin/env bash
# 打发布产物：dist/Sweep-<版本>.dmg（拖进「应用程序」就能装）、同内容的 .zip、sweep 命令行，以及 SHA256SUMS。
#   VERSION=0.3.2 ./scripts/release.sh
set -euo pipefail
cd "$(dirname "$0")/.."

: "${VERSION:?用法：VERSION=0.3.2 ./scripts/release.sh}"
VERSION="$VERSION" ./scripts/build-app.sh

DMG="Sweep-$VERSION.dmg"
ZIP="Sweep-$VERSION.zip"
CLI="sweep-$VERSION-macos-universal.zip"
rm -f "dist/$DMG" "dist/$ZIP" "dist/$CLI"

ditto -c -k --keepParent dist/Sweep.app "dist/$ZIP"   # ditto 保留签名
ditto -c -k dist/sweep "dist/$CLI"

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto dist/Sweep.app "$STAGE/Sweep.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname Sweep -srcfolder "$STAGE" -ov -format UDZO "dist/$DMG"
hdiutil verify -quiet "dist/$DMG"

cd dist
shasum -a 256 "$DMG" "$ZIP" "$CLI" | tee SHA256SUMS
