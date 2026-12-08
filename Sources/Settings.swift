import AppKit
import ServiceManagement
import Carbon.HIToolbox

// MARK: - 设置中心（M2）
// 对应 PRD §7 设置面板、tech-design「配置 schema」：UserDefaults + Codable schema（schemaVersion）
// + 即改即存即生效（Notification 分发）。设置窗口 UI 也在本文件（一个模块一个文件）。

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
    var desktopShelfLabels: Bool = false   // 桌面层图标名称标签（默认关，PRD §7.1）
    var desktopShelfShowAll: Bool = false  // 桌面层显示全部（开 = 免逐个勾选，PRD §7.1）
    var desktopMotionEnabled: Bool = false   // 桌面动效总开关（M5，默认关，功耗优先，PRD §4）
    var desktopMotionIntensity: MotionIntensity = .medium   // 动效强度三档（默认中）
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
        desktopShelfShowAll = try c.decodeIfPresent(Bool.self, forKey: .desktopShelfShowAll) ?? desktopShelfShowAll
        desktopMotionEnabled = try c.decodeIfPresent(Bool.self, forKey: .desktopMotionEnabled) ?? desktopMotionEnabled
        desktopMotionIntensity = try c.decodeIfPresent(MotionIntensity.self, forKey: .desktopMotionIntensity) ?? desktopMotionIntensity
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

    private let defaults = UserDefaults.standard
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

    static let shared = SettingsWindowController()

    private var hiddenRows: [String] = []
    private var hiddenTable: NSTableView?
    private var desktopRows: [String] = []
    private var desktopTable: NSTableView?
    private var rescanButton: NSButton?

    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 500),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "DeskHush 设置"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 520, height: 460)
        window.center()
        self.init(window: window)
        window.contentView = makeTabs()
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

    // MARK: 页签

    private func makeTabs() -> NSView {
        let tabs = NSTabView(frame: NSRect(x: 0, y: 0, width: 520, height: 500))
        tabs.addTabViewItem(tab("通用", build: buildGeneralTab))
        tabs.addTabViewItem(tab("内容", build: buildContentTab))
        tabs.addTabViewItem(tab("外观", build: buildAppearanceTab))
        tabs.addTabViewItem(tab("快捷键", build: buildHotkeysTab))
        tabs.addTabViewItem(tab("多屏", build: buildMultiScreenTab))
        return tabs
    }

    private func tab(_ title: String, build: () -> NSView) -> NSTabViewItem {
        let item = NSTabViewItem(identifier: title)
        item.label = title
        item.view = build()
        return item
    }

    private func grid(rows: [[NSView]]) -> NSGridView {
        let g = NSGridView(views: rows.map { $0 })
        g.translatesAutoresizingMaskIntoConstraints = false
        g.rowSpacing = 14
        g.columnSpacing = 16
        g.column(at: 0).xPlacement = .trailing
        return g
    }

    /// 表格内的分组小标题（通栏，占满首列宽度）
    private func sectionHeader(_ text: String) -> NSTextField {
        let h = label(text)
        h.font = .boldSystemFont(ofSize: 11)
        h.textColor = .secondaryLabelColor
        return h
    }

    /// 网格下方的小字说明（三处重复块收敛于此，间距/样式统一）
    @discardableResult
    private func note(_ text: String, below anchor: NSView, in container: NSView) -> NSTextField {
        let n = label(text)
        n.font = .systemFont(ofSize: 11)
        n.textColor = .secondaryLabelColor
        container.addSubview(n)
        NSLayoutConstraint.activate([
            n.topAnchor.constraint(equalTo: anchor.bottomAnchor, constant: 16),
            n.leadingAnchor.constraint(equalTo: anchor.leadingAnchor),
        ])
        return n
    }

    private func pin(_ view: NSView, into container: NSView, top: CGFloat = 24, leading: CGFloat = 28) {
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: container.topAnchor, constant: top),
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: leading),
            view.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -leading),
        ])
    }

    private func label(_ text: String) -> NSTextField {
        NSTextField(labelWithString: text)
    }

    private func switching(title: String, keyPath: WritableKeyPath<SettingsSchema, Bool>, action: (() -> Void)? = nil) -> NSButton {
        let button = NSButton(checkboxWithTitle: title, target: nil, action: nil)
        button.setButtonType(.switch)
        button.state = SettingsCenter.shared.schema[keyPath: keyPath] ? .on : .off
        button.target = self
        button.action = #selector(toggleChanged(_:))
        button.identifier = NSUserInterfaceItemIdentifier(keyPath._kvcKeyPathString ?? "")
        return button
    }

    @objc private func toggleChanged(_ sender: NSButton) {
        guard let key = sender.identifier?.rawValue else { return }
        let on = sender.state == .on
        SettingsCenter.shared.update { schema in
            switch key {
            case "tidyOnLaunch": schema.tidyOnLaunch = on
            case "menuBarResident": schema.menuBarResident = on
            case "experimentalIconFlyIn": schema.experimentalIconFlyIn = on
            case "desktopShelfEnabled": schema.desktopShelfEnabled = on
            case "desktopShelfLabels": schema.desktopShelfLabels = on
            case "desktopShelfShowAll": schema.desktopShelfShowAll = on
            case "desktopMotionEnabled": schema.desktopMotionEnabled = on
            default: break
            }
        }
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

    // MARK: 通用

    private func buildGeneralTab() -> NSView {
        let container = NSView()
        let launch = switching(title: "开机启动（登录时自动运行）", keyPath: \.launchAtLogin)
        launch.target = self
        launch.action = #selector(launchAtLoginChanged(_:))
        let tidy = switching(title: "启动时自动收拢桌面", keyPath: \.tidyOnLaunch)
        let resident = switching(title: "菜单栏常驻图标", keyPath: \.menuBarResident)
        let lang = popup(
            options: InterfaceLanguage.allCases.map { ($0.title, true) },
            selectedIndex: InterfaceLanguage.allCases.firstIndex(of: SettingsCenter.shared.schema.interfaceLanguage) ?? 0,
            action: #selector(languageChanged(_:))
        )
        // 桌面显示（钉选层）组：总开关 → 显示范围 → 排列 → 名称
        let shelf = switching(title: "收拢时保留桌面显示（钉选层总开关）", keyPath: \.desktopShelfEnabled)
        let shelfShowAll = switching(title: "显示全部应用与文件（免逐个勾选）", keyPath: \.desktopShelfShowAll)
        let shelfLayout = popup(
            options: ShelfLayoutOption.allCases.map { ($0.title, true) },
            selectedIndex: ShelfLayoutOption.allCases.firstIndex(of: SettingsCenter.shared.schema.desktopShelfLayout) ?? 0,
            action: #selector(shelfLayoutChanged(_:))
        )
        let shelfLabels = switching(title: "图标下方显示名称（几何排列模式自动忽略）", keyPath: \.desktopShelfLabels)
        let motion = switching(title: "桌面动效（呼吸漂浮 / 鼠标扰动 / 启动飞出）", keyPath: \.desktopMotionEnabled)
        let motionIntensity = popup(
            options: MotionIntensity.allCases.map { ($0.title, true) },
            selectedIndex: MotionIntensity.allCases.firstIndex(of: SettingsCenter.shared.schema.desktopMotionIntensity) ?? 1,
            action: #selector(motionIntensityChanged(_:))
        )
        let g = grid(rows: [
            [sectionHeader("启动与常驻")],
            [label("开机启动"), launch],
            [label("启动时"), tidy],
            [label("菜单栏"), resident],
            [label("界面语言"), lang],
            [sectionHeader("桌面显示")],
            [label("总开关"), shelf],
            [NSGridCell.emptyContentView, shelfShowAll],
            [label("排列"), shelfLayout],
            [label("名称"), shelfLabels],
            [label("动效"), motion],
            [NSGridCell.emptyContentView, motionIntensity],
        ])
        pin(g, into: container)

        let note1 = note("「显示全部」勾选后收拢时桌面层显示所有应用与文件；不勾选则需在启动台右键逐个勾选。", below: g, in: container)
        note("「菜单栏常驻」关闭后，重新打开 App 可进入设置。", below: note1, in: container)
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

    @objc private func motionIntensityChanged(_ sender: NSPopUpButton) {
        let v = MotionIntensity.allCases[sender.indexOfSelectedItem]
        SettingsCenter.shared.update { $0.desktopMotionIntensity = v }
    }

    @objc private func shelfLayoutChanged(_ sender: NSPopUpButton) {
        let option = ShelfLayoutOption.allCases[sender.indexOfSelectedItem]
        SettingsCenter.shared.update { $0.desktopShelfLayout = option }
    }

    // MARK: 内容

    private func buildContentTab() -> NSView {
        let container = NSView()
        let mode = popup(
            options: DisplayMode.allCases.map { ($0.title, true) },
            selectedIndex: DisplayMode.allCases.firstIndex(of: SettingsCenter.shared.schema.displayMode) ?? 0,
            action: #selector(displayModeChanged(_:))
        )
        let rescan = NSButton(title: "重新扫描", target: self, action: #selector(rescanClicked(_:)))
        rescan.bezelStyle = .rounded
        rescanButton = rescan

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
        scroll.heightAnchor.constraint(equalToConstant: 130).isActive = true
        hiddenTable = table

        let g = grid(rows: [[label("显示模式"), mode], [label("扫描"), rescan]])
        pin(g, into: container)
        container.addSubview(hiddenLabel)
        container.addSubview(scroll)
        NSLayoutConstraint.activate([
            hiddenLabel.topAnchor.constraint(equalTo: g.bottomAnchor, constant: 22),
            hiddenLabel.leadingAnchor.constraint(equalTo: g.leadingAnchor),
            scroll.topAnchor.constraint(equalTo: hiddenLabel.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: g.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -28),
        ])

        // 桌面显示条目（tech-design §8.6：收拢时保持桌面显示的列表，双击恢复收起）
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
        desktopScroll.heightAnchor.constraint(equalToConstant: 130).isActive = true
        self.desktopTable = desktopTable

        container.addSubview(desktopLabel)
        container.addSubview(desktopScroll)
        NSLayoutConstraint.activate([
            desktopLabel.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 22),
            desktopLabel.leadingAnchor.constraint(equalTo: g.leadingAnchor),
            desktopScroll.topAnchor.constraint(equalTo: desktopLabel.bottomAnchor, constant: 8),
            desktopScroll.leadingAnchor.constraint(equalTo: g.leadingAnchor),
            desktopScroll.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -28),
        ])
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
        AppIndex.load { [weak self] in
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

    // MARK: 外观

    private func buildAppearanceTab() -> NSView {
        let container = NSView()
        let s = SettingsCenter.shared.schema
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
        let flyIn = switching(title: "图标飞入动效（呼出时图标从屏缘飞入落位）", keyPath: \.experimentalIconFlyIn)
        let g = grid(rows: [
            [label("排列模式"), layout],
            [label("过渡效果"), transition],
            [label("图标大小"), iconSize],
            [label("背景压暗"), dim],
            [label("背景模糊"), blur],
            [label("实验性"), flyIn],
        ])
        pin(g, into: container)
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

    // MARK: 快捷键

    private func buildHotkeysTab() -> NSView {
        let container = NSView()
        let launcher = RecordKeyView(role: .launcher)
        let tidy = RecordKeyView(role: .tidy)
        let g = grid(rows: [
            [label("启动台热键"), launcher],
            [label("收拢开关热键"), tidy],
        ])
        pin(g, into: container)
        note("点击后按下新组合键即可录制；Esc 取消。", below: g, in: container)
        return container
    }

    // MARK: 多屏

    private func buildMultiScreenTab() -> NSView {
        let container = NSView()
        let s = SettingsCenter.shared.schema
        let mode = popup(
            options: MultiScreenMode.allCases.map { ($0.title, true) },
            selectedIndex: MultiScreenMode.allCases.firstIndex(of: s.multiScreenMode) ?? 0,
            action: #selector(multiScreenChanged(_:))
        )
        let g = grid(rows: [[label("副屏显示"), mode]])
        pin(g, into: container)
        note("「纯遮罩」= 副屏只盖模糊壁纸；「同步启动台」= 副屏同样显示网格。", below: g, in: container)
        return container
    }

    @objc private func multiScreenChanged(_ sender: NSPopUpButton) {
        let mode = MultiScreenMode.allCases[sender.indexOfSelectedItem]
        SettingsCenter.shared.update { $0.multiScreenMode = mode }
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
