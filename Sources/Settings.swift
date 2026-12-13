import AppKit
import ServiceManagement
import Carbon.HIToolbox

// MARK: - 设置中心（M2）
// 对应 PRD §7 设置面板、tech-design「配置 schema」：UserDefaults + Codable schema（schemaVersion）
// + 即改即存即生效（Notification 分发）。设置窗口 UI 也在本文件（一个模块一个文件）。

/// §9.23 显式偏好域：裸二进制没有 bundle id，UserDefaults.standard 会回落到**进程名域**
/// （DeskHush ≠ .app 的 com.leanku.DeskHush），两个入口各存一份设置互不可见（实测踩坑：
/// 裸二进制域里积了 game/48 的探针残留，用户在 .app 里配的值对裸二进制完全不生效）。
/// 统一显式 suite（= .app bundle id 同名 plist），双入口共享同一份设置；
/// suite 与 .app 的 standard 域落盘同文件，.app 行为不变。
enum AppDefaults {
    /// 显式 suite（= .app bundle id 同名 plist），双入口共享同一份设置。
    /// §9.29：suite 初始化失败时回落 standard——UserDefaults(suiteName:) 理论上只对
    /// 空名返回 nil，但 12-12 用户实机两次启动期崩溃实锤过瞬时 nil（cfprefd 未就绪/
    /// 异常态），强解包会把瞬时故障放大成「每次启动必崩」死循环；回落 standard 的
    /// 代价仅是极端瞬间读到旧域数据，可接受。
    static let standard = UserDefaults(suiteName: "com.leanku.DeskHush") ?? .standard
}

// MARK: 类型定义

enum DisplayMode: String, Codable, CaseIterable {
    case all, appsOnly, filesOnly
    var title: String {
        switch self {
        case .all: return "全部"
        case .appsOnly: return "仅应用"
        case .filesOnly: return "仅文件"
        }
    }
}

enum IconSizeOption: String, Codable, CaseIterable {
    case small, medium, large
    var pt: CGFloat {
        switch self {
        case .small: return 96
        case .medium: return 112
        case .large: return 128
        }
    }
    var title: String {
        switch self {
        case .small: return "小"
        case .medium: return "中"
        case .large: return "大"
        }
    }
}

enum BackgroundBlurOption: String, Codable, CaseIterable {
    case light, medium, heavy
    /// 高斯模糊半径（tech-design：小图小半径 ≈ 原图大半径）
    var radius: Double {
        switch self {
        case .light: return 10
        case .medium: return 16
        case .heavy: return 24
        }
    }
    var title: String {
        switch self {
        case .light: return "轻"
        case .medium: return "中"
        case .heavy: return "重"
        }
    }
}

enum InterfaceLanguage: String, Codable, CaseIterable {
    case system, zhHans, en
    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .zhHans: return "中文"
        case .en: return "English"
        }
    }
}

enum MultiScreenMode: String, Codable, CaseIterable {
    case veil, launcher
    var title: String {
        switch self {
        case .veil: return "纯遮罩"
        case .launcher: return "同步启动台"
        }
    }
}

/// 排列模式（M3 四种 + 星球，tech-design §8.1）
enum LayoutModeOption: String, Codable, CaseIterable {
    case grid, honeycomb, ring, shelf, sphere
    var title: String {
        switch self {
        case .grid: return "经典网格"
        case .honeycomb: return "蜂窝"
        case .ring: return "圆盘"
        case .shelf: return "搁架"
        case .sphere: return "星球"
        }
    }
}

/// 桌面动效强度（M5，PRD §7.1 三档：映射漂浮幅度与扰动力度）
enum MotionIntensity: String, Codable, CaseIterable {
    case light, medium, strong
    var title: String {
        switch self {
        case .light: return "轻"
        case .medium: return "中"
        case .strong: return "强"
        }
    }
    /// 幅度参数（tech-design §8.8）：呼吸幅度 px / 呼吸缩放 / 扰动半径 pt / 扰动力 px/s²
    var motionParams: (amp: CGFloat, breath: CGFloat, radius: CGFloat, force: CGFloat) {
        switch self {
        case .light: return (2, 0.010, 140, 350)
        case .medium: return (3, 0.015, 200, 600)
        case .strong: return (5, 0.025, 260, 1000)
        }
    }
}

/// 桌面层排列模式（M4，tech-design §8.6：独立于启动台的钉选层排列）
enum ShelfLayoutOption: String, Codable, CaseIterable {    case follow, grid, honeycomb, ring, shelf, sphere
    var title: String {
        switch self {
        case .follow: return "跟随启动台"
        case .grid: return "经典网格"
        case .honeycomb: return "蜂窝"
        case .ring: return "圆盘"
        case .shelf: return "搁架"
        case .sphere: return "星球"
        }
    }
}

/// 过渡效果（M3 四种全部可用，tech-design §8.2）
enum TransitionOption: String, Codable, CaseIterable {
    case veil, zoom, blinds, hush
    var title: String {
        switch self {
        case .veil: return "面纱"
        case .zoom: return "纵深"
        case .blinds: return "折叠"
        case .hush: return "屏息"
        }
    }
}

// MARK: Schema（可持久化配置）

struct SettingsSchema: Codable {
    static let currentVersion = 1

    var schemaVersion: Int = SettingsSchema.currentVersion

    // 通用
    var launchAtLogin: Bool = false
    var tidyOnLaunch: Bool = true
    var menuBarResident: Bool = true
    var desktopShelfEnabled: Bool = true   // 桌面钉选层总开关（PRD §7.1；关 = 桌面层整体禁用）
    var desktopShelfLayout: ShelfLayoutOption = .follow   // 桌面层排列模式（M4，独立于启动台）
    var desktopShelfLabels: Bool = true    // 静态排列名称标签（§9.19 默认开：静态场景名称是主要识别信息）
    var desktopDanceLabels: Bool = false   // 跳舞/游戏名称标签（§9.19 默认关：动起来的标签是视觉噪音且破坏拼形轮廓）
    var desktopShelfShowAll: Bool = false  // 桌面层显示全部（开 = 免逐个勾选，PRD §7.1）
    var desktopMotionEnabled: Bool = false   // M5 旧键（已被桌面呈现取代）：保留仅为老设置文件 decode 兼容
    var desktopMotionIntensity: MotionIntensity = .medium
    var desktopPresentation: String = "layout"   // 桌面呈现（§9.1）：layout 静态排列 / dance 跳舞（game 贪吃蛇预留 P1b）
    var desktopDanceMode: String = "line"        // 舞动作：line 列队 / wave 人浪 / popping 机械舞 / flash 闪身步
    var desktopDanceAmplitude: Double = 1.0      // 舞幅度倍率 0.5~2.0
    var desktopDanceSpeed: Double = 1.0          // 舞速度倍率 0.5~2.0（作用于节拍推进）
    var desktopDanceIconSize: Double = 1.0       // 跳舞图标大小倍率 0.5~2.0
    var desktopDanceIconCount: Int = 48          // 跳舞图标个数上限 0=全部（§9.4：默认对齐 DesktopDance 48）
    var desktopSnakePlay: String = "ai"          // 贪吃蛇操作方式（§9.6，仅 game 呈现）：ai=AI 演示 / human=自己玩
    var desktopGameMode: String = "snake"        // 游戏选择（§9.25，仅 game 呈现）：snake 贪吃蛇 / tetris 俄罗斯方块
    var interfaceLanguage: InterfaceLanguage = .system

    // 启动台 · 内容
    var displayMode: DisplayMode = .all

    // 启动台 · 外观
    var layoutMode: LayoutModeOption = .grid
    var transitionEffect: TransitionOption = .veil
    var iconSize: IconSizeOption = .medium
    var backgroundDim: Double = 0.15          // 0 ~ 0.40
    var backgroundBlur: BackgroundBlurOption = .medium

    // 实验性（默认关，不影响主流程稳定性，PRD §4）
    var experimentalIconFlyIn: Bool = false   // 图标飞入彩蛋

    // 快捷键（键码 + Carbon 修饰键位；tech-design 修订：原 String 方案改为 Int 对，免解析）
    var launcherKeyCode: Int = Int(kVK_F4)
    var launcherModifiers: Int = 0
    var tidyKeyCode: Int = Int(kVK_ANSI_H)
    var tidyModifiers: Int = Int(controlKey | optionKey)

    // 多屏
    var multiScreenMode: MultiScreenMode = .veil
}

// 向后兼容解码（tech-design 非功能：新增配置键后老版本 JSON 缺键，合成 decode 会整体失败
// → 用户全部设置被重置。逐键 decodeIfPresent：缺键回落当前默认值，老设置全保留）
extension SettingsSchema {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? schemaVersion
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? launchAtLogin
        tidyOnLaunch = try c.decodeIfPresent(Bool.self, forKey: .tidyOnLaunch) ?? tidyOnLaunch
        menuBarResident = try c.decodeIfPresent(Bool.self, forKey: .menuBarResident) ?? menuBarResident
        desktopShelfEnabled = try c.decodeIfPresent(Bool.self, forKey: .desktopShelfEnabled) ?? desktopShelfEnabled
        desktopShelfLayout = try c.decodeIfPresent(ShelfLayoutOption.self, forKey: .desktopShelfLayout) ?? desktopShelfLayout
        desktopShelfLabels = try c.decodeIfPresent(Bool.self, forKey: .desktopShelfLabels) ?? desktopShelfLabels
        desktopDanceLabels = try c.decodeIfPresent(Bool.self, forKey: .desktopDanceLabels) ?? desktopDanceLabels   // §9.19
        desktopShelfShowAll = try c.decodeIfPresent(Bool.self, forKey: .desktopShelfShowAll) ?? desktopShelfShowAll
        desktopMotionEnabled = try c.decodeIfPresent(Bool.self, forKey: .desktopMotionEnabled) ?? desktopMotionEnabled
        desktopMotionIntensity = try c.decodeIfPresent(MotionIntensity.self, forKey: .desktopMotionIntensity) ?? desktopMotionIntensity
        desktopPresentation = try c.decodeIfPresent(String.self, forKey: .desktopPresentation) ?? desktopPresentation
        desktopDanceMode = try c.decodeIfPresent(String.self, forKey: .desktopDanceMode) ?? desktopDanceMode
        desktopDanceAmplitude = try c.decodeIfPresent(Double.self, forKey: .desktopDanceAmplitude) ?? desktopDanceAmplitude
        desktopDanceSpeed = try c.decodeIfPresent(Double.self, forKey: .desktopDanceSpeed) ?? desktopDanceSpeed
        desktopDanceIconSize = try c.decodeIfPresent(Double.self, forKey: .desktopDanceIconSize) ?? desktopDanceIconSize
        desktopDanceIconCount = try c.decodeIfPresent(Int.self, forKey: .desktopDanceIconCount) ?? desktopDanceIconCount
        desktopSnakePlay = try c.decodeIfPresent(String.self, forKey: .desktopSnakePlay) ?? desktopSnakePlay
        desktopGameMode = try c.decodeIfPresent(String.self, forKey: .desktopGameMode) ?? desktopGameMode
        interfaceLanguage = try c.decodeIfPresent(InterfaceLanguage.self, forKey: .interfaceLanguage) ?? interfaceLanguage
        displayMode = try c.decodeIfPresent(DisplayMode.self, forKey: .displayMode) ?? displayMode
        layoutMode = try c.decodeIfPresent(LayoutModeOption.self, forKey: .layoutMode) ?? layoutMode
        transitionEffect = try c.decodeIfPresent(TransitionOption.self, forKey: .transitionEffect) ?? transitionEffect
        iconSize = try c.decodeIfPresent(IconSizeOption.self, forKey: .iconSize) ?? iconSize
        backgroundDim = try c.decodeIfPresent(Double.self, forKey: .backgroundDim) ?? backgroundDim
        backgroundBlur = try c.decodeIfPresent(BackgroundBlurOption.self, forKey: .backgroundBlur) ?? backgroundBlur
        experimentalIconFlyIn = try c.decodeIfPresent(Bool.self, forKey: .experimentalIconFlyIn) ?? experimentalIconFlyIn
        launcherKeyCode = try c.decodeIfPresent(Int.self, forKey: .launcherKeyCode) ?? launcherKeyCode
        launcherModifiers = try c.decodeIfPresent(Int.self, forKey: .launcherModifiers) ?? launcherModifiers
        tidyKeyCode = try c.decodeIfPresent(Int.self, forKey: .tidyKeyCode) ?? tidyKeyCode
        tidyModifiers = try c.decodeIfPresent(Int.self, forKey: .tidyModifiers) ?? tidyModifiers
        multiScreenMode = try c.decodeIfPresent(MultiScreenMode.self, forKey: .multiScreenMode) ?? multiScreenMode
    }
}

// MARK: 设置中心

final class SettingsCenter {

    static let shared = SettingsCenter()

    /// 即改即生效的通知（订阅方：PanelController 外观重排、main 热键重注册/菜单栏显隐）
    static let changedNotification = Notification.Name("deskHushSettingsChanged")

    private(set) var schema: SettingsSchema

    private let defaults = AppDefaults.standard
    private static let storageKey = "settings"
    private static let legacyHiddenKey = "hiddenKeys"   // M1 直存 UserDefaults 的隐藏列表，首次启动迁移

    private init() {
        if let data = defaults.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode(SettingsSchema.self, from: data) {
            schema = decoded
        } else {
            schema = SettingsSchema()
        }
        // 隐藏列表独立存取（M1 兼容；高频小改动，不整包重写 schema）
        if defaults.object(forKey: Self.legacyHiddenKey) == nil {
            defaults.set([String](), forKey: Self.legacyHiddenKey)
        }
    }

    // 隐藏列表（M1 兼容：独立键存储）
    var hiddenKeys: [String] {
        get { defaults.stringArray(forKey: Self.legacyHiddenKey) ?? [] }
        set { defaults.set(newValue, forKey: Self.legacyHiddenKey) }
    }

    func addHidden(key: String) {
        var keys = Set(hiddenKeys)
        keys.insert(key)
        hiddenKeys = Array(keys)
    }

    func restoreHidden(keys: [String]) {
        let removed = Set(keys)
        hiddenKeys = hiddenKeys.filter { !removed.contains($0) }
    }

    /// 即改即存 + 广播
    func update(_ mutate: (inout SettingsSchema) -> Void) {
        mutate(&schema)
        schema.schemaVersion = SettingsSchema.currentVersion
        if let data = try? JSONEncoder().encode(schema) {
            defaults.set(data, forKey: Self.storageKey)
        }
        NotificationCenter.default.post(name: Self.changedNotification, object: nil)
    }

    // MARK: 开机启动（SMAppService，macOS 13+）

    func applyLaunchAtLogin() {
        let service = SMAppService.mainApp
        switch service.status {
        case .enabled:
            if !schema.launchAtLogin { try? service.unregister() }
        case .notRegistered, .notFound:
            if schema.launchAtLogin { try? service.register() }
        case .requiresApproval:
            // 用户需在系统设置里批准；打开对应设置页
            if schema.launchAtLogin { SMAppService.openSystemSettingsLoginItems() }
        @unknown default:
            break
        }
    }

    // MARK: 内容过滤（纯函数，自检可直接断言）

    static func filtered(_ entries: [Entry], mode: DisplayMode) -> [Entry] {
        switch mode {
        case .all: return entries
        case .appsOnly: return entries.filter { $0.kind == .app }
        case .filesOnly: return entries.filter { $0.kind == .desktopFile }
        }
    }

    func filter(entries: [Entry]) -> [Entry] {
        Self.filtered(entries, mode: schema.displayMode)
    }

    // MARK: 热键显示名（录制控件用）

    static func displayName(keyCode: Int, modifiers: Int) -> String {
        var parts: [String] = []
        if modifiers & Int(controlKey) != 0 { parts.append("Ctrl") }
        if modifiers & Int(optionKey) != 0 { parts.append("Option") }
        if modifiers & Int(shiftKey) != 0 { parts.append("Shift") }
        if modifiers & Int(cmdKey) != 0 { parts.append("Cmd") }
        parts.append(keyLabel(keyCode))
        return parts.joined(separator: "+")
    }

    private static func keyLabel(_ keyCode: Int) -> String {
        let named: [(Int, String)] = [
            (Int(kVK_F1), "F1"), (Int(kVK_F2), "F2"), (Int(kVK_F3), "F3"), (Int(kVK_F4), "F4"),
            (Int(kVK_F5), "F5"), (Int(kVK_F6), "F6"), (Int(kVK_F7), "F7"), (Int(kVK_F8), "F8"),
            (Int(kVK_F9), "F9"), (Int(kVK_F10), "F10"), (Int(kVK_F11), "F11"), (Int(kVK_F12), "F12"),
            (Int(kVK_Space), "Space"), (Int(kVK_Tab), "Tab"), (Int(kVK_Return), "Return"),
            (Int(kVK_Escape), "Esc"), (Int(kVK_Delete), "⌫"),
            (Int(kVK_LeftArrow), "←"), (Int(kVK_RightArrow), "→"), (Int(kVK_DownArrow), "↓"), (Int(kVK_UpArrow), "↑"),
            (Int(kVK_ANSI_A), "A"), (Int(kVK_ANSI_B), "B"), (Int(kVK_ANSI_C), "C"), (Int(kVK_ANSI_D), "D"),
            (Int(kVK_ANSI_E), "E"), (Int(kVK_ANSI_F), "F"), (Int(kVK_ANSI_G), "G"), (Int(kVK_ANSI_H), "H"),
            (Int(kVK_ANSI_I), "I"), (Int(kVK_ANSI_J), "J"), (Int(kVK_ANSI_K), "K"), (Int(kVK_ANSI_L), "L"),
            (Int(kVK_ANSI_M), "M"), (Int(kVK_ANSI_N), "N"), (Int(kVK_ANSI_O), "O"), (Int(kVK_ANSI_P), "P"),
            (Int(kVK_ANSI_Q), "Q"), (Int(kVK_ANSI_R), "R"), (Int(kVK_ANSI_S), "S"), (Int(kVK_ANSI_T), "T"),
            (Int(kVK_ANSI_U), "U"), (Int(kVK_ANSI_V), "V"), (Int(kVK_ANSI_W), "W"), (Int(kVK_ANSI_X), "X"),
            (Int(kVK_ANSI_Y), "Y"), (Int(kVK_ANSI_Z), "Z"),
        ]
        for (code, name) in named where code == keyCode { return name }
        // F13+ 等私有 Unicode 区段（NSEvent charactersIgnoringModifiers 返回 \u{F704} 起 = F1）
        if keyCode >= Int(kVK_F13), keyCode <= Int(kVK_F19) { return "F\(keyCode - Int(kVK_F13) + 13)" }
        return "Key(0x\(String(keyCode, radix: 16)))"
    }

    /// NSEvent 修饰键 → Carbon 修饰键位
    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var carbon: UInt32 = 0
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }
        if flags.contains(.option) { carbon |= UInt32(optionKey) }
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
        return carbon
    }
}

// MARK: - 设置窗口（菜单栏 → 设置…）

final class SettingsWindowController: NSWindowController {

    /// §9.11：滚动页文档容器——flipped 使原点在左上角，内容自上而下（普通 NSView 会沉底）
    private final class FlippedDocView: NSView {
        override var isFlipped: Bool { true }
    }

    static let shared = SettingsWindowController()

    private var hiddenRows: [String] = []
    private var hiddenTable: NSTableView?
    private var desktopRows: [String] = []
    private var desktopTable: NSTableView?
    private var rescanButton: NSButton?
    /// 舞动滑杆数值标签（§9.5：key → 标签，拖动实时更新）
    private var danceSliderLabels: [String: NSTextField] = [:]
    // §9.7：桌面页级联行引用（key: layout/danceMode/snakePlay/iconSize/iconCount/amplitude/speed/controls）
    private var cascadeRows: [String: (sep: NSView, row: NSView)] = [:]

    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 520),
            // §9.16：miniaturizable 补齐标准三色灯（黄键可用，绿键随固定尺寸置灰——与其他 Mac 应用一致）
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "DeskHush 设置"
        window.isReleasedWhenClosed = false
        window.center()
        self.init(window: window)
        let root = makeSidebar()
        window.contentView = root
        // 关键：contentView 用约束锁尺寸。否则窗口首布局会把 frame 重算成子树 fittingSize
        // （实测缩成 863×77），导致设置窗只剩一条。
        root.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: 640),
            root.heightAnchor.constraint(equalToConstant: 520),
        ])
        print("[debug] after contentView: \(window.frame)")
        NotificationCenter.default.addObserver(
            self, selector: #selector(settingsChanged),
            name: SettingsCenter.changedNotification, object: nil
        )
    }

    func show() {
        refreshHiddenTable()
        // 启动台面板（level 10）打开时，设置窗口必须浮在其上，否则被盖住要收起启动台才能看到
        if PanelController.shared.isVisible {
            window?.level = NSWindow.Level(rawValue: 11)
        } else {
            window?.level = .normal
        }
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    // MARK: 左侧导航（tech-design §9.2，对齐 Windows §8.25 Win11 设置风：左栏 172pt + 右内容区，
    //       窗口 640×520 固定，页面套 NSScrollView 超高滚动——取代旧 NSTabView 顶部页签）

    private var pages: [NSScrollView] = []
    private var navWraps: [NSView] = []
    private var navBars: [NSView] = []

    private func makeSidebar() -> NSView {
        // §9.13：重建（一键复原 rebuildAllControls）语义 = 全量替换——状态数组必须清空，
        // 否则 pages 含新旧两套 scroll，showPage 显形的是已脱离窗口层级的旧页 → 右侧空白
        pages = []
        navWraps = []
        navBars = []
        danceSliderLabels = [:]
        let root = NSView()

        // 左导航栏
        let nav = NSView()
        nav.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(nav)

        let appTitle = label("DeskHush")
        appTitle.font = .systemFont(ofSize: 15, weight: .semibold)
        appTitle.translatesAutoresizingMaskIntoConstraints = false
        nav.addSubview(appTitle)

        let titles = ["通用", "桌面", "启动台", "快捷键", "关于"]
        var previous: NSView?
        for (i, t) in titles.enumerated() {
            let (wrap, bar) = makeNavItem(title: t, index: i)
            nav.addSubview(wrap)
            NSLayoutConstraint.activate([
                wrap.leadingAnchor.constraint(equalTo: nav.leadingAnchor, constant: 12),
                wrap.trailingAnchor.constraint(equalTo: nav.trailingAnchor, constant: -12),
                wrap.heightAnchor.constraint(equalToConstant: 32),
            ])
            if let p = previous {
                wrap.topAnchor.constraint(equalTo: p.bottomAnchor, constant: 4).isActive = true
            } else {
                wrap.topAnchor.constraint(equalTo: appTitle.bottomAnchor, constant: 14).isActive = true
            }
            previous = wrap
            navWraps.append(wrap)
            navBars.append(bar)
        }
        NSLayoutConstraint.activate([
            appTitle.leadingAnchor.constraint(equalTo: nav.leadingAnchor, constant: 16),
            appTitle.topAnchor.constraint(equalTo: nav.topAnchor, constant: 16),
        ])

        // 右内容区：每页一个 scroll（预建，切换 isHidden 保持表单状态）
        let builders: [() -> NSView] = [buildGeneralTab, buildDesktopTab, buildLauncherTab, buildHotkeysTab, buildAboutTab]
        let host = NSView()
        host.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(host)
        for build in builders {
            // §9.11：文档容器必须 flipped——非 flipped 的 documentView 在 NSScrollView 里
            // 以左下角为原点，内容短于视口时沉底显示（顶部空一片）
            let doc = FlippedDocView()
            doc.translatesAutoresizingMaskIntoConstraints = false
            pinStack([build()], into: doc)
            let scroll = NSScrollView()
            scroll.documentView = doc
            scroll.hasVerticalScroller = true
            scroll.drawsBackground = false
            scroll.translatesAutoresizingMaskIntoConstraints = false
            host.addSubview(scroll)
            NSLayoutConstraint.activate([
                scroll.topAnchor.constraint(equalTo: host.topAnchor),
                scroll.bottomAnchor.constraint(equalTo: host.bottomAnchor),
                scroll.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                scroll.trailingAnchor.constraint(equalTo: host.trailingAnchor),
                // 自适配 documentView：顶/宽 required 锚视口；底锚低优先级（内容短→填满视口，
                // 内容长→内容链 required 赢过底锚 → documentView 被撑高出现滚动）
                doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
                doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
                doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            ])
            let lowBottom = doc.bottomAnchor.constraint(equalTo: scroll.contentView.bottomAnchor)
            lowBottom.priority = NSLayoutConstraint.Priority(250)   // 内容链 required 会赢过它 → 滚动
            lowBottom.isActive = true
            scroll.isHidden = !pages.isEmpty
            pages.append(scroll)
        }
        NSLayoutConstraint.activate([
            nav.topAnchor.constraint(equalTo: root.topAnchor),
            nav.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            nav.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            nav.widthAnchor.constraint(equalToConstant: 172),
            host.topAnchor.constraint(equalTo: root.topAnchor),
            host.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            host.leadingAnchor.constraint(equalTo: nav.trailingAnchor),
            host.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        ])

        // 导航与内容区之间的分隔线
        let sep = NSBox()
        sep.boxType = .separator
        sep.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(sep)
        NSLayoutConstraint.activate([
            sep.leadingAnchor.constraint(equalTo: nav.trailingAnchor),
            sep.topAnchor.constraint(equalTo: root.topAnchor),
            sep.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])

        showPage(0)
        return root
    }

    /// 导航项（hover 浅灰 / 选中白底圆角 + 左侧强调条；AppKit 事件必须由 NSView 子类承接）
    private final class NavItemView: NSView {
        var onSelect: (() -> Void)?
        var isSelected = false { didSet { applyState(hovering: hovering) } }
        private var hovering = false { didSet { applyState(hovering: hovering) } }
        let bar = NSView()

        init(title: String) {
            super.init(frame: .zero)
            // frame 式 init 默认 translates=true → 引擎生成 required 的 width/height==0
            // 自适应约束，压掉外部的 leading/trailing/height 锚点约束（实测导航项 0×0 隐身）
            translatesAutoresizingMaskIntoConstraints = false
            wantsLayer = true
            layer?.cornerRadius = 6
            bar.wantsLayer = true
            bar.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            bar.layer?.cornerRadius = 1.5
            bar.isHidden = true
            bar.translatesAutoresizingMaskIntoConstraints = false
            addSubview(bar)
            let lb = NSTextField(labelWithString: title)
            lb.font = .systemFont(ofSize: 13)
            lb.translatesAutoresizingMaskIntoConstraints = false
            addSubview(lb)
            NSLayoutConstraint.activate([
                bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
                bar.centerYAnchor.constraint(equalTo: centerYAnchor),
                bar.widthAnchor.constraint(equalToConstant: 3),
                bar.heightAnchor.constraint(equalToConstant: 18),
                lb.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
                lb.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        }

        required init?(coder: NSCoder) { fatalError("unsupported") }

        override func mouseDown(with event: NSEvent) { onSelect?() }
        override func mouseEntered(with event: NSEvent) { hovering = true }
        override func mouseExited(with event: NSEvent) { hovering = false }

        private func applyState(hovering: Bool) {
            bar.isHidden = !isSelected
            if isSelected {
                layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
            } else if hovering {
                layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
            }
        }
    }

    private func makeNavItem(title: String, index: Int) -> (wrap: NavItemView, bar: NSView) {
        let wrap = NavItemView(title: title)
        wrap.onSelect = { [weak self] in self?.showPage(index) }
        return (wrap, wrap.bar)
    }

    private func showPage(_ idx: Int) {
        for (i, p) in pages.enumerated() { p.isHidden = i != idx }
        for (i, wrap) in navWraps.enumerated() {
            (wrap as? NavItemView)?.isSelected = i == idx
        }
    }

    // MARK: 关于（tech-design §9.2，文案与 Windows Strings 同源）

    // MARK: 行结构（M4.6 重排：标题+副说明左侧堆叠左对齐，控件统一右对齐；tech-design §8.9）

    /// 分组小标题（自带上下留白）
    private func sectionHeader(_ text: String) -> NSView {
        let wrap = NSView()
        let h = label(text)
        h.font = .boldSystemFont(ofSize: 11)
        h.textColor = .secondaryLabelColor
        h.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(h)
        NSLayoutConstraint.activate([
            h.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 4),
            h.trailingAnchor.constraint(lessThanOrEqualTo: wrap.trailingAnchor, constant: -4),
            h.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 14),
            h.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -4),
        ])
        return wrap
    }

    /// 行间 0.5px 分隔线
    private func separator() -> NSView {
        let box = NSBox()
        box.boxType = .separator
        return box
    }

    /// 标准设置行：左侧「主标题 + 灰色副说明」堆叠（左对齐），右侧控件 trailing 对齐
    private func formRow(title: String, subtitle: String? = nil, control: NSView) -> NSView {
        let row = NSView()
        let titleField = label(title)
        titleField.font = .systemFont(ofSize: 13)
        titleField.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(titleField)
        var bottom: NSLayoutYAxisAnchor = titleField.bottomAnchor
        if let subtitle {
            let sub = label(subtitle)
            sub.font = .systemFont(ofSize: 11)
            sub.textColor = .secondaryLabelColor
            sub.lineBreakMode = .byWordWrapping
            sub.maximumNumberOfLines = 2
            sub.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(sub)
            NSLayoutConstraint.activate([
                sub.leadingAnchor.constraint(equalTo: titleField.leadingAnchor),
                sub.topAnchor.constraint(equalTo: titleField.bottomAnchor, constant: 2),
                sub.trailingAnchor.constraint(lessThanOrEqualTo: row.trailingAnchor, constant: -200),
            ])
            bottom = sub.bottomAnchor
        }
        row.addSubview(control)
        control.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            titleField.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 4),
            titleField.topAnchor.constraint(equalTo: row.topAnchor, constant: 7),
            control.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -4),
            control.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            control.leadingAnchor.constraint(greaterThanOrEqualTo: titleField.trailingAnchor, constant: 12),
            bottom.constraint(equalTo: row.bottomAnchor, constant: -7),
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
        ])
        return row
    }

    /// 页面底部小字说明（自动换行，随内容流动）
    private func footerNote(_ text: String) -> NSView {
        let wrap = NSView()
        let n = label(text)
        n.font = .systemFont(ofSize: 11)
        n.textColor = .secondaryLabelColor
        n.lineBreakMode = .byWordWrapping
        n.maximumNumberOfLines = 0
        n.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(n)
        NSLayoutConstraint.activate([
            n.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 4),
            n.trailingAnchor.constraint(lessThanOrEqualTo: wrap.trailingAnchor, constant: -4),
            n.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 14),
            n.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
        ])
        return wrap
    }

    /// 把行序列垂直串联（元素自带留白，间距 0），水平与容器边距对齐。
    /// 尾行 bottom pin 容器：documentView 高度由内容驱动（§9.2 页面套 NSScrollView 超高滚动）。
    private func pinStack(_ views: [NSView], into container: NSView, top: CGFloat = 16) {
        var previous: NSView?
        for view in views {
            container.addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 24),
                view.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -24),
            ])
            if let p = previous {
                view.topAnchor.constraint(equalTo: p.bottomAnchor).isActive = true
            } else {
                view.topAnchor.constraint(equalTo: container.topAnchor, constant: top).isActive = true
            }
            previous = view
        }
        if let last = previous {
            // required equal：documentView 高度 = 内容高（内容长→滚动，短→clipView 顶部对齐）
            last.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -16).isActive = true
        }
    }

    private func label(_ text: String) -> NSTextField {
        NSTextField(labelWithString: text)
    }

    // 开关 → keyPath 的关联对象键（keyPath 对象可挂 objc 关联引用）
    private static var switchKeyPathKey: UInt8 = 0

    private func switching(title: String, keyPath: WritableKeyPath<SettingsSchema, Bool>, action: (() -> Void)? = nil) -> NSButton {
        let button = NSButton(checkboxWithTitle: title, target: nil, action: nil)
        button.setButtonType(.switch)
        button.state = SettingsCenter.shared.schema[keyPath: keyPath] ? .on : .off
        button.target = self
        button.action = #selector(toggleChanged(_:))
        // 注意：不能用 keyPath._kvcKeyPathString 做 identifier——SettingsSchema 是纯 Swift
        // struct，该属性对 struct 恒返回 nil，identifier 恒为空 → toggleChanged 永远匹配不到
        // case（M2~M4.2 所有布尔开关静默失效的根因）。改为直接挂 keyPath 对象。
        objc_setAssociatedObject(button, &Self.switchKeyPathKey, keyPath, .OBJC_ASSOCIATION_RETAIN)
        return button
    }

    @objc private func toggleChanged(_ sender: NSButton) {
        guard let keyPath = objc_getAssociatedObject(sender, &Self.switchKeyPathKey)
                as? WritableKeyPath<SettingsSchema, Bool> else { return }
        let on = sender.state == .on
        SettingsCenter.shared.update { $0[keyPath: keyPath] = on }
    }

    private func popup(options: [(String, Bool)], selectedIndex: Int, action: Selector) -> NSPopUpButton {
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        for (title, available) in options {
            let item = NSMenuItem(title: available ? title : "\(title)（开发中）", action: nil, keyEquivalent: "")
            item.isEnabled = available
            popup.menu?.addItem(item)
        }
        popup.selectItem(at: selectedIndex)
        popup.target = self
        popup.action = action
        popup.widthAnchor.constraint(equalToConstant: 180).isActive = true
        return popup
    }

    // MARK: 关于（§9.2 对齐 Windows §8.26：hero + 字段行 + 版权）

    private func buildAboutTab() -> NSView {
        let container = NSView()
        let s = SettingsCenter.shared.schema

        // hero：应用名 + 标语 + 版本
        let name = label("DeskHush")
        name.font = .systemFont(ofSize: 24, weight: .bold)
        let tagline = label("让桌面安静下来")
        tagline.font = .systemFont(ofSize: 13)
        tagline.textColor = .secondaryLabelColor
        let version = label("版本 \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")")
        version.font = .systemFont(ofSize: 11)
        version.textColor = .secondaryLabelColor

        func fieldRow(_ title: String, value: String, link: Bool = false) -> NSView {
            let row = NSView()
            let t = label(title)
            t.font = .systemFont(ofSize: 12)
            t.textColor = .secondaryLabelColor
            t.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(t)
            let v: NSTextField
            if link {
                v = NSTextField(labelWithString: value)
                v.textColor = .linkColor
                let click = NSClickGestureRecognizer(target: self, action: #selector(aboutLinkClicked(_:)))
                v.addGestureRecognizer(click)
                objc_setAssociatedObject(v, &Self.aboutLinkKey, value, .OBJC_ASSOCIATION_RETAIN)
            } else {
                v = label(value)
                v.font = .systemFont(ofSize: 12)
            }
            v.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(v)
            NSLayoutConstraint.activate([
                t.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 4),
                t.topAnchor.constraint(equalTo: row.topAnchor, constant: 6),
                t.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -6),
                v.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 96),
                v.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            ])
            return row
        }

        let copyright = label("© 2026 Leanku · DeskHush")
        copyright.font = .systemFont(ofSize: 11)
        copyright.textColor = .tertiaryLabelColor

        pinStack([
            name,
            tagline,
            version,
            separator(),
            fieldRow("作者", value: "Leanku"),
            separator(),
            fieldRow("项目主页", value: "https://github.com/leanku/DeskHush", link: true),
            separator(),
            fieldRow("联系", value: "leanku@hotmail.com"),
            separator(),
            fieldRow("许可", value: "PolyForm Noncommercial 1.0.0"),
            separator(),
            copyright,
        ], into: container)
        _ = s
        return container
    }

    private static var aboutLinkKey: UInt8 = 0

    @objc private func aboutLinkClicked(_ g: NSClickGestureRecognizer) {
        guard let v = g.view as? NSTextField,
              let url = objc_getAssociatedObject(v, &Self.aboutLinkKey) as? String,
              let u = URL(string: url) else { return }
        NSWorkspace.shared.open(u)
    }

    // MARK: 通用（M4.6：启动常驻 + 语言 + 多屏并入；§9.2 一键复原）

    private func buildGeneralTab() -> NSView {
        let container = NSView()
        let launch = switching(title: "", keyPath: \.launchAtLogin)
        launch.target = self
        launch.action = #selector(launchAtLoginChanged(_:))
        let tidy = switching(title: "", keyPath: \.tidyOnLaunch)
        let resident = switching(title: "", keyPath: \.menuBarResident)
        let lang = popup(
            options: InterfaceLanguage.allCases.map { ($0.title, true) },
            selectedIndex: InterfaceLanguage.allCases.firstIndex(of: SettingsCenter.shared.schema.interfaceLanguage) ?? 0,
            action: #selector(languageChanged(_:))
        )
        let reset = NSButton(title: "复原默认配置", target: self, action: #selector(resetDefaultsClicked(_:)))
        reset.bezelStyle = .rounded
        pinStack([
            formRow(title: "开机启动", subtitle: "登录时自动运行 DeskHush", control: launch),
            separator(),
            formRow(title: "启动时收拢", subtitle: "打开 App（含开机自启）后直接进入收拢状态", control: tidy),
            separator(),
            formRow(title: "菜单栏图标", subtitle: "关闭后仅靠热键操作；重新打开 App 可回到设置", control: resident),
            separator(),
            formRow(title: "界面语言", subtitle: "菜单栏菜单与设置窗口的语言", control: lang),
            separator(),
            formRow(title: "一键复原", subtitle: "将所有设置恢复为默认值；桌面勾选清单与排列顺序保留", control: reset),
        ], into: container)
        return container
    }

    /// 一键复原（对齐 Windows m68z：确认框 → 写默认 schema → 全链刷新；
    /// 只复位 settings 整包——隐藏/勾选/排序/常用度等用户数据键不动，与 Windows 同语义）
    @objc private func resetDefaultsClicked(_ sender: NSButton) {
        let alert = NSAlert()
        alert.messageText = "复原默认配置"
        alert.informativeText = "将所有设置恢复为默认值？此操作不可撤销。"
        alert.addButton(withTitle: "复原")
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: window!) { resp in
            guard resp == .alertFirstButtonReturn else { return }
            SettingsCenter.shared.update { $0 = SettingsSchema() }
            self.rebuildAllControls()
        }
    }

    /// 复原后重建全部页面控件（表单值与 schema 对齐）
    private func rebuildAllControls() {
        window?.contentView = makeSidebar()
    }

    // MARK: 桌面（M4.6：钉选层 + 动效归位独立页签，原挤在通用页的「桌面显示」组整体迁入）

    private func buildDesktopTab() -> NSView {
        let container = NSView()
        let s = SettingsCenter.shared.schema
        let shelf = switching(title: "", keyPath: \.desktopShelfEnabled)
        let shelfShowAll = switching(title: "", keyPath: \.desktopShelfShowAll)
        let shelfLayout = popup(
            options: ShelfLayoutOption.allCases.map { ($0.title, true) },
            selectedIndex: ShelfLayoutOption.allCases.firstIndex(of: s.desktopShelfLayout) ?? 0,
            action: #selector(shelfLayoutChanged(_:))
        )
        let shelfLabels = switching(title: "", keyPath: \.desktopShelfLabels)
        let danceLabels = switching(title: "", keyPath: \.desktopDanceLabels)   // §9.19 跳舞/游戏独立开关（默认关）
        // 桌面呈现（§9.7 对齐 Windows 文案）：静态排列 / 跳舞 / 游戏
        let presentation = popup(
            options: [("静态排列", true), ("跳舞", true), ("游戏", true)],
            selectedIndex: ["layout", "dance", "game"].firstIndex(of: s.desktopPresentation) ?? 0,
            action: #selector(presentationChanged(_:))
        )
        let danceMode = popup(
            options: [("列队", true), ("人浪", true), ("机械舞", true), ("闪身步", true)],
            selectedIndex: DanceModes.knownKeys.firstIndex(of: s.desktopDanceMode) ?? 0,
            action: #selector(danceModeChanged(_:))
        )
        // §9.6：贪吃蛇操作方式（仅游戏呈现时显示；文案对齐 Windows Snake.PlayAI=自由演示）
        let snakePlay = popup(
            options: [("自由演示", true), ("自己玩", true)],
            selectedIndex: s.desktopSnakePlay == "human" ? 1 : 0,
            action: #selector(snakePlayChanged(_:))
        )
        // §9.25：游戏选择下拉（v2 口子正式落地；仅游戏呈现时显示）
        let gameMode = popup(
            options: [("贪吃蛇", true), ("俄罗斯方块", true)],
            selectedIndex: ["snake", "tetris"].firstIndex(of: s.desktopGameMode) ?? 0,
            action: #selector(gameModeChanged(_:))
        )
        // §9.5：滑杆右侧数值标签——只看进度条读不出当前值（0=全部 特殊态更无法识别）
        func danceSlider(_ value: Double, _ min: Double, _ max: Double, _ action: Selector, key: String, integer: Bool = false) -> NSView {
            let sl = NSSlider(value: value, minValue: min, maxValue: max, target: self, action: action)
            sl.widthAnchor.constraint(equalToConstant: 180).isActive = true
            let label = NSTextField(labelWithString: Self.danceSliderText(value, integer: integer))
            label.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            label.textColor = .secondaryLabelColor
            danceSliderLabels[key] = label
            let stack = NSStackView(views: [sl, label])
            stack.orientation = .horizontal
            stack.spacing = 6
            return stack
        }
        let amplitude = danceSlider(s.desktopDanceAmplitude, 0.5, 2.0, #selector(danceAmplitudeChanged(_:)), key: "amplitude")
        let speed = danceSlider(s.desktopDanceSpeed, 0.5, 2.0, #selector(danceSpeedChanged(_:)), key: "speed")
        let danceIconSize = danceSlider(s.desktopDanceIconSize, 0.5, 2.0, #selector(danceIconSizeChanged(_:)), key: "iconSize")
        let danceIconCount = danceSlider(Double(s.desktopDanceIconCount), 0, 96, #selector(danceIconCountChanged(_:)), key: "iconCount", integer: true)
        let pause = NSButton(title: DanceSession.paused ? "继续" : "暂停", target: self, action: #selector(dancePauseClicked(_:)))
        pause.bezelStyle = .rounded
        let restore = NSButton(title: "还原", target: self, action: #selector(danceRestoreClicked(_:)))
        restore.bezelStyle = .rounded
        let danceControls = NSStackView(views: [pause, restore])
        danceControls.orientation = .horizontal
        danceControls.spacing = 8
        // §9.7：级联行（行+前方分隔线成对引用，随呈现切换可见性，对齐 Windows UpdateCascade）
        func cascadeRow(_ key: String, _ title: String, _ control: NSView) -> [NSView] {
            let sep = separator()
            let row = formRow(title: title, control: control)
            cascadeRows[key] = (sep: sep, row: row)
            return [sep, row]
        }
        var rows: [NSView] = [
            formRow(title: "收拢时显示钉选条目", control: shelf),
            separator(),
            formRow(title: "静态排列显示名称", control: shelfLabels),
            separator(),
            formRow(title: "跳舞/游戏显示名称", control: danceLabels),   // §9.19 分离双开关
            separator(),
            formRow(title: "显示全部应用与文件", control: shelfShowAll),
            separator(),
            formRow(title: "桌面呈现", control: presentation),
        ]
        rows += cascadeRow("layout", "桌面排列", shelfLayout)
        rows += cascadeRow("danceMode", "舞动作", danceMode)
        rows += cascadeRow("gameMode", "游戏选择", gameMode)
        rows += cascadeRow("snakePlay", "操作方式", snakePlay)
        rows += cascadeRow("iconSize", "图标大小", danceIconSize)
        rows += cascadeRow("iconCount", "图标个数", danceIconCount)
        rows += cascadeRow("amplitude", "幅度", amplitude)
        rows += cascadeRow("speed", "速度", speed)
        rows += cascadeRow("controls", "", danceControls)
        pinStack(rows, into: container)
        updateCascadeRows(presentation: s.desktopPresentation)
        return container
    }

    @objc private func launchAtLoginChanged(_ sender: NSButton) {
        SettingsCenter.shared.update { $0.launchAtLogin = sender.state == .on }
        SettingsCenter.shared.applyLaunchAtLogin()
    }

    @objc private func languageChanged(_ sender: NSPopUpButton) {
        let lang = InterfaceLanguage.allCases[sender.indexOfSelectedItem]
        SettingsCenter.shared.update { $0.interfaceLanguage = lang }
    }

    @objc private func presentationChanged(_ sender: NSPopUpButton) {
        let values = ["layout", "dance", "game"]
        let value = values[sender.indexOfSelectedItem]
        SettingsCenter.shared.update { $0.desktopPresentation = value }
        updateCascadeRows(presentation: value)
    }

    @objc private func snakePlayChanged(_ sender: NSPopUpButton) {
        SettingsCenter.shared.update { $0.desktopSnakePlay = sender.indexOfSelectedItem == 1 ? "human" : "ai" }
    }

    @objc private func gameModeChanged(_ sender: NSPopUpButton) {
        let key = ["snake", "tetris"][sender.indexOfSelectedItem]
        SettingsCenter.shared.update { $0.desktopGameMode = key }
    }

    /// §9.7：级联对齐 Windows UpdateCascade——
    /// 静态排列 = 只显示排列；跳舞 = 舞动作/幅度/速度/图标大小/个数/控制；
    /// 游戏 = 游戏选择/操作方式/速度/图标大小/个数/控制（隐藏舞动作与幅度）
    private func updateCascadeRows(presentation: String) {
        let isDance = presentation == "dance"
        let danceLike = isDance || presentation == "game"
        func setRow(_ key: String, _ visible: Bool) {
            guard let pair = cascadeRows[key] else { return }
            pair.sep.isHidden = !visible
            pair.row.isHidden = !visible
        }
        setRow("layout", !danceLike)
        setRow("danceMode", isDance)
        setRow("gameMode", presentation == "game")
        setRow("snakePlay", presentation == "game")
        setRow("iconSize", danceLike)
        setRow("iconCount", danceLike)
        setRow("amplitude", isDance)
        setRow("speed", danceLike)
        setRow("controls", danceLike)
    }

    @objc private func danceModeChanged(_ sender: NSPopUpButton) {
        let key = DanceModes.knownKeys[sender.indexOfSelectedItem]
        SettingsCenter.shared.update { $0.desktopDanceMode = key }
    }

    @objc private func danceAmplitudeChanged(_ sender: NSSlider) {
        SettingsCenter.shared.update { $0.desktopDanceAmplitude = sender.doubleValue }
        refreshDanceSliderLabel("amplitude", value: sender.doubleValue)
    }

    @objc private func danceSpeedChanged(_ sender: NSSlider) {
        SettingsCenter.shared.update { $0.desktopDanceSpeed = sender.doubleValue }
        refreshDanceSliderLabel("speed", value: sender.doubleValue)
    }

    @objc private func danceIconSizeChanged(_ sender: NSSlider) {
        SettingsCenter.shared.update { $0.desktopDanceIconSize = sender.doubleValue }
        refreshDanceSliderLabel("iconSize", value: sender.doubleValue)
    }

    @objc private func danceIconCountChanged(_ sender: NSSlider) {
        SettingsCenter.shared.update { $0.desktopDanceIconCount = Int(sender.doubleValue) }
        refreshDanceSliderLabel("iconCount", value: sender.doubleValue, integer: true)
    }

    /// §9.5：滑杆数值文案——个数 0 显示「全部」，整数项取整，其余一位小数
    private static func danceSliderText(_ value: Double, integer: Bool = false) -> String {
        if integer { return value < 1 ? "全部" : "\(Int(value.rounded()))" }
        return String(format: "%.1f", value)
    }

    private func refreshDanceSliderLabel(_ key: String, value: Double, integer: Bool = false) {
        danceSliderLabels[key]?.stringValue = Self.danceSliderText(value, integer: integer)
    }

    @objc private func dancePauseClicked(_ sender: NSButton) {
        DanceSession.paused.toggle()
        sender.title = DanceSession.paused ? "继续" : "暂停"
        // 各屏引擎实时读取 paused（1s 遮挡轮询兜底），广播设置变更让引擎即时响应
        NotificationCenter.default.post(name: SettingsCenter.changedNotification, object: nil)
    }

    @objc private func danceRestoreClicked(_ sender: NSButton) {
        NotificationCenter.default.post(name: DanceSession.resetNotification, object: nil)
    }

    @objc private func shelfLayoutChanged(_ sender: NSPopUpButton) {
        let option = ShelfLayoutOption.allCases[sender.indexOfSelectedItem]
        SettingsCenter.shared.update { $0.desktopShelfLayout = option }
    }

    // MARK: 启动台（M4.6：原「内容」+「外观」两页合并）

    private func buildLauncherTab() -> NSView {
        let container = NSView()
        let s = SettingsCenter.shared.schema
        let mode = popup(
            options: DisplayMode.allCases.map { ($0.title, true) },
            selectedIndex: DisplayMode.allCases.firstIndex(of: s.displayMode) ?? 0,
            action: #selector(displayModeChanged(_:))
        )
        let layout = popup(
            options: LayoutModeOption.allCases.map { ($0.title, true) },
            selectedIndex: LayoutModeOption.allCases.firstIndex(of: s.layoutMode) ?? 0,
            action: #selector(layoutModeChanged(_:))
        )
        let transition = popup(
            options: TransitionOption.allCases.map { ($0.title, true) },
            selectedIndex: TransitionOption.allCases.firstIndex(of: s.transitionEffect) ?? 0,
            action: #selector(transitionChanged(_:))
        )
        let iconSize = popup(
            options: IconSizeOption.allCases.map { ($0.title, true) },
            selectedIndex: IconSizeOption.allCases.firstIndex(of: s.iconSize) ?? 1,
            action: #selector(iconSizeChanged(_:))
        )
        let dim = NSSlider(value: s.backgroundDim, minValue: 0, maxValue: 0.40, target: self, action: #selector(dimChanged(_:)))
        dim.widthAnchor.constraint(equalToConstant: 180).isActive = true
        let blur = popup(
            options: BackgroundBlurOption.allCases.map { ($0.title, true) },
            selectedIndex: BackgroundBlurOption.allCases.firstIndex(of: s.backgroundBlur) ?? 1,
            action: #selector(blurChanged(_:))
        )
        let flyIn = switching(title: "", keyPath: \.experimentalIconFlyIn)
        let rescan = NSButton(title: "重新扫描", target: self, action: #selector(rescanClicked(_:)))
        rescan.bezelStyle = .rounded
        rescanButton = rescan

        // 已隐藏条目列表
        let hiddenLabel = label("已隐藏条目（双击恢复）：")
        let table = NSTableView()
        table.headerView = nil
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("hidden"))
        table.addTableColumn(column)
        table.dataSource = self
        table.delegate = self
        table.doubleAction = #selector(hiddenRowDoubleClicked(_:))
        table.target = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: 100).isActive = true
        hiddenTable = table

        // 桌面显示条目列表（tech-design §8.6：收拢时保持桌面显示的列表，双击恢复收起）
        let desktopLabel = label("桌面显示条目（收拢时保持可见，双击恢复收起）：")
        let desktopTable = NSTableView()
        desktopTable.headerView = nil
        desktopTable.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("desktopVisible")))
        desktopTable.dataSource = self
        desktopTable.delegate = self
        desktopTable.doubleAction = #selector(desktopRowDoubleClicked(_:))
        desktopTable.target = self
        let desktopScroll = NSScrollView()
        desktopScroll.documentView = desktopTable
        desktopScroll.hasVerticalScroller = true
        desktopScroll.borderType = .bezelBorder
        desktopScroll.translatesAutoresizingMaskIntoConstraints = false
        desktopScroll.heightAnchor.constraint(equalToConstant: 100).isActive = true
        self.desktopTable = desktopTable

        pinStack([
            sectionHeader("显示与外观"),
            formRow(title: "显示模式", subtitle: "决定启动台网格与搜索范围", control: mode),
            separator(),
            formRow(title: "排列模式", control: layout),
            separator(),
            formRow(title: "过渡效果", subtitle: "系统开启「减少动效」时自动退化", control: transition),
            separator(),
            formRow(title: "图标大小", control: iconSize),
            separator(),
            formRow(title: "背景压暗", control: dim),
            separator(),
            formRow(title: "背景模糊", subtitle: "壁纸高斯模糊半径（轻 / 中 / 重）", control: blur),
            separator(),
            formRow(title: "图标飞入", subtitle: "实验性：呼出时图标从屏缘飞入落位", control: flyIn),
            sectionHeader("条目管理"),
            formRow(title: "重新扫描", subtitle: "立即重扫应用与桌面文件", control: rescan),
            hiddenLabel,
            scroll,
            desktopLabel,
            desktopScroll,
        ], into: container)
        refreshLists()
        return container
    }

    @objc private func displayModeChanged(_ sender: NSPopUpButton) {
        let mode = DisplayMode.allCases[sender.indexOfSelectedItem]
        SettingsCenter.shared.update { $0.displayMode = mode }
    }

    @objc private func rescanClicked(_ sender: NSButton) {
        sender.isEnabled = false
        sender.title = "扫描中…"
        AppIndex.load(force: true) { [weak self] in   // §9.20 M3：手动重扫不受节流
            PanelController.shared.reloadGridPublic()
            sender.isEnabled = true
            sender.title = "重新扫描"
            _ = self
        }
    }

    private func refreshHiddenTable() {
        let hidden = SettingsCenter.shared.hiddenKeys
        let byKey = Dictionary(uniqueKeysWithValues: AppIndex.entries.map { ($0.hiddenKey, $0.name) })
        hiddenRows = hidden.map { byKey[$0] ?? "（已不存在的条目）\($0)" }
        hiddenTable?.reloadData()
        desktopRows = DesktopVisibleStore.keys.map { byKey[$0] ?? "（已不存在的条目）\($0)" }
        desktopTable?.reloadData()
    }

    /// 两张列表统一刷新入口（buildContentTab 调用）
    private func refreshLists() {
        refreshHiddenTable()
    }

    @objc private func hiddenRowDoubleClicked(_ sender: AnyObject) {
        guard let table = hiddenTable, table.selectedRow >= 0, table.selectedRow < hiddenRows.count else { return }
        restoreHidden(at: table.selectedRow)
    }

    private func restoreHidden(at index: Int) {
        let keys = SettingsCenter.shared.hiddenKeys
        guard index < keys.count else { return }
        SettingsCenter.shared.restoreHidden(keys: [keys[index]])
        refreshHiddenTable()
        PanelController.shared.reloadGridPublic()
    }

    /// 桌面显示条目双击 → 恢复收起
    @objc private func desktopRowDoubleClicked(_ sender: AnyObject) {
        guard let table = desktopTable, table.selectedRow >= 0, table.selectedRow < desktopRows.count else { return }
        let keys = DesktopVisibleStore.keys
        guard table.selectedRow < keys.count else { return }
        DesktopVisibleStore.remove(key: keys[table.selectedRow])
        refreshHiddenTable()
    }

    // MARK: 快捷键

    private func buildHotkeysTab() -> NSView {
        let container = NSView()
        let launcher = RecordKeyView(role: .launcher)
        let tidy = RecordKeyView(role: .tidy)
        pinStack([
            formRow(title: "启动台热键", subtitle: "呼出 / 收起启动台", control: launcher),
            separator(),
            formRow(title: "收拢开关热键", subtitle: "收起或展开桌面", control: tidy),
            footerNote("点击录制框后按下新组合键即可录入；按 Esc 取消；不允许无修饰键的单键。"),
        ], into: container)
        return container
    }

    @objc private func layoutModeChanged(_ sender: NSPopUpButton) {
        let mode = LayoutModeOption.allCases[sender.indexOfSelectedItem]
        SettingsCenter.shared.update { $0.layoutMode = mode }
    }

    @objc private func transitionChanged(_ sender: NSPopUpButton) {
        let option = TransitionOption.allCases[sender.indexOfSelectedItem]
        SettingsCenter.shared.update { $0.transitionEffect = option }
    }

    @objc private func iconSizeChanged(_ sender: NSPopUpButton) {
        let size = IconSizeOption.allCases[sender.indexOfSelectedItem]
        SettingsCenter.shared.update { $0.iconSize = size }
    }

    @objc private func dimChanged(_ sender: NSSlider) {
        SettingsCenter.shared.update { $0.backgroundDim = sender.doubleValue }
    }

    @objc private func blurChanged(_ sender: NSPopUpButton) {
        let blur = BackgroundBlurOption.allCases[sender.indexOfSelectedItem]
        SettingsCenter.shared.update { $0.backgroundBlur = blur }
    }

    @objc private func settingsChanged() {
        refreshHiddenTable()
    }
}

// MARK: 列表数据源（已隐藏条目 + 桌面显示条目两张表）

extension SettingsWindowController: NSTableViewDataSource, NSTableViewDelegate {
    private func rows(for tableView: NSTableView) -> [String] {
        tableView === desktopTable ? desktopRows : hiddenRows
    }
    func numberOfRows(in tableView: NSTableView) -> Int { rows(for: tableView).count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView()
        let text = NSTextField(labelWithString: rows(for: tableView)[row])
        text.lineBreakMode = .byTruncatingMiddle
        cell.addSubview(text)
        text.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}

// MARK: 热键录制控件

final class RecordKeyView: NSView {

    enum Role { case launcher, tidy }

    private let role: Role
    private let field = NSTextField(labelWithString: "")
    private var monitor: Any?
    private(set) var recording = false

    init(role: Role) {
        self.role = role
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        layer?.cornerRadius = 6
        field.stringValue = currentText()
        field.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        field.translatesAutoresizingMaskIntoConstraints = false
        addSubview(field)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 180),
            heightAnchor.constraint(equalToConstant: 28),
            field.centerXAnchor.constraint(equalTo: centerXAnchor),
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("不支持从 nib 创建") }

    private func currentText() -> String {
        let s = SettingsCenter.shared.schema
        switch role {
        case .launcher: return SettingsCenter.displayName(keyCode: s.launcherKeyCode, modifiers: s.launcherModifiers)
        case .tidy: return SettingsCenter.displayName(keyCode: s.tidyKeyCode, modifiers: s.tidyModifiers)
        }
    }

    override func mouseDown(with event: NSEvent) {
        recording ? stopRecording(save: false) : startRecording()
    }

    private func startRecording() {
        guard monitor == nil else { return }
        recording = true
        field.stringValue = "按下新组合键…（Esc 取消）"
        field.textColor = .secondaryLabelColor
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.recording else { return event }
            if event.keyCode == UInt16(kVK_Escape) {
                self.stopRecording(save: false)
                return nil
            }
            let modifiers = SettingsCenter.carbonModifiers(from: event.modifierFlags)
            guard modifiers != 0 else {
                // 不允许无修饰键的单键（会抢走正常输入）
                return nil
            }
            self.apply(keyCode: Int(event.keyCode), modifiers: Int(modifiers))
            self.stopRecording(save: true)
            return nil
        }
    }

    private func stopRecording(save: Bool) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        self.monitor = nil
        recording = false
        field.textColor = .labelColor
        field.stringValue = currentText()
        if save {
            SettingsCenter.shared.update { _ in }   // 触发广播 → main 重注册热键
        }
    }

    private func apply(keyCode: Int, modifiers: Int) {
        // 冲突检测：与另一组热键相同则拒绝
        let s = SettingsCenter.shared.schema
        let (otherCode, otherMods, otherName) = role == .launcher
            ? (s.tidyKeyCode, s.tidyModifiers, "收拢开关")
            : (s.launcherKeyCode, s.launcherModifiers, "启动台")
        if keyCode == otherCode, modifiers == otherMods {
            field.stringValue = "与「\(otherName)」冲突"
            NSSound.beep()
            return
        }
        SettingsCenter.shared.update { schema in
            switch role {
            case .launcher:
                schema.launcherKeyCode = keyCode
                schema.launcherModifiers = modifiers
            case .tidy:
                schema.tidyKeyCode = keyCode
                schema.tidyModifiers = modifiers
            }
        }
    }
}
