import AppKit
import ScreenCaptureKit

// MARK: - 壁纸供给
// tech-design「壁纸渲染保真」三级兜底；策略参考 DesktopDance 公开描述的行为，实现独立编写。
// 红线：绝不主动申请录屏权限（CGPreflightScreenCaptureAccess 只探测、不弹窗）。
enum WallpaperProvider {

    /// 取某屏壁纸画面，主线程回调。三级依次尝试：截壁纸层 → 壁纸文件 → nil（调用方纯色兜底）。
    static func image(for screen: NSScreen, completion: @escaping (CGImage?) -> Void) {
        if CGPreflightScreenCaptureAccess() {
            captureWallpaperLayer(for: screen) { img in
                if let img {
                    DispatchQueue.main.async { completion(img) }
                } else {
                    fromFileAsync(screen: screen, completion: completion)
                }
            }
        } else {
            fromFileAsync(screen: screen, completion: completion)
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

    /// 各帧平均亮度缓存（动态壁纸 heic 解码较慢，按 URL 记一次；仅后台队列访问）
    private static var luminanceCache: [URL: [Double]] = [:]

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
            let measured = (0..<count).compactMap { luminance(of: CGImageSourceCreateImageAtIndex(src, $0, nil)) }
            guard measured.count == count else { return CGImageSourceCreateImageAtIndex(src, 0, nil) }
            luminanceCache[url] = measured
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

    /// 图片就绪回调（TidyController 用于"全部就绪再落幕"的节流）
    var onReady: (() -> Void)?
    private(set) var isReady = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        // 落幕前的底色：避免壁纸加载完成前透出真桌面
        layer?.backgroundColor = NSColor(white: 0.08, alpha: 1).cgColor
    }

    required init?(coder: NSCoder) { fatalError("不支持从 nib 创建") }

    /// 主线程调用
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
        if !isReady {
            isReady = true
            onReady?()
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
    /// 已就绪壁纸窗计数（自检 + 落幕节流用）
    private(set) var readyWallpaperCount = 0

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
                self?.readyWallpaperCount += 1
                if self?.readyWallpaperCount == pending { tryReveal() }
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
    }

    private func refreshWallpapers() {
        for (window, screen) in zip(wallpaperWindows, NSScreen.screens) {
            guard let view = window.contentView as? WallpaperView else { continue }
            WallpaperProvider.image(for: screen) { [weak view] img in
                guard let view, view.window != nil else { return }   // 窗口可能已被重建
                view.display(img, fallbackFor: screen)
            }
        }
    }

    private static func makeWallpaperWindow(for screen: NSScreen) -> NSWindow {
        let window = NSWindow(
            contentRect: screen.frame,
            styleMask: [.borderless],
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
