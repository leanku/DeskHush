import AppKit

// MARK: - 过渡效果（M3，tech-design §8.2，对应 PRD §6）
// 协议化替换 Panel show/dismiss 中的硬编码动画：背景动画作用于启动台容器层，
// cells 动画作用于布局视图当前可见格子。翻页动画是布局内行为，不在本体系。
// 系统开启「减少动效」时全部退化为纯淡入淡出（0.1s）。

enum TransitionEffects {

    static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    // MARK: 入场（Panel 整层 alpha 0→1 由 PanelController 统一保留，此处叠加效果层）

    static func show(_ effect: TransitionOption, container: NSView, cells: [NSView]) {
        // 图标飞入彩蛋（tech-design §8.5）：开启时替代 cells 入场动画，与过渡叠加只保留背景部分
        if SettingsCenter.shared.schema.experimentalIconFlyIn, !reduceMotion {
            flyIn(cells, container: container)
            return
        }
        if reduceMotion { fadeIn(cells, duration: 0.1); return }
        switch effect {
        case .veil:
            // 毛玻璃淡入 + 图标波浪式缩落（相邻错峰 20ms，scale 1.18→1.0，图标由透明渐显）
            stagger(cells, delay: 0.02) { cell, delay in
                cell.alphaValue = 0
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.22
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    cell.animator().alphaValue = 1
                }
                animate(cell, delay: delay, duration: 0.22) { $0.layerScale(1.18, then: 1.0) }
            }
        case .zoom:
            // 整层 1.35x→1.0「镜头后拉」，图标随镜头错峰浮现（与 Veil 的波浪缩落明显区分）
            container.layerScale(1.35, then: 1.0, duration: 0.35)
            stagger(cells, delay: 0.015) { cell, delay in
                cell.alphaValue = 0
                animate(cell, delay: delay, duration: 0.25) { view in
                    NSAnimationContext.runAnimationGroup { ctx in
                        ctx.duration = 0.25
                        ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                        view.animator().alphaValue = 1
                    }
                }
            }
        case .blinds:
            // 背景自顶部整幅滑入 + 网格自底大幅推入（位移是四种里最大的，辨识度最高）
            let dy = container.bounds.height
            container.layerTranslate(dx: 0, dy: -dy, then: .zero, duration: 0.3)
            stagger(cells, delay: 0.015) { cell, delay in
                cell.layerTranslate(dx: 0, dy: 60, then: .zero, duration: 0.25, delay: delay)
            }
        case .hush:
            // 从屏幕中心涟漪向外铺开（按距中心排序错峰，涟漪落差 1.3x）
            ripple(cells, container: container)
        }
    }

    // MARK: 退场（整层淡出 + orderOut 由 PanelController 统一处理，此处只做效果层叠加）

    static func hide(_ effect: TransitionOption, container: NSView, cells: [NSView]) {
        guard !reduceMotion else { return }
        switch effect {
        case .veil, .zoom:
            break   // 整层淡出已由 Panel 的 alpha 动画承担
        case .blinds:
            // 反向：背景上滑出
            let dy = container.bounds.height
            container.layerTranslate(dx: 0, dy: 0, then: NSPoint(x: 0, y: -dy), duration: 0.2)
        case .hush:
            // 收缩回中心
            ripple(cells, container: container, reverse: true)
        }
    }

    // MARK: 动画基元（CATransform 层动画，不污染 frame/布局状态）

    private static func stagger(_ cells: [NSView], delay: TimeInterval,
                                apply: (NSView, TimeInterval) -> Void) {
        for (i, cell) in cells.enumerated() {
            apply(cell, TimeInterval(i) * delay)
        }
    }

    /// Hush 涟漪：cells 按与屏幕中心距离排序错峰缩落；reverse = 收缩回中心
    private static func ripple(_ cells: [NSView], container: NSView, reverse: Bool = false) {
        let center = NSPoint(x: container.bounds.midX, y: container.bounds.midY)
        let ordered = cells.sorted {
            let a = $0.frameCenter(in: container), b = $1.frameCenter(in: container)
            return hypot(a.x - center.x, a.y - center.y) < hypot(b.x - center.x, b.y - center.y)
        }
        stagger(ordered, delay: 0.018) { cell, delay in
            if reverse {
                cell.layerScale(1.0, then: 0.0, duration: 0.15, delay: delay)
                cell.animator().alphaValue = 0
            } else {
                animate(cell, delay: delay, duration: 0.22) { $0.layerScale(1.3, then: 1.0) }
            }
        }
    }

    /// 图标飞入彩蛋（PRD §4：呼出瞬间图标"跑"进网格；弹簧动画 + 10ms 错峰）
    /// 起点为屏缘随机点（桌面文件的真实排列位置 Finder 不公开，tech-design 回填时注明）。
    private static func flyIn(_ cells: [NSView], container: NSView) {
        for (i, cell) in cells.enumerated() {
            let start = Self.randomEdgePoint(in: container.bounds)
            cell.layerFly(from: start, delay: TimeInterval(i) * 0.01)
        }
    }

    private static func randomEdgePoint(in bounds: NSRect) -> NSPoint {
        let edge = Int.random(in: 0..<4)
        switch edge {
        case 0: return NSPoint(x: bounds.width * CGFloat.random(in: 0...1), y: -80)
        case 1: return NSPoint(x: bounds.width * CGFloat.random(in: 0...1), y: bounds.height + 80)
        case 2: return NSPoint(x: -80, y: bounds.height * CGFloat.random(in: 0...1))
        default: return NSPoint(x: bounds.width + 80, y: bounds.height * CGFloat.random(in: 0...1))
        }
    }

    private static func animate(_ view: NSView, delay: TimeInterval, duration: TimeInterval, transform: @escaping (NSView) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            transform(view)
        }
    }

    private static func fadeIn(_ cells: [NSView], duration: TimeInterval) {
        for cell in cells {
            cell.alphaValue = 0
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = duration
                cell.animator().alphaValue = 1
            }
        }
    }

    private static func fadeOut(_ view: NSView, duration: TimeInterval, completion: (() -> Void)?) {
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            view.animator().alphaValue = 0
        }, completionHandler: completion)
    }
}

// MARK: CATransform 助手（动画结束后立即复位，不与 needsLayout 重排冲突）
// internal：Grid 翻页 / 布局缓动也复用这些基元

extension NSView {

    func frameCenter(in view: NSView) -> NSPoint {
        let f = convert(frame, to: view)
        return NSPoint(x: f.midX, y: f.midY)
    }

    /// 图标飞入：CASpringAnimation 位移（tech-design §8.5）
    func layerFly(from start: NSPoint, delay: TimeInterval) {
        wantsLayer = true
        guard let layer = layer else { return }
        let anim = CASpringAnimation(keyPath: "position")
        anim.fromValue = NSValue(point: start)
        anim.toValue = NSValue(point: NSPoint(x: layer.position.x, y: layer.position.y))
        anim.stiffness = 180
        anim.damping = 20
        anim.mass = 1
        anim.duration = anim.settlingDuration
        anim.beginTime = CACurrentMediaTime() + delay
        anim.fillMode = .both
        anim.isRemovedOnCompletion = true
        layer.add(anim, forKey: "deskHushFlyIn")
    }

    /// 弹簧滑入：模型位置已是终点，layer 从 offset 处弹簧滑到模型位置（翻页/落位用）。
    /// offset 为相对终点的位移（layer 坐标系 y 向上，调用方注意方向取反）。
    func layerSpring(fromOffset dx: CGFloat, dy: CGFloat, delay: TimeInterval = 0) {
        wantsLayer = true
        guard let layer = layer else { return }
        let anim = CASpringAnimation(keyPath: "position")
        anim.fromValue = NSValue(point: NSPoint(x: layer.position.x + dx, y: layer.position.y + dy))
        anim.toValue = NSValue(point: layer.position)
        anim.stiffness = 220
        anim.damping = 24
        anim.mass = 1
        anim.duration = anim.settlingDuration
        anim.beginTime = CACurrentMediaTime() + delay
        anim.fillMode = .both
        anim.isRemovedOnCompletion = true
        layer.add(anim, forKey: "deskHushSpring")
    }

    /// scale from→then（动画后复位到 1.0，避免布局重排时残留 transform）
    func layerScale(_ from: CGFloat, then to: CGFloat, duration: TimeInterval = 0.18, delay: TimeInterval = 0) {
        wantsLayer = true
        guard let layer = layer else { return }
        let anim = CABasicAnimation(keyPath: "transform.scale")
        anim.fromValue = from
        anim.toValue = to
        anim.duration = duration
        anim.beginTime = CACurrentMediaTime() + delay
        anim.fillMode = .both
        anim.isRemovedOnCompletion = true
        layer.add(anim, forKey: "deskHushScale")
    }

    /// 平移 from(dx,dy)→终点 to；结束后移除动画（布局重排时 transform 自然归零）
    func layerTranslate(dx: CGFloat, dy: CGFloat, then to: NSPoint, duration: TimeInterval = 0.25, delay: TimeInterval = 0) {
        wantsLayer = true
        guard let layer = layer else { return }
        for (keyPath, fromValue, toValue) in [
            ("transform.translation.x", dx, to.x),
            ("transform.translation.y", dy, to.y),
        ] {
            let anim = CABasicAnimation(keyPath: keyPath)
            anim.fromValue = fromValue as NSNumber
            anim.toValue = toValue as NSNumber
            anim.duration = duration
            anim.beginTime = CACurrentMediaTime() + delay
            anim.fillMode = .both
            anim.isRemovedOnCompletion = false
            layer.add(anim, forKey: "deskHushTranslate.\(keyPath)")
            DispatchQueue.main.asyncAfter(deadline: .now() + delay + duration + 0.05) {
                layer.removeAnimation(forKey: "deskHushTranslate.\(keyPath)")
            }
        }
    }
}
