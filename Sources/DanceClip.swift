import Foundation
import CoreGraphics

// MARK: - 动作片段体系（tech-design §9.1，移植自 Windows MotionClip.cs）
// 视频提取的人体姿态序列回放：数据格式与提取工具完全兼容（跨端共用 *-motion.json）。
// 坐标约定：加载后 = 身高单位、地面原点、y 向上。

/// 动作数据文件模型（JSON 字段名对齐提取工具输出）。
private struct MotionFileJSON: Decodable {
    let fps: Double?
    let aspect: Double?
    let cuts: [Double]?
    let frames: [MotionFrameJSON]

    private enum CodingKeys: String, CodingKey {
        case fps, aspect, cuts, frames
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fps = try c.decodeIfPresent(Double.self, forKey: .fps)
        aspect = try c.decodeIfPresent(Double.self, forKey: .aspect)
        cuts = try c.decodeIfPresent([Double].self, forKey: .cuts)
        frames = (try? c.decodeIfPresent([MotionFrameJSON].self, forKey: .frames)) ?? []
    }
}

private struct MotionFrameJSON: Decodable {
    let t: Double
    /// 关节名 → [x, y, confidence]；低置信度帧由上层按洞补齐
    let j: [String: [Double]]?
    let ball: [Double]?

    private enum CodingKeys: String, CodingKey { case t, j, ball }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        t = try c.decode(Double.self, forKey: .t)
        j = try c.decodeIfPresent([String: [Double]].self, forKey: .j)
        ball = try c.decodeIfPresent([Double].self, forKey: .ball)
    }
}

/// 片段回放采样：17 关节（身高单位）+ 球位置与可见度。
struct MotionSample {
    var joints: [CGPoint] = []
    var ball: CGPoint = .zero
    var ballAlpha: Double = 0
}

/// 处理好的动作片段：补洞 → 平滑 → 身高归一化 → 校准，循环回放。
/// 初始化失败抛错（坏文件不崩，上层回落程序化步态）。
final class MotionClip {

    let duration: Double
    let frameCount: Int
    /// 肢体（含球）离身体中线最远的常态伸展（幅度排版换算）。
    let maxY: Double
    let maxRootX: Double
    let maxLocalX: Double
    let hasBall: Bool

    private let dt: Double
    private var tracks: [[CGPoint]] = []   // [关节][帧]
    private var ballTrack: [CGPoint] = []
    private var ballVis: [Double] = []
    private var cutFrames: [Int] = []
    private var meansCache: (root: CGPoint, offs: [CGPoint], ball: CGPoint)?
    private var growthCache: [Int: (y: Double, x: Double)] = [:]

    static let jointNames = [
        "nose", "neck", "lsho", "rsho", "lelb", "relb", "lwri", "rwri", "root",
        "lhip", "rhip", "lkne", "rkne", "lank", "rank", "lear", "rear",
    ]
    static let nose = 0, neck = 1, lsho = 2, rsho = 3, lelb = 4, relb = 5, lwri = 6, rwri = 7
    static let root = 8, lhip = 9, rhip = 10, lkne = 11, rkne = 12, lank = 13, rank = 14
    static let lear = 15, rear = 16
    static let jointCount = 17

    /// 加载内嵌资源（内置片段）。失败返回 nil（诊断字符串供自检）。
    static func loadBuiltin() -> (clip: MotionClip?, error: String?) {
        guard let url = Bundle.module.url(forResource: "flash-step-motion", withExtension: "json") else {
            return (nil, "资源缺失: flash-step-motion.json")
        }
        do {
            let data = try Data(contentsOf: url)
            let file = try JSONDecoder().decode(MotionFileJSON.self, from: data)
            return (try MotionClip(file), nil)
        } catch {
            return (nil, "\(type(of: error)): \(error.localizedDescription)")
        }
    }

    private init(_ f: MotionFileJSON) throws {
        let frames = f.frames
        let n = frames.count
        guard n >= 8 else { throw DanceClipError.tooFewFrames }
        let total = frames[n - 1].t - frames[0].t
        guard total > 0.05 else { throw DanceClipError.badTimeline }   // 时间戳全一样/乱序
        frameCount = n
        dt = total / Double(n - 1)
        duration = total + dt
        let aspect = (f.aspect ?? 1) > 0.1 ? f.aspect! : 1

        // 镜头分段（切点前后各 ≥5 帧才切开）
        var starts = [0]
        for c in (f.cuts ?? []).sorted() {
            if let i = frames.firstIndex(where: { $0.t >= c - 1e-6 }),
               i > (starts.last ?? 0) + 4, n - i >= 5 { starts.append(i) }
        }
        var segs: [(lo: Int, hi: Int)] = []
        for s in 0..<starts.count {
            segs.append((starts[s], s + 1 < starts.count ? starts[s + 1] : n))
        }
        cutFrames = Array(starts.dropFirst())

        // 关节轨迹：低置信度→nil，段内线性补洞（整段无好帧则拒载）
        var tmp: [[CGPoint?]] = []
        for name in Self.jointNames {
            var pts: [CGPoint?] = Array(repeating: nil, count: n)
            for i in 0..<n {
                if let a = frames[i].j?[name], a.count >= 3, a[2] > 0.25 {
                    pts[i] = CGPoint(x: a[0] * aspect, y: a[1])
                }
            }
            for seg in segs {
                let good = (seg.lo..<seg.hi).filter { pts[$0] != nil }
                guard !good.isEmpty else { throw DanceClipError.missingJoint(name) }
                for i in seg.lo..<seg.hi where pts[i] == nil {
                    // 洞两侧好帧（显式 -1 起步——段头/段尾洞钳到最近好帧，对齐 Windows m68k 修复）
                    var a = -1, b = -1
                    for g in good {
                        if g < i { a = g } else { b = g; break }
                    }
                    if a >= 0 && b > 0 {
                        let k = Double(i - a) / Double(b - a)
                        pts[i] = Self.lerp(pts[a]!, pts[b]!, k)
                    } else {
                        pts[i] = pts[a >= 0 ? a : b]
                    }
                }
            }
            tmp.append(pts)
        }
        let neckT = Self.solid(tmp[Self.neck])
        let rootT = Self.solid(tmp[Self.root])

        // 逐帧身高估算：各骨实际长/参考长的比值取第 3 大（避开个别识别错的骨），1s 窗 80 分位 + 盒平滑
        let bones: [(Int, Int, Double)] = [
            (Self.neck, Self.root, 0.29), (Self.lhip, Self.lkne, 0.245), (Self.rhip, Self.rkne, 0.245),
            (Self.lkne, Self.lank, 0.246), (Self.rkne, Self.rank, 0.246),
            (Self.lsho, Self.lelb, 0.172), (Self.rsho, Self.relb, 0.172),
            (Self.lelb, Self.lwri, 0.157), (Self.relb, Self.rwri, 0.157), (Self.lsho, Self.rsho, 0.20),
        ]
        var raw: [[CGPoint?]] = (0..<Self.jointCount).map { tmp[$0] }
        var inst = [Double](repeating: 0, count: n)
        for i in 0..<n {
            var ratios: [Double] = []
            for (ja, jb, len) in bones {
                if let pa = raw[ja][i], let pb = raw[jb][i] {
                    ratios.append(hypot(pa.x - pb.x, pa.y - pb.y) / len)
                }
            }
            ratios.sort(by: >)
            inst[i] = ratios.count >= 3 ? ratios[2] : (ratios.last ?? 0.5)
        }
        let win = max(1, Int((1.0 / dt).rounded()))
        var unit = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let lo = max(0, i - win), hi = min(n - 1, i + win)
            var w = Array(inst[lo...hi]).sorted()
            unit[i] = max(w[min(w.count - 1, w.count * 8 / 10)], 0.02)
        }
        Self.boxSmooth(&unit, win / 2)

        // 缺失关节用相邻关节推算（按身体比例占位）
        func or(_ j: Int, _ fb: (Int) -> CGPoint) -> [CGPoint] {
            (0..<n).map { i in raw[j][i] ?? fb(i) }
        }
        let lshoT = or(Self.lsho) { CGPoint(x: neckT[$0].x + unit[$0] * 0.09, y: neckT[$0].y) }
        let rshoT = or(Self.rsho) { CGPoint(x: neckT[$0].x - unit[$0] * 0.09, y: neckT[$0].y) }
        let lelbT = or(Self.lelb) { CGPoint(x: lshoT[$0].x, y: lshoT[$0].y - unit[$0] * 0.15) }
        let relbT = or(Self.relb) { CGPoint(x: rshoT[$0].x, y: rshoT[$0].y - unit[$0] * 0.15) }
        let lwriT = or(Self.lwri) { CGPoint(x: lelbT[$0].x, y: lelbT[$0].y - unit[$0] * 0.15) }
        let rwriT = or(Self.rwri) { CGPoint(x: relbT[$0].x, y: relbT[$0].y - unit[$0] * 0.15) }
        let lhipT = or(Self.lhip) { CGPoint(x: rootT[$0].x + unit[$0] * 0.05, y: rootT[$0].y) }
        let rhipT = or(Self.rhip) { CGPoint(x: rootT[$0].x - unit[$0] * 0.05, y: rootT[$0].y) }
        let lkneT = or(Self.lkne) { CGPoint(x: lhipT[$0].x, y: lhipT[$0].y - unit[$0] * 0.21) }
        let rkneT = or(Self.rkne) { CGPoint(x: rhipT[$0].x, y: rhipT[$0].y - unit[$0] * 0.21) }
        let lankT = or(Self.lank) { CGPoint(x: lkneT[$0].x, y: lkneT[$0].y - unit[$0] * 0.21) }
        let rankT = or(Self.rank) { CGPoint(x: rkneT[$0].x, y: rkneT[$0].y - unit[$0] * 0.21) }
        let noseT = or(Self.nose) { CGPoint(x: neckT[$0].x, y: neckT[$0].y + unit[$0] * 0.11) }
        let learT = or(Self.lear) { noseT[$0] }
        let rearT = or(Self.rear) { noseT[$0] }
        var all = [noseT, neckT, lshoT, rshoT, lelbT, relbT, lwriT, rwriT, rootT,
                   lhipT, rhipT, lkneT, rkneT, lankT, rankT, learT, rearT]

        // 篮球：≤8 帧短暂丢失插值，长丢用最后看见处占位，可见度 5 帧平滑
        var ballRaw: [CGPoint?] = Array(repeating: nil, count: n)
        for i in 0..<n {
            if let b = frames[i].ball, b.count >= 4, b[3] > 0.3 {
                ballRaw[i] = CGPoint(x: b[0] * aspect, y: b[1])
            }
        }
        for seg in segs {
            let good = (seg.lo..<seg.hi).filter { ballRaw[$0] != nil }
            for i in seg.lo..<seg.hi where ballRaw[i] == nil {
                var a = -1, b = -1
                for g in good {
                    if g < i { a = g } else { b = g; break }
                }
                if a >= 0 && b > 0 && b - a - 1 <= 8 {
                    ballRaw[i] = Self.lerp(ballRaw[a]!, ballRaw[b]!, Double(i - a) / Double(b - a))
                }
            }
        }
        var ball = [CGPoint](repeating: .zero, count: n)
        var vis = [Double](repeating: 0, count: n)
        var lastSeen: CGPoint?
        for i in 0..<n {
            if let p = ballRaw[i] { ball[i] = p; lastSeen = p; vis[i] = 1 }
            else { ball[i] = lastSeen ?? CGPoint(x: rwriT[i].x, y: rwriT[i].y - unit[i] * 0.07) }
        }
        let visRaw = ballRaw.map { $0 != nil ? 1.0 : 0.0 }
        for i in 0..<n {
            var s = 0.0, c = 0
            for k in -2...2 {
                let j = i + k
                if j >= 0 && j < n { s += visRaw[j]; c += 1 }
            }
            vis[i] = s / Double(c)
        }
        hasBall = (vis.max() ?? 0) > 0.5

        // 分段平滑（腕踝 radius=1 保脆劲；余 2），球 radius=1
        for j in 0..<Self.jointCount {
            let r = (j == Self.lwri || j == Self.rwri || j == Self.lank || j == Self.rank) ? 1 : 2
            for seg in segs { Self.smooth(&all[j], seg.lo, seg.hi, r) }
        }
        for seg in segs { Self.smooth(&ball, seg.lo, seg.hi, 1) }

        // 地面：1s 窗内脚踝最低处（跳起时地面不跟着上去）+ 盒平滑
        var ground = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let lo = max(0, i - win), hi = min(n - 1, i + win)
            var m = Double.greatestFiniteMagnitude
            for k in lo...hi { m = min(m, min(lankT[k].y, rankT[k].y)) }
            ground[i] = m
        }
        Self.boxSmooth(&ground, win / 2)

        // 换算「身高单位、地面原点」：x 以 root 中位数为轴居中
        let centerX = rootT.map { $0.x }.sorted()[n / 2]
        for j in 0..<Self.jointCount {
            for i in 0..<n {
                all[j][i] = CGPoint(x: (all[j][i].x - centerX) / unit[i],
                                    y: (all[j][i].y - (ground[i] - unit[i] * 0.03)) / unit[i])
            }
        }
        for i in 0..<n {
            ball[i] = CGPoint(x: (ball[i].x - centerX) / unit[i],
                              y: (ball[i].y - (ground[i] - unit[i] * 0.03)) / unit[i])
        }

        // 站立校准：头顶 p90 + 0.085 ≈ 1 个身高
        var headY = [Double](repeating: 0, count: n)
        for i in 0..<n {
            headY[i] = (all[Self.nose][i].y + all[Self.lear][i].y + all[Self.rear][i].y) / 3
        }
        let standing = Self.percentile(headY, 0.9) + 0.085
        let calib = standing > 0.3 ? 1 / standing : 1
        tracks = all.map { $0.map { CGPoint(x: $0.x * calib, y: $0.y * calib) } }
        ballTrack = ball.map { CGPoint(x: $0.x * calib, y: $0.y * calib) }
        ballVis = vis

        // 幅度统计（跳起取真实最大，横向取常态 p97+安全边——偶发甩出由舞台边界兜住）
        var topY = [Double](repeating: 0, count: n)
        var absX = [Double](repeating: 0, count: n)
        var localX = [Double](repeating: 0, count: n)
        var rx = 0.0
        for i in 0..<n {
            var ty = 0.0, ax = 0.0, lx = 0.0
            for j in 0..<Self.jointCount {
                ty = max(ty, tracks[j][i].y)
                ax = max(ax, abs(tracks[j][i].x))
                lx = max(lx, abs(tracks[j][i].x - tracks[Self.root][i].x))
            }
            if vis[i] > 0.5 {
                ax = max(ax, abs(ballTrack[i].x)); ty = max(ty, ballTrack[i].y)
                lx = max(lx, abs(ballTrack[i].x - tracks[Self.root][i].x))
            }
            topY[i] = ty; absX[i] = ax; localX[i] = lx
            rx = max(rx, abs(tracks[Self.root][i].x))
        }
        maxY = max((topY.max() ?? 1.0), 1.0) + 0.10
        maxLocalX = Self.percentile(localX, 0.97) + 0.08
        maxRootX = rx
    }

    private static func solid(_ pts: [CGPoint?]) -> [CGPoint] { pts.map { $0! } }

    // MARK: 采样

    private func frameAt(_ f0: Double) -> MotionSample {
        let f = max(0, min(f0, Double(frameCount - 1)))
        let i = Int(f)
        var j = min(i + 1, frameCount - 1)
        if cutFrames.contains(j) { j = i }   // 不跨镜头插值
        let k = f - Double(i)
        return MotionSample(
            joints: tracks.map { Self.lerp($0[i], $0[j], k) },
            ball: Self.lerp(ballTrack[i], ballTrack[j], k),
            ballAlpha: ballVis[i] + (ballVis[j] - ballVis[i]) * k
        )
    }

    /// 取 t 秒姿态；循环播放，镜头切换/首尾 0.2s 交叉淡化（快动作而非瞬移）。
    func sample(_ time: Double) -> MotionSample {
        var t = time.truncatingRemainder(dividingBy: duration)
        if t < 0 { t += duration }
        let f = t / dt
        let cur = frameAt(f)
        let blend = 0.2 / dt
        var cut = -1
        for c in cutFrames where Double(c) <= f && f - Double(c) < blend { cut = c }
        if cut >= 0 {
            let w = Self.smooth01((f - Double(cut)) / blend)
            return blendSamples(frameAt(Double(cut) - 1), cur, w)
        }
        if t > duration - 0.2 {
            let w = Self.smooth01((t - (duration - 0.2)) / 0.2)
            return blendSamples(cur, frameAt(0), w)
        }
        return cur
    }

    // MARK: 平均姿势与幅度夸张（走位不变、下蹲/挥臂放大）

    /// 整段动作的平均姿势：root 平均位置 + 各关节相对 root 的平均偏移 + 球平均偏移。
    var means: (root: CGPoint, offs: [CGPoint], ball: CGPoint) {
        if let m = meansCache { return m }
        let m = max(2, Int(duration * 20))
        var acc = [CGPoint](repeating: .zero, count: Self.jointCount)
        var rootSum = CGPoint.zero, ballSum = CGPoint.zero, ballN = 0
        for i in 0..<m {
            let smp = sample(duration * Double(i) / Double(m))
            let r = smp.joints[Self.root]
            rootSum = CGPoint(x: rootSum.x + r.x, y: rootSum.y + r.y)
            for j in 0..<Self.jointCount {
                acc[j] = CGPoint(x: acc[j].x + smp.joints[j].x - r.x,
                                 y: acc[j].y + smp.joints[j].y - r.y)
            }
            if smp.ballAlpha > 0.5 {
                ballSum = CGPoint(x: ballSum.x + smp.ball.x - r.x, y: ballSum.y + smp.ball.y - r.y)
                ballN += 1
            }
        }
        let offs = acc.map { CGPoint(x: $0.x / Double(m), y: $0.y / Double(m)) }
        let rMean = CGPoint(x: rootSum.x / Double(m), y: rootSum.y / Double(m))
        let bMean = ballN > 0 ? CGPoint(x: ballSum.x / Double(ballN), y: ballSum.y / Double(ballN)) : CGPoint.zero
        meansCache = (rMean, offs, bMean)
        return meansCache!
    }

    /// 幅度放大 ex 倍后「最高点」「肢体最宽处」相对原样的倍数（≥1，按 ex*50 缓存）。
    func growth(_ ex: Double) -> (y: Double, x: Double) {
        let key = Int((ex * 50).rounded())
        if let v = growthCache[key] { return v }
        let mm = means
        func extent(_ e: Double) -> (Double, Double) {
            var my = 0.001, mx = 0.001
            let m = max(2, Int(duration * 20))
            for i in 0..<m {
                let smp = sample(duration * Double(i) / Double(m))
                let r0 = smp.joints[Self.root]
                let r1y = mm.root.y + (r0.y - mm.root.y) * e
                for j in 0..<Self.jointCount {
                    let px = r0.x + mm.offs[j].x + (smp.joints[j].x - r0.x - mm.offs[j].x) * e
                    let py = r1y + mm.offs[j].y + (smp.joints[j].y - r0.y - mm.offs[j].y) * e
                    my = max(my, py)
                    mx = max(mx, abs(px - r0.x))   // 横向只看肢体伸多开，走位不变
                }
            }
            return (my, mx)
        }
        let a = extent(1), b = extent(ex)
        let v = (max(1, b.0 / a.0), max(1, b.1 / a.1))
        growthCache[key] = v
        return v
    }

    // MARK: 工具

    private static func lerp(_ a: CGPoint, _ b: CGPoint, _ k: Double) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k)
    }
    private static func smooth(_ t: inout [CGPoint], _ lo: Int, _ hi: Int, _ radius: Int) {
        guard radius > 0 else { return }
        let src = t
        for i in lo..<hi {
            var sx = 0.0, sy = 0.0, w = 0.0
            for k in -radius...radius {
                let j = max(lo, min(hi - 1, i + k))
                let wt = Double(radius + 1 - abs(k))
                sx += src[j].x * wt; sy += src[j].y * wt; w += wt
            }
            t[i] = CGPoint(x: sx / w, y: sy / w)
        }
    }
    private static func percentile(_ v: [Double], _ p: Double) -> Double {
        let s = v.sorted()
        return s[min(s.count - 1, Int(Double(s.count) * p))]
    }
    private static func boxSmooth(_ v: inout [Double], _ r: Int) {
        guard r > 0 else { return }
        let src = v
        for i in 0..<v.count {
            let lo = max(0, i - r), hi = min(v.count - 1, i + r)
            var s = 0.0
            for k in lo...hi { s += src[k] }
            v[i] = s / Double(hi - lo + 1)
        }
    }
    private static func smooth01(_ x0: Double) -> Double {
        let x = max(0, min(1, x0))
        return x * x * (3 - 2 * x)
    }
    private func blendSamples(_ a: MotionSample, _ b: MotionSample, _ w: Double) -> MotionSample {
        let joints = a.joints.enumerated().map { i, p in Self.lerp(p, b.joints[i], w) }
        let ball: CGPoint
        if a.ballAlpha < 0.05 { ball = b.ball }
        else if b.ballAlpha < 0.05 { ball = a.ball }
        else { ball = Self.lerp(a.ball, b.ball, w) }
        return MotionSample(joints: joints, ball: ball,
                            ballAlpha: a.ballAlpha + (b.ballAlpha - a.ballAlpha) * w)
    }
}

enum DanceClipError: Error {
    case tooFewFrames
    case badTimeline
    case missingJoint(String)
}

/// 内置动作片段库：懒加载缓存；失败回落 nil → 程序化步态。
enum MotionLibrary {
    private static var cached: MotionClip?
    private static var loaded = false

    /// 内置片段（懒加载；诊断错误字符串供自检）。
    static var builtin: MotionClip? {
        if !loaded {
            let (clip, _) = MotionClip.loadBuiltin()
            cached = clip
            loaded = true
        }
        return cached
    }
    static var lastLoadError: String? {
        if !loaded { _ = builtin }
        if cached != nil { return nil }
        return MotionClip.loadBuiltin().error
    }
    /// 自检注入：替换内置片段（置回 nil 恢复真实加载）。
    static func injectForTest(_ c: MotionClip?) {
        cached = c
        loaded = true
    }
}
