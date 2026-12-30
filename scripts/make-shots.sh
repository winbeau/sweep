#!/usr/bin/env bash
# 用演示数据重新生成 README 和演示站的截图、动图。数据是编造的，不读本机文件，也不需要录屏权限。
# 需要 ffmpeg 和 cwebp，运行时屏幕右上角会出现约 40 秒的演示面板。
set -euo pipefail
cd "$(dirname "$0")/.."
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p docs/images "$TMP/shots" "$TMP/frames"

swift build --product SweepApp
BIN="$(swift build --show-bin-path)/SweepApp"
export SWEEP_DEMO=1 SWEEP_OPEN=1 SWEEP_WALLPAPER="$PWD/scripts/wallpaper.webp"
SWEEP_SHOTS="$TMP/shots" "$BIN" -sweepLanguage zh
mkdir "$TMP/en"; SWEEP_SHOTS="$TMP/en" "$BIN" -sweepLanguage en
SWEEP_SHOTS="$TMP/frames" SWEEP_FRAMES=1 "$BIN" -sweepLanguage zh

for f in "$TMP"/shots/*.png; do
  case "$f" in *wechat-files* | *wechat-quit* | *disks-confirm* | *disks-format* | *disks-keep* | *disks-moving* | *disks-refused* | *disks-dark* | *disks-light* | *choose-dark*) continue ;; esac   # 只用来检查界面，文档里不放
  sips --matchTo "/System/Library/ColorSync/Profiles/sRGB Profile.icc" "$f" >/dev/null   # 屏幕是 P3，网页按 sRGB 显示
  cwebp -quiet -q 88 "$f" -o "docs/images/$(basename "$f" .png).webp"
done

# 展示站「搬到硬盘」一节，中英文各一张
for l in zh:shots en:en; do
  f="$TMP/${l#*:}/disks-choose-light.png"
  sips --matchTo "/System/Library/ColorSync/Profiles/sRGB Profile.icc" "$f" >/dev/null
  cwebp -quiet -q 88 "$f" -o "site/assets/drive-${l%:*}.webp"
done

# 掉帧的地方用上一帧补齐，保证动图速度和真实一致
last=""; i=0
end="$(ls "$TMP/frames" | tail -1 | sed 's/\.png//')"
while [ "$i" -le "$((10#$end))" ]; do
  f="$TMP/frames/$(printf '%04d' "$i").png"
  if [ -f "$f" ]; then last="$f"; elif [ -n "$last" ]; then cp "$last" "$f"; fi
  i=$((i + 1))
done
first="$(ls "$TMP/frames" | head -1 | sed 's/\.png//')"
ffmpeg -loglevel error -y -framerate 15 -start_number "$((10#$first))" -i "$TMP/frames/%04d.png" \
  -vf "scale=560:-2:flags=lanczos,split[a][b];[a]palettegen=max_colors=200:stats_mode=full[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle" \
  docs/images/demo.gif
ls -lh docs/images
