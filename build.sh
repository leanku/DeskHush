#!/bin/sh
# 构建 DeskHush（只需要 Xcode 命令行工具：xcode-select --install）
# SwiftPM 产线（§9.8）：源码引用 Bundle.module 是 SwiftPM 生成访问器，裸 swiftc 无法编译。
# 产物（§9.9）：
#   build/DeskHush.app          —— 标准应用包（Info.plist + AppIcon.icns + 资源包），
#                                  Dock/Finder 图标唯一可靠载体（裸二进制 applicationIconImage 不可靠）
#   build/DeskHush(+bundle)     —— 裸二进制+资源包，保留供诊断旗标直跑
set -euo pipefail
cd "$(dirname "$0")"

# 架构：默认只编当前这台 Mac 的架构（本地迭代快）；ARCHS="arm64 x86_64" ./build.sh
# 编 universal2 通用版（发布用）。SwiftPM 资源访问器要求经 swift build 产出，
# 故逐架构各跑一次 swift build，再 lipo 合并（一次出 fat 需要 xcbuild，本机没有）。
ARCHS="${ARCHS:-$(uname -m)}"

SLICES=()
for arch in $ARCHS; do
    echo "==> swift build ($arch)"
    swift build --triple "${arch}-apple-macosx" --disable-sandbox -c release
    SLICES+=(".build/${arch}-apple-macosx/release/DeskHush")
done

BIN=build/DeskHush
mkdir -p build
if [ "${#SLICES[@]}" -gt 1 ]; then
    lipo -create "${SLICES[@]}" -output "$BIN"
else
    cp "${SLICES[0]}" "$BIN"
fi

# 资源包（诊断直跑用；裸二进制必须与 bundle 成对，缺 bundle 则 Bundle.module 静默失败。
# bundle 是纯资源，任意架构切片的都一样）
rm -rf build/DeskHush_DeskHush.bundle
cp -R ".build/${arch}-apple-macosx/release/DeskHush_DeskHush.bundle" build/

# —— .app 组装（§9.9）——
APP=build/DeskHush.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# logo.png → AppIcon.icns（标准 iconset 全尺寸）
# §9.10：logo 为满幅构图，先内缩至 824×824 居中于 1024 透明画布并自绘 Apple 圆角（≈185），
# 否则 Dock 里比规范图标大一圈；iconset 各尺寸从处理后源图重采样
ICONSET=build/AppIcon.iconset
rm -rf "$ICONSET"; mkdir -p "$ICONSET"
cat > build/make-icns.swift <<'SWIFT'
import AppKit

let srcPath = "Sources/Resources/logo.png"
let outPath = "build/icon-padded-1024.png"
guard let src = NSImage(contentsOfFile: srcPath),
      let tiff = src.tiffRepresentation,
      let rep = NSBitmapImageRep(data: tiff),
      let cg = rep.cgImage else { fatalError("logo.png 读取失败") }

let size = 1024
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))
ctx.interpolationQuality = .high
// §9.24（用户实测反馈）：Dock 图标视觉偏小。根因是三重内缩叠加——824 squircle 画布
// ×0.78 格子内缩 ×logo.png 自身边距（实测内容 bbox 只占源图 78.4%），最终内容仅占
// 画布 49%（Apple 模板约 80%，非方圆角图形类惯例 72~78%）。
// logo 是透明底格子图形（无底板，squircle 裁剪形同虚设），直接按内容占比绘制：
// 目标内容 75% 画布 = 768px；logo.png 自身边距系数 0.784（实测内容 bbox 504 / 旧绘制
// 边长 643）→ 绘制边长 = 768 / 0.784 ≈ 980，居中，无裁剪。
let logoContentFrac: CGFloat = 0.784
let draw = 768 / logoContentFrac        // ≈ 980
let pad = (CGFloat(size) - draw) / 2
ctx.draw(cg, in: CGRect(x: pad, y: pad, width: draw, height: draw))
let png = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    .representation(using: .png, properties: [:])!
try! png.write(to: URL(fileURLWithPath: outPath))
print("icns 源图已生成（内容占比目标 75%）：\(outPath)")
SWIFT
swift build/make-icns.swift
SRC=build/icon-padded-1024.png
sips -z 16 16     "$SRC" --out "$ICONSET/icon_16x16.png"      >/dev/null
sips -z 32 32     "$SRC" --out "$ICONSET/icon_16x16@2x.png"   >/dev/null
sips -z 32 32     "$SRC" --out "$ICONSET/icon_32x32.png"      >/dev/null
sips -z 64 64     "$SRC" --out "$ICONSET/icon_32x32@2x.png"   >/dev/null
sips -z 128 128   "$SRC" --out "$ICONSET/icon_128x128.png"    >/dev/null
sips -z 256 256   "$SRC" --out "$ICONSET/icon_128x128@2x.png" >/dev/null
sips -z 256 256   "$SRC" --out "$ICONSET/icon_256x256.png"    >/dev/null
sips -z 512 512   "$SRC" --out "$ICONSET/icon_256x256@2x.png" >/dev/null
sips -z 512 512   "$SRC" --out "$ICONSET/icon_512x512.png"    >/dev/null
sips -z 1024 1024 "$SRC" --out "$ICONSET/icon_512x512@2x.png" >/dev/null
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET" build/make-icns.swift build/icon-padded-1024.png

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>DeskHush</string>
    <key>CFBundleDisplayName</key><string>DeskHush</string>
    <key>CFBundleIdentifier</key><string>com.leanku.DeskHush</string>
    <key>CFBundleExecutable</key><string>DeskHush</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.2</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>Copyright © Leanku. All rights reserved.</string>
</dict>
</plist>
PLIST

cp "$BIN" "$APP/Contents/MacOS/DeskHush"
cp -R .build/release/DeskHush_DeskHush.bundle "$APP/Contents/Resources/"

# —— 裸二进制 Dock 图标（§9.22，2026-12-12）——
# 无 bundle 进程的 Dock 瓦片显示的是文件本身的图标（运行期 applicationIconImage 对
# 裸二进制不可靠，§9.9 两次复测失败）；给可执行文件挂自定义文件图标
# （resource fork 'icns' 资源 + kHasCustomIcon 标志）后瓦片即显示 logo。
# 先清旧 resource fork 保证幂等（Rez -a 是追加语义，重复构建会堆积重复资源）。
BAKE_RSRC=build/DeskHush-icon.rsrc
{
    echo "data 'icns' (-16455) {"
    xxd -p "$APP/Contents/Resources/AppIcon.icns" | tr -d '\n' | fold -w 256 | sed 's/^\(.*\)$/    $"\1"/'
    echo "};"
} > "$BAKE_RSRC"
xattr -d com.apple.ResourceFork build/DeskHush 2>/dev/null || true
Rez -a "$BAKE_RSRC" -o build/DeskHush
SetFile -a C build/DeskHush
rm -f "$BAKE_RSRC"

# ad-hoc 签名（本地运行免 Gatekeeper；新 TCC 身份首次启动需重新授权屏幕录制）
codesign --force --deep -s - "$APP" 2>/dev/null || echo "codesign 跳过（无签名工具）"

echo "构建完成：build/DeskHush.app（${ARCHS}，含图标）+ build/DeskHush（裸二进制诊断用）"
echo "试运行：./build/DeskHush --self-test"
