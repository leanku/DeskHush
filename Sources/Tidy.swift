import AppKit
import ScreenCaptureKit

// MARK: - 壁纸供给
// tech-design「壁纸渲染保真」三级兜底；策略参考 DesktopDance 公开描述的行为，实现独立编写。
// 红线：绝不主动申请录屏权限（CGPreflightScreenCaptureAccess 只探测、不弹窗）。
enum WallpaperProvider {

    /// 最近一次成功取到的壁纸原图（按显示器缓存）。
    /// 启动台呼出先显示缓存再后台刷新——SCShareableContent 首查要 1~3 秒，
    /// 没有缓存时呼出只能看到暗色底（M3 实测"黑屏几秒"的根因）。
    private static var originalCache: [CGDirectDisplayID: CGImage] = [:]

    /// 主线程调用；毫秒级返回（可能为 nil：首次尚未截取成功过）
    static func cachedImage(for screen: NSScreen) -> CGImage? {
        originalCache[displayID(of: screen)]
    }

    /// 取某屏壁纸画面，主线程回调。三级依次尝试：截壁纸层 → 壁纸文件 → nil（调用方纯色兜底）。
    /// fastReveal：截屏与文件双路并发，谁先就绪先显示谁——黑屏时间 = min(两路)，而非串行相加（M3 反馈）。
    /// completionQueue：nil = 调用方线程直接回调（默认 .main；壁纸层用 nil 让就绪信号绕开主队列）
    static func image(for screen: NSScreen, fastReveal: Bool = false, completionQueue: DispatchQueue? = .main, completion: @escaping (CGImage?) -> Void) {
        let did = displayID(of: screen)
        func deliver(_ img: CGImage?) {
            if let img { originalCache[did] = img }
            if let completionQueue {
                completionQueue.async { completion(img) }
            } else {
                completion(img)
            }
        }
        if fastReveal {
            if CGPreflightScreenCaptureAccess() {
                captureWallpaperLayer(for: screen) { img in
                    if let img { deliver(img) }   // 像素级精修（含动态壁纸当前帧）
                }
            }
            fromFileAsync(screen: screen, completion: deliver)   // 文件失败 → nil → 调用方纯色兜底
            return
        }
        if CGPreflightScreenCaptureAccess() {
            captureWallpaperLayer(for: screen) { img in
                if let img {
                    deliver(img)
                } else {
                    fromFileAsync(screen: screen, completion: deliver)
                }
            }
        } else {
            fromFileAsync(screen: screen, completion: deliver)
        }
    }

    // MARK: 一级：截壁纸层窗口（像素级，含动态壁纸当前帧）

    private static func captureWallpaperLayer(for screen: NSScreen, completion: @escaping (CGImage?) -> Void) {
        var finished = false
        func finish(_ img: CGImage?) {
            guard !finished else { return }
            finished = true
            completion(img)
        }
        // 2 秒没回来就走下一级（finish 的去重保证晚到的截图被丢弃）
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { finish(nil) }

        let did = displayID(of: screen)
        let wallLevel = Int(CGWindowLevelForKey(.desktopWindow))
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, _ in
            guard let content,
                  let display = content.displays.first(where: { $0.displayID == did }) else { finish(nil); return }
            // 壁纸层特征：层级不高于桌面层，且横向铺满整屏
            let minWidth = screen.frame.width * 0.9
            let walls = content.windows.filter { $0.windowLayer <= wallLevel && $0.frame.width >= minWidth }
            guard !walls.isEmpty else { finish(nil); return }
            let filter = SCContentFilter(display: display, including: walls)
            let cfg = SCStreamConfiguration()
            let scale = screen.backingScaleFactor
            cfg.width = max(1, Int(screen.frame.width * scale))
            cfg.height = max(1, Int(screen.frame.height * scale))
            cfg.showsCursor = false
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) { img, _ in
                finish(img)
            }
        }
    }

    // MARK: 二级：壁纸文件 + 时段选帧 + aspect-fill 裁切

    private static func fromFileAsync(screen: NSScreen, completion: @escaping (CGImage?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let img = fromFile(screen: screen)
            DispatchQueue.main.async { completion(img) }
        }
    }

    /// 各帧平均亮度缓存（内存 + UserDefaults 持久化：二次启动免重扫，首启也已用 64px 缩略图提速）
    private static var luminanceCache: [URL: [Double]] = {
        let saved = UserDefaults.standard.dictionary(forKey: "wallpaperLuminance.v1") as? [String: [Double]] ?? [:]
        var map: [URL: [Double]] = [:]
        for (key, values) in saved {
            if let url = URL(string: key) { map[url] = values }
        }
        return map
    }()

    private static func persistLuminanceCache() {
        let saved = Dictionary(uniqueKeysWithValues: luminanceCache.map { ($0.key.absoluteString, $0.value) })
        UserDefaults.standard.set(saved, forKey: "wallpaperLuminance.v1")
    }

    private static func fromFile(screen: NSScreen) -> CGImage? {
        guard let url = NSWorkspace.shared.desktopImageURL(for: screen),
              let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = bestFrame(from: src, cachedAt: url) else { return nil }
        return croppedToFill(image: image, screen: screen)
    }

    /// 动态壁纸按帧选时段：Finder 按太阳位置渲染，这里按当地时间亮度曲线取最接近帧（tech-design 细则 2）
    private static func bestFrame(from src: CGImageSource, cachedAt url: URL) -> CGImage? {
        let count = CGImageSourceGetCount(src)
        guard count > 0 else { return nil }
        guard count > 1 else { return CGImageSourceCreateImageAtIndex(src, 0, nil) }   // 静态壁纸直接取

        let lums: [Double]
        if let cached = luminanceCache[url], cached.count == count {
            lums = cached
        } else {
            // 亮度测量用 64px 缩略图（kCGImageSourceThumbnailMaxPixelSize）：
            // 全尺寸解码 8~16 帧 5K heic 要数秒（M3 实测"启动黑屏几秒"根因），缩略图毫秒级
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: false,
                kCGImageSourceThumbnailMaxPixelSize: 64,
            ]
            let measured = (0..<count).compactMap { luminance(of: CGImageSourceCreateThumbnailAtIndex(src, $0, opts as CFDictionary)) }
            guard measured.count == count else { return CGImageSourceCreateImageAtIndex(src, 0, nil) }
            luminanceCache[url] = measured
            persistLuminanceCache()
            lums = measured
        }
        // 亮度曲线：13 点峰值、夜间谷值（近似 Finder 的太阳高度变化）
        let hour = Double(Calendar.current.component(.hour, from: Date()))
        let daylight = max(0, cos((hour - 13) / 24 * 2 * .pi))
        let expected = (lums.min() ?? 0) + ((lums.max() ?? 1) - (lums.min() ?? 0)) * daylight
        var best = 0
        for i in 1..<lums.count where abs(lums[i] - expected) < abs(lums[best] - expected) { best = i }
        return CGImageSourceCreateImageAtIndex(src, best, nil)
    }

    /// 离屏 64×64 降采样测平均亮度（感知加权）
    private static func luminance(of image: CGImage?) -> Double? {
        guard let image else { return nil }
        let side = 64
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let ctx = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8,
                                  bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        var sum = 0.0
        for p in stride(from: 0, to: pixels.count, by: 4) {
            sum += 0.2126 * Double(pixels[p]) + 0.7152 * Double(pixels[p + 1]) + 0.0722 * Double(pixels[p + 2])
        }
        return sum / Double(side * side)
    }

    /// aspect-fill：按屏幕物理像素居中裁切填满（NSImageView 没有 fill 能力，必须 CGContext 自绘）
    private static func croppedToFill(image: CGImage, screen: NSScreen) -> CGImage? {
        let scale = screen.backingScaleFactor
        let w = max(1, Int(screen.frame.width * scale))
        let h = max(1, Int(screen.frame.height * scale))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        let k = max(Double(w) / Double(image.width), Double(h) / Double(image.height))
        let dw = Double(image.width) * k
        let dh = Double(image.height) * k
        ctx.draw(image, in: CGRect(x: (Double(w) - dw) / 2, y: (Double(h) - dh) / 2, width: dw, height: dh))
        return ctx.makeImage()
    }

    private static func displayID(of screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }
}

// MARK: - 壁纸视图

/// 画壁纸的层视图：CGImage + resizeAspectFill（tech-design 细则 1）。
/// 无壁纸图时回退系统填充色，再不行暗色兜底。
final class WallpaperView: NSView {

    /// 图片就绪回调（TidyController 用于"全部就绪再落幕"的节流）。
    /// 可能在后台线程触发（markReadyIfNeeded 由后台 deliver 调用），消费方须自行跳主队列。
    var onReady: (() -> Void)?
    private let readyLock = NSLock()
    private var readyFired = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        // 落幕前的底色：避免壁纸加载完成前透出真桌面
        layer?.backgroundColor = NSColor(white: 0.08, alpha: 1).cgColor
    }

    required init?(coder: NSCoder) { fatalError("不支持从 nib 创建") }

    /// 就绪去重（线程安全：后台 deliver 路径直接调用，不等主队列投递——
    /// 自检的重入 RunLoop.run 不服务主队列，就绪信号走主队列会整体延迟到循环结束）
    func markReadyIfNeeded() {
        readyLock.lock()
        let first = !readyFired
        readyFired = true
        readyLock.unlock()
        if first { onReady?() }
    }

    /// 主线程调用（仅贴图，就绪信号见 markReadyIfNeeded）
    func display(_ image: CGImage?, fallbackFor screen: NSScreen) {
        if let image {
            layer?.contents = image
            layer?.contentsGravity = .resizeAspectFill
            layer?.contentsScale = screen.backingScaleFactor
            layer?.backgroundColor = nil
        } else {
            // 三级兜底：纯色填充 → 暗色
            let fill = NSWorkspace.shared.desktopImageOptions(for: screen)?[.fillColor] as? NSColor
            layer?.contents = nil
            layer?.backgroundColor = (fill ?? NSColor(white: 0.08, alpha: 1)).cgColor
        }
    }
}

// MARK: - 全局三态与收拢态控制器

/// 全局三态（tech-design §4）：normal ⇄ tidy ⇄ launcher（launcher 仅存在于 tidy 之上）
enum DeskState {
    case normal
    case tidy
    case launcher
}

/// 收拢态控制器：每屏一个桌面级壁纸覆盖窗。
/// 壁纸覆盖法（tech-design §1 方案 A）：覆盖窗 level 取「桌面图标层 + 1」，
/// 视觉上桌面图标全部消失，但不碰 Finder、零权限、随时可逆。
///
/// 收拢后桌面上唯一的"找回内容"入口是系统程序坞/任务栏里的 DeskHush 应用图标
/// （点击 Dock 图标 = 切换启动台，见 main.swift 的 reopen 处理），桌面本身不再画任何东西。
final class TidyController: NSObject {

    static let shared = TidyController()

    private(set) var isTidy = false

    private var wallpaperWindows: [NSWindow] = []
    private var refreshTimer: Timer?
    private var observers: [NSObjectProtocol] = []
    /// 桌面层交互监视器（tech-design §8.6：面板不成为 key，事件经本地监视器接管）
    private var eventMonitors: [Any] = []
    /// 桌面层双击判定
    private var lastShelfClick: (time: TimeInterval, point: NSPoint, key: String)?
    /// 已就绪壁纸窗计数（自检 + 落幕节流用；后台线程递增，锁保护）
    private let readyLock = NSLock()
    private var readyCountValue = 0
    var readyWallpaperCount: Int {
        get { readyLock.lock(); defer { readyLock.unlock() }; return readyCountValue }
        set { readyLock.lock(); readyCountValue = newValue; readyLock.unlock() }
    }

    private enum Const {
        static let refreshInterval: TimeInterval = 60     // 动态壁纸推进/截取路径的周期刷新
        static let revealTimeout: TimeInterval = 0.8      // 壁纸未就绪也照常落幕的最长等待
        static let fadeIn: TimeInterval = 0.18
        static let fadeOut: TimeInterval = 0.15
    }

    /// 当前全局状态
    var state: DeskState {
        if !isTidy { return .normal }
        return PanelController.shared.isVisible ? .launcher : .tidy
    }

    /// 壁纸覆盖窗数量（自检用）
    var wallpaperWindowCount: Int { wallpaperWindows.count }


    func toggleTidy() {
        isTidy ? tidyOff() : tidyOn()
    }

    /// 收拢：壁纸层落下，桌面图标"消失"
    func tidyOn() {
        guard !isTidy else { return }
        isTidy = true
        readyWallpaperCount = 0
        rebuildWindows()
        installObservers()

        // 落幕节流：等各屏壁纸就绪（或超时）再淡入，避免淡入完成时还透着真桌面
        let pending = wallpaperWindows.count
        var revealed = false
        func tryReveal() {
            guard !revealed else { return }
            revealed = true
            wallpaperWindows.forEach { $0.alphaValue = 0 }
            wallpaperWindows.forEach { $0.orderFrontRegardless() }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = Const.fadeIn
                wallpaperWindows.forEach { $0.animator().alphaValue = 1 }
            }
        }
        wallpaperWindows.forEach { window in
            guard let view = window.contentView as? WallpaperView else { return }
            view.onReady = { [weak self] in
                guard let self else { return }
                self.readyLock.lock()
                self.readyCountValue += 1
                let allReady = self.readyCountValue == pending
                self.readyLock.unlock()
                if allReady {
                    DispatchQueue.main.async { tryReveal() }   // 后台线程触发，跳主队列做动画
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Const.revealTimeout) { tryReveal() }
        refreshWallpapers()
    }

    /// 还原：撤掉壁纸层，桌面恢复原样
    func tidyOff() {
        guard isTidy else { return }
        PanelController.shared.dismissIfVisible()   // 启动台开着先收
        isTidy = false
        removeObservers()
        removeShelfMonitors()
        let closing = wallpaperWindows
        wallpaperWindows = []
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Const.fadeOut
            closing.forEach { $0.animator().alphaValue = 0 }
        }, completionHandler: {
            closing.forEach { $0.orderOut(nil) }
        })
    }

    // MARK: - 私有实现

    private func installObservers() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        // Space 切换后重读壁纸（每屏壁纸可能不同）
        observers.append(workspaceCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.refreshWallpapers() })
        // 屏幕插拔/分辨率变化后重建窗口
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.isTidy else { return }
            self.rebuildWindows()
            self.refreshWallpapers()
        })
        // 定时器兜底：动态壁纸推进 / 定时换壁纸没有系统通知可用
        refreshTimer = Timer.scheduledTimer(withTimeInterval: Const.refreshInterval, repeats: true) { [weak self] _ in
            self?.refreshWallpapers()
        }
        // 桌面显示条目变动（启动台右键勾选/设置页移除）→ 桌面层即时增删
        observers.append(NotificationCenter.default.addObserver(
            forName: DesktopVisibleStore.changedNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.refreshShelves() })
        // 总开关（PRD §7.1 desktopShelfEnabled）→ 桌面层整体增删
        observers.append(NotificationCenter.default.addObserver(
            forName: SettingsCenter.changedNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.applyShelves() })
    }

    private func removeObservers() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        observers.forEach { workspaceCenter.removeObserver($0) }
        observers = []
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    private func rebuildWindows() {
        wallpaperWindows.forEach { $0.orderOut(nil) }
        wallpaperWindows = []
        readyWallpaperCount = 0
        for screen in NSScreen.screens {
            wallpaperWindows.append(Self.makeWallpaperWindow(for: screen))
        }
        applyShelves()
    }

    /// 桌面显示层按总开关增删（PRD §7.1：desktopShelfEnabled；设置切换时即时生效）
    private func applyShelves() {
        let enabled = SettingsCenter.shared.schema.desktopShelfEnabled
        for window in wallpaperWindows {
            guard let contentView = window.contentView else { continue }
            let existing = contentView.subviews.compactMap { $0 as? DesktopShelfView }
            if enabled {
                if let shelf = existing.first {
                    shelf.refresh()
                } else {
                    let shelf = DesktopShelfView(frame: contentView.bounds)
                    shelf.autoresizingMask = [.width, .height]
                    shelf.refresh()
                    contentView.addSubview(shelf)
                }
            } else {
                existing.forEach { $0.removeFromSuperview() }
            }
        }
        if enabled {
            installShelfMonitors()
        } else {
            removeShelfMonitors()
        }
    }

    private func refreshWallpapers() {
        for (window, screen) in zip(wallpaperWindows, NSScreen.screens) {
            guard let view = window.contentView as? WallpaperView else { continue }
            // 双路并发：截屏与壁纸文件谁先就绪先显示谁，落幕（尤其启动即收拢）不黑屏（M3 反馈）。
            // completionQueue: nil = 后台线程回调：就绪信号不经主队列（重入 RunLoop.run 不服务主队列），
            // 贴图在此跳主队列；view.window 弱读仅作粗判（后台线程读窗口归属，误判无害）
            WallpaperProvider.image(for: screen, fastReveal: true, completionQueue: nil) { [weak view] img in
                guard let view, view.window != nil else { return }   // 窗口可能已被重建
                view.markReadyIfNeeded()
                DispatchQueue.main.async {
                    guard view.window != nil else { return }
                    view.display(img, fallbackFor: screen)
                }
            }
        }
    }

    // MARK: 桌面显示层（tech-design §8.6）

    private func refreshShelves() {
        for window in wallpaperWindows {
            window.contentView?.subviews
                .compactMap { $0 as? DesktopShelfView }
                .forEach { $0.refresh() }
        }
    }

    /// 桌面层事件接管：面板不成为 key（不抢焦点），本地监视器命中图标后处理双击/右键
    private func installShelfMonitors() {
        removeShelfMonitors()
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        let monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            return (self?.handleShelfClick(event) ?? false) ? nil : event   // 命中则消费事件
        }
        if let monitor { eventMonitors.append(monitor) }
    }

    private func removeShelfMonitors() {
        eventMonitors.forEach { NSEvent.removeMonitor($0) }
        eventMonitors = []
    }

    /// 处理落在桌面层图标上的点击；返回是否已消费
    private func handleShelfClick(_ event: NSEvent) -> Bool {
        guard isTidy, let window = event.window,
              let shelf = window.contentView?.subviews.first(where: { $0 is DesktopShelfView }),
              let entry = (shelf as? DesktopShelfView)?.entry(at: event.locationInWindow) else { return false }

        if event.type == .rightMouseDown {
            let menu = NSMenu()
            let reveal = NSMenuItem(title: "在 Finder 中显示", action: #selector(shelfReveal(_:)), keyEquivalent: "")
            let restore = NSMenuItem(title: "恢复收起（不在桌面显示）", action: #selector(shelfRestore(_:)), keyEquivalent: "")
            [reveal, restore].forEach { $0.target = self; $0.representedObject = entry.hiddenKey }
            menu.addItem(reveal)
            menu.addItem(restore)
            NSMenu.popUpContextMenu(menu, with: event, for: shelf)
            return true
        }

        // 双击打开（桌面语义：单击不响应）
        let now = CACurrentMediaTime()
        if let last = lastShelfClick, last.key == entry.hiddenKey,
           now - last.time < 0.45, hypot(event.locationInWindow.x - last.point.x, event.locationInWindow.y - last.point.y) < 6 {
            lastShelfClick = nil
            NSWorkspace.shared.open(entry.path)
            return true
        }
        lastShelfClick = (now, event.locationInWindow, entry.hiddenKey)
        return true
    }

    @objc private func shelfReveal(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String,
              let entry = AppIndex.entries.first(where: { $0.hiddenKey == key }) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([entry.path])
    }

    @objc private func shelfRestore(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        DesktopVisibleStore.remove(key: key)   // 广播触发 refreshShelves
    }

    private static func makeWallpaperWindow(for screen: NSScreen) -> NSWindow {
        let window = WallpaperPanel(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],   // 点击桌面层不激活 DeskHush（对齐桌面语义）
            backing: .buffered,
            defer: false
        )
        // 关键：压在桌面图标层之上、普通窗口层之下
        // kCGDesktopIconWindowLevelKey 在 CGWindowLevel.h 枚举中序号为 18（Swift 导入名不可用，用原始值）
        let desktopIconLevel = CGWindowLevelForKey(CGWindowLevelKey(rawValue: 18)!)
        window.level = NSWindow.Level(rawValue: Int(desktopIconLevel) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isMovable = false

        let wallpaper = WallpaperView(frame: NSRect(origin: .zero, size: screen.frame.size))
        wallpaper.autoresizingMask = [.width, .height]
        window.contentView = wallpaper
        return window
    }
}

/// 壁纸覆盖窗（tech-design §8.6）：非激活面板——点击桌面层的图标不把 DeskHush 带到前台，
/// 焦点仍留在用户当前应用；事件由本地监视器接管（面板本身不成为 key）。
final class WallpaperPanel: NSPanel {
    override var canBecomeKey: Bool { false }
}

// MARK: - 桌面显示层（tech-design §8.6 DesktopShelf）
// 收拢时"保持桌面显示"的条目画在壁纸之上：48pt 图标、无名称（tooltip 显示），
// 双击打开、右键菜单（Finder 显示 / 恢复收起）。位置自屏幕左上角网格排布。

final class DesktopShelfView: NSView {

    private enum Const {
        static let topInset: CGFloat = 60        // 菜单栏下方留白
        static let edgeInset: CGFloat = 20
        static let iconSize: CGFloat = 48
        static let pitchX: CGFloat = 88
        static let pitchY: CGFloat = 62
    }

    private(set) var entries: [Entry] = []

    override var isFlipped: Bool { true }

    /// 收拢时保持桌面显示的条目（从启动台组合结果过滤；文件夹成员不显示）
    func refresh() {
        let visible = Set(DesktopVisibleStore.keys)
        entries = AppIndex.entries.filter {
            $0.kind == .desktopFile && $0.folderID == nil && visible.contains($0.hiddenKey)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        subviews.forEach { $0.removeFromSuperview() }
        guard bounds.width > Const.pitchX, bounds.height > Const.topInset else { return }
        let rows = max(1, Int((bounds.height - Const.topInset - Const.edgeInset) / Const.pitchY))
        for (i, entry) in entries.enumerated() {
            let col = CGFloat(i / rows), row = CGFloat(i % rows)
            let cell = GridCell(entry: entry)
            cell.applyMetrics(
                cellWidth: Const.iconSize + 8, cellHeight: Const.iconSize + 8, iconSize: Const.iconSize
            )
            cell.frame.origin = NSPoint(
                x: Const.edgeInset + col * Const.pitchX,
                y: Const.topInset + row * Const.pitchY
            )
            cell.setLabel(hidden: true)
            cell.setSelected(false)
            cell.toolTip = entry.name
            addSubview(cell)
        }
    }

    /// 命中检测（窗口坐标 → 图标）
    func entry(at pointInWindow: NSPoint) -> Entry? {
        let p = convert(pointInWindow, from: nil)
        for cell in subviews.compactMap({ $0 as? GridCell }) where NSPointInRect(p, cell.frame) {
            return cell.entry
        }
        return nil
    }
}
