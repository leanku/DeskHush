import AppKit

// MARK: - 桌面动效引擎（M5，tech-design §8.8，PRD §4 桌面动效）
//
// 架构原则：动画只施加在格子 layer 的 transform 上（offset/scale），不污染 frame 布局——
// 与拖拽排序、翻页等 frame 级逻辑零冲突；经 LauncherLayout.visibleCells 读取格子，
// 五种排列模式（Grid/Honeycomb/Ring/Shelf/Sphere）自动全部生效。
//
// 功耗状态机：active(120Hz) → idle(鼠标 10s 未动，30Hz) → suspended(60s 未动 /
// 前台全屏应用遮挡 / 系统减少动效 / 总开关关) → 任一恢复条件成立即回 active。
// suspended 态 ticker 整体 invalidate，常驻功耗趋近零。

final class DesktopMotionEngine {

    enum MotionState { case active, idle, suspended }

    private enum Const {
        static let idleAfter: TimeInterval = 10      // 鼠标空闲降频阈值
        static let suspendAfter: TimeInterval = 60   // 鼠标空闲暂停阈值
        static let breathPeriod: TimeInterval = 4.0  // 呼吸周期（秒）
        static let springK: CGFloat = 30             // 扰动弹簧回复刚度（1/s²）
        static let damping: CGFloat = 6              // 扰动阻尼（1/s）
        static let maxOffset: CGFloat = 60           // 扰动位移上限（防失控）
        static let wallpaperLevel: Int = -2147483601 // 壁纸窗层级（Tidy.swift 同源）
        static let occlusionCheckInterval: TimeInterval = 1
    }

    /// 格子视图提供者（布局实例可能在模式切换时重建，用闭包弱引用实时取）
    private let layoutProvider: () -> (NSView & LauncherLayout)?

    private(set) var state: MotionState = .active

    private var ticker: Timer?
    private var occlusionTimer: Timer?
    private var settingsObserver: NSObjectProtocol?
    private var clock: CFTimeInterval = 0        // 引擎累计时间（呼吸相位基准）
    private var lastTick: CFTimeInterval = 0
    private var lastMouse: NSPoint?
    private var idleSeconds: TimeInterval = 0
    /// 遮挡标记（1s 轮询更新；step 只读缓存，不逐帧查窗口列表）
    private var occluded = false

    /// 扰动物理：格子 → 位移/速度（px，布局视图坐标系，施加在 layer transform）
    private var offsets: [ObjectIdentifier: CGVector] = [:]
    private var velocities: [ObjectIdentifier: CGVector] = [:]

    // 设置直读（每次 step 读取，响应即时；schema 读取为内存属性，开销可忽略）
    /// 测试注入点：非 nil 时覆盖总开关读取（自检用，不触真实设置）
    var enabledOverride: Bool?
    private var isEnabled: Bool { enabledOverride ?? SettingsCenter.shared.schema.desktopMotionEnabled }
    private var intensity: MotionIntensity { SettingsCenter.shared.schema.desktopMotionIntensity }
    private var reduceMotionActive: Bool {
        (CFPreferencesCopyAppValue("reduceMotion" as CFString,
                                   "com.apple.universalaccess" as CFString) as? Bool) ?? false
    }

    init(layoutProvider: @escaping () -> (NSView & LauncherLayout)?) {
        self.layoutProvider = layoutProvider
    }

    // MARK: 生命周期

    /// 开始驱动（桌面层上屏时调用；重复调用无害）
    func start() {
        stop()
        registerSettingsObserver()
        occlusionTimer = Timer.scheduledTimer(
            withTimeInterval: Const.occlusionCheckInterval, repeats: true
        ) { [weak self] _ in
            guard let self else { return }
            self.occluded = self.computeOccluded()
            self.step(mouseMoved: false, dt: Const.occlusionCheckInterval)
        }
        step(mouseMoved: true, dt: 0)   // 初始状态判定
    }

    /// 完全停止（桌面层下屏/销毁时调用）
    func stop() {
        ticker?.invalidate(); ticker = nil
        occlusionTimer?.invalidate(); occlusionTimer = nil
        if let o = settingsObserver { NotificationCenter.default.removeObserver(o); settingsObserver = nil }
        state = .suspended
        resetTransforms()
    }

    private func registerSettingsObserver() {
        settingsObserver = NotificationCenter.default.addObserver(
            forName: SettingsCenter.changedNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // 开关/强度变化即时重判（suspended 时 ticker 已停，靠此唤醒）
            self?.step(mouseMoved: true, dt: 0)
        }
    }

    // MARK: 状态机（自检可直调；occluded 为 1s 轮询缓存）

    func step(mouseMoved: Bool, dt: TimeInterval) {
        if mouseMoved { idleSeconds = 0 } else { idleSeconds += dt }
        let next: MotionState
        if !isEnabled || reduceMotionActive || occluded || idleSeconds >= Const.suspendAfter {
            next = .suspended
        } else if idleSeconds >= Const.idleAfter {
            next = .idle
        } else {
            next = .active
        }
        if next != state {
            state = next
            rebuildTicker()
            if next == .suspended { resetTransforms() }
        }
        switch state {
        case .active, .idle: animate(dt: dt)
        case .suspended: break
        }
    }

    private func rebuildTicker() {
        ticker?.invalidate(); ticker = nil
        guard state != .suspended else { return }
        let interval: TimeInterval = state == .active ? 1.0 / 120.0 : 1.0 / 30.0
        ticker = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.tickFromTimer()
        }
    }

    private func tickFromTimer() {
        let now = CACurrentMediaTime()
        let dt = lastTick == 0 ? 0 : min(now - lastTick, 0.1)   // 首帧/长卡顿钳制
        lastTick = now
        let mouse = NSEvent.mouseLocation
        let moved = lastMouse.map { hypot(mouse.x - $0.x, mouse.y - $0.y) > 0.5 } ?? true
        lastMouse = mouse
        step(mouseMoved: moved, dt: dt)
    }

    // MARK: 遮挡检测（前台全屏应用 / 启动台打开 / 减少动效）

    private func computeOccluded() -> Bool {
        if PanelController.shared.isVisible { return true }   // 启动台盖在桌面上
        if reduceMotionActive { return true }
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
                as? [[String: Any]] else { return false }
        let myPID = ProcessInfo.processInfo.processIdentifier
        let screens = NSScreen.screens.map { $0.frame.size }
        for w in list {
            // 只看高于壁纸窗层级的他进程窗口（桌面图标层以下的不算遮挡）
            let layer = w[kCGWindowLayer as String] as? Int ?? 0
            guard layer > Const.wallpaperLevel else { continue }
            guard let pid = w[kCGWindowOwnerPID as String] as? Int,
                  pid != myPID else { continue }
            guard let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
            let size = CGSize(width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            // 覆盖任一整屏 = 全屏应用遮挡（尺寸判定足够：全屏窗口必 ≥ 屏幕尺寸）
            if screens.contains(where: { size.width >= $0.width && size.height >= $0.height }) {
                return true
            }
        }
        return false
    }

    // MARK: 逐帧动画（呼吸漂浮 + 扰动弹簧）

    private func animate(dt: TimeInterval) {
        guard dt > 0, let layout = layoutProvider() else { return }
        clock += dt
        let p = intensity.motionParams

        // 鼠标 → 布局视图坐标（NSEvent.mouseLocation 为全局屏幕坐标，无需辅助功能权限）
        var mouseLocal: NSPoint?
        if let win = layout.window {
            let origin = win.convertFromScreen(NSRect(origin: NSEvent.mouseLocation, size: .zero)).origin
            mouseLocal = layout.convert(origin, from: nil)
        }

        let cells = layout.visibleCells
        CATransaction.begin()
        CATransaction.setDisableActions(true)   // 逐帧写模型 transform，禁隐式动画防抖
        for (i, cell) in cells.enumerated() {
            let key = ObjectIdentifier(cell)

            // 1) 闲置呼吸/漂浮：相位错开（phase = i·0.7），周期 4s
            let phase = Double(i) * 0.7
            let breathY = p.amp * CGFloat(sin(clock * 2 * .pi / Const.breathPeriod + phase))
            let breathScale = 1 + p.breath * CGFloat(sin(clock * 2 * .pi / Const.breathPeriod * 0.6 + phase))

            // 2) 鼠标扰动力场：推开 + 弹簧回位 + 阻尼（半隐式欧拉积分）
            var off = offsets[key] ?? .zero
            var vel = velocities[key] ?? .zero
            if let mouse = mouseLocal {
                let center = NSPoint(x: cell.frame.midX, y: cell.frame.midY)
                let d = hypot(center.x - mouse.x, center.y - mouse.y)
                if d < p.radius, d > 0.5 {
                    let f = p.force * (1 - CGFloat(d) / p.radius)
                    vel = CGVector(
                        dx: vel.dx + (center.x - mouse.x) / CGFloat(d) * f * CGFloat(dt),
                        dy: vel.dy + (center.y - mouse.y) / CGFloat(d) * f * CGFloat(dt)
                    )
                }
            }
            vel = CGVector(
                dx: vel.dx * (1 - Const.damping * CGFloat(dt)) - off.dx * Const.springK * CGFloat(dt),
                dy: vel.dy * (1 - Const.damping * CGFloat(dt)) - off.dy * Const.springK * CGFloat(dt)
            )
            off = CGVector(
                dx: min(Const.maxOffset, max(-Const.maxOffset, off.dx + vel.dx * CGFloat(dt))),
                dy: min(Const.maxOffset, max(-Const.maxOffset, off.dy + vel.dy * CGFloat(dt)))
            )
            offsets[key] = off
            velocities[key] = vel

            let tr = CGAffineTransform(
                translationX: off.dx, y: off.dy + breathY
            ).scaledBy(x: breathScale, y: breathScale)
            cell.layer?.setAffineTransform(tr)
        }
        CATransaction.commit()

        // 回收已消失格子的物理状态（布局重建后键不泄漏）
        let alive = Set(cells.map { ObjectIdentifier($0) })
        offsets = offsets.filter { alive.contains($0.key) }
        velocities = velocities.filter { alive.contains($0.key) }
    }

    private func resetTransforms() {
        clock = 0
        offsets = [:]
        velocities = [:]
        for cell in layoutProvider()?.visibleCells ?? [] {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            cell.layer?.setAffineTransform(.identity)
            CATransaction.commit()
        }
    }

    // MARK: 双击启动飞出（tech-design §8.8：图标飞向屏幕中心淡出后复位，再真正启动）

    func flyOut(entry: Entry, activate: @escaping () -> Void) {
        guard let layout = layoutProvider() else { activate(); return }
        let bounds = layout.bounds
        guard let cell = layout.visibleCells.first(where: {
            ($0 as? GridCell)?.entry.hiddenKey == entry.hiddenKey
        }), let layer = cell.layer else { activate(); return }

        let dx = bounds.midX - cell.frame.midX
        let dy = bounds.midY - cell.frame.midY

        // 平移+缩放+淡出拆成 keyPath 动画（macOS 的 CABasicAnimation transform 值包装繁琐，
        // 分轴 keyPath 更直观且不触碰模型 transform——动画结束后格子自然复位）
        func anim(_ keyPath: String, from: CGFloat, to: CGFloat) -> CABasicAnimation {
            let a = CABasicAnimation(keyPath: keyPath)
            a.fromValue = from
            a.toValue = to
            a.duration = 0.35
            a.timingFunction = CAMediaTimingFunction(name: .easeIn)
            return a
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock {
            layer.removeAnimation(forKey: "motionFlyX")
            layer.removeAnimation(forKey: "motionFlyY")
            layer.removeAnimation(forKey: "motionShrink")
            layer.removeAnimation(forKey: "motionFade")
            activate()   // 动画完成才真正启动应用
        }
        layer.add(anim("transform.translation.x", from: 0, to: dx), forKey: "motionFlyX")
        layer.add(anim("transform.translation.y", from: 0, to: dy), forKey: "motionFlyY")
        layer.add(anim("transform.scale", from: 1, to: 0.3), forKey: "motionShrink")
        layer.add(anim("opacity", from: 1, to: 0), forKey: "motionFade")
        CATransaction.commit()
    }
}
