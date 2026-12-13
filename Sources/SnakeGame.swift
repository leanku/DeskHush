import Foundation
import CoreGraphics
import AppKit

/// 桌面游戏·贪吃蛇（tech-design §9.6，移植 Windows §8.20/§8.21/§8.21R SnakeGame.cs）。
/// 有状态模式（区别于编舞的确定性函数）：tick 按 DanceTempo.dBeat 累计推进（每 0.4 拍走一格），
/// 渲染仍走 DancePose 管线——DanceEngine 的入场/暂停/还原/遮挡/差量格子全部复用。
/// 语义：格子 min(W,H)/18（≥44px）；图标视觉≈格子 0.85（scale 基准 = 图标图像尺寸
/// GridView.Const.iconSize——规避 Windows m68p 的 CellWidth 误基线）；插值滑行；吃食尾节
/// 脉冲（Glow 衰减）；食物 2 拍正弦呼吸；蛇头角度最短角路径插值；撞墙/撞身判死用「尾巴
/// 同拍让位」（不吃时尾格可进）；吃食蛇身+1（上限 n-1，留 1 个当食物）；满盘通关重开。
/// 状态按舞台尺寸 (W,H) 分键（对齐 Windows §8.21R 多屏分局；Mac 单主屏下恒单局）。
enum SnakeGame {

    struct Cell: Equatable {
        var x: Int
        var y: Int
    }

    /// 舞台尺寸键（CGSize 在旧 macOS 上未承诺 Hashable，自定结构替代）
    private struct StageKey: Hashable {
        let w: CGFloat
        let h: CGFloat
    }

    /// 单局状态（按舞台尺寸分键）。
    final class GameState {
        var body: [Cell] = []
        var oldBody: [Cell] = []       // 上一 tick 快照（插值渲染起点）
        var dir = Cell(x: 1, y: 0)
        var prevDir = Cell(x: 1, y: 0)
        // 转向输入队列（§8.21R）：只存最后一个会丢连按拐弯；缓冲 3 个依次消费，
        // 无效项（掉头/同向）丢弃取下一个
        var pending: [Cell] = []
        var food = Cell(x: 0, y: 0)
        var lastN = -1
        var lastPlay = ""
        var tickAcc: Double = 0
        var glow: Double = 0           // 吃食脉冲（尾节放大），随节拍衰减
        var cols = 0
        var rows = 0
        // §9.27 弹簧平滑渲染态（只作用于渲染层，几何/棋盘逻辑零改动）
        var smP: [CGPoint] = []        // 逐节平滑位置（index 对齐 body）
        var smV: [CGPoint] = []        // 逐节平滑速度（临界阻尼弹簧状态量）
        // §9.27 ③吃食动画计时（仅新食物淡入；初值>时长=不播动画，重开归 10）
        var foodAge: Double = 10       // 食物淡入计时（s），placeFood 归零
        // §9.27 ④重开过渡（串行：旧局蛇淡出 0.35s → 新局蛇淡入 0.35s，期间游戏冻结）
        var exitActive = false         // 退场中（旧局蛇淡出，快照渲染）
        var exitAge: Double = 0        // 退场计时（s）
        var exitPoses: [CGPoint] = []  // 旧局蛇弹簧位快照（退场渲染源）
        var enterAge: Double = 10      // 进场计时（s）；初值>enterDur=不播（reset 归 0）
    }

    static let beatsPerCell = 0.4   // 0.4 拍/格（120 BPM = 2.5 格/秒，速度滑块等比缩放）
    // §9.27 观感参数（真机复测后可调）
    static let springOmega = 22.0   // ①临界阻尼弹簧角频率 rad/s：位置+速度双连续（丝滑本质），
                                    //  稳态跟踪滞后 ≈ 2·格速/ω ≈ 0.45 格（头略滞后于格位属预期）
    static let aiPersistence = 0.45 // ②AI 持向减免（格）：直行不增距就延续——消斜向逼近之字步
    static let foodFadeDur = 0.35   // ③新食物淡入时长（s）；吃食过渡=原版尾节 glow 脉冲（无其他动画）
    static let exitDur = 0.35       // ④重开退场时长（s）：旧局蛇淡出+轻微收缩
    static let enterDur = 0.35      // ④重开进场时长（s）：新局蛇淡入放大

    private static var games: [StageKey: GameState] = [:]
    private static var rng = SystemRandomNumberGenerator()

    // MARK: 人工转向入口（鼠标拖动 / 键盘监听调用）

    /// 入队（去连续同向重按；队列满 3 丢最旧）。掉头判定在消费时做（相对当前实际方向）。
    static func setDir(_ dx: Int, _ dy: Int) {
        for g in games.values {
            let c = Cell(x: dx, y: dy)
            if let last = g.pending.last, last == c { continue }   // 连续同向去重
            if g.pending.count >= 3 { g.pending.removeFirst() }
            g.pending.append(c)
        }
    }

    // MARK: 每帧入口（DanceModes 注册）

    static func step(_ n: Int, _ t: DanceTempo, _ st: DanceStageGeometry, _ ground: inout DanceModes.GroundAnchor?) -> [DancePose] {
        guard n >= 4, st.w >= 120, st.h >= 120 else { return [] }

        let boardCell = max(44.0, min(Double(st.w), Double(st.h)) / 18)   // 棋盘格距（游戏几何基准，不变）
        let cols = max(6, Int((Double(st.w) - 32) / boardCell))
        let rows = max(6, Int((Double(st.h) - 32) / boardCell))
        // §9.17 S1（用户定案「蛇身太分散」）：渲染间距收紧 ×0.85（80→68px），
        // 只影响视觉映射（蛇/食物都走同一 center() 映射，棋盘逻辑仍用 boardCell 格距）
        let cellPx = boardCell * 0.85
        let ox = (Double(st.w) - Double(cols) * cellPx) / 2
        let oy = (Double(st.h) - Double(rows) * cellPx) / 2

        let key = StageKey(w: st.w, h: st.h)
        var g = games[key]
        if g == nil {
            if games.count > 4 { games.removeAll() }   // 分辨率变更残局清理
            g = GameState()
            games[key] = g
        }
        g!.cols = cols; g!.rows = rows

        let play = SettingsCenter.shared.schema.desktopSnakePlay == "human" ? "human" : "ai"
        if n != g!.lastN || play != g!.lastPlay {
            g!.lastN = n; g!.lastPlay = play
            reset(g!, n)
        }

        // ④退场期冻结游戏推进（tickAcc/dBeat 不累计；键盘 pending 保留，进场后生效）
        if !g!.exitActive {
            g!.tickAcc += t.dBeat
            g!.glow = max(0, g!.glow - t.dBeat / beatsPerCell * 0.4)   // 吃食脉冲 ~2.5 格衰减
            var guardCount = 0
            while g!.tickAcc >= beatsPerCell && guardCount < 8 {
                g!.tickAcc -= beatsPerCell
                tick(g!, n, play)
                guardCount += 1
            }
        }

        // §9.27 ③④：动画计时（dt=0 暂停定格自然冻结）
        g!.foodAge += t.dt
        g!.enterAge += t.dt
        if g!.exitActive { g!.exitAge += t.dt }

        // 插值进度：本 tick 剩余节拍 / 每格节拍 → 0~1 连续滑动
        let prog = min(max(g!.tickAcc / beatsPerCell, 0), 1)
        // 图标视觉 = 格距 1.0（§9.17 S1：0.85→1.0，蛇身节节相接更粗壮连贯）
        let iconScale = cellPx * 1.0 / max(Double(GridView.Const.iconSize), 1)
        let tailBoost = 1 + 0.18 * g!.glow

        // §9.27 ④退场渲染：旧局蛇快照整体淡出 + 轻微收缩（位置=重开瞬间的弹簧位定格）。
        // 串行独占图标池（快照节数 ≤ n-1），退完转新局进场。alpha 线性、scale ×0.9 收缩。
        if g!.exitActive {
            let k = min(max(g!.exitAge / exitDur, 0), 1)
            if k >= 1 {
                g!.exitActive = false
            } else {
                var poses = [DancePose]()
                poses.reserveCapacity(n)
                let m = min(g!.exitPoses.count, n)
                for i in 0..<m {
                    poses.append(DancePose(pos: g!.exitPoses[i], rotDeg: 0,
                                           scale: iconScale * 0.96 * (1 - 0.1 * k),
                                           alpha: 1 - k, z: 0))
                }
                while poses.count < n {
                    poses.append(DancePose(pos: .zero, rotDeg: 0, scale: 0.5, alpha: 0, z: 0))
                }
                return poses
            }
        }
        // ④进场系数：新局蛇淡入放大（alpha easeOut 0→1 + scale 0.8→1）
        let enterK = min(max(g!.enterAge / enterDur, 0), 1)
        let enterEase = 1 - pow(1 - enterK, 3)

        // 目标位置：现有直线插值几何（§9.26 不动——平滑只作用于渲染层）
        let count = min(g!.body.count, n)
        var targets = [CGPoint](repeating: .zero, count: count)
        for i in 0..<count {
            let from = i < g!.oldBody.count ? g!.oldBody[i] : g!.body[i]   // 新尾节从原位弹出
            targets[i] = lerp(center(from, ox, oy, cellPx), center(g!.body[i], ox, oy, cellPx), prog)
        }

        // §9.27 ① 蛇身临界阻尼弹簧平滑：位置+速度双连续——一阶低通的位置连续但速度仍在
        // tick 边界跳变，弹簧（二阶）连加速度也连续，转弯是真弧线。解析解任意 dt 无条件稳定；
        // dt=0（暂停定格 advance(0)）自然冻结（e=1 原式不动）。重开/首次 snap（pos=target、
        // vel=0）；吃食增长保留已有节弹簧态、新尾节 snap 原位（对齐「从原位弹出」）。
        if g!.smP.count != count {
            var rebuiltP = [CGPoint](repeating: .zero, count: count)
            var rebuiltV = [CGPoint](repeating: .zero, count: count)
            for i in 0..<count {
                rebuiltP[i] = i < g!.smP.count ? g!.smP[i] : targets[i]
                rebuiltV[i] = i < g!.smV.count ? g!.smV[i] : .zero
            }
            g!.smP = rebuiltP
            g!.smV = rebuiltV
        }
        if t.dt > 0 {
            let w = springOmega
            let e = CGFloat(exp(-w * t.dt))
            let d = CGFloat(t.dt)
            for i in 0..<count {
                var p = g!.smP[i]
                var v = g!.smV[i]
                // x 轴：c1=位移差 c2=速度+ω·c1 → p'=target+(c1+c2·dt)·e，v'=(c2−ω·(c1+c2·dt))·e
                let c1x = p.x - targets[i].x
                let c2x = v.x + CGFloat(w) * c1x
                let s1x = c1x + c2x * d
                p.x = targets[i].x + s1x * e
                v.x = (c2x - CGFloat(w) * s1x) * e
                // y 轴同式
                let c1y = p.y - targets[i].y
                let c2y = v.y + CGFloat(w) * c1y
                let s1y = c1y + c2y * d
                p.y = targets[i].y + s1y * e
                v.y = (c2y - CGFloat(w) * s1y) * e
                g!.smP[i] = p
                g!.smV[i] = v
            }
        }

        // §9.27 蛇头回退中午版（§9.6 初版，用户指定最终形态）：最短角路径连续插值——
        // 转弯时头平滑扫过中间角度（右→上经过 45°），连贯圆润「转头」感。
        let headRot = lerpAngle(dirDeg(g!.prevDir), dirDeg(g!.dir), prog)

        // §9.27 ③终案（2026-12-12 复测「找原来的效果」）：回退到原版吃食观感（对齐 Windows
        // SnakeGame.cs）——无淡入/无滑行，唯一过渡 = 尾节 Glow 放大脉冲（tailBoost ~2.5 格衰减）：
        // 尾格本拍不缩 + 尾节鼓一下，蛇头前进自然拉开。渐入与头部吞下脉冲均删除。

        // 渲染：蛇身（弹簧平滑位置）+ 食物，多余图标隐藏（吃食增长有图标加入感）。
        // ④进场期 alpha/scale 乘 enterEase（新局淡入放大）；进场完成后恒 1/1 无开销差异。
        var poses = [DancePose]()
        poses.reserveCapacity(n)
        var idx = 0
        while idx < count {
            let i = idx
            let head = i == 0
            let tailGlow = !head && i == g!.body.count - 1
            let s = (head ? iconScale * 1.05 : iconScale * 0.96) * (tailGlow ? tailBoost : 1)
            poses.append(DancePose(pos: g!.smP[i], rotDeg: head ? headRot : 0,
                                   scale: s * (0.8 + 0.2 * enterEase),
                                   alpha: enterEase, z: 0))
            idx += 1
        }
        if idx < n {
            // 食物呼吸（§8.21R 观感）：连续正弦（周期 2 拍，无突变点）+ §9.27 淡入（×④进场系数）
            let breathe = 0.93 + 0.07 * (0.5 - 0.5 * cos(t.beat * .pi))
            let fadeRaw = min(max(g!.foodAge / foodFadeDur, 0), 1)
            let fade = (1 - pow(1 - fadeRaw, 3)) * enterEase   // easeOut
            poses.append(DancePose(pos: center(g!.food, ox, oy, cellPx), rotDeg: 0,
                                   scale: iconScale * 0.75 * breathe * (0.5 + 0.5 * fade),
                                   alpha: Double(fade), z: 0))
            idx += 1
        }
        while idx < n {
            poses.append(DancePose(pos: center(g!.food, ox, oy, cellPx), rotDeg: 0, scale: 0.5, alpha: 0, z: 0))
            idx += 1
        }
        return poses   // ground 保持 nil：snake 无接触阴影（对齐 Windows §8.20）
    }

    // MARK: 局内逻辑

    private static func reset(_ g: GameState, _ n: Int) {
        // §9.27 ④：串行过渡——有旧蛇时先淡出（快照当前弹簧位定格），新局随后进场淡入。
        // 旧蛇为空（首帧建局）则跳过退场只进场；键盘 pending 保留（进场后生效）。
        if !g.smP.isEmpty {
            g.exitActive = true
            g.exitAge = 0
            g.exitPoses = g.smP
        }
        g.enterAge = 0
        g.body.removeAll()
        let midY = g.rows / 2
        let startX = max(1, g.cols / 6)
        let len = max(3, min(6, n / 4))
        for i in 0..<len { g.body.append(Cell(x: max(0, startX - i), y: midY)) }
        g.dir = Cell(x: 1, y: 0)
        g.prevDir = g.dir
        // pending 不清（§9.27 ④）：重开过渡期按的方向保留，进场后立即生效
        g.tickAcc = 0
        g.glow = 0
        g.oldBody = g.body   // 插值基线与初始蛇身一致（不跨图滑动）
        // §9.27：重开清平滑态与吃食动画态（新局 snap 起始位，不跨局滑行）
        g.smP.removeAll()
        g.smV.removeAll()
        placeFood(g)
    }

    private static func placeFood(_ g: GameState) {
        g.foodAge = 0   // §9.27：新食物淡入计时归零
        for _ in 0..<(g.cols * g.rows) {
            let c = Cell(x: Int.random(in: 0..<g.cols, using: &rng),
                         y: Int.random(in: 0..<g.rows, using: &rng))
            if !g.body.contains(c) { g.food = c; return }
        }
        g.food = Cell(x: g.cols / 2, y: g.rows / 2)   // 满盘兜底（实际到不了：满长度即重开）
    }

    private static func tick(_ g: GameState, _ n: Int, _ play: String) {
        let maxLen = max(3, n - 1)   // 留 1 个图标当食物
        let head = g.body[0]

        // 快照：本 tick 前的蛇身/方向（插值渲染基线）
        g.oldBody = g.body
        g.prevDir = g.dir

        // 方向：human 依次消费输入队列（掉头/同向项丢弃取下一个）；否则 AI 决策
        if play == "human" {
            while !g.pending.isEmpty {
                let p = g.pending.removeFirst()
                if !(p.x == -g.dir.x && p.y == -g.dir.y) && (p.x != g.dir.x || p.y != g.dir.y) {
                    g.dir = p
                    break
                }
            }
        } else {
            g.dir = aiDir(g, head)
        }

        let nxt = Cell(x: head.x + g.dir.x, y: head.y + g.dir.y)
        let ate = nxt == g.food

        // 撞墙/撞身：尾巴同拍让位——不吃时尾格可进（经典蛇规则）
        let checkLen = ate ? g.body.count : g.body.count - 1
        var hit = nxt.x < 0 || nxt.x >= g.cols || nxt.y < 0 || nxt.y >= g.rows
        if !hit {
            for i in 0..<checkLen where g.body[i] == nxt { hit = true; break }
        }
        if hit {
            reset(g, n)
            return
        }

        g.body.insert(nxt, at: 0)
        if !ate {
            g.body.removeLast()
        } else {
            placeFood(g)
            g.glow = 1   // 尾节脉冲（原版唯一吃食过渡）：生长观感（尾格本拍不空出 + 放大）
        }
        if g.body.count >= maxLen { reset(g, n) }   // 满盘通关：重开一局
    }

    /// AI 方向决策（§9.27 持向版）：安全方向（不掉头/不出界/不撞身含尾巴让位）里选
    /// 「到食物曼哈顿距离 − aiPersistence·同向减免 + 微扰」最小者。旧版「主轴优先」在
    /// |dx|==|dy| 时每 tick 换主轴 → 交替轴步之字形；持向减免让直行只要不增距就延续，
    /// 路径变「长直行 + 一次转弯」的 L 形（总路程不变，曼哈顿度量）。直行增距（食物在
    /// 垂直轴）时转弯仍胜出，不会冲过头。全堵返回当前方向（判死重开，对齐旧版）。
    private static func aiDir(_ g: GameState, _ head: Cell) -> Cell {
        let candidates = [Cell(x: 1, y: 0), Cell(x: -1, y: 0), Cell(x: 0, y: 1), Cell(x: 0, y: -1)]
        var best: Cell?
        var bestScore = Double.infinity
        for d in candidates {
            if d.x == -g.dir.x && d.y == -g.dir.y { continue }   // 不掉头
            let nxt = Cell(x: head.x + d.x, y: head.y + d.y)
            let ate = nxt == g.food
            let checkLen = ate ? g.body.count : g.body.count - 1   // 尾巴同拍让位
            var hit = nxt.x < 0 || nxt.x >= g.cols || nxt.y < 0 || nxt.y >= g.rows
            if !hit {
                for i in 0..<checkLen where g.body[i] == nxt { hit = true; break }
            }
            if hit { continue }
            var score = Double(abs(g.food.x - nxt.x) + abs(g.food.y - nxt.y))
            if d == g.dir { score -= aiPersistence }               // 持向减免
            score += Double.random(in: -0.05...0.05, using: &rng)  // 微扰破平局（路径多样性）
            if score < bestScore { bestScore = score; best = d }
        }
        return best ?? g.dir
    }

    // MARK: 几何助手

    private static func center(_ c: Cell, _ ox: Double, _ oy: Double, _ cellPx: Double) -> CGPoint {
        CGPoint(x: ox + (Double(c.x) + 0.5) * cellPx, y: oy + (Double(c.y) + 0.5) * cellPx)
    }

    private static func lerp(_ a: CGPoint, _ b: CGPoint, _ k: Double) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * CGFloat(k), y: a.y + (b.y - a.y) * CGFloat(k))
    }

    /// 角度插值（最短角路径）：蛇头转向不跳变。
    private static func lerpAngle(_ a: Double, _ b: Double, _ k: Double) -> Double {
        var d = (b - a).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d < -180 { d += 360 }
        return a + d * k
    }

    /// 方向 → 角度（Mac 坐标 y 向下：右=90、左=-90、下=180、上=0，与 Windows 布局一致）。
    private static func dirDeg(_ d: Cell) -> Double {
        d.x == 1 ? 90 : d.x == -1 ? -90 : d.y == 1 ? 180 : 0
    }
}

/// 贪吃蛇·自己玩的键盘输入（§9.6 对齐 Windows SnakeKeys）：壁纸窗永不成为 key window
/// 收不到键盘——用 NSEvent globalMonitor 在系统输入流里旁路读取方向键/WASD。
/// 不消费事件（对齐 Windows「不吞键」）；globalMonitor 需辅助功能权限，未授权时挂载
/// 失败静默降级（鼠标拖动转向仍可用）。生命周期严格跟游戏态（DanceEngine 摘挂）。
enum SnakeKeys {
    private static var globalMonitor: Any?
    private static var localMonitor: Any?
    private static var active = false

    /// 游戏态开关（幂等）。
    static func setActive(_ on: Bool) {
        guard on != active else { return }
        active = on
        if on {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { handle($0) }
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                handle(event)
                return event   // 不吞键
            }
            if globalMonitor == nil { setActiveOff() }   // 未授权：降级（拖动转向仍可用）
        } else {
            setActiveOff()
        }
    }

    private static func setActiveOff() {
        if let m = globalMonitor { NSEvent.removeMonitor(m); globalMonitor = nil }
        if let l = localMonitor { NSEvent.removeMonitor(l); localMonitor = nil }
        active = false
    }

    private static func handle(_ event: NSEvent) {
        // 带 Cmd/Ctrl/Option 的组合键不参与转向（避免与系统/应用快捷键意图混淆）
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods.contains(.command) || mods.contains(.control) || mods.contains(.option) { return }
        switch event.keyCode {
        case 123, 0: SnakeGame.setDir(-1, 0)   // ← / A
        case 126, 13: SnakeGame.setDir(0, -1)  // ↑ / W
        case 124, 2: SnakeGame.setDir(1, 0)    // → / D
        case 125, 1: SnakeGame.setDir(0, 1)    // ↓ / S
        default: break
        }
    }
}
