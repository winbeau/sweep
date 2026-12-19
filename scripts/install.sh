#!/usr/bin/env bash
# 本机编译并装到 /Applications，然后启动。
#   ./scripts/install.sh            安装
#   ./scripts/install.sh --login    安装并设为开机自启
set -euo pipefail
cd "$(dirname "$0")/.."

NATIVE=1 ./scripts/build-app.sh
launchctl remove com.sweep.menubar 2>/dev/null || true
pkill -x SweepApp 2>/dev/null && sleep 1 || true
rm -rf /Applications/Sweep.app
ditto dist/Sweep.app /Applications/Sweep.app
if [ "${1:-}" = --login ]; then
  dist/sweep loginitem install
else
  open /Applications/Sweep.app
fi
echo "已装到 /Applications/Sweep.app"
