#!/bin/bash
# 逻辑测试：把纯逻辑源码 + Tests 编成一个小可执行文件直接跑。
# 不依赖 XCTest，也不需要 Xcode.app —— 和 App 的构建方式保持一致。
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="build/island-tests"
mkdir -p build

echo "==> 编译测试"
swiftc -O \
  src/Core/*.swift \
  src/ChatCore.swift \
  src/L10n.swift src/L10nEN.swift src/L10nJA.swift \
  src/Services/GuardianService.swift \
  src/Services/MCPClient.swift \
  src/Services/GUICandidates.swift \
  src/Services/StashStore.swift \
  src/HotKeyManager.swift \
  Tests/*.swift \
  -o "$OUT"

echo "==> 运行测试"
"$OUT"
