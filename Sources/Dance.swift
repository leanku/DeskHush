import AppKit

// MARK: - 桌面跳舞引擎（tech-design §9.1，移植自 Windows Choreo.cs + DanceStage.cs）
// 桌面呈现 = 跳舞时，逐帧对桌面层 GridView 的格子施加编舞姿势（layer 仿射变换）。
// 格子所有权仍在布局（home 提供者），引擎只写变换——与拖拽排序/翻页零冲突。

// MARK: 节拍

struct DanceTempo {
    var beat: Double = 0
    var pulse: Double = 0
    var dBeat: Double = 0
    var dt: Double = 0
}

/// 120 BPM（0.5s 一拍）：整数拍越过时 Pulse=1，随后指数衰减。
final class DanceBeatClock {
    static let defaultBpm = 120.0
    private(set) var beat: Double = 0
    private(set) var pulse: Double = 0
    private(set) var energy = 0.55

    /// 推进 dt 秒，返回本帧 Tempo（dt=0 时不推进——暂停定格恢复用）。
    @discardableResult
    func advance(_ dt: Double) -> DanceTempo {
        let dBeat = dt * DanceBeatClock.defaultBpm / 60.0
        let b0 = Int(beat.rounded(.down)), b1 = Int((beat + dBeat).rounded(.down))
        beat += dBeat
        pulse = b1 > b0 ? 1.0 : pulse * exp(-dt * 6)   // 过拍点燃，随后衰减
        return DanceTempo(beat: beat, pulse: pulse, dBeat: dBeat, dt: dt)
    }
}

// MARK: 姿势

/// 单格编舞姿势：pos = 舞台坐标格心；z = 深度遮挡序（拼形类按段给定，其余按屏幕 y）。
struct DancePose {
    var pos: CGPoint
    var rotDeg: Double
    var scale: Double
    var alpha: Double
    var z: Int
    static func atHome(_ p: CGPoint) -> DancePose { DancePose(pos: p, rotDeg: 0, scale: 1, alpha: 1, z: 0) }
}

/// 舞台几何（DanceEngine 每帧前写入；自检可直接构造）。
struct DanceStageGeometry {
    var w: CGFloat
    var h: CGFloat
}

// MARK: 编舞（DanceModes）

/// 舞动作：确定性姿势函数 + 是否使用 home 位（律动类在原位跳，列队/拼形类编舞全权）。
struct DanceModeDef {
    let key: String
    let usesHomes: Bool
    /// 返回 n 个姿势；groundOut = 拼形接触阴影锚点（x, y=地线, w=阴影全宽, lift=腾空度 0~1）。
    let step: (Int, DanceTempo, [CGPoint]?, DanceStageGeometry, Double, inout (CGFloat, CGFloat, CGFloat, Double)?) -> [DancePose]
}

enum DanceModes {

    static let defaultKey = "line"
    private static var all: [String: DanceModeDef] = {
        var m: [String: DanceModeDef] = [:]
        m["line"] = DanceModeDef(key: "line", usesHomes: false, step: lineStep)
        m["wave"] = DanceModeDef(key: "wave", usesHomes: true, step: waveStep)
        m["popping"] = DanceModeDef(key: "popping", usesHomes: true, step: poppingStep)
        m["flash"] = DanceModeDef(key: "flash", usesHomes: false, step: flashStep)
        // §9.6：有状态游戏模式（呈现 game 专用，knownKeys 不含——舞动作下拉过滤不外露）
        // §9.25：游戏选择下拉（desktopGameMode）在 snake/tetris 间切换
        m["snake"] = DanceModeDef(key: "snake", usesHomes: false, step: snakeStep)
        m["tetris"] = DanceModeDef(key: "tetris", usesHomes: false, step: tetrisStep)
        return m
    }()

    static func resolve(_ key: String?) -> DanceModeDef {
        all[key ?? ""] ?? all[defaultKey]!
    }
    static let knownKeys = ["line", "wave", "popping", "flash"]

    /// 拼形接触阴影锚点（x, y=地线, w=全宽, lift）。
    typealias GroundAnchor = (CGFloat, CGFloat, CGFloat, Double)

    /// 贪吃蛇（§9.6）：SnakeGame 持状态，tick 按 dBeat 推进；无接触阴影、不吃 amp。
    private static func snakeStep(_ n: Int, _ t: DanceTempo, _ homes: [CGPoint]?, _ st: DanceStageGeometry, _ amp: Double, _ ground: inout GroundAnchor?) -> [DancePose] {
        SnakeGame.step(n, t, st, &ground)
    }

    /// 俄罗斯方块（§9.25）：TetrisGame 持状态；无接触阴影、不吃 amp（同 snake 例外）。
    private static func tetrisStep(_ n: Int, _ t: DanceTempo, _ homes: [CGPoint]?, _ st: DanceStageGeometry, _ amp: Double, _ ground: inout GroundAnchor?) -> [DancePose] {
        TetrisGame.step(n, t, st, &ground)
    }

    // ---- 列队：图标沿椭圆轨道绕舞台行进（跟队间距一致），重拍整体弹一下 ----

    private static func lineStep(_ n: Int, _ t: DanceTempo, _ homes: [CGPoint]?, _ st: DanceStageGeometry, _ amp: Double, _ ground: inout GroundAnchor?) -> [DancePose] {
        guard n > 0 else { return [] }
        let cx = st.w / 2, cy = st.h / 2
        // Mac 调优（tech-design §9.4）：Windows 原公式 rx=W/2-格宽 在全屏舞台上图标贴屏边
        // （中心距边缘仅 ~140px），收进安全区各乘 0.8；Windows 保持原公式不动
        let rx = max(80, (st.w / 2 - GridView.Const.cellWidth) * 0.8)
        let ry = max(60, (st.h / 2 - GridView.Const.cellHeight) * 0.8)
        let advance = t.beat * 0.35                        // 每拍前进 0.35 弧度
        let spacing = 2 * .pi / Double(max(n, 6))          // 队伍均匀分布
        let pop = 1 + t.pulse * 0.12                       // 重拍整体弹
        var poses = [DancePose]()
        poses.reserveCapacity(n)
        for i in 0..<n {
            let a = advance - Double(i) * spacing
            let x = cx + cos(a) * rx
            let y = cy + sin(a) * ry * 0.7
            // 朝向 = 轨道切线方向的小幅倾斜，跟队感
            let tx = -sin(a), ty = cos(a) * 0.7
            let rot = atan2(ty, tx) * 180 / .pi * 0.12
            poses.append(DancePose(pos: CGPoint(x: x, y: y), rotDeg: rot, scale: pop, alpha: 1, z: 0))
        }
        return poses
    }

    // ---- 人浪：正弦波沿「行×列」相位差扫过整个 home 网格，波峰弹起、波谷压扁 ----

    private static func waveStep(_ n: Int, _ t: DanceTempo, _ homes: [CGPoint]?, _ st: DanceStageGeometry, _ amp: Double, _ ground: inout GroundAnchor?) -> [DancePose] {
        guard n > 0 else { return [] }
        let phPerPx = Double.pi / 3 / 170                  // 约六列一个波周期
        var poses = [DancePose]()
        poses.reserveCapacity(n)
        for i in 0..<n {
            let home = homes != nil && i < homes!.count ? homes![i] : CGPoint(x: Double(i % 8) * 170, y: Double(i / 8) * 170)
            let ph = (Double(home.x) + Double(home.y) * 0.6) * phPerPx
            let w = sin(t.beat * 2 * .pi - ph)
            let lift = max(0, w)                           // 只有波峰抬升，波谷原地压扁
            poses.append(DancePose(
                pos: CGPoint(x: home.x, y: home.y - lift * 30),
                rotDeg: w * 3,
                scale: 1 - 0.10 * lift + t.pulse * 0.06,
                alpha: 1, z: 0))
        }
        return poses
    }

    // ---- 机械舞：姿势按拍量化定格（唯一非连续风格）——每拍从姿势表轮换，拍内前 12% 快速插值到位 ----

    private static func poppingStep(_ n: Int, _ t: DanceTempo, _ homes: [CGPoint]?, _ st: DanceStageGeometry, _ amp: Double, _ ground: inout GroundAnchor?) -> [DancePose] {
        guard n > 0 else { return [] }
        // 姿势表（dx, dy, rot, scale）：定格 / 跳起 / 左倾 / 压扁
        func poseOf(_ k: Int) -> (Double, Double, Double, Double) {
            switch k {
            case 1: return (0, -18, 0, 1.06)
            case 2: return (-6, 0, -8, 1.0)
            case 3: return (0, 8, 0, 0.92)
            default: return (0, 0, 0, 1.0)
            }
        }
        let beat = t.beat
        let idx = Int(beat.rounded(.down))
        var frac = min(1, (beat - Double(idx)) / 0.12)     // 拍内前 12% 到位
        frac = 1 - (1 - frac) * (1 - frac)                 // easeOut：快起慢停，机械感
        var poses = [DancePose]()
        poses.reserveCapacity(n)
        for i in 0..<n {
            let home = homes != nil && i < homes!.count ? homes![i] : CGPoint.zero
            let cur = poseOf((i + idx) % 4)
            let prev = poseOf((i + idx + 3) % 4)
            let dx = prev.0 + (cur.0 - prev.0) * frac
            let dy = prev.1 + (cur.1 - prev.1) * frac
            let rot = prev.2 + (cur.2 - prev.2) * frac
            let s = prev.3 + (cur.3 - prev.3) * frac + t.pulse * 0.04
            poses.append(DancePose(
                pos: CGPoint(x: home.x + dx, y: home.y + dy),
                rotDeg: rot, scale: s, alpha: 1, z: 0))
        }
        return poses
    }

    // ---- 闪身步：动作片段优先（视频动作完整复刻），无片段回落程序化步态 ----

    private static func flashStep(_ n: Int, _ t: DanceTempo, _ homes: [CGPoint]?, _ st: DanceStageGeometry, _ amp: Double, _ ground: inout GroundAnchor?) -> [DancePose] {
        if n < 10 { return flashIcons(n, t, homes) }       // 图标太少拼不成形：观众席脉冲优先
        if let clip = MotionLibrary.builtin { return flashClip(n, clip, t, st, amp, &ground) }
        return flashProcedural(n, t, st, amp, &ground)     // 片段加载失败：程序化步态静默回落
    }

    /// 视频动作回放（图标拼形）：关节直接来自 MotionClip.sample（身高单位、地面原点），
    /// 复用分段分配 + 折线采样拼成小人；带球的片段预留 1 个图标当球。
    private static func flashClip(_ n: Int, _ clip: MotionClip, _ t: DanceTempo, _ st: DanceStageGeometry, _ amp0: Double, _ ground: inout GroundAnchor?) -> [DancePose] {
        // 幅度 = 相对「平均姿势」夸张：走位不变、下蹲/挥臂放大
        let amp = max(0.3, min(2.5, amp0))
        let ex = amp <= 1 ? max(amp, 0.3) : 1 + (min(amp, 2) - 1) * 0.7
        let exaggerate = abs(ex - 1) > 0.01
        let (growY, growX) = exaggerate ? clip.growth(ex) : (1.0, 1.0)

        // 身高像素：撑满 74% 舞台高（tech-design §9 Mac 调优：头顶要留图标半高+上缘余量，
        // 98% 时头顶图标必出屏；图标随 spacing 联动同步变小）；横向走位 travel 压缩（肢体幅度原样）
        let h = st.h * 0.74 / max(clip.maxY * growY, 0.3)
        let halfW = st.w * 0.5
        let reachX = clip.maxLocalX * growX
        var height = h
        var travel = 1.0
        if (clip.maxRootX + reachX) * height > halfW {
            travel = clip.maxRootX > 0.001 ? min(max((halfW / height - reachX) / clip.maxRootX, 0), 1) : 0
            if reachX * height > halfW { height = halfW / reachX }
        }
        let groundY = st.h * 0.94
        let clipT = t.beat * 0.5                           // 120 BPM → 每拍 0.5s
        var s = clip.sample(clipT)
        let s0 = clip.sample(clipT - 0.1)                  // 0.1s 前帧：头部看路/末端甩动差分速度
        if ProcessInfo.processInfo.arguments.contains("--dance-dump") {
            let jys = s.joints.map { $0.y }, jxs = s.joints.map { $0.x }
            print("[clip] maxY=\(String(format: "%.2f", clip.maxY)) maxRootX=\(String(format: "%.2f", clip.maxRootX)) maxLocalX=\(String(format: "%.2f", clip.maxLocalX)) h=\(String(format: "%.0f", h)) height=\(String(format: "%.0f", height)) travel=\(String(format: "%.2f", travel)) groundY=\(String(format: "%.0f", groundY)) beat=\(String(format: "%.2f", t.beat)) clipT=\(String(format: "%.2f", clipT)) jx=[\(String(format: "%.2f", jxs.min() ?? 0))~\(String(format: "%.2f", jxs.max() ?? 0))] jy=[\(String(format: "%.2f", jys.min() ?? 0))~\(String(format: "%.2f", jys.max() ?? 0))]")
        }
        var J = s.joints
        var ballP = s.ball
        let withBall = clip.hasBall && s.ballAlpha > 0.5 && n >= 12
        let bodyN = withBall ? n - 1 : n
        guard bodyN >= 6 else { return [] }

        // 幅度夸张：root 纵向相对平均根位放大；各关节/球相对「root + 平均偏移」放大
        if exaggerate {
            let mm = clip.means
            let r0x = J[8].x, r0y = J[8].y
            let r1y = mm.root.y + (r0y - mm.root.y) * ex
            for j in 0..<J.count {
                J[j] = CGPoint(
                    x: r0x + mm.offs[j].x + (J[j].x - r0x - mm.offs[j].x) * ex,
                    y: r1y + mm.offs[j].y + (J[j].y - r0y - mm.offs[j].y) * ex)
            }
            if withBall {
                ballP = CGPoint(
                    x: r0x + mm.ball.x + (ballP.x - r0x - mm.ball.x) * ex,
                    y: r1y + mm.ball.y + (ballP.y - r0y - mm.ball.y) * ex)
            }
        }
        // 走位压缩：root 横移整体收 travel 倍（肢体相对位置不变，小人不会走出画面）
        if travel < 1 {
            let shift = J[8].x * (travel - 1)
            for j in 0..<J.count { J[j] = CGPoint(x: J[j].x + shift, y: J[j].y) }
            ballP = CGPoint(x: ballP.x + shift, y: ballP.y)
        }

        let nose = J[0], neck = J[1], root = J[8]
        let shL = J[2], elL = J[4], wrL = J[6]
        let shR = J[3], elR = J[5], wrR = J[7]
        let hpL = J[9], knL = J[11], anL = J[13]
        let hpR = J[10], knR = J[12], anR = J[14]

        // 固定分段权重（头=实心方块 §9.13、躯干=双列 2×列长），最大余数法保证总数
        // §9 Mac 调优：头部 0.060→0.042（用户反馈头偏大），权重随周长同步 0.48→0.336
        let weights: [Double] = [0.336, 0.58, 0.40, 0.40, 0.43, 0.43]
        let counts = allocate(bodyN, weights)
        let spacing = weights.reduce(0, +) * height / Double(bodyN)
        // 图标尺寸双约束（tech-design §9 Mac 调优）：贴分段间距之外，不得超过身高的 12%——
        // 小屏上身材缩小后若只按间距算，图标相对人形过大，左右肢/头环互相盖成一团；
        // 大屏 spacing 项先到上限（Windows 1440p 实测仍 clamp 1.0），行为不变
        let iconPx = min(spacing * 1.15, height * 0.12)
        let k = min(max(iconPx / Double(GridView.Const.cellWidth), 0.34), 1.0)

        func scr(_ p: CGPoint) -> CGPoint { CGPoint(x: st.w / 2 + p.x * height, y: groundY - p.y * height) }
        // 躯干/头倾斜角（相对竖直）
        let torsoDeg = atan2(root.x - neck.x, neck.y - root.y) * 180 / .pi

        var poses = [DancePose]()
        poses.reserveCapacity(n)
        // 头（实心方块 §9.13 + 活起来）：看路 = 水平偏移∝root 横速；点头 = 按拍正弦微沉
        let hr = 0.042   // 方形头半边长（身高占比，§9 调优 0.060→0.042 用户反馈头偏大）
        let vx = (J[8].x - s0.joints[8].x) / 0.1
        let headC = CGPoint(
            x: nose.x + min(max(vx * 0.12, -0.4 * hr), 0.4 * hr),
            y: nose.y - sin((t.beat - t.beat.rounded(.down)) * .pi) * 0.2 * hr)
        let hc = counts[0]
        for j in 0..<hc {
            let p = hc < 3 ? headC : squareRing(headC, hr, j, hc)
            poses.append(DancePose(pos: scr(p), rotDeg: torsoDeg * 0.6, scale: k * 0.92, alpha: 1, z: 900 + j))   // §9.18 头部微缩 0.92 消「头大」感
        }
        func addLine(_ pts: [CGPoint], _ c: Int, _ rot: Double, _ z: Int, _ endTilt: Double = 0) {
            for j in 0..<c {
                let p = samplePolyline(pts, (Double(j) + 0.5) / Double(c))
                let rr = j == c - 1 && endTilt != 0 ? endTilt : rot   // 末端甩动
                poses.append(DancePose(pos: scr(p), rotDeg: rr, scale: k, alpha: 1, z: z + j))
            }
        }
        // 躯干两列竖排：沿轴向两列各弧长均分，列距 ±0.032（身高单位）
        func addTorso(_ a: CGPoint, _ b: CGPoint, _ c: Int, _ rot: Double, _ z: Int) {
            let ddx = b.x - a.x, ddy = b.y - a.y
            let len = sqrt(ddx * ddx + ddy * ddy)
            let px = len > 1e-6 ? -ddy / len : 1.0, py = len > 1e-6 ? ddx / len : 0.0
            let w = 0.032
            let c1 = (c + 1) / 2
            let ab = [a, b]
            for j in 0..<c {
                let left = j < c1
                let jj = left ? j : j - c1
                let cc = max(left ? c1 : c - c1, 1)
                let baseP = samplePolyline(ab, (Double(jj) + 0.5) / Double(cc))
                let p = CGPoint(x: baseP.x + px * (left ? -w : w), y: baseP.y + py * (left ? -w : w))
                poses.append(DancePose(pos: scr(p), rotDeg: rot, scale: k, alpha: 1, z: z + j))
            }
        }
        // 髋部中心补位：两列等宽，root 处加 1 图标填裆
        let torsoC = counts[1]
        if torsoC >= 3 {
            addTorso(neck, root, torsoC - 1, torsoDeg * 0.6, 500)
            poses.append(DancePose(pos: scr(root), rotDeg: torsoDeg * 0.6, scale: k, alpha: 1, z: 520))
        } else {
            addTorso(neck, root, torsoC, torsoDeg * 0.6, 500)
        }
        let tiltL = min(max((J[6].x - s0.joints[6].x) * 400, -25), 25)
        let tiltR = min(max((J[7].x - s0.joints[7].x) * 400, -25), 25)
        let tiltAL = min(max((J[13].x - s0.joints[13].x) * 400, -25), 25)
        let tiltAR = min(max((J[14].x - s0.joints[14].x) * 400, -25), 25)
        addLine([shL, elL, wrL], counts[2], 0, 1000, tiltL)
        addLine([shR, elR, wrR], counts[3], 0, 1100, tiltR)
        addLine([hpL, knL, anL], counts[4], 0, 300, tiltAL)
        addLine([hpR, knR, anR], counts[5], 0, 200, tiltAR)

        if withBall {
            poses.append(DancePose(pos: scr(ballP), rotDeg: 0, scale: min(max(k * 0.7, 0.3), 0.9), alpha: 1, z: 2000))
        }

        // 接触阴影锚点：双脚踝中点贴地；腾空度 = 脚踝离地高度（跳起阴影缩小变淡）
        let anLs = scr(anL), anRs = scr(anR)
        let lift = min(max((groundY - max(anLs.y, anRs.y)) / (height * 0.35), 0), 1)
        ground = ((anLs.x + anRs.x) / 2, groundY, height * 0.5, lift)

        var result = [DancePose](repeating: .atHome(.zero), count: n)
        for i in 0..<n { result[i] = poses[min(i, poses.count - 1)] }
        return result
    }

    /// 程序化闪身步（无动作片段时的回落）：图标拼形 + 手写步态。
    private static func flashProcedural(_ n: Int, _ t: DanceTempo, _ st: DanceStageGeometry, _ amp: Double, _ ground: inout GroundAnchor?) -> [DancePose] {
        let H = min(st.h * 0.9, st.w * 0.62)               // 身高像素
        let groundY = st.h * 0.94                          // 地面屏幕 y
        let stepW = 0.26 * amp                             // 每拍横移（身高单位）
        let halfW = max(0, st.w / 2 - H * 0.18)            // 身体中心可动半径
        let maxSteps = max(1, Int(floor(halfW / (stepW * H))))
        let beat = t.beat

        // 三角波往返路径：第 idx 拍时身体从 col(idx) 移向 col(idx+1)
        func col(_ i: Int) -> Int {
            let period = 2 * maxSteps
            let m = ((i % period) + period) % period
            return m <= maxSteps ? m : period - m
        }
        // 路径连续值（步数单位）：每拍 u∈[0.1,0.6] smoothstep 移动窗，其余定格
        func path(_ b: Double) -> Double {
            let i = Int(b.rounded(.down))
            let u = b - Double(i)
            let uM = min(max((u - 0.1) / 0.5, 0), 1)
            let e = uM * uM * (3 - 2 * uM)
            let c0 = col(i), c1 = col(i + 1)
            let dir = c1 > c0 ? 1.0 : (c1 < c0 ? -1.0 : 0.0)
            return Double(c0) + dir * e
        }

        let sBody = path(beat)                             // 身体（=双脚中点）
        let sA = path(beat - 0.18)                         // 脚 A：延迟 0.18 拍（迈步）
        let sB = path(beat - 0.36)                         // 脚 B：延迟 0.36 拍（收脚）
        let uMove = min(max((beat - beat.rounded(.down) - 0.1) / 0.5, 0), 1)
        let bump = sin(.pi * uMove)                        // 移动窗内的起落包络
        let dip = min(0.12, 0.05 * amp) * bump             // 下蹲
        let lean = Double((col(Int(beat) + 1) - col(Int(beat))).signum())
            * min(0.2, 0.09 * amp) * bump                  // 朝移动方向倾斜

        // 骨架（单位坐标；屏幕转换 scr()）
        let bx = sBody * stepW
        let hip = CGPoint(x: bx, y: 0.40 - dip)
        let up = CGPoint(x: sin(lean), y: cos(lean))
        let right = CGPoint(x: cos(lean), y: -sin(lean))
        let neck = CGPoint(x: hip.x + up.x * 0.30, y: hip.y + up.y * 0.30)
        let head = CGPoint(x: neck.x + sin(lean * 1.3) * 0.115, y: neck.y + cos(lean * 1.3) * 0.115)
        let shA = CGPoint(x: neck.x + right.x * 0.09 - up.x * 0.015, y: neck.y + right.y * 0.09 - up.y * 0.015)
        let shB = CGPoint(x: neck.x - right.x * 0.09 - up.x * 0.015, y: neck.y - right.y * 0.09 - up.y * 0.015)
        // 双手：闪身步时甩向移动反方向（平衡感）+ 静态微张
        let leanSign: Double = lean < 0 ? -1 : (lean > 0 ? 1 : 0)
        let handA = CGPoint(x: bx + 0.20 - leanSign * 0.12 * bump, y: 0.46 + 0.03 * bump)
        let handB = CGPoint(x: bx - 0.20 - leanSign * 0.12 * bump, y: 0.46 - 0.03 * bump)
        let hipA = CGPoint(x: hip.x + right.x * 0.05, y: hip.y + right.y * 0.05)
        let hipB = CGPoint(x: hip.x - right.x * 0.05, y: hip.y - right.y * 0.05)
        let footA = CGPoint(x: sA * stepW, y: 0)
        let footB = CGPoint(x: sB * stepW, y: 0)

        let armA = ik(shA, handA, 0.155, 0.155, 1)
        let armB = ik(shB, handB, 0.155, 0.155, -1)
        let legA = ik(hipA, footA, 0.215, 0.215, 1)
        let legB = ik(hipB, footB, 0.215, 0.215, -1)

        func scr(_ p: CGPoint) -> CGPoint { CGPoint(x: st.w / 2 + p.x * H, y: groundY - p.y * H) }
        let leanDeg = lean * 180 / .pi

        // 分段分配：段长权重（头实心方块/躯干双列/双臂/双腿），最大余数法保证总数
        let weights: [Double] = [0.336, 0.58, 0.40, 0.40, 0.43, 0.43]
        let counts = allocate(n, weights)
        let spacing = weights.reduce(0, +) * H / Double(n)
        let iconPx = min(spacing * 1.15, H * 0.12)   // 双约束同 flashClip（§9 Mac 调优）
        let k = min(max(iconPx / Double(GridView.Const.cellWidth), 0.34), 1.0)

        var poses = [DancePose]()
        poses.reserveCapacity(n)
        // 头（实心方块 §9.13 + 活起来）：看路∝身体横速；点头按拍微沉（不足 3 个叠头心）
        let hr = 0.042   // 方形头半边长（同 flashClip §9 调优）
        let vx = (sBody - path(beat - 0.1)) * stepW / 0.05   // 0.1 拍 = 0.05s
        let headC = CGPoint(
            x: head.x + min(max(vx * 0.12, -0.4 * hr), 0.4 * hr),
            y: head.y - sin((beat - beat.rounded(.down)) * .pi) * 0.2 * hr)
        let hc = counts[0]
        for j in 0..<hc {
            let p = hc < 3 ? headC : squareRing(headC, hr, j, hc)
            poses.append(DancePose(pos: scr(p), rotDeg: leanDeg * 0.6, scale: k * 0.92, alpha: 1, z: 900 + j))   // §9.18 头部微缩 0.92 消「头大」感
        }
        func addLine(_ pts: [CGPoint], _ count: Int, _ rot: Double, _ z: Int, _ endTilt: Double = 0) {
            for j in 0..<count {
                let p = samplePolyline(pts, (Double(j) + 0.5) / Double(count))
                let rr = j == count - 1 && endTilt != 0 ? endTilt : rot
                poses.append(DancePose(pos: scr(p), rotDeg: rr, scale: k, alpha: 1, z: z + j))
            }
        }
        func addTorso(_ a: CGPoint, _ b: CGPoint, _ c: Int, _ rot: Double, _ z: Int) {
            let ddx = b.x - a.x, ddy = b.y - a.y
            let len = sqrt(ddx * ddx + ddy * ddy)
            let px = len > 1e-6 ? -ddy / len : 1.0, py = len > 1e-6 ? ddx / len : 0.0
            let w = 0.032
            let c1 = (c + 1) / 2
            let ab = [a, b]
            for j in 0..<c {
                let left = j < c1
                let jj = left ? j : j - c1
                let cc = max(left ? c1 : c - c1, 1)
                let baseP = samplePolyline(ab, (Double(jj) + 0.5) / Double(cc))
                let p = CGPoint(x: baseP.x + px * (left ? -w : w), y: baseP.y + py * (left ? -w : w))
                poses.append(DancePose(pos: scr(p), rotDeg: rot, scale: k, alpha: 1, z: z + j))
            }
        }
        // 髋部中心补位：同片段路径
        let torsoC = counts[1]
        if torsoC >= 3 {
            addTorso(neck, hip, torsoC - 1, leanDeg * 0.6, 500)
            poses.append(DancePose(pos: scr(hip), rotDeg: leanDeg * 0.6, scale: k, alpha: 1, z: 520))
        } else {
            addTorso(neck, hip, torsoC, leanDeg * 0.6, 500)
        }
        let handTilt = min(max(-lean * 80, -25), 25) * bump   // 手甩向移动反方向
        let footVA = (sA - path(beat - 0.1)) * stepW / 0.05
        let footVB = (sB - path(beat - 0.1)) * stepW / 0.05
        addLine([neck, shA, armA.joint, armA.end], counts[2], 0, 1000, handTilt)
        addLine([neck, shB, armB.joint, armB.end], counts[3], 0, 1100, handTilt)
        addLine([hipA, legA.joint, legA.end], counts[4], 0, 300, min(max(footVA * 400, -25), 25))
        addLine([hipB, legB.joint, legB.end], counts[5], 0, 200, min(max(footVB * 400, -25), 25))

        // 接触阴影锚点：双脚中点贴地（闪身步双脚始终贴地 → lift=0）
        let fA = scr(footA), fB = scr(footB)
        ground = ((fA.x + fB.x) / 2, groundY, H * 0.5, 0)

        var result = [DancePose](repeating: .atHome(.zero), count: n)
        for i in 0..<n { result[i] = poses[min(i, poses.count - 1)] }
        return result
    }

    /// 观众席回落（n<10）：home 位静止 + 重拍微脉冲。
    private static func flashIcons(_ n: Int, _ t: DanceTempo, _ homes: [CGPoint]?) -> [DancePose] {
        guard n > 0 else { return [] }
        var poses = [DancePose]()
        poses.reserveCapacity(n)
        for i in 0..<n {
            let home = homes != nil && i < homes!.count ? homes![i] : CGPoint.zero
            poses.append(DancePose(pos: home, rotDeg: 0, scale: 1 + t.pulse * 0.05, alpha: 1, z: 0))
        }
        return poses
    }

    // ---- 几何工具 ----

    /// 两段等长 IK：给定起点/目标/两段长/弯向，回传关节与端点；
    /// 距离超两段和时拉直到达（脚永远贴地、手永远够到目标）。
    private static func ik(_ a: CGPoint, _ target0: CGPoint, _ l1: Double, _ l2: Double, _ bend: Double) -> (joint: CGPoint, end: CGPoint) {
        var target = target0
        var dx = target.x - a.x, dy = target.y - a.y
        var dist = sqrt(dx * dx + dy * dy)
        let maxD = l1 + l2 - 0.001
        if dist > maxD {
            let f = maxD / dist
            dx *= f; dy *= f; dist = maxD
            target = CGPoint(x: a.x + dx, y: a.y + dy)
        }
        let h = sqrt(max(0, l1 * l1 - (dist / 2) * (dist / 2)))
        let ux = dx / max(dist, 1e-6), uy = dy / max(dist, 1e-6)
        let joint = CGPoint(x: a.x + dx / 2 - uy * h * bend, y: a.y + dy / 2 + ux * h * bend)
        return (joint, target)
    }

    /// §9.18 头型对齐 Windows（Choreo.SquareRing，用户定案）：图标沿方形周长均匀分布——
    /// 周长 8r 按 hc 均分，绕头心一圈（底边→右边→顶边→左边），中心镂空；hc<3 不进此函数
    private static func squareRing(_ c: CGPoint, _ r: Double, _ j: Int, _ hc: Int) -> CGPoint {
        var d = (Double(j) + 0.5) / Double(max(hc, 4)) * (8 * r)
        if d < 2 * r { return CGPoint(x: c.x - r + d, y: c.y + r) }
        d -= 2 * r
        if d < 2 * r { return CGPoint(x: c.x + r, y: c.y + r - d) }
        d -= 2 * r
        if d < 2 * r { return CGPoint(x: c.x + r - d, y: c.y - r) }
        d -= 2 * r
        return CGPoint(x: c.x - r, y: c.y - r + d)
    }

    /// 折线均匀采样：t∈[0,1] 按累计弧长取点。
    private static func samplePolyline(_ pts: [CGPoint], _ t0: Double) -> CGPoint {
        var seg = [Double](repeating: 0, count: pts.count - 1)
        var total = 0.0
        for i in 0..<pts.count - 1 {
            let dx = pts[i + 1].x - pts[i].x, dy = pts[i + 1].y - pts[i].y
            seg[i] = sqrt(dx * dx + dy * dy)
            total += seg[i]
        }
        var want = min(max(t0, 0), 1) * total
        for i in 0..<seg.count {
            if want <= seg[i] || i == seg.count - 1 {
                let f = seg[i] > 1e-6 ? min(max(want / seg[i], 0), 1) : 0
                return CGPoint(x: pts[i].x + (pts[i + 1].x - pts[i].x) * f,
                               y: pts[i].y + (pts[i + 1].y - pts[i].y) * f)
            }
            want -= seg[i]
        }
        return pts.last!
    }

    /// 按权重把 total 分成 counts（最大余数法，各段至少 1）。
    private static func allocate(_ total: Int, _ weights: [Double]) -> [Int] {
        let parts = weights.count
        let sum = weights.reduce(0, +)
        let raw = weights.map { $0 / sum * Double(total) }
        var counts = raw.map { Int($0.rounded(.down)) }
        var rest = total - counts.reduce(0, +)
        let order = Array(0..<parts).sorted { raw[$0].truncatingRemainder(dividingBy: 1) > raw[$1].truncatingRemainder(dividingBy: 1) }
        for i in order {
            if rest <= 0 { break }
            counts[i] += 1; rest -= 1
        }
        // 保证每段至少 1（从最大段借）
        var i = 0
        while i < parts && rest < 0 {
            if counts[i] == 0 { counts[i] = 1; rest += 1 }
            i += 1
        }
        while rest < 0 {
            var big = 0
            for j in 1..<parts where counts[j] > counts[big] { big = j }
            counts[big] -= 1; rest += 1
        }
        return counts
    }
}

// MARK: - 跳舞会话状态（会话级：不持久化，对齐 Windows JsonIgnore 语义）

enum DanceSession {
    /// 跳舞暂停（冻结当前姿势）。设置窗按钮切换，各屏引擎实时读取。
    static var paused = false
    /// 还原请求（设置窗「还原」按钮）：广播给所有引擎实例清场。
    static let resetNotification = Notification.Name("DeskHushDanceReset")
}

// MARK: - 跳舞引擎

/// 驱动桌面层格子跳编舞：120Hz Timer + 遮挡停帧 + 入场/暂停/定格语义全对齐 Windows DanceStage。
/// 格子所有权在布局（home 提供者）；引擎只写 layer 变换/z 序/透明度与接触阴影。
final class DanceEngine {

    /// 入场动画：拼形汇聚——图标从 home（含抖动）飞向当前拍拼形位，
    /// 按离舞台重心距离错落起步（躯干先成形→四肢→头部），1.2s ease-out quint。
    private enum Const {
        static let entranceDur = 1.2
        static let entranceStagger = 0.3
        static let shadowOpacity: Float = 0.07   // §8.17：接触阴影淡化
        static let wallpaperLevel = -2147483601  // 壁纸窗层级（Tidy.swift 同源）
    }

    private let layoutProvider: () -> (NSView & LauncherLayout)?
    private var ticker: Timer?
    private var occlusionTimer: Timer?
    private var resetObserver: NSObjectProtocol?
    private var settingsObserver: NSObjectProtocol?
    private var panelObserver: NSObjectProtocol?   // §9.8 启动台可见性广播
    private var clock = CACurrentMediaTime() - 1
    private var lastTick: CFTimeInterval = 0
    private let beatClock = DanceBeatClock()
    private var mode = DanceModes.resolve(nil)
    private var visible = false
    private var occluded = false
    private var loopRunning = false
    private var lastSignature = ""
    private var lastModeKey = ""
    private var lastTickPose: [DancePose] = []
    private var homesBuffer: [CGPoint] = []   // §9.20 M1：usesHomes 模式 home 坐标复用缓冲

    /// 调试导出：最近一帧姿势（位置/缩放/透明度），--dance-dump 用
    var debugPoses: [(x: CGFloat, y: CGFloat, scale: Double, alpha: Double)] {
        lastTickPose.map { ($0.pos.x, $0.pos.y, $0.scale, $0.alpha) }
    }
    /// 图层实际渲染位置：舞姿层渲染中心（position 即中心，anchor 居中）+ 变换尺度（§9.12）
    var debugCellMappedCenters: [(x: CGFloat, y: CGFloat, scale: CGFloat)] {
        guard let layout = layoutProvider() else { return [] }
        return layout.visibleCells.compactMap { cell in
            guard let g = cell as? GridCell else { return nil }
            let m = g.dancePoseLayer.affineTransform()
            let O = cell.frame.origin
            let c = g.dancePoseLayer.position
            return (O.x + c.x, O.y + c.y, sqrt(abs(m.a * m.d - m.b * m.c)))
        }
    }
    var debugCellFrame: CGRect { layoutProvider()?.visibleCells.first?.frame ?? .zero }

    // 入场动画状态
    private var entranceStart = -1.0
    private var entranceFrom: [CGPoint] = []
    private var entranceDelay: [Double] = []
    private var cleared = false

    // 帧写防抖：变化小于阈值不写（消掉近静止帧的无效重绘）
    private var lastS: [CGFloat] = [], lastR: [Double] = [], lastX: [CGFloat] = [], lastY: [CGFloat] = []
    private var lastZ: [Int] = []
    // 接触阴影池（拼形仅用 [0]）
    private var shadows: [CALayer] = []
    private var lastSh: [(x: CGFloat, y: CGFloat, w: CGFloat, o: Float)] = []

    private var reduceMotionActive: Bool {
        (CFPreferencesCopyAppValue("reduceMotion" as CFString,
                                   "com.apple.universalaccess" as CFString) as? Bool) ?? false
    }
    private var presentation: String { SettingsCenter.shared.schema.desktopPresentation }

    init(layoutProvider: @escaping () -> (NSView & LauncherLayout)?) {
        self.layoutProvider = layoutProvider
        resetObserver = NotificationCenter.default.addObserver(
            forName: DanceSession.resetNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.clearStage() }
        settingsObserver = NotificationCenter.default.addObserver(
            forName: SettingsCenter.changedNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.updateLoop() }   // 暂停切换/速度调整即时响应
        // §9.8：启动台开合即时重算遮挡（原来只能等 1s 遮挡轮询，关台后图标驻留网格、开台后动画多跳 1s）
        panelObserver = NotificationCenter.default.addObserver(
            forName: PanelController.visibilityDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.occluded = self.computeOccluded()
            self.updateLoop()
        }
    }

    deinit {
        if let o = resetObserver { NotificationCenter.default.removeObserver(o) }
        if let o = settingsObserver { NotificationCenter.default.removeObserver(o) }
        if let o = panelObserver { NotificationCenter.default.removeObserver(o) }
    }

    // MARK: 生命周期

    /// 自检/诊断：引擎内部状态快照
    var debugState: String {
        "visible=\(visible) occluded=\(occluded) loop=\(loopRunning) ticker=\(ticker != nil) link=\(displayLink != nil) " +
        "entrance=\(entranceStart >= 0) mode=\(mode.key) sig#\(lastSignature.count) " +
        "cells#\(layoutProvider()?.visibleCells.count ?? -1)"
    }

    /// 桌面层上屏/下屏（对齐 Windows SetVisible：上屏开跑，下屏停帧归位）。
    func setVisible(_ on: Bool) {
        visible = on
        if on {
            startOcclusionPoll()
            updateLoop()
        } else {
            stopLoop()
        }
    }

    /// 配置变化（refresh 每次调用）：签名未变（幅度/速度/暂停微调）不重摆，只刷运行状态。
    func configure(entries: [Entry], danceMode: String) {
        // configure 仅在跳舞呈现分支被调用（静态排列走 deactivate）——即「跳舞已激活」信号。
        // 静态期 deactivate 会清 visible 并停遮挡轮询；切回跳舞时窗口不会重新上屏，
        // 必须在此恢复可见态，否则 updateLoop 恒判 blocked，引擎死锁在停止态。
        if layoutProvider()?.window != nil {
            visible = true
            startOcclusionPoll()
        }
        let size = max(0.5, min(2.0, SettingsCenter.shared.schema.desktopDanceIconSize))
        let sig = "\(danceMode)|\(entries.count)|\(size)|\(entries.map { $0.hiddenKey }.joined(separator: ","))"
        mode = DanceModes.resolve(danceMode)
        if sig != lastSignature {
            lastSignature = sig
            if mode.key != lastModeKey {
                lastModeKey = mode.key
                // 入场只在运行态触发；暂停/清场态重建不定格入场（清场保持隐藏，暂停走定格恢复）
                if !cleared && !DanceSession.paused {
                    startEntrance()
                }
            }
        }
        updateLoop()
    }

    private func startOcclusionPoll() {
        guard occlusionTimer == nil else { return }
        occlusionTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.occluded = self.computeOccluded()
            self.updateLoop()
        }
    }

    /// 遮挡：启动台可见 / **前台**全屏他进程窗口 / 减少动效。
    /// 只判前台进程（对齐 Windows 语义）：后台占满屏的最大化窗口（如聊天窗 1440×900）
    /// 不构成遮挡——移植时漏掉「前台」限定会让引擎误判永久停帧（图标恒为静态网格）。
    private func computeOccluded() -> Bool {
        if ProcessInfo.processInfo.arguments.contains("--dance-dump") { return false }   // 诊断模式免遮挡
        if PanelController.shared.isVisible { return true }
        if reduceMotionActive { return true }
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return false }
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
                as? [[String: Any]] else { return false }
        // §9.5：只与舞台所在屏比对——他屏整屏窗（如副屏最大化的编辑器）不影响本屏舞台，
        // 否则双屏下任何一块屏被前台窗口盖满都会误停帧（图标归位网格、遮挡抖动横跳）
        let stageScreen = layoutProvider()?.window?.screen ?? NSScreen.screens.first
        let stageSize = stageScreen?.frame.size ?? NSScreen.main?.frame.size ?? .zero
        guard stageSize.width > 0, stageSize.height > 0 else { return false }
        for w in list {
            guard let pid = w[kCGWindowOwnerPID as String] as? Int, pid == front.processIdentifier else { continue }
            let layer = w[kCGWindowLayer as String] as? Int ?? 0
            guard layer > Const.wallpaperLevel else { continue }
            guard let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
            let size = CGSize(width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            if size.width >= stageSize.width && size.height >= stageSize.height {
                return true
            }
        }
        return false
    }

    private func updateLoop() {
        if DanceSession.paused {
            freeze()
            return
        }
        if cleared {
            cleared = false
            startEntrance()
        }
        let blocked = !visible || occluded || reduceMotionActive
        if blocked { stopLoop() } else { startLoop() }
        updateSnakeInput()
    }

    /// §9.6：键盘监听生命周期——「snake+自己玩 / tetris（键盘随时接管 §9.25）+ 跑帧可见」挂监听
    /// （幂等，其余一律摘除）
    private func updateSnakeInput() {
        let s = SettingsCenter.shared.schema
        let want = (mode.key == "snake" && s.desktopSnakePlay == "human"
                    || mode.key == "tetris")
            && loopRunning && visible && !DanceSession.paused
        SnakeKeys.setActive(mode.key == "snake" && want)
        TetrisKeys.setActive(mode.key == "tetris" && want)
    }

    /// §9.6：自己玩拖动转向是否生效（DesktopShelfView hitTest/拖动用）
    var snakeInputActive: Bool {
        mode.key == "snake"
            && SettingsCenter.shared.schema.desktopSnakePlay == "human"
            && loopRunning && visible && !DanceSession.paused
    }

    /// 冻结：只摘帧驱动，不归位（暂停语义）。§8.28：暂停态重新上屏时 loopRunning 已被
    /// 下屏 stopLoop+applyHome 归位——早退前补一次定格姿势恢复，否则图标停在 home 排列。
    private func freeze() {
        // 入场中途暂停（tech-design §9.3）：直接定格到成形人形——散布中途态不该驻留
        if entranceStart >= 0 { entranceStart = -1 }
        SnakeKeys.setActive(false)   // §9.6：暂停即摘键盘监听
        TetrisKeys.setActive(false)  // §9.25：暂停即摘方块键盘监听
        // §9.22：暂停必须停帧驱动——tick 无 paused 门控时 link 存活时钟会继续走（暂停失效）
        loopRunning = false
        stopFrameDriver()
        if cleared {
            applyHome()   // 还原态 + 暂停：保持图标隐藏，不写姿势
        } else if layoutProvider() != nil {
            writePoses(beatClock.advance(0))   // 定格成形姿势（不再驻留入场中途帧）
        }
    }

    /// 彻底停机（切回静态排列）：停帧驱动 + 复位格子变换/透明度并移除阴影层。
    /// §9.22：必须停 CVDisplayLink（§9.20 M1 引入后此处只清了 Timer 兜底）——
    /// link 存活则 tick 每帧继续 writePoses + enterDancePose，静态格子被重新拉回舞姿，
    /// 标签也按静态意愿（prefHidden=false）常显——「切静态仍舞动/标签开关错乱」根因。
    func deactivate() {
        visible = false
        stopFrameDriver()
        occlusionTimer?.invalidate(); occlusionTimer = nil
        loopRunning = false
        SnakeKeys.setActive(false)   // §9.6：清场即摘键盘监听
        TetrisKeys.setActive(false)  // §9.25：清场即摘方块键盘监听
        entranceStart = -1
        cleared = false
        lastS = []; lastR = []; lastX = []; lastY = []; lastZ = []
        guard let layout = layoutProvider() else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for cell in layout.visibleCells {
            (cell as? GridCell)?.exitDancePose()   // §9.12 恢复 iconView 常规视觉
            if let layer = cell.layer {
                layer.setAffineTransform(.identity)
                layer.opacity = 1
                layer.zPosition = 0
            }
            // §9.11：切回静态排列，解除重建窗口期隐藏
            if let g = cell as? GridCell, g.engineHoldShow {
                g.engineHoldShow = false
                cell.isHidden = false
            }
        }
        for l in shadows { l.removeFromSuperlayer() }
        shadows.removeAll(); lastSh.removeAll()
        CATransaction.commit()
    }

    /// §9.20 M1：vsync 驱动（CVDisplayLink）。120Hz Timer 每秒强唤醒主线程 120 次（非 vsync
    /// 对齐，CPU/电池开销最大项）；改由合成器帧回调驱动（60Hz 屏 = 60 次回调），回调线程
    /// hop 主队列执行 tick（tick 触碰视图/图层，必须主线程）。
    private var displayLink: CVDisplayLink?

    private func startFrameDriver() {
        ticker?.invalidate(); ticker = nil
        guard displayLink == nil else { return }
        var link: CVDisplayLink?
        guard CVDisplayLinkCreateWithActiveCGDisplays(&link) == kCVReturnSuccess, let link else {
            // 兜底：60Hz Timer（原 120Hz 无 vsync 对齐意义）
            ticker = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                self?.tick()
            }
            return
        }
        CVDisplayLinkSetOutputCallback(link, { _, _, _, _, _, ctx -> CVReturn in
            guard let ctx else { return kCVReturnSuccess }
            let engine = Unmanaged<DanceEngine>.fromOpaque(ctx).takeUnretainedValue()
            // §9.20 M1：hop 主线程用 RunLoop.perform 而非 DispatchQueue.main.async——
            // tick 触碰视图/图层必须主线程；且自检框架（--self-test 手动 RunLoop.run）
            // 只服务 RunLoop 源不服务主队列块（§9.14 同款坑），perform 两边都兼容
            RunLoop.main.perform { engine.tick() }
            return kCVReturnSuccess
        }, Unmanaged.passUnretained(self).toOpaque())
        CVDisplayLinkStart(link)
        displayLink = link
    }

    private func stopFrameDriver() {
        if let link = displayLink { CVDisplayLinkStop(link) }
        displayLink = nil
        ticker?.invalidate(); ticker = nil
    }

    private func startLoop() {
        guard !loopRunning else { return }
        loopRunning = true
        startFrameDriver()
    }

    private func stopLoop() {
        guard loopRunning else { return }
        loopRunning = false
        stopFrameDriver()
        SnakeKeys.setActive(false)   // §9.6：停帧即摘键盘监听
        // §9.9：启动台遮挡「定格不归位」——归位网格会被面板 0.18s 淡入透出（Windows 背景不透明无此问题）；
        // 他应用全屏遮挡仍归位网格（Windows 语义保留）
        if PanelController.shared.isVisible, layoutProvider() != nil {
            writePoses(beatClock.advance(0))
        } else {
            applyHome()   // 停帧回 home 静态（跳舞图标归位）
        }
    }

    private func tick() {
        // §9.22：运行态门控兜底——帧驱动漏停（§9.20 M1 deactivate 漏停 link 的教训）时
        // tick 不再越权写姿势；暂停/遮挡/下屏语义由 updateLoop 统一裁决
        guard loopRunning, visible, !DanceSession.paused else { return }
        guard let layout = layoutProvider(), !layout.visibleCells.isEmpty else { return }
        let now = CACurrentMediaTime()
        let dt = lastTick == 0 ? 0 : min(now - lastTick, 0.1)   // 首帧/长卡顿钳制
        lastTick = now
        guard dt > 0 else { return }
        let speed = max(0.5, min(2.0, SettingsCenter.shared.schema.desktopDanceSpeed))
        writePoses(beatClock.advance(dt * speed))
    }

    // MARK: 入场

    private func startEntrance() {
        entranceStart = CACurrentMediaTime()
        let cells = layoutProvider()?.visibleCells ?? []
        entranceFrom = Array(repeating: .zero, count: cells.count)
        entranceDelay = Array(repeating: 0, count: cells.count)
        var seeded = SplitMix64(seed: 0x5A5A1234)   // 固定种子：确定性散布
        guard let layout = layoutProvider() else { return }
        let center = CGPoint(x: layout.bounds.midX, y: layout.bounds.midY)
        var maxD = 1.0
        var froms = [CGPoint](repeating: .zero, count: cells.count)
        for i in 0..<cells.count {
            let home = CGPoint(x: cells[i].frame.midX, y: cells[i].frame.midY)
            froms[i] = CGPoint(x: home.x + (seeded.next01() - 0.5) * 160,
                               y: home.y + (seeded.next01() - 0.5) * 160)
            maxD = max(maxD, abs(Double(froms[i].x - center.x)) + abs(Double(froms[i].y - center.y)))
        }
        entranceFrom = froms
        for i in 0..<cells.count {   // 离重心越近越先动（躯干先成形）
            entranceDelay[i] = (abs(Double(froms[i].x - center.x)) + abs(Double(froms[i].y - center.y))) / maxD * Const.entranceStagger
        }
    }

    /// 还原态：清场后图标隐藏，直至再次开跳（取消暂停）经入场重新汇聚。
    private func clearStage() {
        cleared = true
        entranceStart = -1
        applyHome()
    }

    // MARK: 写帧

    /// 把当前拍姿势写入格子（帧体；暂停中恢复亦用——advance(0) 定格，不推进节拍）。
    private func writePoses(_ tempo: DanceTempo) {
        guard let layout = layoutProvider() else { return }
        // §9.23：层树未就绪（重建后首个 vsync 抢在 AppKit 给新 GridView 建层之前）时
        // ensureShadows 会静默早退 → shadows.count=0 → 拼形分支 `1..<shadows.count`
        // Range 崩溃（12-12 三份崩溃日志 +7492 反汇编实锤）。跳过本帧，等层就绪自然恢复。
        guard layout.layer != nil else { return }
        let cells = layout.visibleCells
        guard !cells.isEmpty else { return }
        // 格子数变化 → 重建防抖/z 序缓存（applyHome/deactivate 清空后首帧必走此路；
        // 四段缓存必须与 lastZ 同步建满——防抖判定靠 i < lastS.count 跳过，空数组会让
        // 首帧落到写回分支 lastS[i] = sc 直接越界崩溃）
        if lastZ.count != cells.count {
            lastS = Array(repeating: CGFloat(-1), count: cells.count)
            lastR = Array(repeating: Double(999), count: cells.count)
            lastX = Array(repeating: CGFloat(-9999), count: cells.count)
            lastY = Array(repeating: CGFloat(-9999), count: cells.count)
            lastZ = Array(repeating: Int.min, count: cells.count)
        }
        let schema = SettingsCenter.shared.schema
        let amp = max(0.5, min(2.0, schema.desktopDanceAmplitude))
        let size = CGFloat(max(0.5, min(2.0, schema.desktopDanceIconSize)))
        let st = DanceStageGeometry(w: layout.bounds.width, h: layout.bounds.height)
        // §9.20 M1：home 缓冲复用（逐帧 map 新数组 → 固定缓冲就地写；仅 usesHomes 模式才填）
        var homes: [CGPoint] = []
        if mode.usesHomes {
            if homesBuffer.count != cells.count { homesBuffer = Array(repeating: .zero, count: cells.count) }
            for i in cells.indices { homesBuffer[i] = CGPoint(x: cells[i].frame.midX, y: cells[i].frame.midY) }
            homes = homesBuffer
        }
        var ground: DanceModes.GroundAnchor? = nil
        var poses = mode.step(cells.count, tempo, mode.usesHomes ? homes : nil, st, amp, &ground)

        // 标定实验：--pose-line 把所有格子摆成已知水平线（标定模型→屏幕映射）
        if ProcessInfo.processInfo.arguments.contains("--pose-line") {
            let lineScale: CGFloat = ProcessInfo.processInfo.arguments.contains("--pose-line-small") ? 0.35 : 1.0
            for i in 0..<poses.count {
                poses[i].pos = CGPoint(x: 200 + CGFloat(i) * 50, y: 700)
                poses[i].alpha = 1
                poses[i].rotDeg = 0
                poses[i].scale = lineScale
            }
        }

        // 幅度倍率：home 类锚各自 home，列队类锚舞台中心；位移/旋转/缩放偏移等比放大。
        // flash 拼形例外：位置是骨架本身，幅度已在 Flash 内作用于步距/下蹲/倾斜。
        // §9.15：贪吃蛇同例外（对齐 Windows——DanceModes.Amp 只进编舞函数，游戏不吃 amp；
        // snake usesHomes=false 锚=舞台中心，post-hoc 放大会拉伸蛇骨架）
        if mode.key != "flash" && mode.key != "snake" && mode.key != "tetris" {
            let cx = st.w / 2, cy = st.h / 2
            for i in 0..<poses.count {
                let anchor = mode.usesHomes && i < homes.count ? homes[i] : CGPoint(x: cx, y: cy)
                var p = poses[i]
                p.pos = CGPoint(x: anchor.x + (p.pos.x - anchor.x) * amp,
                                y: anchor.y + (p.pos.y - anchor.y) * amp)
                p.rotDeg *= amp
                p.scale = 1 + (p.scale - 1) * amp
                poses[i] = p
            }
        }

        let stageH = max(st.h, 1)
        let isFigure = mode.key == "flash"

        // 入场插值：渲染时钟计（不受暂停/速度影响），1.2s ease-out quint + 离重心错落起步
        if entranceStart >= 0 {
            let et = CACurrentMediaTime() - entranceStart
            if et >= Const.entranceDur + Const.entranceStagger {
                entranceStart = -1
            } else {
                for i in 0..<min(poses.count, entranceFrom.count) {
                    var p = poses[i]
                    let delay = i < entranceDelay.count ? entranceDelay[i] : 0
                    let ti = min(max((et - delay) / Const.entranceDur, 0), 1)
                    if ti <= 0 { p.alpha = 0; poses[i] = p; continue }
                    let e = 1 - pow(1 - ti, 5)
                    let fade = min(ti / 0.35, 1)
                    let f = entranceFrom[i]
                    p.pos = CGPoint(x: f.x + (p.pos.x - f.x) * e, y: f.y + (p.pos.y - f.y) * e)
                    p.rotDeg *= e
                    p.scale = 1 + (p.scale - 1) * e
                    p.alpha = min(p.alpha, fade)
                    poses[i] = p
                }
            }
        }

        ensureShadows(cells.count, size)
        CATransaction.begin()
        CATransaction.setDisableActions(true)   // 逐帧写模型 transform，禁隐式动画防抖
        for i in 0..<cells.count {
            guard i < poses.count else { break }
            let cell = cells[i]
            guard let g = cell as? GridCell else { continue }
            var p = poses[i]
            g.enterDancePose()   // §9.12 舞姿层接管图标视觉（幂等）
            let poseLayer = g.dancePoseLayer
            // §9.11 首拍显形：alpha>0 即解除重建窗口期的隐藏（入场延迟格 alpha=0 保持隐藏→淡入衔接）
            if p.alpha > 0.01, cell.isHidden, g.engineHoldShow {
                g.engineHoldShow = false
                cell.isHidden = false
            }
            // 2.5D 深度场：靠上微缩（远）靠下微放大（近）
            let s25 = 0.94 + 0.12 * min(max(Double(p.pos.y / stageH), 0), 1)
            // 深度场之上的 flash 基准乘子（§9.11 ×1.2 → §9.12 ×1.4 用户复测仍偏小，
            // 对齐贪吃蛇默认图标观感）；只放大图标视觉、不动位置骨架（人体比例不变）
            let sc = CGFloat(p.scale) * size * CGFloat(s25) * (isFigure ? 1.4 : 1.0)
            // 防抖：四段变化都低于感知阈值 → 整格跳过
            if i < lastS.count,
               abs(sc - lastS[i]) < 0.001, abs(p.rotDeg - lastR[i]) < 0.05,
               abs(p.pos.x - lastX[i]) < 0.25, abs(p.pos.y - lastY[i]) < 0.25 {
                continue
            }
            lastS[i] = sc; lastR[i] = p.rotDeg; lastX[i] = p.pos.x; lastY[i] = p.pos.y
            // §9.12 舞姿写 poseLayer（纯 CALayer）：AppKit 的 layer 树重建
            // （_updateLayerGeometryFromView）只重置 view 自带 layer 的仿射——舞姿写
            // view layer 会被系统性抹成 identity（§9.12 根因），纯子层不受影响。
            // 位置/缩放/旋转全在 cell 坐标系（flipped，与 pose 语义一致）：
            //   position = P - O（poseLayer anchor (0.5,0.5) → 渲染中心恒在 position）
            //   transform = R·S 绕图标视觉中心（anchor 居中，§9.7 语义天然满足）
            let O = cell.frame.origin
            let P = p.pos
            poseLayer.position = CGPoint(x: P.x - O.x, y: P.y - O.y)
            let rad = CGFloat(p.rotDeg * .pi / 180)
            poseLayer.setAffineTransform(
                CGAffineTransform(rotationAngle: rad).scaledBy(x: sc, y: sc))
            // §9.17 标签恒水平：poseLabelLayer 写 pose 仿射的逆——R·S·S⁻¹R⁻¹=I，
            // 文字不随图标旋转/缩放（尺寸恒定），标签中心仍随 R·S 刚体跟随图标
            let ll = g.dancePoseLabelLayer
            if !ll.isHidden {
                ll.setAffineTransform(poseLayer.affineTransform().inverted())
            }
            let alpha = Float(p.alpha)
            if abs(alpha - 1) > 0.001 || cell.layer?.opacity != 1 { cell.layer?.opacity = alpha }
            // 深度遮挡：拼形用编舞段 z，其余按屏幕 y 排（§9.27 贪吃蛇吞咽滑行用 p.z=500 置顶——
            // 鼓包贴着蛇身滑过时压住身体图标；其余模式 z 恒 0 无行为变化）
            let z = isFigure ? p.z : Int(p.pos.y) + p.z
            if i < lastZ.count, lastZ[i] != z {
                lastZ[i] = z
                cell.layer?.zPosition = CGFloat(1000 + z)
            }
            // 接触阴影（非拼形）：锚在地面（home 底边 / 舞台底线），图标腾空 → 阴影收窄变淡
            if !isFigure {
                let gw = CGFloat(GridView.Const.cellWidth) * size
                let gy = mode.usesHomes && i < homes.count
                    ? homes[i].y + CGFloat(GridView.Const.cellHeight) * size / 2
                    : stageH * 0.92
                let lift = max(0, gy - (p.pos.y + CGFloat(GridView.Const.cellHeight) * size / 2))
                let wf = min(max(1 - lift / (gw * 1.2), 0.35), 1)
                setShadow(i, p.pos.x, gy, wf, Const.shadowOpacity * Float(wf))
            }
        }
        // 拼形单阴影（双脚踝中点，编舞回传 Ground），其余阴影隐藏
        if isFigure, let g = ground {
            let bw = CGFloat(GridView.Const.cellWidth) * size
            setShadow(0, g.0, g.1, min(max(g.2 / max(bw, 1), 0.2), 3),
                      Const.shadowOpacity * Float(1 - 0.5 * g.3))
            if shadows.count > 1 {   // §9.23：count=0/1 时 1..<count 越界崩溃（见函数头防线注释）
                for i in 1..<shadows.count { setShadow(i, -9999, -9999, 0.001, 0) }
            }
        }
        CATransaction.commit()
        lastTickPose = poses
    }

    /// 复位到 home 静态姿势（停帧/重建时）。
    private func applyHome() {
        guard let layout = layoutProvider() else { return }
        let cells = layout.visibleCells
        let schema = SettingsCenter.shared.schema
        let size = CGFloat(max(0.5, min(2.0, schema.desktopDanceIconSize)))
        ensureShadows(cells.count, size)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for cell in cells {
            (cell as? GridCell)?.exitDancePose()   // §9.12 恢复 iconView 常规视觉
            if let layer = cell.layer {
                layer.setAffineTransform(.identity)
                layer.opacity = cleared ? 0 : 1
                layer.zPosition = 0
            }
            // §9.11：非 cleared 态解除重建窗口期隐藏（cleared=还原态保持隐藏）
            if let g = cell as? GridCell, g.engineHoldShow, !cleared {
                g.engineHoldShow = false
                cell.isHidden = false
            }
        }
        // 还原态：图标隐藏 = 干净桌面，阴影一并清零
        if cleared {
            for i in 0..<shadows.count { setShadow(i, -9999, -9999, 0.001, 0) }
        } else {
            let gy0 = max(layout.bounds.height, 600) * 0.92
            for i in 0..<shadows.count {
                let home = i < cells.count ? CGPoint(x: cells[i].frame.midX, y: cells[i].frame.midY) : .zero
                setShadow(i, home.x, gy0, 1, Const.shadowOpacity)
            }
        }
        CATransaction.commit()
        lastS = []; lastR = []; lastX = []; lastY = []; lastZ = []
    }

    // MARK: 阴影池

    private func ensureShadows(_ count: Int, _ size: CGFloat) {
        guard let layout = layoutProvider(), let hostLayer = layout.layer else { return }
        while shadows.count < count {
            let l = CALayer()
            l.backgroundColor = NSColor.black.withAlphaComponent(0.8).cgColor
            l.cornerRadius = 999
            l.zPosition = -1000   // 永远垫在格子层之下
            l.opacity = 0
            hostLayer.addSublayer(l)
            shadows.append(l)
            lastSh.append((0, 0, 0, 0))
        }
        while shadows.count > count {
            shadows.removeLast().removeFromSuperlayer()
            lastSh.removeLast()
        }
    }

    private func setShadow(_ i: Int, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ opacity: Float) {
        guard i < shadows.count else { return }
        let prev = lastSh[i]
        if abs(prev.x - x) < 0.5, abs(prev.y - y) < 0.5, abs(prev.w - w) < 0.5, abs(prev.o - opacity) < 0.001 {
            return
        }
        lastSh[i] = (x, y, w, opacity)
        let l = shadows[i]
        let h = max(w * 0.22, 4)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        l.frame = CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h)
        l.cornerRadius = h / 2
        l.opacity = opacity
        CATransaction.commit()
    }

    // MARK: 命中（跳舞态图标飞离布局位——用逆变换找真实被点的格子）

    /// 布局坐标 → 命中的格子（layer 仿射求逆映射回原 frame 判定）。
    func hitCell(at pointInLayout: NSPoint) -> NSView? {
        guard let layout = layoutProvider() else { return nil }
        let cells = layout.visibleCells
        for cell in cells {
            guard let g = cell as? GridCell else { continue }
            let m = g.dancePoseLayer.affineTransform()
            let c = g.dancePoseLayer.position
            let O = cell.frame.origin
            let inv = m.inverted()
            // rendered_icon_center = O + c + M·(x - c) → 逆解 x
            let d = CGPoint(x: pointInLayout.x - O.x - c.x, y: pointInLayout.y - O.y - c.y)
            let x = c.x + d.applying(inv).x, y = c.y + d.applying(inv).y
            if x >= 0 && y >= 0 && x <= cell.frame.width && y <= cell.frame.height {
                return cell
            }
        }
        return nil
    }
}

// 确定性散布随机（固定种子，对齐 Windows new Random(0x5A5A1234)）
private struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func next01() -> Double {
        Double(next() >> 11) / Double(1 << 53)
    }
}

private extension CGPoint {
    init(point: NSPoint) { self.init(x: point.x, y: point.y) }
}
