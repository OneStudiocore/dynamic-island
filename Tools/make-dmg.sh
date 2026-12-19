#!/bin/bash
# 打一个能直接拖进「应用程序」的 DMG。
#
# 用法：
#   ./Tools/make-dmg.sh                # 版本号取 src/Info.plist
#   ./Tools/make-dmg.sh 1.5.2          # 指定版本号
#
# 可选（有开发者证书时才需要，普通用户不用管）：
#   SIGN_IDENTITY="Developer ID Application: xxx (TEAMID)" \
#   NOTARY_PROFILE="island-notary" \
#   ./Tools/make-dmg.sh 1.5.2
#
#   NOTARY_PROFILE 是 `xcrun notarytool store-credentials` 存好的钥匙串配置名。
set -euo pipefail

cd "$(dirname "$0")/.."

APP="灵动岛.app"
PLIST_VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" src/Info.plist 2>/dev/null || echo "1.0")
VERSION="${1:-$PLIST_VERSION}"
DMG="dist/DynamicIsland-${VERSION}.dmg"
STAGE="dist/stage"

if [ ! -d "$APP" ]; then
  echo "==> 没找到 $APP，先跑 ./build.sh"
  exit 1
fi

# 正式签名：深度签、带时间戳、开 hardened runtime，公证才能过
if [ -n "${SIGN_IDENTITY:-}" ]; then
  echo "==> 用 Developer ID 重新签名"
  codesign --force --deep --options runtime --timestamp \
    --sign "$SIGN_IDENTITY" "$APP"
  codesign --verify --deep --strict "$APP" && echo "    签名校验通过"
fi

mkdir -p dist
rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

cat > "$STAGE/首次启动必读.txt" <<'TXT'
灵动岛 · 安装说明

1. 把「灵动岛.app」拖进「应用程序」文件夹。
2. 第一次打开若被系统拦下，打开「终端」执行一次：

   xattr -dr com.apple.quarantine "/Applications/灵动岛.app"

3. 再双击打开即可。App 不联网校验、不装后台服务，删掉就干净。

要求 macOS 26 及以上（液态玻璃 API 的门槛），Apple Silicon 优化，Intel 未测。
遇到问题：https://github.com/OneStudiocore/dynamic-island/issues
TXT

echo "==> 打包 DMG"
hdiutil create \
  -volname "灵动岛" \
  -srcfolder "$STAGE" \
  -fs HFS+ \
  -format UDZO \
  -ov \
  "$DMG" >/dev/null

rm -rf "$STAGE"

# 公证：DMG 也要一起签，再提交、staple，否则离线机器打不开
if [ -n "${SIGN_IDENTITY:-}" ]; then
  echo "==> 签名 DMG"
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
fi
if [ -n "${NOTARY_PROFILE:-}" ]; then
  echo "==> 提交公证（要等几分钟）"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
  echo "    公证票据已装订"
fi

SHA=$(shasum -a 256 "$DMG" | cut -d' ' -f1)
echo "==> 完成: ${DMG}（$(du -h "$DMG" | cut -f1)）"
echo "    sha256: $SHA"
echo
echo "Homebrew cask 里填："
echo "    version \"${VERSION}\""
echo "    sha256 \"${SHA}\""
