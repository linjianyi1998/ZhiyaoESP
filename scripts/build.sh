#!/usr/bin/env bash
# ---------------------------------------------------------------
#  知遥·王者透视 (ZhiyaoESP) —— dylib 构建脚本
#  需要 macOS + Xcode（GitHub Actions 使用 macos-14 runner）
#  用法: bash scripts/build.sh [输出文件名]
# ---------------------------------------------------------------
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

OUT="${1:-ZhiyaoESP.dylib}"
MIN_IOS="15.0"

if ! xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1; then
  echo "[!] 未检测到 Xcode / iPhoneOS SDK，请在 macOS 上运行" >&2
  exit 1
fi

SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
SRCS=(src/*.mm)

COMMON=(
  -isysroot "$SDK"
  -miphoneos-version-min="$MIN_IOS"
  -std=gnu++17
  -fobjc-arc
  -O2
  -Wall
  -Wno-unused-function
  -Wno-deprecated-declarations
  -dynamiclib
  -Wl,-install_name,@executable_path/ZhiyaoESP.dylib
  -framework UIKit
  -framework Foundation
  -framework CoreGraphics
  -framework QuartzCore
)

echo "[*] SDK : $SDK"
echo "[*] 源  : ${SRCS[*]}"
echo "[*] 目标: $OUT (iOS >= $MIN_IOS)"

rm -f "$OUT"

if xcrun --sdk iphoneos clang++ -arch arm64 -arch arm64e "${COMMON[@]}" "${SRCS[@]}" -o "$OUT" 2>build.err; then
  echo "[✓] 构建成功（通用二进制 arm64 + arm64e）"
else
  echo "[!] arm64e 构建失败，回退为 arm64 单架构。错误日志："
  tail -n 25 build.err || true
  xcrun --sdk iphoneos clang++ -arch arm64 "${COMMON[@]}" "${SRCS[@]}" -o "$OUT"
  echo "[✓] 构建成功（arm64）"
fi

rm -f build.err
ls -lh "$OUT"

# ---- 对照用空壳 dylib（只有一行 POSIX 写日志，用于区分"注入/反作弊"还是"ZhiyaoESP 自身"）----
echo "[*] 构建对照空壳 DiagEmpty.dylib"
rm -f DiagEmpty.dylib
DIAG=(
  -isysroot "$SDK"
  -miphoneos-version-min="$MIN_IOS"
  -O2
  -dynamiclib
  -Wl,-install_name,@executable_path/DiagEmpty.dylib
)
if ! xcrun --sdk iphoneos clang -arch arm64 -arch arm64e "${DIAG[@]}" diag/DiagEmpty.mm -o DiagEmpty.dylib; then
  echo "[!] DiagEmpty arm64e 失败，回退 arm64"
  xcrun --sdk iphoneos clang -arch arm64 "${DIAG[@]}" diag/DiagEmpty.mm -o DiagEmpty.dylib
fi
ls -lh DiagEmpty.dylib
