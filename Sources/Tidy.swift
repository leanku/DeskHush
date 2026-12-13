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

    /// §9.20 M2：壁纸身份（URL+mtime，毫秒级）与动态性（多帧）判定，后台回调。
    /// screen 须在主线程捕获（AppKit 线程约束）。
    static func wallpaperIdentity(for screen: NSScreen, completion: @escaping (_ identity: String?, _ dynamic: Bool) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            guard let url = NSWorkspace.shared.desktopImageURL(for: screen) else {
                completion(nil, false)
                return
            }
            let mtime = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
            var dynamic = false
            if let src = CGImageSourceCreateWithURL(url as CFURL, nil) { dynamic = CGImageSourceGetCount(src) > 1 }
            completion(url.absoluteString + "|\(Int(mtime?.timeIntervalSince1970 ?? 0))", dynamic)
        }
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
        let saved = AppDefaults.standard.dictionary(forKey: "wallpaperLuminance.v1") as? [String: [Double]] ?? [:]
        var map: [URL: [Double]] = [:]
        for (key, values) in saved {
            if let url = URL(string: key) { map[url] = values }
        }
        return map
    }()

    private static func persistLuminanceCache() {
        let saved = Dictionary(uniqueKeysWithValues: luminanceCache.map { ($0.key.absoluteString, $0.value) })
        AppDefaults.standard.set(saved, forKey: "wallpaperLuminance.v1")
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

/// §9.31 收拢态桌面右键转发：空白处右键合成 CGEvent 投递 Finder，桌面原生菜单照常弹出
/// （对齐 Windows M6.5 ForwardDesktopContextMenu；左键仍无动作，避免点到被盖住的隐形真实图标）。
/// 权限模型与 SnakeKeys 一致：CGEventPostToPid 需辅助功能权限，未授权静默降级。
enum DesktopEventForward {

    /// 把视图内右键事件转发给 Finder 桌面（原生菜单）。失败/未授权静默（记 log）。
    static func forwardRightClick(event: NSEvent, in view: NSView) {
        guard AXIsProcessTrusted() else {
            NSLog("[DeskHush] 桌面右键转发：未授权辅助功能，静默降级")
            return
        }
        guard let finder = NSWorkspace.shared.runningApplications.first(
            where: { $0.bundleIdentifier == "com.apple.finder" }) else { return }
        // 视图坐标 → 窗口坐标 → 屏幕全局坐标 → CG 坐标（y 从顶部算起）
        let inView = view.convert(event.locationInWindow, from: nil)
        let screenPoint = view.window?.convertToScreen(NSRect(origin: inView, size: .zero)).origin ?? inView
        let primary = NSScreen.screens.first?.frame ?? NSScreen.main!.frame
        let cgPoint = CGPoint(x: screenPoint.x, y: primary.maxY - screenPoint.y)
        for type: CGEventType in [.rightMouseDown, .rightMouseUp] {
            guard let e = CGEvent(mouseEventSource: nil, mouseType: type,
                                  mouseCursorPosition: cgPoint, mouseButton: .right) else { continue }
            e.postToPid(finder.processIdentifier)
        }
    }
}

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

    /// §9.31：空白处右键（格子命中时 GridCell 自有菜单不冒泡到此）→ 转发 Finder 原生菜单
    override func rightMouseDown(with event: NSEvent) {
        DesktopEventForward.forwardRightClick(event: event, in: self)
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

        // 索引兜底加载：桌面层装载依赖 AppIndex，但此前只有「呼出启动台」和设置页
        // 「重新扫描」两处会触发 load——启动即收拢/未呼出过启动台时桌面层永远空白
        // （didUpdate 通知链早已就位，缺的是触发者）。load 为全量重扫+主线程广播，重复调用安全。
        AppIndex.load()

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
        UsageStore.flush()   // 桌面层双击启动的常用度计数落盘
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
        // §9.20 M2：定时兜底走「身份快检」——壁纸未变（静态）时零截屏零位图分配；
        // macOS 无公开的壁纸变更通知（didActivateWallpaper 不存在），60s 周期保留但
        // 未变化时退化为毫秒级 URL+mtime 检查；动态壁纸不受门控（帧随时间推进）
        refreshTimer = Timer.scheduledTimer(withTimeInterval: Const.refreshInterval, repeats: true) { [weak self] _ in
            self?.refreshWallpapersIfChanged()
        }
        // 桌面显示条目变动（启动台右键勾选/设置页移除）→ 桌面层即时增删
        observers.append(NotificationCenter.default.addObserver(
            forName: DesktopVisibleStore.changedNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.refreshShelves() })
        // 应用/文件索引更新（首扫完成、重扫、重组）→ 桌面层刷新
        // （启动即收拢时索引尚未就绪，桌面层会先空着；此前无此钩子会一直空白）
        observers.append(NotificationCenter.default.addObserver(
            forName: AppIndex.didUpdateNotification, object: nil, queue: .main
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

    /// §9.20 M2：定时兜底的门控入口——壁纸身份（URL+mtime）未变且非动态 → 直接返回，
    /// 不再全屏截取。直接刷新路（tidyOn/Space 切换/屏幕变化）仍走 refreshWallpapers 不受门控。
    private func refreshWallpapersIfChanged() {
        guard let screen = NSScreen.screens.first else { return }
        WallpaperProvider.wallpaperIdentity(for: screen) { [weak self] ident, dynamic in
            DispatchQueue.main.async {
                guard let self else { return }
                if !dynamic, ident == self.lastWallpaperIdentity { return }
                self.lastWallpaperIdentity = ident
                self.refreshWallpapers()
            }
        }
    }
    private var lastWallpaperIdentity: String?   // §9.20 M2：上次壁纸身份快检结果

    private func rebuildWindows() {
        wallpaperWindows.forEach { $0.orderOut(nil) }
        wallpaperWindows = []
        readyWallpaperCount = 0
        // 多屏收敛（tech-design §9.3，2026-12-11 用户定案）：只处理主屏，副屏完全不动
        if let screen = NSScreen.screens.first {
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
    }

    private func refreshWallpapers() {
        // 多屏收敛（tech-design §9.3）：壁纸层只上主屏
        guard let screen = NSScreen.screens.first else { return }
        for window in wallpaperWindows {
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

    /// 自检/诊断：桌面层装载条目数（各屏取最大）
    var shelfItemCount: Int {
        wallpaperWindows.compactMap {
            $0.contentView?.subviews.compactMap { $0 as? DesktopShelfView }.first?.layoutItemCount
        }.max() ?? 0
    }
    /// 自检/诊断：各屏桌面层视图
    var shelfDebugViews: [DesktopShelfView] {
        wallpaperWindows.compactMap {
            $0.contentView?.subviews.compactMap { $0 as? DesktopShelfView }.first
        }
    }
    /// 自检/诊断：各屏桌面层装载描述
    var shelfDebugInfo: String {
        wallpaperWindows.compactMap {
            $0.contentView?.subviews.compactMap { $0 as? DesktopShelfView }.first?.layoutDebugDescription
        }.joined(separator: " | ")
    }

    /// 调试导出：跳舞引擎最近一帧姿势与格子基准 frame（--dance-dump 用）
    var danceDebugDump: (poses: [(x: CGFloat, y: CGFloat, scale: Double, alpha: Double)], cell: CGRect)? {
        wallpaperWindows.compactMap {
            $0.contentView?.subviews.compactMap { $0 as? DesktopShelfView }.first?.danceDebugDump
        }.first
    }
    /// 调试导出：图层实际渲染格心（transform 映射后，§9.5 投递诊断）
    var danceDebugMappedCenters: [(x: CGFloat, y: CGFloat, scale: CGFloat)] {
        wallpaperWindows.compactMap {
            $0.contentView?.subviews.compactMap { $0 as? DesktopShelfView }.first?.danceDebugMappedCenters
        }.first ?? []
    }
    /// 调试导出：0 号格子全量细节（frame/矩阵/姿势，§9.5 投递诊断）
    var debugShelfForProbe: DesktopShelfView? {
        wallpaperWindows.compactMap {
            $0.contentView?.subviews.compactMap { $0 as? DesktopShelfView }.first
        }.first
    }
    /// 自检/诊断：首屏桌面层跳舞引擎状态
    var danceDebugState: String {
        wallpaperWindows.compactMap {
            $0.contentView?.subviews.compactMap { $0 as? DesktopShelfView }.first?.danceDebugState
        }.joined(separator: " | ")
    }
    /// 调试导出：桌面层布局配置与类型（--dance-dump 用）
    var layoutDebugDescription: String {
        wallpaperWindows.compactMap {
            $0.contentView?.subviews.compactMap { $0 as? DesktopShelfView }.first?.layoutDebugDescription
        }.first ?? "no shelf"
    }
    /// 调试导出：各屏桌面层当前页格子 frame（--dance-dump 用）
    var debugCellFrames: [String] {
        wallpaperWindows.compactMap { win -> String? in
            guard let shelf = win.contentView?.subviews.compactMap({ $0 as? DesktopShelfView }).first,
                  let layout = shelf.layoutViewForDebug as? LauncherLayout,
                  !layout.visibleCells.isEmpty else { return nil }
            let frames = layout.visibleCells.map { "\($0.frame.origin.x),\($0.frame.origin.y)" }
            return "shelf[\(shelf.bounds.size)]: \(frames.joined(separator: " ")) [danceState: \(shelf.danceDebugState)]"
        }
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

// MARK: - 桌面钉选层（tech-design §8.6 DesktopShelf，M4 重定义：例外 → 钉选）
// 收拢时"保持桌面显示"的条目（应用 + 桌面文件）画在壁纸之上，嵌入 LauncherLayout 复用五排列
// （tech-design §8.7 布局参数化：度量跟随启动台档位 + 单屏不翻页，两端视觉一致）。
// 交互保持桌面语义：双击打开、右键钉选菜单（GridCell desktop 分支）、Grid 模式可拖拽排序。

final class DesktopShelfView: NSView {

    /// 当前嵌入的排列布局（模式/标签设置变化时重建）
    private var layoutView: LauncherLayout?
    /// 上次构建布局的配置（避免无关设置变更触发重建；分页态入列——
    /// 静态网格(分页)↔跳舞网格(单页) 切换必须重建，metrics 无 didSet 不会自动生效，§9.4）
    private var lastConfig: (mode: LayoutModeOption, labels: Bool, paging: Bool)?
    /// §9.12：布局重建待执行标记（合并同一拍内的连续 refresh 触发）
    private var rebuildPending = false
    /// §9.13：待重建配置存档（async 闭包与同步 flush 共用同一份参数）
    private var pendingRebuild: (mode: LayoutModeOption, labels: Bool, paging: Bool)?
    /// 桌面跳舞引擎（tech-design §9.1：桌面呈现 = 跳舞时驱动格子跳编舞；M5 动效引擎退役）
    private lazy var dance = DanceEngine { [weak self] in self?.layoutView }
    /// 自检/诊断：跳舞引擎状态
    var danceDebugState: String { dance.debugState }
    /// §9.6：贪吃蛇自己玩拖动转向——game+human 时格子不命中测试（点击不误启动），
    /// 按住拖过阈值取主轴方向；每次触发后重置起点支持连续转向（对齐 Windows DanceStage）
    private var snakeDragOrigin: NSPoint?
    override func mouseDown(with event: NSEvent) {
        if dance.snakeInputActive {
            snakeDragOrigin = convert(event.locationInWindow, from: nil)
            return
        }
        super.mouseDown(with: event)
    }
    override func mouseDragged(with event: NSEvent) {
        if dance.snakeInputActive {
            guard let o = snakeDragOrigin else { return }
            let p = convert(event.locationInWindow, from: nil)
            let dx = p.x - o.x, dy = p.y - o.y
            if abs(dx) >= 24 || abs(dy) >= 24 {
                if abs(dx) >= abs(dy) { SnakeGame.setDir(dx > 0 ? 1 : -1, 0) }
                else { SnakeGame.setDir(0, dy > 0 ? 1 : -1) }
                snakeDragOrigin = p
            }
            return
        }
        super.mouseDragged(with: event)
    }
    override func mouseUp(with event: NSEvent) {
        snakeDragOrigin = nil
        if !dance.snakeInputActive { super.mouseUp(with: event) }
    }
    /// 调试导出：跳舞引擎最近一帧姿势与格子基准 frame（--dance-dump 用）
    var danceDebugDump: (poses: [(x: CGFloat, y: CGFloat, scale: Double, alpha: Double)], cell: CGRect)? {
        layoutView?.visibleCells.isEmpty == false ? (dance.debugPoses, dance.debugCellFrame) : nil
    }
    /// 调试导出：图层实际渲染格心（transform 映射后，§9.5 投递诊断）
    var danceDebugMappedCenters: [(x: CGFloat, y: CGFloat, scale: CGFloat)] { dance.debugCellMappedCenters }
    /// 调试导出：0 号格子全量细节（§9.5 投递诊断）
    var probeCell0Detail: String {
        guard let grid = layoutView, let cell = grid.visibleCells.first else { return "no cells" }
        // §9.12：读舞姿层（view layer 仿射被 AppKit 周期重置，不再承载舞姿）
        let g = cell as? GridCell
        let m = g?.dancePoseLayer.affineTransform() ?? .identity
        let pose = dance.debugPoses.first ?? (0, 0, 0, 0)
        let pl = g?.dancePoseLayer
        let plInfo = " poseLayer: hidden=\(pl?.isHidden ?? true) contents=\(pl?.contents != nil) bounds=\(pl.map { "\($0.bounds.size)" } ?? "?") pos=\(pl.map { "\($0.position)" } ?? "?") iconViewHidden=\(g.map { $0.iconView.isHidden } ?? false) cellHidden=\(cell.isHidden)"
        let ll = g?.dancePoseLabelLayer
        var llInfo = " labelLayer: hidden=\(ll?.isHidden ?? true) contents=\(ll?.contents != nil) frame=\(ll.map { "\($0.frame)" } ?? "?")"
        // §9.15 复测：contents 非 nil 不代表非空（全透明位图=标签永不显示）——采样 alpha 覆盖率
        if let cg = ll?.contents as! CGImage? {
            let w = 8, h = 4
            if let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
                let buf = ctx.data!.assumingMemoryBound(to: UInt8.self)
                let opaque = (0..<w*h).filter { buf[$0*4+3] > 40 }.count
                llInfo += " pxOpaque=\(opaque)/\(w*h) dims=\(cg.width)x\(cg.height)"
            }
        }
        return "frame=\(cell.frame) gridBounds=\(grid.bounds) gridFrame=\(grid.frame)" + plInfo + llInfo + " " +
            "m=(a:\(String(format: "%.3f", m.a)),b:\(String(format: "%.3f", m.b)),c:\(String(format: "%.3f", m.c)),d:\(String(format: "%.3f", m.d)),tx:\(String(format: "%.1f", m.tx)),ty:\(String(format: "%.1f", m.ty))) " +
            "pose0=(\(String(format: "%.1f", pose.0)),\(String(format: "%.1f", pose.1)),sc:\(String(format: "%.2f", pose.2)))"
    }
    /// 调试导出：子视图树（递归类名+frame，找多余渲染层）
    var probeViewTree: String {
        func walk(_ v: NSView, depth: Int) -> String {
            let ind = String(repeating: "  ", count: depth)
            var s = "\n\(ind)\(String(describing: type(of: v))) frame=(\(v.frame.origin.x.rounded()),\(v.frame.origin.y.rounded()),\(v.frame.width.rounded()),\(v.frame.height.rounded())) hidden=\(v.isHidden) sub=\(v.subviews.count)"
            if depth < 4 {
                for sub in v.subviews { s += walk(sub, depth: depth + 1) }
            }
            return s
        }
        return walk(self, depth: 0)
    }

    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // 引擎生命周期跟随桌面层上/下屏（遮挡轮询与停帧语义在引擎内部）
        dance.setVisible(window != nil)
    }

    /// 跳舞态图标飞离布局位：AppKit hitTest 走 frame（不感知 layer 变换），
    /// 用引擎的逆变换命中找真实被点的格子（双击打开语义保持）。
    override func hitTest(_ point: NSPoint) -> NSView? {
        // §9.6：game+human 自己玩——格子不命中测试（拖动转向直达舞台，点击不误启动图标）
        if dance.snakeInputActive { return self }
        if SettingsCenter.shared.schema.desktopPresentation == "dance", let layout = layoutView {
            let local = layout.convert(point, from: self)
            if let cell = dance.hitCell(at: local) { return cell }
        }
        return super.hitTest(point)
    }

    /// §9.31：收拢态空白处右键 → 转发 Finder 原生菜单（覆盖 snakeInputActive 命中 self
    /// 的场景与所有空白处冒泡；图标命中走 GridCell 自有菜单，不会到这里）
    override func rightMouseDown(with event: NSEvent) {
        DesktopEventForward.forwardRightClick(event: event, in: self)
    }

    /// 收拢时保持桌面显示的条目：ShowAll 开 = 全部应用与文件；关 = 逐个勾选清单
    /// （文件夹不参与钉选；M4.1 desktopShelfShowAll，PRD §7.1）
    func refresh() {
        if ProcessInfo.processInfo.arguments.contains("--dance-probe") {
            print("[refresh] called on \(ObjectIdentifier(self).hashValue) lastConfig=\(lastConfig != nil) pending=\(rebuildPending)")
        }
        let base = AppIndex.entries.filter {
            ($0.kind == .app || $0.kind == .desktopFile) && $0.folderID == nil
        }
        let pinned: [Entry]
        if SettingsCenter.shared.schema.desktopShelfShowAll {
            pinned = base
        } else {
            let visible = Set(DesktopVisibleStore.keys)
            pinned = base.filter { visible.contains($0.hiddenKey) }
        }

        // 排列解析：跳舞/游戏呈现固定用 GridView 作 home 提供者（§9.1/§9.6）；静态排列 = follow 语义
        let s = SettingsCenter.shared.schema
        let isDance = s.desktopPresentation == "dance" || s.desktopPresentation == "game"
        // §9.6：game 呈现按「游戏选择」强制有状态模式（§9.25 tetris 落地；下拉不外露）
        let danceModeKey = s.desktopPresentation == "game"
            ? (s.desktopGameMode == "tetris" ? "tetris" : "snake")
            : s.desktopDanceMode
        let mode: LayoutModeOption = isDance ? .grid
            : (s.desktopShelfLayout == .follow
                ? s.layoutMode
                : LayoutModeOption(rawValue: s.desktopShelfLayout.rawValue) ?? .grid)
        // §9.19：名称标签分流——静态排列用 desktopShelfLabels（默认开），
        // 跳舞/游戏用 desktopDanceLabels（默认关：移动标签是噪音且破坏拼形轮廓）；
        // §9.25：tetris 棋盘内标签强制关（棋盘语义，标签是噪音）
        let isTetris = s.desktopPresentation == "game" && s.desktopGameMode == "tetris"
        let labels = isTetris ? false : (isDance ? s.desktopDanceLabels : s.desktopShelfLabels)

        // 排列模式或标签/分页态变了 → 重建布局实例（§9.4：跳舞单页、静态分页）
        // §9.11：重建包裹禁隐式动画（呈现切换闪动卡顿）
        // §9.12：重建移出点击事件栈——同步重建（几何计算+全格子布局+layer 树重建）
        // 是「切桌面排列卡顿」主因；下一拍 async 直接执行重建体并重新装载，
        // rebuildPending 合并连续触发（async 体内先清标记再重建，防无限重调度）
        if layoutView == nil || lastConfig.map({ $0.mode != mode || $0.labels != labels || $0.paging != !isDance }) ?? true {
            // §9.13：自检/诊断模式重建同步执行——手动 RunLoop.run 不服务主队列 async，
            // async 路径在自检里永不执行（layoutView 恒 nil / lastConfig 恒旧），必须显式同步
            if CommandLine.arguments.contains("--self-test") {
                pendingRebuild = (mode, labels, !isDance)
                rebuildPending = true   // flush 的 guard 依赖此标记
                flushPendingRebuild()
                return
            }
            let m = mode, lb = labels, pg = !isDance
            pendingRebuild = (m, lb, pg)
            if !rebuildPending {
                rebuildPending = true
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    // §9.14：不在闭包里清 rebuildPending——flush 的 guard 依赖此标记，
                    // 闭包预清会让 flush 永远早退（§9.13 回归：桌面层重建静默失效）
                    self.flushPendingRebuild()   // 清标记 + 重建 + 装载条目 + configure
                }
            }
            return
        }

        // Grid 模式按桌面层独立顺序键重排（tech-design §8.6 desktopShelfOrder）；
        // 几何排列（蜂窝/圆盘/星球）由布局内部按常用度排序，Shelf 保持输入顺序
        var ordered: [Entry]
        if let grid = layoutView as? GridView {
            ordered = DesktopShelfOrder.applied(to: pinned.map { $0.hiddenKey })
                .compactMap { key in pinned.first { $0.hiddenKey == key } }
            grid.moveOrder = { DesktopShelfOrder.move(entries: $0, from: $1, to: $2) }
            grid.onOrderChanged = { [weak self] in self?.refresh() }
        } else {
            ordered = pinned
        }

        // 跳舞图标个数上限（§9.1 对齐 Windows DanceCountLimit：0=全部）
        // 注意顺序（tech-design §9.3）：configure（触发 startEntrance 捕获格子 frame 作入场起点）
        // 必须在布局重建+立即布局之后——否则静态(星球)切跳舞时入场起点捕获的是旧散布位
        if isDance {
            let cnt = s.desktopDanceIconCount
            if cnt > 0, ordered.count > cnt { ordered = Array(ordered.prefix(cnt)) }
            (layoutView as? GridView)?.deferCellShow = true   // §9.11 新格子首拍显形
        } else {
            (layoutView as? GridView)?.deferCellShow = false
        }
        layoutView?.onActivate = { [weak self] entry in
            // 双击启动（M5 双击飞出随动效引擎退役——Windows 跳舞/静态均为直接启动语义）
            NSWorkspace.shared.open(entry.path)
            UsageStore.increment(key: entry.hiddenKey)
        }
        layoutView?.update(entries: ordered)

        // 关键：update 只标记 needsLayout，实际布局要等窗口的更新周期（事件驱动）。
        // 壁纸窗是无事件、非 key 的常驻面板，可能永远等不到布局轮次 → 格子停留在
        // frame = .zero，肉眼不可见（自检因 RunLoop 高频活动而掩盖了此问题）。
        // 此处显式立即布局，不依赖窗口事件。
        layoutView?.layoutSubtreeIfNeeded()

        if isDance {
            dance.configure(entries: ordered, danceMode: danceModeKey)
        } else {
            dance.deactivate()   // 切回静态排列：停引擎并复位格子变换（不重建阴影）
        }
    }

    /// §9.13：同步冲刷待重建（自检/诊断用手动 RunLoop 不服务主队列 async，需显式驱动）
    func flushPendingRebuild() {
        if ProcessInfo.processInfo.arguments.contains("--dance-probe") {
            print("[flush] on \(ObjectIdentifier(self).hashValue) pending=\(rebuildPending) cfg=\(pendingRebuild != nil)")
        }
        guard rebuildPending, let cfg = pendingRebuild else { return }
        rebuildPending = false
        rebuildLayout(mode: cfg.mode, labels: cfg.labels, paging: cfg.paging)
        refresh()   // 重建完成后装载条目 + configure
    }

    /// §9.12：布局实例同步重建（含禁动画包裹）——refresh 的 async 分支调用
    private func rebuildLayout(mode: LayoutModeOption, labels: Bool, paging: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutView?.removeFromSuperview()
        let view = Self.makeLayout(mode)
        view.context = .desktop
        view.metrics = .desktop(labels: labels, paging: paging)
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view)
        layoutView = view
        lastConfig = (mode, labels, paging)
        CATransaction.commit()
    }

    /// 自检/诊断：当前装载条目数
    var layoutItemCount: Int { layoutView?.itemCount ?? 0 }

    /// §9.13 诊断：refresh 内部状态快照（自检舞蹈段 0/0 排查用）
    var shelfDebugRefreshState: String {
        "lastConfig=\(lastConfig.map { "\($0.mode) labels=\($0.labels) paging=\($0.paging)" } ?? "nil") rebuildPending=\(rebuildPending) visibleKeys=\(DesktopVisibleStore.keys.count) presentation=\(SettingsCenter.shared.schema.desktopPresentation)"
    }
    /// 自检/诊断：布局视图本体（像素级诊断用）
    var layoutViewForDebug: NSView? { layoutView }
    /// 自检/诊断：模式、布局类型与装载情况
    var layoutDebugDescription: String {
        let cfg = lastConfig.map { "\($0.mode.rawValue) labels=\($0.labels)" } ?? "nil"
        return "cfg=\(cfg) type=\(String(describing: type(of: layoutView))) items=\(layoutItemCount)"
    }

    /// 与 Panel 同款工厂（启动台/桌面层共用布局实现，tech-design §8.7）
    private static func makeLayout(_ mode: LayoutModeOption) -> LauncherLayout {
        let view: LauncherLayout
        switch mode {
        case .grid: view = GridView(frame: .zero)
        case .honeycomb: view = HoneycombView(frame: .zero)
        case .ring: view = RingView(frame: .zero)
        case .shelf: view = ShelfView(frame: .zero)
        case .sphere: view = SphereView(frame: .zero)
        }
        return view
    }

    override func layout() {
        super.layout()
        layoutView?.frame = bounds
    }
}
