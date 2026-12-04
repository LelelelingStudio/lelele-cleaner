#!/bin/bash
# 编 QuickLook 扩展（.appex）并塞进 App 的 Contents/PlugIns
# 只在 Mac 上跑；需要 Xcode 工具链（和 build.sh 同一套）
set -e
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
SWIFTC="$(xcode-select -p)/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc"
SDK="$(xcrun --show-sdk-path)"
MIN="12.0"
APP="build/LeleleCleaner.app"
QL="build/LeleleCleanerQL.appex"

echo "==> compiling quicklook extension"
rm -rf "$QL"
mkdir -p "$QL/Contents/MacOS" "$QL/Contents/Resources"
for a in arm64 x86_64; do
  $SWIFTC -sdk "$SDK" -O -module-name LeleleCleanerQL -target $a-apple-macos$MIN \
    -framework QuickLookUI -framework CoreGraphics -framework ImageIO -framework UniformTypeIdentifiers \
    -application-extension -Xlinker -e -Xlinker _NSExtensionMain \
    -o build/ql-$a QuickLook/PreviewProvider.swift Sources/LSFP.swift
done
lipo -create build/ql-arm64 build/ql-x86_64 -output "$QL/Contents/MacOS/LeleleCleanerQL"
cp QuickLook/Info.plist "$QL/Contents/Info.plist"

mkdir -p "$APP/Contents/PlugIns"
rm -rf "$APP/Contents/PlugIns/LeleleCleanerQL.appex"
cp -R "$QL" "$APP/Contents/PlugIns/"
# 先签扩展（带沙箱 entitlement），再签外层 App；
# 注意不能再用 --deep 签 App，它会用无 entitlement 的签名覆盖扩展
codesign --force --sign - --entitlements QuickLook/QuickLook.entitlements "$APP/Contents/PlugIns/LeleleCleanerQL.appex"
codesign --force --sign - "$APP"

echo "==> registering with the system"
pluginkit -a "$APP/Contents/PlugIns/LeleleCleanerQL.appex" 2>/dev/null || true
qlmanage -r >/dev/null 2>&1 || true
qlmanage -r cache >/dev/null 2>&1 || true
echo "==> done: $APP/Contents/PlugIns/LeleleCleanerQL.appex"
