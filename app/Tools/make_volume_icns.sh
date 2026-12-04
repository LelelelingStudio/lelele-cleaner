#!/bin/bash
# 生成 DMG 卷图标（带下载徽标）并打包成 icns
set -e
cd "$(dirname "$0")/.."

SRC="build/AppIcon.icns"
BASE="build/dmg/vol-1024.png"
OUT="build/dmg/VolumeIcon.icns"
SET="build/dmg/vol.iconset"

[ -d build/dmg/app.iconset ] || iconutil -c iconset "$SRC" -o build/dmg/app.iconset
swift Tools/make_volume_icon.swift build/dmg/app.iconset/icon_512x512@2x.png "$BASE" >/dev/null

rm -rf "$SET" "$OUT"
mkdir -p "$SET"
for s in 16 32 64 128 256 512; do
  sips -z $s $s "$BASE" --out "$SET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$BASE" --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$SET" -o "$OUT"
echo "$OUT"
