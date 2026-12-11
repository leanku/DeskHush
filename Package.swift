// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DeskHush",
    platforms: [
        .macOS(.v14)
    ],
    targets: [
        .executableTarget(
            name: "DeskHush",
            path: "Sources",
            resources: [
                // 动作片段数据（tech-design §9.1）：内置闪身步视频动作（与 Windows 共用同一提取产物）
                .copy("Resources/flash-step-motion.json"),
                // 应用图标（§9.7）：与 Windows 共用 logo，运行期设 Dock 图标
                .copy("Resources/logo.png"),
                // 菜单栏图标（§9.10）：3×3 缺一角单色 template，自适应深浅色
                .copy("Resources/menubar-template.png")
            ]
        )
    ]
)
