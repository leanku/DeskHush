#!/bin/sh
# 构建 DeskHush（只需要 Xcode 命令行工具：xcode-select --install）
# SwiftPM 产线（§9.8）：源码引用 Bundle.module 是 SwiftPM 生成访问器，裸 swiftc 无法编译。
# 产物（§9.9）：
#   build/DeskHush.app          —— 标准应用包（Info.plist + AppIcon.icns + 资源包），
#                                  Dock/Finder 图标唯一可靠载体（裸二进制 applicationIconImage 不可靠）
#   build/DeskHush(+bundle)     —— 裸二进制+资源包，保留供诊断旗标直跑
set -euo pipefail
cd "$(dirname "$0")"

swift build --disable-sandbox -c release

# 裸二进制 + 资源包（诊断直跑用；两者必须成对，缺 bundle 则 Bundle.module 静默失败）
rm -rf build/DeskHush build/DeskHush_DeskHush.bundle
mkdir -p build
cp .build/release/DeskHush build/DeskHush
cp -R .build/release/DeskHush_DeskHush.bundle build/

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
let inset = CGFloat(100)          // (1024-824)/2，Apple 图标网格边距
let rect = CGRect(x: inset, y: inset, width: 824, height: 824)
ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 185, cornerHeight: 185, transform: nil))
ctx.clip()
ctx.interpolationQuality = .high
// §9.10 A1（用户选定）：格子图案不填满 squircle，内缩到 78% 居中留呼吸边
let tile = CGFloat(824) * 0.78
let pad = (CGFloat(size) - tile) / 2
ctx.draw(cg, in: CGRect(x: pad, y: pad, width: tile, height: tile))
let png = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    .representation(using: .png, properties: [:])!
try! png.write(to: URL(fileURLWithPath: outPath))
print("icns 源图已生成（内缩+圆角）：\(outPath)")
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

cp .build/release/DeskHush "$APP/Contents/MacOS/DeskHush"
cp -R .build/release/DeskHush_DeskHush.bundle "$APP/Contents/Resources/"

# ad-hoc 签名（本地运行免 Gatekeeper；新 TCC 身份首次启动需重新授权屏幕录制）
codesign --force --deep -s - "$APP" 2>/dev/null || echo "codesign 跳过（无签名工具）"

echo "构建完成：build/DeskHush.app（含图标）+ build/DeskHush（裸二进制诊断用）"
echo "试运行：./build/DeskHush --self-test"
