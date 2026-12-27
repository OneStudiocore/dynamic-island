#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")"
APP_NAME="灵动岛"
EXEC_NAME="DynamicIsland"
APP_DIR="$APP_NAME.app"

# 优先用外置盘 Xcode-beta 自带工具链；默认 CLT 的 swift-frontend 在这台机器上
# 因 SwiftSyntax 符号缺失会直接 Abort（与本项目无关）。检测不到再退回系统 swift。
XCODE_TOOLCHAIN="/Volumes/macos/Applications/Xcode-beta.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin"
if [ -x "$XCODE_TOOLCHAIN/swiftc" ]; then
  SWIFT="$XCODE_TOOLCHAIN/swift"
  SWIFTC="$XCODE_TOOLCHAIN/swiftc"
  export DEVELOPER_DIR="/Volumes/macos/Applications/Xcode-beta.app/Contents/Developer"
else
  SWIFT="swift"
  SWIFTC="swiftc"
fi

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"

cp src/Info.plist "$APP_DIR/Contents/Info.plist"

# Kokoro 朗读 worker：App 首次使用时会拷到 Application Support 里跑
cp src/Services/tts_worker.py "$APP_DIR/Contents/Resources/tts_worker.py"

# 二进制素材是可选的：仓库里没带壁纸和位图 logo 时，跳过拷贝也能编出可用 App
if [ -f assets/preview-wallpaper.png ]; then
  cp assets/preview-wallpaper.png "$APP_DIR/Contents/Resources/preview-wallpaper.png"
else
  echo "==> 跳过 preview-wallpaper.png（未提供，设置页预览会退回渐变底）"
fi

if [ -d assets/clouds ]; then
  cp -R assets/clouds "$APP_DIR/Contents/Resources/clouds"
else
  echo "==> 跳过 clouds（云图会退回程序化噪声）"
fi

if [ -d assets/star ]; then
  cp -R assets/star "$APP_DIR/Contents/Resources/star"
else
  echo "==> 跳过 star（流星会退回自绘光带）"
fi

if [ -d assets/moons ]; then
  cp -R assets/moons "$APP_DIR/Contents/Resources/moons"
else
  echo "==> 跳过 moons（夜晚会退回圆形光斑）"
fi

if [ -d assets/logos ]; then
  cp -R assets/logos "$APP_DIR/Contents/Resources/logos"
else
  echo "==> 跳过 logos（未提供，厂商图标会退回 SF Symbol）"
fi

# 图标是代码画的：每次构建重新渲染 iconset → icns，不往仓库塞二进制
echo "==> 绘制 App 图标"
mkdir -p build
if "$SWIFTC" -O Tools/make-icon.swift -o build/make-icon \
   && ./build/make-icon build \
   && iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns; then
  cp build/AppIcon.icns "$APP_DIR/Contents/Resources/AppIcon.icns"
elif [ -f build/AppIcon.icns ]; then
  cp build/AppIcon.icns "$APP_DIR/Contents/Resources/AppIcon.icns"
  echo "==> 图标重新生成失败，复用上次的 build/AppIcon.icns"
else
  echo "==> 图标生成失败，跳过（App 会用系统默认图标）"
fi

echo "==> 编译 Swift 源码"
# 优先走 Package.swift + swift build：增量编译，改一个文件只重编那一个（全量 swiftc 每次 1~2 分钟）
# 包描述坏了 / 没有 SwiftPM 时自动退回原来的全量 swiftc
if [ -f Package.swift ] && command -v "$SWIFT" >/dev/null 2>&1 \
   && "$SWIFT" build -c release --disable-sandbox --package-path "$PWD" >/tmp/island-spm-build.log 2>&1; then
  echo "    用 SwiftPM 构建成功"
  cp ".build/release/$EXEC_NAME" "$APP_DIR/Contents/MacOS/$EXEC_NAME"
else
  echo "    SwiftPM 构建失败（日志 /tmp/island-spm-build.log），退回 swiftc 全量编译"
  "$SWIFTC" \
    -O \
    -target arm64-apple-macos26.0 \
    -o "$APP_DIR/Contents/MacOS/$EXEC_NAME" \
    src/*.swift src/Core/*.swift src/Services/*.swift src/Pet/*.swift src/Welcome/*.swift
fi

# 排障页的源码索引：把 src 全量拼成一个带文件标记的 txt，运行时可检索
echo "==> 生成源码索引"
: > build/SourceIndex.txt
while IFS= read -r f; do
  echo "// ==== FILE: ${f#./} ====" >> build/SourceIndex.txt
  cat "$f" >> build/SourceIndex.txt
  echo >> build/SourceIndex.txt
done < <(find src -name '*.swift' | sort)
cp build/SourceIndex.txt "$APP_DIR/Contents/Resources/SourceIndex.txt"
echo "    索引大小 $(du -h build/SourceIndex.txt | cut -f1)"

echo "==> 生成 PkgInfo"
printf 'APPL????' > "$APP_DIR/Contents/PkgInfo"

echo "==> 临时签名"
# 有开发者证书就用它签：ad-hoc 签名每次重建 cdhash 都变，系统"输入监控"授权会
# 跟着失效——用户体感就是"监听只好了第一次"。用固定证书签名后授权可以长期保留。
if [ "${ISLAND_ADHOC_SIGN:-0}" = "1" ]; then
  # 调试用：跳过钥匙串里开发者证书的密码弹窗，直接 ad-hoc 签名。
  codesign --force --sign - --timestamp=none "$APP_DIR" >/dev/null 2>&1 || true
elif security find-identity -v -p codesigning 2>/dev/null | grep -q "Apple Development"; then
  codesign --force --sign "Apple Development: 13874002@qq.com (V3R2G39K58)" --timestamp=none "$APP_DIR" >/dev/null 2>&1 \
    || codesign --force --sign - --timestamp=none "$APP_DIR" >/dev/null 2>&1 || true
else
  codesign --force --sign - --timestamp=none "$APP_DIR" >/dev/null 2>&1 || true
fi

echo "==> 完成: $APP_DIR"
