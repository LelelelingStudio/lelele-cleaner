#!/bin/bash
# 打包成带自定义窗口样式 + 自定义卷图标的 DMG
set -e
cd "$(dirname "$0")/.."

VERSION="1.6.2"
APP="build/LeleleCleaner.app"
OUT="build/LeleleCleaner-${VERSION}.dmg"
STAGE="build/dmg/stage"
TMP="build/dmg/tmp.dmg"
VOL="Lelele Cleaner"

[ -d "$APP" ] || { echo "先跑 ./build.sh"; exit 1; }
[ -f build/dmg/bg.png ] || swift Tools/make_dmg_bg.swift build/dmg/bg.png
[ -f build/dmg/VolumeIcon.icns ] || ./Tools/make_volume_icns.sh

rm -rf "$STAGE" "$TMP" "$OUT"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/LeleleCleaner.app"
ln -s /Applications "$STAGE/Applications"
# 背景图藏进 App 包内，DMG 根目录就只剩「应用 + 应用程序」两样，干净
cp build/dmg/bg.png "$STAGE/LeleleCleaner.app/Contents/Resources/dmg-bg.png"
# 背景图是打包时才塞进去的，必须在放进 stage 之后重新签名，否则签名资源不匹配
codesign --force --deep --sign - "$STAGE/LeleleCleaner.app" >/dev/null 2>&1

hdiutil create -volname "$VOL" -srcfolder "$STAGE" -ov -format UDRW -quiet "$TMP"
hdiutil attach -readwrite -noverify -noautoopen -quiet "$TMP"
MOUNT="/Volumes/$VOL"

# 清掉系统自动生成的 .fseventsd，卸载前再删一次
rm -rf "$MOUNT/.fseventsd" "$MOUNT/.Trashes" 2>/dev/null || true

osascript <<EOF >/dev/null 2>&1 || echo "（Finder 样式设置被跳过，DMG 仍然可用）"
tell application "Finder"
  tell disk "$VOL"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 110, 880, 550}
    set theViewOptions to the icon view options of container window
    set arrangement of theViewOptions to not arranged
    set icon size of theViewOptions to 132
    set background picture of theViewOptions to file "LeleleCleaner.app:Contents:Resources:dmg-bg.png"
    set position of item "LeleleCleaner.app" of container window to {190, 232}
    set position of item "Applications" of container window to {490, 232}
    update without registering applications
    delay 1
    close
  end tell
end tell
EOF

# 卷图标（带下载徽标）：桌面/Dock 里显示成我们的 logo
cp build/dmg/VolumeIcon.icns "$MOUNT/.VolumeIcon.icns"
SetFile -a C "$MOUNT"
SetFile -a V "$MOUNT/.VolumeIcon.icns" 2>/dev/null || true

rm -rf "$MOUNT/.fseventsd" 2>/dev/null || true
sync
sleep 1
hdiutil detach "$MOUNT" -quiet || hdiutil detach "$MOUNT" -force -quiet
hdiutil convert "$TMP" -format UDZO -imagekey zlib-level=9 -o "$OUT" -quiet
rm -f "$TMP"
ls -lh "$OUT"
