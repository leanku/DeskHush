import AppKit
import Carbon.HIToolbox

// MARK: - 应用入口
// 生命周期：常驻程序坞（regular，Dock 图标即「找回桌面内容」的唯一入口）
//   → 注册双热键 → 点击 Dock 图标 / F4 = 启动台开关；Ctrl+Option+H = 桌面收拢开关

final class AppDelegate: NSObject, NSApplicationDelegate {

    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // regular 策略：应用出现在程序坞（Windows 端对应任务栏），图标即入口
        NSApp.setActivationPolicy(.regular)
        installStatusBar()
        HotKeyCenter.shared.register(HotKeyCenter.HotKeyBinding(keyCode: UInt32(kVK_F4), modifiers: 0)) {
            PanelController.shared.toggleHush()
        }
        HotKeyCenter.shared.register(
            HotKeyCenter.HotKeyBinding(keyCode: UInt32(kVK_ANSI_H), modifiers: UInt32(controlKey | optionKey))
        ) {
            TidyController.shared.toggleTidy()
        }
        if CommandLine.arguments.contains("--self-test") {
            SelfTest.run()
        }
    }

    /// 点击程序坞里的 DeskHush 图标（应用已运行且启动台未显示）= 切换启动台。
    /// 收拢时它就是桌面上唯一的内容入口；平时点一下直接呼出启动台（会先自动收拢桌面）。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        PanelController.shared.toggleHush()
        return true
    }

    private func installStatusBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            let icon = NSImage(systemSymbolName: "moon.haze", accessibilityDescription: "DeskHush")
            icon?.isTemplate = true
            button.image = icon
            if icon == nil { button.title = "DH" }   // SF Symbol 拿不到时的兜底
        }
        let menu = NSMenu()
        menu.addItem(withTitle: "启动台（F4）", action: #selector(toggleHush), keyEquivalent: "")
        menu.addItem(withTitle: "收起桌面 / 还原桌面（Ctrl+Option+H）", action: #selector(toggleTidy), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 DeskHush", action: #selector(quit), keyEquivalent: "q")
        menu.items.forEach { $0.target = self }
        item.menu = menu
        statusItem = item
    }

    @objc private func toggleHush() { PanelController.shared.toggleHush() }
    @objc private func toggleTidy() { TidyController.shared.toggleTidy() }
    @objc private func quit() { NSApp.terminate(nil) }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
