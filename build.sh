#!/bin/sh
# 构建 DeskHush（只需要 Xcode 命令行工具：xcode-select --install）
# M0 直接 swiftc 编译可执行文件；release.sh（M2）会做完整 .app bundle 与签名
set -euo pipefail
cd "$(dirname "$0")"

ARCH="${ARCH:-$(uname -m)}"
rm -rf build/DeskHush
mkdir -p build

swiftc -O -swift-version 5 \
  -target "${ARCH}-apple-macos14.2" \
  Sources/*.swift \
  -framework AppKit -framework Carbon -framework ScreenCaptureKit -framework QuickLookThumbnailing \
  -o build/DeskHush

echo "构建完成：build/DeskHush（${ARCH}）"
echo "试运行：./build/DeskHush --self-test"
