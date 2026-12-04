#!/bin/bash
# 1.6.2：给 DMG 算 SHA-256 并用 Ed25519 私钥签名，输出可直接粘进 update.json 的字段。
# 私钥：~/Library/Application Support/LeleleCleaner/Signing/update-ed25519.key（不随仓库分发）
# 用法：./Tools/sign_release.sh build/LeleleCleaner-1.6.2.dmg
set -e
DMG="${1:?用法: sign_release.sh <dmg>}"
KEY="$HOME/Library/Application Support/LeleleCleaner/Signing/update-ed25519.key"
[ -f "$KEY" ] || { echo "找不到私钥: $KEY"; exit 1; }
DIR="$(cd "$(dirname "$0")" && pwd)"
xcrun swift "$DIR/ed_sign.swift" "$DMG" "$KEY"
