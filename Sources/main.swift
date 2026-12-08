import AppKit
import Carbon.HIToolbox

// MARK: - 应用入口
// 生命周期：常驻程序坞（regular，Dock 图标即「找回桌面内容」的唯一入口）
//   → 注册双热键（设置可改）→ 点击 Dock 图标 / 启动台热键 = 启动台开关；收拢热键 = 桌面收拢开关
//   → 设置面板（菜单栏 → 设置…）即改即存，经 SettingsCenter.changedNotification 广播生效

final class AppDelegate: NSObject, NSApplicationDelegate {

    private var statusItem: NSStatusItem?
    private var settingsObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // regular 策略：应用出现在程序坞（Windows 端对应任务栏），图标即入口
        NSApp.setActivationPolicy(.regular)
        installStatusBar()
        applyHotkeys()
        if SettingsCenter.shared.schema.menuBarResident == false {
            statusItem?.isVisible = false
        }
        // 设置变更 → 热键/菜单栏/语言即时生效（外观类由 PanelController 自己订阅）
        settingsObserver = NotificationCenter.default.addObserver(
            forName: SettingsCenter.changedNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.applyHotkeys()
            self?.statusItem?.isVisible = SettingsCenter.shared.schema.menuBarResident
            self?.rebuildStatusBarMenu()
        }

        // 「默认收起」（PRD §7.1，默认开）：启动即收拢桌面。
        // self-test 需要从 normal 态开始走完整流程，跳过。
        if SettingsCenter.shared.schema.tidyOnLaunch, !CommandLine.arguments.contains("--self-test") {
            // 延后一拍让壁纸预取管线先就绪（tech-design 接线点说明）
            DispatchQueue.main.async { TidyController.shared.tidyOn() }
        }

        if CommandLine.arguments.contains("--self-test") {
            SelfTest.run()
        }
    }

    /// 点击程序坞里的 DeskHush 图标（应用已运行）：
    /// 菜单栏常驻时 = 切换启动台；关闭菜单栏常驻时 = 打开设置（找回途径，tech-design 接线点说明）
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if SettingsCenter.shared.schema.menuBarResident {
            PanelController.shared.toggleHush()
        } else {
            SettingsWindowController.shared.show()
        }
        return true
    }

    // MARK: 热键（来自设置，可录制改绑）

    private func applyHotkeys() {
        HotKeyCenter.shared.unregisterAll()
        let s = SettingsCenter.shared.schema
        HotKeyCenter.shared.register(
            HotKeyCenter.HotKeyBinding(keyCode: UInt32(s.launcherKeyCode), modifiers: UInt32(s.launcherModifiers))
        ) {
            PanelController.shared.toggleHush()
        }
        HotKeyCenter.shared.register(
            HotKeyCenter.HotKeyBinding(keyCode: UInt32(s.tidyKeyCode), modifiers: UInt32(s.tidyModifiers))
        ) {
            TidyController.shared.toggleTidy()
        }
    }

    // MARK: 菜单栏

    private func installStatusBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            let icon = NSImage(systemSymbolName: "moon.haze", accessibilityDescription: "DeskHush")
            icon?.isTemplate = true
            button.image = icon
            if icon == nil { button.title = "DH" }   // SF Symbol 拿不到时的兜底
        }
        statusItem = item
        rebuildStatusBarMenu()
    }

    private func rebuildStatusBarMenu() {
        guard let item = statusItem else { return }
        let titles = Self.menuTitles()
        let menu = NSMenu()
        menu.addItem(withTitle: titles.launcher, action: #selector(toggleHush), keyEquivalent: "")
        menu.addItem(withTitle: titles.tidy, action: #selector(toggleTidy), keyEquivalent: "")
        menu.addItem(.separator())
        let settings = menu.addItem(withTitle: titles.settings, action: #selector(openSettings), keyEquivalent: ",")
        settings.keyEquivalentModifierMask = .command
        menu.addItem(.separator())
        menu.addItem(withTitle: titles.quit, action: #selector(quit), keyEquivalent: "q")
        menu.items.forEach { $0.target = self }
        item.menu = menu
    }

    /// 界面语言（PRD §7.1）：跟随系统 / 中文 / English。当前覆盖菜单栏菜单文案。
    private static func menuTitles() -> (launcher: String, tidy: String, settings: String, quit: String) {
        let lang = SettingsCenter.shared.schema.interfaceLanguage
        let isEnglish: Bool
        switch lang {
        case .zhHans: isEnglish = false
        case .en: isEnglish = true
        case .system:
            // 注意：swiftc 直编产物没有 .lproj 本地化资源，Bundle.preferredLocalizations
            // 恒返回 ["en"]（M3 实测菜单栏英文的根因）。改用系统首选语言判定。
            let preferred = Locale.preferredLanguages.first ?? "en"
            isEnglish = !preferred.lowercased().hasPrefix("zh")
        }
        let tidyHotkey = SettingsCenter.displayName(
            keyCode: SettingsCenter.shared.schema.tidyKeyCode,
            modifiers: SettingsCenter.shared.schema.tidyModifiers
        )
        if isEnglish {
            return ("Open Launcher", "Tidy / Restore Desktop (\(tidyHotkey))", "Settings…", "Quit DeskHush")
        }
        return ("启动台", "收起桌面 / 还原桌面（\(tidyHotkey)）", "设置…", "退出 DeskHush")
    }

    @objc private func toggleHush() { PanelController.shared.toggleHush() }
    @objc private func toggleTidy() { TidyController.shared.toggleTidy() }
    @objc private func openSettings() { SettingsWindowController.shared.show() }
    @objc private func quit() { NSApp.terminate(nil) }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
