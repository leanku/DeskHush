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
        // §9.7：应用图标与 Windows 统一（裸二进制无 .app bundle，运行期设 Dock 图标）
        if let url = Bundle.module.url(forResource: "logo", withExtension: "png"),
           let icon = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = icon
        }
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
        // 调试：--dance-dump 导出闪身步一帧姿势（位置/缩放），诊断人形形状用
        if CommandLine.arguments.contains("--dance-dump") {
            setbuf(stdout, nil)
            let savedPres = SettingsCenter.shared.schema.desktopPresentation
            let savedMode = SettingsCenter.shared.schema.desktopDanceMode
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                SettingsCenter.shared.update {
                    $0.desktopPresentation = "dance"
                    $0.desktopDanceMode = "flash"
                    $0.desktopDanceAmplitude = 1.0
                }
                TidyController.shared.tidyOn()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 6.0) {
                var frames = 0
                Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { t in
                    frames += 1
                    if let dump = TidyController.shared.danceDebugDump {
                        let xs = dump.poses.map { $0.x }, ys = dump.poses.map { $0.y }
                        let alpha0 = dump.poses.first?.alpha ?? 0
                        print("[dump] f\(frames): n=\(dump.poses.count) x=[\(String(format: "%.0f", xs.min() ?? 0))~\(String(format: "%.0f", xs.max() ?? 0))] y=[\(String(format: "%.0f", ys.min() ?? 0))~\(String(format: "%.0f", ys.max() ?? 0))] a0=\(String(format: "%.2f", alpha0))")
                    } else {
                        print("[dump] f\(frames): no poses")
                    }
                    if frames == 5 {
                        t.invalidate()
                        SettingsCenter.shared.update {
                            $0.desktopPresentation = savedPres
                            $0.desktopDanceMode = savedMode
                        }
                        NSApp.terminate(nil)
                    }
                }
            }
        }
        // 诊断：--dance-probe 真实运行态探针（不豁免遮挡）——每秒输出引擎状态+前台应用+姿势范围，
        // 用于定位「真机呈网格但 dump 健康」类问题（2026-12-11 §9.5 遮挡误判诊断）
        if CommandLine.arguments.contains("--dance-probe") {
            setbuf(stdout, nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                TidyController.shared.tidyOn()
                if !CommandLine.arguments.contains("--storm-nowin") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        SettingsWindowController.shared.show()   // 复刻用户场景：设置窗口开着拖滑杆
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) {
                var n = 0
                Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { t in
                    n += 1
                    let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "<nil>"
                    let state = TidyController.shared.danceDebugState
                    let mapped = TidyController.shared.danceDebugMappedCenters
                    let mxs = mapped.map { $0.x }, mys = mapped.map { $0.y }
                    let ms = mapped.map { $0.scale }
                    if n == 3, let shelf = TidyController.shared.debugShelfForProbe {
                        print("[rebuild] \(shelf.shelfDebugRefreshState) | \(shelf.layoutDebugDescription)")
                    }
                    if let dump = TidyController.shared.danceDebugDump {
                        let xs = dump.poses.map { $0.x }, ys = dump.poses.map { $0.y }
                        let alphas = dump.poses.map { $0.alpha }
                        print("[probe] #\(n) front=\(front) \(state) n=\(dump.poses.count) pose x=[\(String(format: "%.0f", xs.min() ?? 0))~\(String(format: "%.0f", xs.max() ?? 0))] y=[\(String(format: "%.0f", ys.min() ?? 0))~\(String(format: "%.0f", ys.max() ?? 0))] layer x=[\(String(format: "%.0f", mxs.min() ?? 0))~\(String(format: "%.0f", mxs.max() ?? 0))] y=[\(String(format: "%.0f", mys.min() ?? 0))~\(String(format: "%.0f", mys.max() ?? 0))] sc=[\(String(format: "%.2f", (ms.min() ?? 0)))~\(String(format: "%.2f", (ms.max() ?? 0)))]")
                        if n == 3 {
                            // 导出完整图层坐标（离屏渲染对照用）
                            let json = mapped.map { "[\($0.x.rounded()),\($0.y.rounded()),\((String(format: "%.2f", $0.scale)))]" }.joined(separator: ",")
                            print("[centers] [\(json)]")
                        }
                        if n == 3, let shelf = TidyController.shared.debugShelfForProbe {
                            print("[cell0] \(shelf.probeCell0Detail)")
                            print("[rebuild] \(shelf.shelfDebugRefreshState) | \(shelf.layoutDebugDescription)")
                            // 全窗口清单：本进程所有 CG 窗口（bounds/layer/alpha）
                            if let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] {
                                let myPid = ProcessInfo.processInfo.processIdentifier
                                let mine = list.filter { ($0[kCGWindowOwnerPID as String] as? Int).map { $0 == myPid } ?? false }
                                for w in mine {
                                    let b = w[kCGWindowBounds as String] as? [String: CGFloat] ?? [:]
                                    let layer = (w[kCGWindowLayer as String] as? Int).map(String.init) ?? "?"
                                    let alpha = (w[kCGWindowAlpha as String] as? Int).map(String.init) ?? "?"
                                    print("[win] bounds=\(b) layer=\(layer) alpha=\(alpha)")
                                }
                            }
                            print("[tree] \(shelf.probeViewTree)")
                        }
                    } else {
                        print("[probe] #\(n) front=\(front) \(state) no-poses")
                    }
                    if n == 10 {
                        t.invalidate()
                        NSApp.terminate(nil)
                    }
                }
            }
        }
        // 诊断：--open-probe 呼出延迟剖析（§9.16 启动台开启卡顿定位）——
        // 收拢后自动 hushDown，hushDown 内部各阶段打点（Panel.lap）输出耗时
        if CommandLine.arguments.contains("--open-probe") {
            setbuf(stdout, nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                TidyController.shared.tidyOn()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    print("[open] === hushDown begin (first) ===")
                    PanelController.shared.hushDown()
                    // §9.16：第二轮复用路实测——收起后再呼出应 ~50ms 级
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                        print("[open] === dismiss ===")
                        PanelController.shared.dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                            print("[open] === hushDown begin (reuse) ===")
                            PanelController.shared.hushDown()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                                NSApp.terminate(nil)
                            }
                        }
                    }
                }
            }
        }
        // 诊断：--slider-storm 模拟滑杆连打（§9.12 复测「拖滑杆现网格」实证）——
        // 每 120ms 乱调幅度/速度/图标大小/个数并抓「渲染中心 vs 网格 home」偏移：
        // 跳舞态偏移应显著非零（图标被姿势拉离 home）；若归零 = 图标被打回网格态
        if CommandLine.arguments.contains("--slider-storm") {
            setbuf(stdout, nil)
            // 复刻 .app 用户域环境（flash 模式 / 40 个）——裸二进制域设置可能不同
            SettingsCenter.shared.update {
                $0.desktopPresentation = "dance"
                $0.desktopDanceMode = "flash"
                $0.desktopDanceIconCount = 40
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                TidyController.shared.tidyOn()
                if !CommandLine.arguments.contains("--storm-nowin") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        SettingsWindowController.shared.show()   // 复刻用户场景：设置窗口开着拖滑杆
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) {
                var n = 0
                let baseCount = SettingsCenter.shared.schema.desktopDanceIconCount
                let step: TimeInterval = CommandLine.arguments.contains("--storm-fast") ? 0.016 : 0.12
                Timer.scheduledTimer(withTimeInterval: step, repeats: true) { (t: Timer) in
                    n += 1
                    let r = Double(n)
                    let onlyCount = CommandLine.arguments.contains("--storm-count")
                    let noCount = CommandLine.arguments.contains("--storm-nocount")
                    SettingsCenter.shared.update { s in
                        if !noCount {
                            s.desktopDanceAmplitude = 0.5 + (r.truncatingRemainder(dividingBy: 4)) * 0.3
                            s.desktopDanceSpeed = 0.5 + (r.truncatingRemainder(dividingBy: 3)) * 0.4
                            s.desktopDanceIconSize = 0.6 + (r.truncatingRemainder(dividingBy: 6)) * 0.2
                        }
                        if !onlyCount || n % 3 == 0 {
                            s.desktopDanceIconCount = (!noCount && n % 3 == 0) ? max(0, baseCount - 5) : baseCount
                        }
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        var offSum: CGFloat = 0, gridLike = 0, total = 0
                        // §9.12：映射中心改读舞姿层（view layer 仿射已被迁移）
                        let mapped = TidyController.shared.danceDebugMappedCenters
                        if let grid = TidyController.shared.debugShelfForProbe?.layoutViewForDebug as? GridView {
                            let homes = grid.visibleCells.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
                            for (i, home) in homes.enumerated() where i < mapped.count {
                                let off = abs(mapped[i].x - home.x) + abs(mapped[i].y - home.y)
                                offSum += off
                                total += 1
                                if off < 4 { gridLike += 1 }
                            }
                        }
                        var ids = ""
                        if let grid = TidyController.shared.debugShelfForProbe?.layoutViewForDebug as? GridView {
                            ids = "lv\(ObjectIdentifier(grid).hashValue % 1000)"
                            if let c0 = grid.visibleCells.first { ids += " c0\(ObjectIdentifier(c0).hashValue % 1000)" }
                        }
                        print("[storm] #\(n) cells=\(total) offAvg=\(String(format: "%.1f", total > 0 ? offSum / CGFloat(total) : 0)) gridLike=\(gridLike)/\(total) \(ids) | \(TidyController.shared.danceDebugState) front=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")")
                    }
                    if n == 20 {
                        t.invalidate()
                        SettingsCenter.shared.update { s in
                            s.desktopDanceIconCount = baseCount
                        }
                        NSApp.terminate(nil)
                    }
                }
            }
        }
        // 诊断：--layout-dump 用当前静态呈现收拢并打印格子 frame（对照截图用）
        if CommandLine.arguments.contains("--layout-dump") {
            setbuf(stdout, nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                for line in TidyController.shared.debugCellFrames { print("[cells] \(line)") }
                NSApp.terminate(nil)
            }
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
            // §9.10：优先自定义「3×3 缺一角」template（呼应 logo 母题，单色自适应深浅色）；
            // 资源缺失退回系统网格符号，再缺失兜底「DH」文字
            let icon: NSImage?
            if let url = Bundle.module.url(forResource: "menubar-template", withExtension: "png"),
               let template = NSImage(contentsOf: url) {
                template.isTemplate = true
                template.size = NSSize(width: 18, height: 18)
                icon = template
            } else {
                icon = NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: "DeskHush")
                icon?.isTemplate = true
            }
            if let icon = icon {
                button.image = icon
            } else { button.title = "DH" }   // 图标拿不到时的兜底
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
