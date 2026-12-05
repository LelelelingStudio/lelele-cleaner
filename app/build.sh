#!/bin/bash
# 通用二进制：arm64 + x86_64 各编一份，再 lipo 合成，最低 macOS 12
set -e
cd "$(dirname "$0")"
APP="build/LeleleCleaner.app"
PLUGIN="/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins"
MIN="12.0"
# 向 macOS 12 回溯部署需要 Swift 兼容库（不装 Xcode 时也在 CLT 里）
# x86_64 的兼容库只有 Xcode 工具链里才有（CLT 那份只有 arm64），所以统一走 Xcode
export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
SWIFTC="$(xcode-select -p)/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc"
COMPAT="-L $DEVELOPER_DIR/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/macosx -lswiftCompatibility56 -lswiftCompatibilityConcurrency"
SDK="$(xcrun --show-sdk-path)"
$SWIFTC --version >/dev/null
ARCHS="arm64 x86_64"

echo "==> compiling app"
for a in $ARCHS; do
  $SWIFTC -sdk "$SDK" -O -parse-as-library -target $a-apple-macos$MIN $COMPAT \
    -plugin-path "$PLUGIN" -o build/app-$a Sources/*.swift
done
lipo -create build/app-arm64 build/app-x86_64 -output LeleleCleaner

echo "==> compiling cli"
for a in $ARCHS; do
  $SWIFTC -sdk "$SDK" -O -target $a-apple-macos$MIN $COMPAT -o build/lclean-$a \
    Sources/Scanner.swift Sources/L10n.swift Sources/ProtectedPaths.swift Sources/FullHash.swift Sources/DeleteLog.swift Sources/UpdateIntegrity.swift CLI/main.swift
done
lipo -create build/lclean-arm64 build/lclean-x86_64 -output build/lclean

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/Info.plist"
cp LeleleCleaner "$APP/Contents/MacOS/LeleleCleaner"
cp build/lclean "$APP/Contents/MacOS/lclean"
chmod +x "$APP/Contents/MacOS/lclean"
[ -f build/AppIcon.icns ] && cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
echo "==> signing"
# 1.5.5 起用固定自签名身份（Lelele Cleaner），
# 让系统把每次更新都认成同一个 App，权限（全盘访问 / 辅助功能）不再失效。
SIGN_ID="Lelele Cleaner"
# 专用钥匙串不自动锁定，codesign 才拿得到私钥（它只存这张证书，不含别的）
KC="$HOME/Library/Keychains/lcleaner-signing.keychain-db"
# 1.6.3（安全评审）：钥匙串口令不再写死在仓库里，改为读环境变量；未提供时若钥匙串已解锁也能继续。
[ -n "${LC_KEYCHAIN_PASS:-}" ] && [ -f "$KC" ] && security unlock-keychain -p "$LC_KEYCHAIN_PASS" "$KC" 2>/dev/null

# 1.5.5：嵌套的 .appex 必须自己带 entitlements 单独签，再用「不带 --deep」的方式签外层。
# 之前用 --deep 一把梭，会把扩展的沙盒 entitlement 盖掉，深度校验直接不过。
sign_inner() {
  local id="$1"
  # 内置的命令行 lclean 也是独立 Mach-O，必须先单独签，否则外层会报 "code object is not signed at all"
  [ -e "$APP/Contents/MacOS/lclean" ] && codesign --force --options runtime --sign "$id" "$APP/Contents/MacOS/lclean" || return 1
  for x in "$APP"/Contents/PlugIns/*.appex; do
    [ -e "$x" ] || continue
    codesign --force --options runtime --sign "$id" --entitlements QuickLook/QuickLook.entitlements "$x" || return 1
  done
  codesign --force --options runtime --sign "$id" "$APP"
}

if sign_inner "$SIGN_ID"; then
  echo "   signed as: $SIGN_ID"
else
  echo "   (固定身份不可用，回退 ad-hoc —— 这一版权限会重置)"
  sign_inner - || codesign --force --deep --sign - "$APP"
fi
echo "==> done: $APP"
lipo -info "$APP/Contents/MacOS/LeleleCleaner"
