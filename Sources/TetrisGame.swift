import Foundation
import CoreGraphics
import AppKit
import QuartzCore

/// 桌面游戏 v2·俄罗斯方块（tech-design §9.25，2026-12-12 用户立项）。
/// 有状态 DanceModes 模式（与贪吃蛇同构）：tick 按 dBeat 推进（每 1 拍下落一格），
/// 渲染全走 Pose 管线——DanceEngine 入场/暂停/遮挡/清场全复用。
/// 语义：标准 10×20 居中（格距 min(W/14, H/23)，底边离屏底 1 格）；7-bag 随机；
/// 活动块 = 4 个真实图标（亮 alpha1 / scale 0.88），落定堆叠 = 暗化（alpha 0.75 / scale 0.82）；
/// 图标池（iconCount 上限，0=全部）=「令牌」：每个桌面图标一枚，落锁占 4 枚、消行归还——
/// 占用格数达 池容量-8 判「仓满重开」（桌面图标不能复制，对齐蛇满盘重开语义）；
/// AI = 经典四权启发式一次 lookahead；键盘随时接管（ai 模式输入后临时 human，静默 5s 恢复）；
/// 消行 1 拍淡出+上方行插值下移；消 4 行脉冲；堆到顶 game over 全盘淡出自动重开。
enum TetrisGame {

    struct Cell: Hashable {
        var x: Int
        var y: Int
    }

    enum PieceType: Int, CaseIterable {
        case i, o, t, s, z, j, l
    }

    struct Piece {
        var type: PieceType = .t
        var rot: Int = 0
        var x: Int = 3
        var y: Int = 0
    }

    /// 形状表（y 向下；I box4 / O box2 / 其余 box3）。旋转：cw (x,y)→(b-1-y, x)。
    static let shapes: [PieceType: (box: Int, cells: [Cell])] = [
        .i: (4, [Cell(x: 0, y: 1), Cell(x: 1, y: 1), Cell(x: 2, y: 1), Cell(x: 3, y: 1)]),
        .o: (2, [Cell(x: 0, y: 0), Cell(x: 1, y: 0), Cell(x: 0, y: 1), Cell(x: 1, y: 1)]),
        .t: (3, [Cell(x: 1, y: 0), Cell(x: 0, y: 1), Cell(x: 1, y: 1), Cell(x: 2, y: 1)]),
        .s: (3, [Cell(x: 1, y: 0), Cell(x: 2, y: 0), Cell(x: 0, y: 1), Cell(x: 1, y: 1)]),
        .z: (3, [Cell(x: 0, y: 0), Cell(x: 1, y: 0), Cell(x: 1, y: 1), Cell(x: 2, y: 1)]),
        .j: (3, [Cell(x: 0, y: 0), Cell(x: 0, y: 1), Cell(x: 1, y: 1), Cell(x: 2, y: 1)]),
        .l: (3, [Cell(x: 2, y: 0), Cell(x: 0, y: 1), Cell(x: 1, y: 1), Cell(x: 2, y: 1)]),
    ]

    static let cols = 10
    static let rows = 20
    static let beatsPerDrop = 1.0      // 每 1 拍下落一格（速度滑杆经 BeatClock 缩放）
    static let beatsPerClear = 1.0     // 消行动画时长（拍）
    static let beatsPerOver = 2.0      // game over 全盘淡出时长（拍）
    static let takeoverSilence = 5.0   // AI 接管恢复静默（秒）

    /// 舞台尺寸键（对齐 SnakeGame 分局语义）
    private struct StageKey: Hashable {
        let w: CGFloat
        let h: CGFloat
    }

    final class TetrisState {
        var board: [Int] = Array(repeating: -1, count: cols * rows)   // token（视图序）或 -1
        var piece = Piece()
        var pieceTokens: [Int] = [-1, -1, -1, -1]                     // 活动块 4 格令牌
        var freeTokens: [Int] = []
        var bag: [PieceType] = []
        var tickAcc: Double = 0
        var lastN = -1
        var lastPool = -1
        var lastPlay = ""
        var lastInputAt: TimeInterval = -9999   // 接管：最近键盘输入时刻
        var clearing: [Int] = []                // 消行中的行号
        var clearAcc: Double = 0
        var overAcc: Double = 0
        var gameOver = false
        var plan: (rot: Int, x: Int)? = nil     // AI 落点规划
        var lineClears = 0                      // 消行总数（探针/自检）
        var poolCount = 0
    }

    private static var games: [StageKey: TetrisState] = [:]
    private static var rng = SystemRandomNumberGenerator()

    /// 棋盘几何快照（格线层/探针用；step 每帧刷新）
    struct Geometry {
        var ox: CGFloat = 0      // 棋盘左缘
        var oy: CGFloat = 0      // 棋盘顶缘
        var cell: CGFloat = 0
    }
    static private(set) var lastGeometry = Geometry()

    // MARK: 人工输入入口（键盘接管 / 自己玩）

    enum InputAction {
        case left, right, softDrop, hardDrop, rotCW, rotCCW
    }

    /// 键盘动作：立即执行（不等重力拍）；ai 模式下记录接管时刻。
    static func input(_ action: InputAction) {
        for g in games.values {
            g.lastInputAt = Date().timeIntervalSinceReferenceDate
            guard !g.gameOver, g.clearing.isEmpty else { continue }
            switch action {
            case .left: tryMove(g, -1, 0)
            case .right: tryMove(g, 1, 0)
            case .softDrop:
                if tryMove(g, 0, 1) { g.tickAcc = 0 }   // 软降重置重力拍
            case .hardDrop:
                while tryMove(g, 0, 1) {}
                lockPiece(g)
                g.tickAcc = 0
            case .rotCW: tryRotate(g, 1)
            case .rotCCW: tryRotate(g, -1)
            }
        }
    }

    // MARK: 每帧入口（DanceModes 注册）

    static func step(_ n: Int, _ t: DanceTempo, _ st: DanceStageGeometry, _ ground: inout DanceModes.GroundAnchor?) -> [DancePose] {
        guard n >= 8, st.w >= 200, st.h >= 400 else { return [] }

        let cell = CGFloat(min(Double(st.w) / 14, Double(st.h) / 23))
        let ox = (Double(st.w) - Double(cols) * Double(cell)) / 2
        let oy = Double(st.h) - Double(rows + 1) * Double(cell)   // 底边离屏底 1 格
        lastGeometry = Geometry(ox: CGFloat(ox), oy: CGFloat(oy), cell: cell)

        let key = StageKey(w: st.w, h: st.h)
        if games[key] == nil {
            if games.count > 4 { games.removeAll() }
            games[key] = TetrisState()
        }
        guard let g = games[key] else { return [] }

        // 图标池（iconCount 上限，0=全部）：令牌总量
        let schema = SettingsCenter.shared.schema
        let cap = schema.desktopDanceIconCount
        let pool = max(8, min(n, cap == 0 ? n : cap))
        g.poolCount = pool

        // 操作方式：human 或 ai 被接管（静默 5s 内）→ 手动。重置判定用**设置值**
        // （接管态翻转不重置整局——否则每按一次键静默 5s 就重开），接管只影响 tick 行为。
        let playSetting = schema.desktopSnakePlay == "human" ? "human" : "ai"
        let takeover = Date().timeIntervalSinceReferenceDate - g.lastInputAt < takeoverSilence
        let play = (playSetting == "human" || takeover) ? "human" : "ai"

        if n != g.lastN || pool != g.lastPool || playSetting != g.lastPlay {
            g.lastN = n; g.lastPool = pool; g.lastPlay = playSetting
            reset(g, pool)
        }

        // 消行动画 / game over 淡出推进（不占重力 tick）
        if g.gameOver {
            g.overAcc += t.dBeat
            if g.overAcc >= beatsPerOver {
                g.gameOver = false
                g.overAcc = 0
                reset(g, pool)
            }
        } else if !g.clearing.isEmpty {
            g.clearAcc += t.dBeat
            if g.clearAcc >= beatsPerClear { compactRows(g) }
        } else {
            g.tickAcc += t.dBeat
            var guardCount = 0
            while g.tickAcc >= beatsPerDrop && guardCount < 8 {
                g.tickAcc -= beatsPerDrop
                tick(g, play)
                if g.gameOver || !g.clearing.isEmpty { break }
                guardCount += 1
            }
        }

        return render(g, n, t, ox, oy, cell)
    }

    // MARK: 局内逻辑

    private static func reset(_ g: TetrisState, _ pool: Int) {
        g.board = Array(repeating: -1, count: cols * rows)
        g.freeTokens = Array(0..<pool)
        g.bag.removeAll()
        g.tickAcc = 0
        g.clearing.removeAll()
        g.clearAcc = 0
        g.overAcc = 0
        g.gameOver = false
        g.plan = nil
        g.lineClears = 0
        spawn(g)
    }

    private static func nextType(_ g: TetrisState) -> PieceType {
        if g.bag.isEmpty {
            g.bag = PieceType.allCases.shuffled(using: &rng)
        }
        return g.bag.removeFirst()
    }

    private static func spawn(_ g: TetrisState) {
        // 令牌余量不足（仓满）：对齐蛇满盘重开语义——全盘淡出后重开
        if g.freeTokens.count < 8 {
            g.gameOver = true
            g.overAcc = 0
            return
        }
        let type = nextType(g)
        g.piece = Piece(type: type, rot: 0, x: 3, y: 0)
        for i in 0..<4 {
            g.pieceTokens[i] = g.freeTokens.removeLast()
        }
        g.plan = nil
        // 出生即重叠（顶部被堆满）：判负
        if collide(g, g.piece) { g.gameOver = true; g.overAcc = 0 }
    }

    private static func shape(_ type: PieceType, _ rot: Int) -> [Cell] {
        guard let (box, base) = shapes[type] else { return [] }
        var cells = base
        let r = type == .o ? 0 : rot % 4
        for _ in 0..<r {
            cells = cells.map { Cell(x: box - 1 - $0.y, y: $0.x) }   // 顺时针 90°（y 向下）
        }
        return cells
    }

    private static func collide(_ g: TetrisState, _ p: Piece) -> Bool {
        for c in shape(p.type, p.rot) {
            let x = p.x + c.x, y = p.y + c.y
            if x < 0 || x >= cols || y >= rows { return true }
            if y >= 0 && g.board[y * cols + x] >= 0 { return true }   // y<0 允许（顶上缓冲区）
        }
        return false
    }

    @discardableResult
    private static func tryMove(_ g: TetrisState, _ dx: Int, _ dy: Int) -> Bool {
        var p = g.piece
        p.x += dx; p.y += dy
        if collide(g, p) { return false }
        g.piece = p
        return true
    }

    private static func tryRotate(_ g: TetrisState, _ dir: Int) {
        var p = g.piece
        p.rot = (p.rot + dir + 4) % 4
        for kick in [0, -1, 1, -2, 2] {   // 简化踢墙
            var q = p
            q.x += kick
            if !collide(g, q) { g.piece = q; return }
        }
    }

    private static func tick(_ g: TetrisState, _ play: String) {
        // AI：按规划每拍一步（先旋后移再落）
        if play == "ai" {
            if g.plan == nil { g.plan = aiPlan(g) }
            if let plan = g.plan {
                // 每拍一步：先转（每拍一步，I 型转 3 步内到位）→ 后移 → 就位靠重力下落
                if g.piece.rot != plan.rot {
                    tryRotate(g, 1)
                } else if g.piece.x < plan.x {
                    if !tryMove(g, 1, 0) { g.plan = aiPlan(g) }
                } else if g.piece.x > plan.x {
                    if !tryMove(g, -1, 0) { g.plan = aiPlan(g) }
                }
                if g.piece.rot == plan.rot && g.piece.x == plan.x {
                    g.plan = nil   // 已就位（本拍重力下落；下拍按新局面重规划）
                }
            }
        }
        if !tryMove(g, 0, 1) {
            lockPiece(g)
            g.tickAcc = 0
        }
    }

    private static func lockPiece(_ g: TetrisState) {
        var above = false
        for (i, c) in shape(g.piece.type, g.piece.rot).enumerated() {
            let x = g.piece.x + c.x, y = g.piece.y + c.y
            if y < 0 { above = true; continue }
            g.board[y * cols + x] = g.pieceTokens[i]
        }
        if above { g.gameOver = true; g.overAcc = 0; return }

        // 消行检测
        var full: [Int] = []
        for y in 0..<rows {
            let row = (y * cols)..<((y + 1) * cols)
            if row.allSatisfy({ g.board[$0] >= 0 }) { full.append(y) }
        }
        g.lineClears += full.count
        if !full.isEmpty {
            g.clearing = full
            g.clearAcc = 0
        } else {
            spawn(g)
        }
        // 仓满判定（对齐蛇满盘重开）：占用格数达 池-8
        if !g.gameOver && lockedTokenCount(g) >= g.poolCount - 8 && g.clearing.isEmpty {
            g.gameOver = true
            g.overAcc = 0
        }
    }

    /// 消行动画结束后压实棋盘（归还令牌）
    private static func compactRows(_ g: TetrisState) {
        let full = Set(g.clearing)
        var newBoard = [Int]()
        newBoard.reserveCapacity(cols * rows)
        for y in 0..<rows where !full.contains(y) {
            newBoard.append(contentsOf: g.board[(y * cols)..<((y + 1) * cols)])
        }
        for _ in 0..<full.count {
            newBoard.append(contentsOf: Array(repeating: -1, count: cols))
        }
        g.board = newBoard
        g.clearing.removeAll()
        g.clearAcc = 0
        spawn(g)
    }

    /// 渲染：n 个视图，令牌 → 视图序直接映射（board/pieceTokens 存的就是视图序）。
    private static func render(_ g: TetrisState, _ n: Int, _ t: DanceTempo, _ ox: Double, _ oy: Double, _ cell: CGFloat) -> [DancePose] {
        let iconSize = max(Double(GridView.Const.iconSize), 1)
        let activeScale = Double(cell) * 0.88 / iconSize
        let settledScale = Double(cell) * 0.82 / iconSize
        let shift = g.clearing.isEmpty ? 0.0 : min(g.clearAcc / beatsPerClear, 1)
        let clearRows = Set(g.clearing)

        var poses = [DancePose?](repeating: nil, count: n)
        func put(_ token: Int, _ c: Cell, _ alpha: Double, _ scale: Double, _ dropRows: Int) {
            guard token >= 0, token < n else { return }
            let y = Double(c.y) + shift * Double(dropRows)
            poses[token] = DancePose(
                pos: CGPoint(x: ox + (Double(c.x) + 0.5) * Double(cell),
                             y: oy + (y + 0.5) * Double(cell)),
                rotDeg: 0, scale: scale, alpha: alpha, z: 0)
        }
        // 落定格（暗化）；消行行淡出+缩；上方行插值下移
        for y in 0..<rows {
            let drop = g.clearing.filter { $0 > y && shift > 0 }.count
            for x in 0..<cols {
                let token = g.board[y * cols + x]
                guard token >= 0 else { continue }
                if clearRows.contains(y) {
                    put(token, Cell(x: x, y: y), 0.75 * (1 - shift), settledScale * (1 - 0.3 * shift), 0)
                } else {
                    put(token, Cell(x: x, y: y), 0.75, settledScale, drop)
                }
            }
        }
        // 活动块（亮）
        if !g.gameOver && g.clearing.isEmpty {
            for (i, c) in shape(g.piece.type, g.piece.rot).enumerated() {
                put(g.pieceTokens[i], Cell(x: g.piece.x + c.x, y: g.piece.y + c.y), 1, activeScale, 0)
            }
        }
        // 未使用视图隐藏（棋盘中心）
        let hiddenPos = CGPoint(x: ox + Double(cols) * Double(cell) / 2, y: oy + Double(rows) * Double(cell) / 2)
        var out = [DancePose]()
        out.reserveCapacity(n)
        for p in poses {
            out.append(p ?? DancePose(pos: hiddenPos, rotDeg: 0, scale: 0.5, alpha: 0, z: 0))
        }
        // game over：全盘淡出（统一乘衰减）
        if g.gameOver {
            let fade = max(0, 1 - g.overAcc / beatsPerOver)
            for i in 0..<out.count { out[i].alpha *= fade }
        }
        return out
    }

    // MARK: AI（经典四权启发式一次 lookahead）

    /// 枚举（旋向×列）试落，评估取最优 → 规划 (rot, x)。
    private static func aiPlan(_ g: TetrisState) -> (rot: Int, x: Int)? {
        var best: (rot: Int, x: Int, score: Double)? = nil
        for rot in 0..<4 {
            for x in -2..<cols {
                var p = g.piece
                p.rot = rot; p.x = x; p.y = g.piece.y
                if collide(g, p) { continue }
                while !collide(g, p) { p.y += 1 }
                p.y -= 1
                if p.y < 0 { continue }
                var board = g.board
                var valid = true
                for c in shape(p.type, p.rot) {
                    let idx = (p.y + c.y) * cols + p.x + c.x
                    if p.y + c.y < 0 || board[idx] >= 0 { valid = false; break }
                    board[idx] = 0
                }
                guard valid else { continue }
                let score = evaluate(&board)
                if best == nil || score > best!.score { best = (rot, x, score) }
            }
        }
        return best.map { ($0.rot, $0.x) }
    }

    private static func evaluate(_ board: inout [Int]) -> Double {
        var colHeights = [Int](repeating: 0, count: cols)
        var holes = 0
        for x in 0..<cols {
            var seen = false
            for y in 0..<rows {
                if board[y * cols + x] >= 0 {
                    if !seen { colHeights[x] = rows - y; seen = true }
                } else if seen {
                    holes += 1
                }
            }
        }
        let agg = colHeights.reduce(0, +)
        var bump = 0.0
        for x in 0..<(cols - 1) { bump += abs(Double(colHeights[x] - colHeights[x + 1])) }
        // 消行数（试落局面里直接数满行）
        var lines = 0
        for y in 0..<rows {
            let row = (y * cols)..<((y + 1) * cols)
            if row.allSatisfy({ board[$0] >= 0 }) { lines += 1 }
        }
        return -0.51 * Double(agg) + 0.76 * Double(lines) - 0.36 * Double(holes) - 0.18 * bump
    }

    private static func lockedTokenCount(_ g: TetrisState) -> Int {
        g.board.lazy.filter { $0 >= 0 }.count
    }

    // MARK: 探针/自检

    static var debugSummary: String {
        guard let g = games.values.first else { return "no-game" }
        return "settled=\(lockedTokenCount(g)) piece=\(g.piece.type)/rot\(g.piece.rot)/x\(g.piece.x) clears=\(g.lineClears) over=\(g.gameOver) pool=\(g.poolCount)"
    }
}

/// 俄罗斯方块键盘输入（§9.25）：语义对齐 SnakeKeys——globalMonitor 旁路读取不吞键，
/// 辅助功能未授权静默降级。tetris 模式挂载（ai 模式也挂：键盘输入=随时接管）。
enum TetrisKeys {
    private static var globalMonitor: Any?
    private static var localMonitor: Any?
    private static var active = false

    static func setActive(_ on: Bool) {
        guard on != active else { return }
        active = on
        if on {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { handle($0) }
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                handle(event)
                return event   // 不吞键
            }
            if globalMonitor == nil { setActiveOff() }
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
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods.contains(.command) || mods.contains(.control) || mods.contains(.option) { return }
        switch event.keyCode {
        case 123, 0: TetrisGame.input(.left)          // ← / A
        case 124, 2: TetrisGame.input(.right)         // → / D
        case 125, 1: TetrisGame.input(.softDrop)      // ↓ / S
        case 126, 13: TetrisGame.input(.rotCW)        // ↑ / W
        case 7: TetrisGame.input(.rotCW)              // X
        case 6: TetrisGame.input(.rotCCW)             // Z
        case 49: TetrisGame.input(.hardDrop)          // Space
        default: break
        }
    }
}
