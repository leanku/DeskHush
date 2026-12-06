# DeskHush 技术设计（Tech Design）

| | |
|---|---|
| 关联文档 | 产品需求见 [prd.md](prd.md) |
| 范围 | 实现策略、架构、模块划分、性能实现、自检方案 |

## 1. 关键实现决策

### "收起桌面"的实现策略

| 方案 | 做法 | 评价 |
|------|------|------|
| **A. 全屏覆盖层（采用）** | 活跃屏（鼠标所在屏/主屏）盖全屏毛玻璃+网格，其余副屏盖纯毛玻璃遮罩；支持切换禅模式隐藏网格 | Launchpad / DesktopVeil 同款做法；不碰系统状态，还原即消失；多屏分工清晰 |
| B. 真隐藏桌面图标 | Mac 改 `CreateDesktop` + 重启 Finder；Win 改桌面 ListView | 粗暴、有崩溃恢复风险，**不进 v1**；若 v2 做，参照 DesktopVeil 的壁纸覆盖法（每屏一个桌面级窗口画壁纸，不重启 Finder） |

### 技术栈

- **双端原生、不共享代码**，借鉴 DesktopDance 的轻量工程哲学：小模块、同概念异实现。
- Windows 端建议 **WPF**（而非 DesktopDance 的 WinForms）：过渡动画质量更高；枚举/热键等 Native 部分可参考 Win32 P/Invoke 思路独立实现。
- **毛玻璃背景渲染差异化**：macOS 直接使用原生 `NSVisualEffectView`；Windows 端避免非公开 `SetWindowCompositionAttribute` 实时 Acrylic 与大面积 60fps WPF 图标动画叠加造成的掉帧，优先采用**“呼出瞬间截取桌面快照 + 快速高斯模糊作为静态底图”**（或 Win11 官方 `DwmSetWindowAttribute` 配合降级快照），确保全高刷多屏下 60fps 稳定不拖影。

## 2. macOS 架构（Swift + AppKit，目标 macOS 14+，无沙盒、无第三方依赖）

```
DeskHush/
└── Sources/
    ├── main.swift        // 入口、生命周期、菜单栏项（NSStatusItem，无 Dock 图标）
    ├── Panel.swift       // 全屏覆盖窗（参考覆盖层思路：borderless + 自定义 level）
    │                     //   + NSVisualEffectView 毛玻璃 + 活跃屏/副屏遮罩分工 + 禅模式切换
    │                     //   + 点空白处/副屏自动收起
    ├── HotKeys.swift     // Carbon RegisterEventHotKey 全局热键实现
    │                     //   说明：物理 F4 媒体键在非标准功能键模式下需提示用户；v1.1 增捏合手势
    ├── AppIndex.swift    // 应用枚举/去重/图标缓存
    │                     //   扫描 /Applications、~/Applications、/System/Applications、
    │                     //   /System/Applications/Utilities（兼容 Cryptex 软链）
    │                     //   提取本地化名称+英文原名；bundle id 去重；支持隐藏列表与增量刷新
    ├── Layout.swift      // LayoutEngine 协议 + Grid（含超页滚动/基础分页）/Honeycomb/Ring/Shelf
    ├── Effects.swift     // Transition 协议 + 四种过渡；Core Animation 驱动
    ├── Search.swift      // 模糊匹配（本地化名 + 英文原名 + 全拼 + 首字母缩写），自动高亮首项
    ├── Settings.swift    // UserDefaults/JSON 配置 + 独立 usage.json（收起时异步落盘，不阻塞启动）
    └── SelfTest.swift    // 无人值守自检（枚举/缓存断言 + 离屏渲染快照 + 状态切换），CI 可跑
```

预估规模：v1 约 1200~1500 行（独立实现，整体保持类似原生小工具的精简代码体量）。

## 3. Windows 架构（C# WPF，目标 Windows 10 x64+）

```
DeskHush/
├── DeskHush.csproj
└── src/
    ├── Program.cs        // 入口、托盘图标（NotifyIcon）、单实例互斥
    ├── Overlay.cs        // WPF 全屏无边框窗（WS_EX_TOOLWINDOW 不进 Alt+Tab）
    │                     //   桌面快照高斯模糊底图（或 Win11 官方 Backdrop）+ 多屏分工 + 禅模式
    ├── HotKeys.cs        // RegisterHotKey（默认 Ctrl+Alt+Space，避开输入法与系统菜单冲突）
    │                     //   全屏独占检测（SHQueryUserNotificationState）防误触
    ├── AppIndex.cs       // 开始菜单 .lnk 扫描（%ProgramData% + %AppData%）
    │                     //   内置清洗：过滤 Uninstall/.url/帮助文档及跨源重复项；支持右键隐藏
    │                     //   UWP：shell:AppsFolder 枚举 + IApplicationActivationManager 启动
    │                     //   图标：IShellItemImageFactory 提取 + 落盘缓存 + FileSystemWatcher 增量刷新
    ├── Layout.cs         // 同一套 LayoutEngine 概念，WPF Canvas 定位（含超页滚动/基础分页）
    ├── Effects.cs        // Storyboard / Composition API 实现四种过渡
    ├── Search.cs         // 模糊匹配（中文全拼/首字母/英文），默认高亮首项
    ├── Settings.cs       // %AppData%\DeskHush\settings.json + usage.json（异步落盘）
    └── SelfTest.cs
```

## 4. 共享概念层（文档约定，非代码共享）

两端保持以下同构概念，命名一致，便于对照维护：

```swift
AppEntry         { name, englishName?, path, bundleId|appId, icon, launchSpec, usageCount, isHidden }
LayoutMode       { grid | honeycomb | ring | shelf }
TransitionEffect { veil | zoom | blinds | hush }
HushView         { launcher | zen }   // 启动台网格 vs 纯净禅模式面纱
State            { normal ⇄ hushed }  // 唯二的全局状态
```

### 核心协议（两端同构）

```swift
// 布局引擎：返回每个图标的中心点与缩放，动画系统据此插值
protocol LayoutEngine {
    func layout(_ items: [AppEntry], in bounds: CGSize) -> [Frame]
}

// 过渡效果：只需 appear / disappear 两个钩子
protocol Transition {
    func appear(_ frames: [AnimatableFrame]) -> Duration    // 落下
    func disappear(_ frames: [AnimatableFrame]) -> Duration // 收起
}
```

新增排列模式或过渡效果 = 新增一个协议实现，不触碰既有模块。

## 5. 性能实现要点

| 指标（PRD 验收标准） | 实现手段 |
|------|------|
| 呼出 ≤ 120ms | 覆盖窗常驻但隐藏（不重建窗口）；图标已缓存时直接命中 |
| 首次扫描 ≤ 800ms 且不阻塞 | 后台线程扫描，先出骨架网格再异步补图标；扫描结果落盘缓存 |
| 二次呼出 ≤ 50ms | 图标缓存（PNG 落盘 + 内存字典），秒开旧缓存后后台增量校验变更 |
| 60fps | Mac：Core Animation 层驱动（非 CPU 绘制）；Win：静态模糊底图 + Composition/Storyboard；错峰动画用帧插值而非逐帧回调 |
| 减少动效退化 | 监听系统减少动效设置，四效果统一退化为 0.1s 直接淡入 |
| 内存控制（待机 ≤ 50MB / 激活 ≤ 150MB） | 图标按屏幕 DPI 合理尺寸缓存（如 128px PNG + LRU 内存字典）；覆盖窗隐藏时释放底图快照与渲染大纹理 |

## 6. 安全实现细则（对应 PRD §7 红线）

1. **只读原则**：对应用/桌面目录仅 `contentsOfDirectory` 与图标读取；写盘仅限自身配置、用量统计与图标缓存（`~/Library/Application Support/DeskHush/`、`%AppData%\DeskHush\`）。
2. **按键透传与防误触**：覆盖层不拦截系统级快捷键；仅消费 Esc 与本 app 注册的热键，其余原样放行（Mac 注意 `ignoresCycle` 不抢 `Cmd+Tab`；Win 注意 `WS_EX_TOOLWINDOW` 且检测 `SHQueryUserNotificationState` 避开全屏独占游戏/锁屏）。
3. **启动隔离**：启动应用一律走系统 API（`NSWorkspace.open` / `IApplicationActivationManager`），不自行拼 shell 命令，杜绝注入面。
4. **分发**：无签名分发流程提供清晰的首次放行引导（macOS「隐私与安全性」放行、Windows SmartScreen「仍要运行」引导）。

## 7. 自检方案（两端 CI 无人值守）

参考同类工具的自检思路，实现独立的 `SelfTest` 模块，以 `--self-test` 参数启动：

1. 扫描断言：应用枚举数量 > 0，含已知系统应用且垃圾卸载项已过滤，缓存文件生成
2. 呼出断言：模拟热键 → 校验窗口坐标树/离屏视图快照有效（注：macOS 无 Xvfb，GitHub Actions 无屏录权限时以窗口视图离屏快照为 CI 断言，真机屏录全屏快照作为本地/带权限回归）
3. 还原断言：Esc / 点击空白处 → 覆盖层隐藏 → 状态回到 `normal` 且大纹理释放
4. 退出码：全过 0，任一失败非 0
