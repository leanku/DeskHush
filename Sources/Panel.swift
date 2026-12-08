import AppKit
import CoreImage

/// 启动台全屏视图（launcher 态）：毛玻璃 + 搜索框 + 应用/桌面文件网格，叠在收拢态壁纸层之上。
/// 呼出时若桌面未收拢则先自动收拢；收起后回到收拢态（不是还原桌面）。
/// 点击空白处 / Esc 收起；方向键移动选中，回车启动。
final class PanelController: NSObject, NSTextFieldDelegate {

    static let shared = PanelController()

    private(set) var isVisible = false

    private var panels: [NSPanel] = []
    private var keyMonitor: Any?
    private var blurObserver: NSObjectProtocol?
    private var settingsObserver: NSObjectProtocol?
    private var searchField: NSTextField?
    private var grid: GridView?
    private var backdrop: LauncherBackdropView?
    private var query = ""

    override init() {
        super.init()
        // 设置变更 → 外观即时生效（重排网格 + 背景重新渲染）
        settingsObserver = NotificationCenter.default.addObserver(
            forName: SettingsCenter.changedNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.isVisible else { return }
            self.grid?.needsLayout = true
            self.reloadGrid()
        }
    }

    private enum Const {
        static let fadeIn: TimeInterval = 0.18
        static let fadeOut: TimeInterval = 0.15
        static let escKeyCode: UInt16 = 53
        static let leftKeyCode: UInt16 = 123
        static let rightKeyCode: UInt16 = 124
        static let downKeyCode: UInt16 = 125
        static let upKeyCode: UInt16 = 126
        static let searchWidth: CGFloat = 240
    }

    /// 覆盖窗数量（自检用）
    var panelCount: Int { panels.count }
    /// 网格条目数（自检用）
    var itemCount: Int { grid?.itemCount ?? 0 }
    /// 网格视图宽度（自检用：>0 才说明真的铺开了）
    var gridWidth: CGFloat { grid?.bounds.width ?? 0 }
    /// 分页数（自检用）
    var gridPageCount: Int { grid?.pageCount ?? 0 }

    func toggleHush() {
        isVisible ? dismiss() : hushDown()
    }

    /// 呼出启动台（launcher 态）
    func hushDown() {
        guard !isVisible else { return }
        if !TidyController.shared.isTidy {
            // 桌面没收拢时先自动收拢，保证「桌面上只剩一个入口」的体验
            TidyController.shared.tidyOn()
        }
        isVisible = true

        let primary = Self.screenContainingMouse()
        let launcherEverywhere = SettingsCenter.shared.schema.multiScreenMode == .launcher
        for screen in NSScreen.screens {
            let panel = Self.makePanel(for: screen)
            // 副屏行为（PRD §7.5）：纯遮罩（默认）或同步启动台
            if screen == primary || launcherEverywhere {
                panel.contentView?.addSubview(makeLauncherLayer(for: screen))
            }
            panels.append(panel)
        }
        panels.forEach { $0.alphaValue = 0 }
        panels.forEach { $0.orderFrontRegardless() }
        NSApp.activate(ignoringOtherApps: true)
        panels.last?.makeKey()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Const.fadeIn
            panels.forEach { $0.animator().alphaValue = 1 }
        }
        installMonitors()

        // 索引：先用缓存即时显示，再异步重扫刷新
        reloadGrid()
        AppIndex.load { [weak self] in self?.reloadGrid() }
        // 搜索框聚焦（等面板成为 key window）
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.searchField?.window?.makeFirstResponder(self?.searchField)
        }
    }

    /// 收起启动台，回到收拢态（桌面保持收拢，入口仍是 Dock 图标）
    func dismiss() {
        guard isVisible else { return }
        isVisible = false
        removeMonitors()

        let closing = panels
        panels = []
        searchField = nil
        grid = nil
        backdrop = nil
        query = ""
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Const.fadeOut
            closing.forEach { $0.animator().alphaValue = 0 }
        }, completionHandler: {
            closing.forEach { $0.orderOut(nil) }
        })
    }

    func dismissIfVisible() {
        guard isVisible else { return }
        dismiss()
    }

    /// 右键菜单「从启动台隐藏」（列表在设置 → 内容里恢复）
    func hide(entry: Entry) {
        SettingsCenter.shared.addHidden(key: entry.hiddenKey)
        reloadGrid()
    }

    /// 设置面板「重新扫描」/「恢复隐藏条目」调用的公开刷新入口
    func reloadGridPublic() {
        reloadGrid()
    }

    // MARK: - 私有实现

    private func installMonitors() {
        // Esc：先清搜索词再收起；方向键移动选中项
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible else { return event }
            switch event.keyCode {
            case Const.escKeyCode:
                if let field = self.searchField, !field.stringValue.isEmpty {
                    field.stringValue = ""
                    self.query = ""
                    self.reloadGrid()
                } else {
                    self.dismiss()
                }
                return nil
            case Const.leftKeyCode:
                self.grid?.moveSelection(dx: -1, dy: 0); return nil
            case Const.rightKeyCode:
                self.grid?.moveSelection(dx: 1, dy: 0); return nil
            case Const.upKeyCode:
                self.grid?.moveSelection(dx: 0, dy: -1); return nil
            case Const.downKeyCode:
                self.grid?.moveSelection(dx: 0, dy: 1); return nil
            default:
                return event
            }
        }
        // 失焦即收：启动台失去焦点回到收拢态
        blurObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.dismissIfVisible()
        }
    }

    private func removeMonitors() {
        if let monitor = keyMonitor { NSEvent.removeMonitor(monitor) }
        keyMonitor = nil
        if let observer = blurObserver { NotificationCenter.default.removeObserver(observer) }
        blurObserver = nil
    }

    /// 用「显示模式 + 隐藏列表 + 当前搜索词」过滤索引并刷新网格
    private func reloadGrid() {
        let hidden = Set(SettingsCenter.shared.hiddenKeys)
        let visible = AppIndex.entries
            .filter { !hidden.contains($0.hiddenKey) }
        let modeFiltered = SettingsCenter.shared.filter(entries: visible)
        let filtered = query.isEmpty ? modeFiltered : SearchEngine.filter(modeFiltered, query: query)
        grid?.update(entries: filtered)
        grid?.needsLayout = true
        self.backdrop?.refresh()
    }

    private static func screenContainingMouse() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
    }

    private func makeLauncherLayer(for screen: NSScreen) -> NSView {
        let container = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        container.autoresizingMask = [.width, .height]

        // 背景：壁纸快照 + 大半径高斯模糊（对齐原生 Launchpad 观感，tech-design 视觉规格）
        let backdrop = LauncherBackdropView(frame: NSRect(origin: .zero, size: screen.frame.size))
        backdrop.autoresizingMask = [.width, .height]
        backdrop.load(for: screen)
        container.addSubview(backdrop)
        self.backdrop = backdrop

        // 搜索框（顶部居中，紧凑尺寸对齐原生）
        let field = NSTextField()
        field.placeholderString = "搜索"
        field.font = .systemFont(ofSize: 13)
        field.alignment = .center
        field.bezelStyle = .roundedBezel
        field.focusRingType = .none
        field.delegate = self
        field.target = self
        field.action = #selector(activateSelected)
        field.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(field)

        // 分页网格（占满搜索框以下区域；页点画在网格底部，程序坞在面板层之上保持清晰）
        let grid = GridView(frame: NSRect(x: 0, y: 86, width: screen.frame.width, height: screen.frame.height - 86))
        grid.autoresizingMask = [.width, .height]
        grid.onActivate = { [weak self] entry in self?.activate(entry: entry) }
        container.addSubview(grid)
        self.grid = grid
        self.searchField = field

        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: container.topAnchor, constant: 24),
            field.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            field.widthAnchor.constraint(equalToConstant: Const.searchWidth),
            field.heightAnchor.constraint(equalToConstant: 28),
        ])
        return container
    }

    // MARK: 搜索与启动

    func controlTextDidChange(_ obj: Notification) {
        query = searchField?.stringValue ?? ""
        reloadGrid()
    }

    @objc private func activateSelected() {
        grid?.activateSelected()
    }

    /// 点击图标 / 回车启动：打开后启动台收起（回到 tidy 态）
    private func activate(entry: Entry) {
        NSWorkspace.shared.open(entry.path)
        dismiss()
    }

    private static func makePanel(for screen: NSScreen) -> NSPanel {
        let panel = LauncherPanel(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // 层级对齐系统 Launchpad：普通窗口(0)之上、程序坞(约20)之下
        // → 程序坞保持清晰可见，普通窗口被毛玻璃盖住；不进 Cmd+Tab；全屏应用之上也能显示
        panel.level = NSWindow.Level(rawValue: 10)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.titleVisibility = .hidden

        let veil = VeilView(frame: NSRect(origin: .zero, size: screen.frame.size))
        veil.material = .underWindowBackground
        veil.blendingMode = .behindWindow
        veil.state = .active
        veil.autoresizingMask = [.width, .height]
        panel.contentView = veil
        return panel
    }
}

/// 启动台的毛玻璃底视图。点击空白处（没落在网格/搜索框上）收起。
final class VeilView: NSVisualEffectView {
    override func mouseDown(with event: NSEvent) {
        PanelController.shared.dismiss()
    }
}

/// 启动台背景：壁纸快照 → 降采样 → 大半径高斯模糊 → 轻压暗（对齐原生 Launchpad「模糊壁纸」观感）。
/// 模糊档位与压暗深度来自设置（PRD §7.3），设置变更即时重渲染。图片未就绪时底下有 VeilView 兜底。
final class LauncherBackdropView: NSView {

    private var pressPoint: NSPoint?
    private var didDrag = false
    private var lastSource: CGImage?

    /// 主线程调用
    func load(for screen: NSScreen) {
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.05, alpha: 1).cgColor
        WallpaperProvider.image(for: screen) { [weak self] img in
            guard let self, self.window != nil else { return }
            self.lastSource = img
            self.display(blurred: img)
        }
    }

    /// 设置变更后重渲染（用最近一次壁纸快照）
    func refresh() {
        display(blurred: lastSource)
    }

    private func display(blurred image: CGImage?) {
        guard let image else { return }
        let s = SettingsCenter.shared.schema
        guard let blurred = Self.gaussianBlurred(image, radius: s.backgroundBlur.radius, dim: s.backgroundDim) else { return }
        layer?.contents = blurred
        layer?.contentsGravity = .resizeAspectFill
        if let scale = window?.screen?.backingScaleFactor {
            layer?.contentsScale = scale
        }
        layer?.backgroundColor = nil
    }

    /// 先缩小到 ~640px 宽再模糊：小图小半径 ≈ 原图大半径，毫秒级完成；
    /// clampedToExtent 防模糊后边缘发虚；最后按设置叠黑压暗保证文字可读。
    private static func gaussianBlurred(_ image: CGImage, radius: Double, dim: Double) -> CGImage? {
        let targetW = 640
        let scaleX = Double(targetW) / Double(image.width)
        let scaleY = scaleX
        let ci = CIImage(cgImage: image).transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        let extent = ci.extent
        guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
        filter.setValue(ci.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(radius, forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage?.cropped(to: extent) else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ciCtx = CIContext()
        guard let rendered = ciCtx.createCGImage(output, from: extent) else { return nil }
        let w = rendered.width, h = rendered.height
        guard let g = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                space: colorSpace,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        g.draw(rendered, in: CGRect(x: 0, y: 0, width: w, height: h))
        g.setFillColor(CGColor(gray: 0, alpha: dim))
        g.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return g.makeImage()
    }

    // 顶部空白条（搜索框两侧）的点击：与网格一致，松手才算点击
    override func mouseDown(with event: NSEvent) {
        pressPoint = convert(event.locationInWindow, from: nil)
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        if pressPoint != nil, abs(event.deltaX) > 10 { didDrag = true }
    }

    override func mouseUp(with event: NSEvent) {
        guard !didDrag else { return }
        PanelController.shared.dismiss()
        pressPoint = nil
    }
}

/// 无边框面板默认不能成为 key window → 搜索框永远拿不到键盘焦点、打字无效
/// （Esc/方向键能用的假象来自事件监听器，不走焦点链）。必须显式放开。
final class LauncherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}
