using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace DeskHush
{
    // ---- 动作片段体系（tech-design §8.11）：视频提取的人体姿态序列回放 ----
    // 数据格式与 DesktopDance 的提取工具完全兼容（跨机共享 *-motion.json）；
    // 处理管线思想参照、C# 实现原写。坐标约定：加载后 = 身高单位、地面原点、y 向上。

    /// <summary>动作数据文件模型（JSON 字段名对齐提取工具输出）。</summary>
    sealed class MotionFileJson
    {
        [JsonPropertyName("fps")] public double Fps { get; set; }
        [JsonPropertyName("aspect")] public double Aspect { get; set; } = 1;
        [JsonPropertyName("cuts")] public double[]? Cuts { get; set; }
        [JsonPropertyName("frames")] public MotionFrameJson[] Frames { get; set; } = Array.Empty<MotionFrameJson>();
    }

    sealed class MotionFrameJson
    {
        [JsonPropertyName("t")] public double T { get; set; }
        [JsonPropertyName("j")] public Dictionary<string, double[]>? J { get; set; }
        [JsonPropertyName("ball")] public double[]? Ball { get; set; }
    }

    /// <summary>片段回放采样：17 关节（身高单位）+ 球位置与可见度。</summary>
    public sealed class MotionSample
    {
        public PointD[] Joints = Array.Empty<PointD>();
        public PointD Ball;
        public double BallAlpha;
    }

    /// <summary>
    /// 处理好的动作片段：补洞 → 平滑 → 身高归一化 → 校准，循环回放。
    /// 加载失败返回 null（坏文件不崩，对齐 AppIndex 容错风格）。
    /// </summary>
    public sealed class MotionClip
    {
        public double Duration { get; }
        /// <summary>帧数（自检诊断/设置窗片段状态行用）。</summary>
        public int FrameCount => count;
        readonly double dt;
        readonly int count;
        readonly PointD[][] tracks = Array.Empty<PointD[]>();   // [关节][帧]
        readonly PointD[] ballTrack;
        readonly double[] ballVis;
        readonly int[] cutFrames;
        readonly double[] unit;                                  // 逐帧身高（身高单位估算基准）
        public double MaxY { get; } = 1.1;
        public double MaxAbsX { get; } = 0.6;
        public double MaxRootX { get; }
        /// <summary>肢体（含球）离身体中线最远的常态伸展（§8.14 对齐 Mac maxLocalX）。</summary>
        public double MaxLocalX { get; } = 0.3;
        public bool HasBall { get; }

        static readonly string[] JointNames =
        {
            "nose", "neck", "lsho", "rsho", "lelb", "relb", "lwri", "rwri", "root",
            "lhip", "rhip", "lkne", "rkne", "lank", "rank", "lear", "rear",
        };
        const int Nose = 0, Neck = 1, Lsho = 2, Rsho = 3, Lelb = 4, Relb = 5, Lwri = 6, Rwri = 7,
                  Root = 8, Lhip = 9, Rhip = 10, Lkne = 11, Rkne = 12, Lank = 13, Rank = 14,
                  Lear = 15, Rear = 16;

        /// <summary>嵌入资源加载（内置片段）。失败记录 LastLoadError（自检诊断用）。</summary>
        internal static string? LastLoadError;
        public static MotionClip? LoadEmbedded(string resourceName)
        {
            try
            {
                var asm = Assembly.GetExecutingAssembly();
                using var s = asm.GetManifestResourceStream(resourceName);
                if (s == null) { LastLoadError = "资源缺失: " + resourceName; return null; }
                var file = JsonSerializer.Deserialize<MotionFileJson>(s);
                return file == null ? null : new MotionClip(file);
            }
            catch (Exception ex) { LastLoadError = ex.GetType().Name + ": " + ex.Message; return null; }
        }

        MotionClip(MotionFileJson f)
        {
            var frames = f.Frames;
            int n = frames.Length;
            if (n < 8) throw new InvalidDataException();
            double total = frames[n - 1].T - frames[0].T;
            if (total <= 0.05) throw new InvalidDataException();   // 时间戳全一样/乱序
            count = n;
            dt = total / (n - 1);
            Duration = total + dt;
            double aspect = f.Aspect > 0.1 ? f.Aspect : 1;

            // 镜头分段（切点前后各 ≥5 帧才切开）
            var starts = new List<int> { 0 };
            foreach (var c in (f.Cuts ?? Array.Empty<double>()).OrderBy(x => x))
            {
                int i = Array.FindIndex(frames, fr => fr.T >= c - 1e-6);
                if (i > starts[^1] + 4 && n - i >= 5) starts.Add(i);
            }
            var segs = new List<(int lo, int hi)>();
            for (int s = 0; s < starts.Count; s++)
                segs.Add((starts[s], s + 1 < starts.Count ? starts[s + 1] : n));
            cutFrames = starts.Skip(1).ToArray();

            // 关节轨迹：低置信度→null，段内线性补洞（整段无好帧则拒载）
            var tmp = new List<PointD?[]>();
            foreach (var name in JointNames)
            {
                var pts = new PointD?[n];
                for (int i = 0; i < n; i++)
                {
                    var v = frames[i].J != null && frames[i].J!.TryGetValue(name, out var a) && a != null && a.Length >= 3 && a[2] > 0.25
                        ? new PointD(a[0] * aspect, a[1]) : (PointD?)null;
                    pts[i] = v;
                }
                foreach (var (lo, hi) in segs)
                {
                    var good = Enumerable.Range(lo, hi - lo).Where(i => pts[i] != null).ToList();
                    if (good.Count == 0) throw new InvalidDataException(name);
                    foreach (var i in Enumerable.Range(lo, hi - lo).Where(i => pts[i] == null))
                    {
                        // 洞两侧的好帧（LastOrDefault 默认 0 会把「段头洞」错指到可能是 null 的第 0 帧——
                        // 2026-12-10 m68k 修：显式 -1 起步，段头/段尾洞钳到最近好帧，对齐 Swift fill 语义）
                        int a = -1, b = -1;
                        foreach (var g in good) { if (g < i) a = g; else { b = g; break; } }
                        if (a >= 0 && b > 0)
                        {
                            double k = (double)(i - a) / (b - a);
                            pts[i] = Lerp(pts[a]!.Value, pts[b]!.Value, k);
                        }
                        else pts[i] = pts[a >= 0 ? a : b];
                    }
                }
                tmp.Add(pts);
            }
            var neck = Solid(tmp[Neck]); var root = Solid(tmp[Root]);

            // 逐帧身高估算：各骨实际长/参考长的比值取第 3 大（避开个别识别错的骨），1s 窗 80 分位 + 盒平滑
            // ——人朝镜头走远近会变、骨头正对镜头会显短，取偏大值保小人大小恒定
            (int a, int b, double len)[] bones =
            {
                (Neck, Root, 0.29), (Lhip, Lkne, 0.245), (Rhip, Rkne, 0.245), (Lkne, Lank, 0.246), (Rkne, Rank, 0.246),
                (Lsho, Lelb, 0.172), (Rsho, Relb, 0.172), (Lelb, Lwri, 0.157), (Relb, Rwri, 0.157), (Lsho, Rsho, 0.20),
            };
            var raw = new List<PointD?>[17];
            for (int j = 0; j < 17; j++) raw[j] = tmp[j].ToList();
            var inst = new double[n];
            for (int i = 0; i < n; i++)
            {
                var ratios = new List<double>();
                foreach (var (ja, jb, len) in bones)
                    if (raw[ja][i] != null && raw[jb][i] != null)
                        ratios.Add(Dist(raw[ja][i]!.Value, raw[jb][i]!.Value) / len);
                ratios.Sort((x, y) => y.CompareTo(x));
                inst[i] = ratios.Count >= 3 ? ratios[2] : ratios.Count > 0 ? ratios[^1] : 0.5;
            }
            int win = Math.Max(1, (int)Math.Round(1.0 / dt));
            unit = new double[n];
            for (int i = 0; i < n; i++)
            {
                int lo = Math.Max(0, i - win), hi = Math.Min(n - 1, i + win);
                var w = inst[lo..(hi + 1)].OrderBy(x => x).ToList();
                unit[i] = Math.Max(w[Math.Min(w.Count - 1, w.Count * 8 / 10)], 0.02);
            }
            BoxSmooth(unit, win / 2);

            // 缺失关节用相邻关节推算（按身体比例占位）
            PointD[] Or(int j, Func<int, PointD> fb)
            {
                var outp = new PointD[n];
                for (int i = 0; i < n; i++) outp[i] = raw[j][i] ?? fb(i);
                return outp;
            }
            var lsho = Or(Lsho, i => new PointD(neck[i].X + unit[i] * 0.09, neck[i].Y));
            var rsho = Or(Rsho, i => new PointD(neck[i].X - unit[i] * 0.09, neck[i].Y));
            var lelb = Or(Lelb, i => new PointD(lsho[i].X, lsho[i].Y - unit[i] * 0.15));
            var relb = Or(Relb, i => new PointD(rsho[i].X, rsho[i].Y - unit[i] * 0.15));
            var lwri = Or(Lwri, i => new PointD(lelb[i].X, lelb[i].Y - unit[i] * 0.15));
            var rwri = Or(Rwri, i => new PointD(relb[i].X, relb[i].Y - unit[i] * 0.15));
            var lhip = Or(Lhip, i => new PointD(root[i].X + unit[i] * 0.05, root[i].Y));
            var rhip = Or(Rhip, i => new PointD(root[i].X - unit[i] * 0.05, root[i].Y));
            var lkne = Or(Lkne, i => new PointD(lhip[i].X, lhip[i].Y - unit[i] * 0.21));
            var rkne = Or(Rkne, i => new PointD(rhip[i].X, rhip[i].Y - unit[i] * 0.21));
            var lank = Or(Lank, i => new PointD(lkne[i].X, lkne[i].Y - unit[i] * 0.21));
            var rank = Or(Rank, i => new PointD(rkne[i].X, rkne[i].Y - unit[i] * 0.21));
            var nose = Or(Nose, i => new PointD(neck[i].X, neck[i].Y + unit[i] * 0.11));
            var lear = Or(Lear, i => nose[i]);
            var rear = Or(Rear, i => nose[i]);
            var all = new[] { nose, neck, lsho, rsho, lelb, relb, lwri, rwri, root, lhip, rhip, lkne, rkne, lank, rank, lear, rear };

            // 篮球：≤8 帧短暂丢失插值，长丢用最后看见处占位，可见度 5 帧平滑
            var ballRaw = new PointD?[n];
            var ballConf = new double[n];
            for (int i = 0; i < n; i++)
            {
                var b = frames[i].Ball;
                if (b != null && b.Length >= 4 && b[3] > 0.3) { ballRaw[i] = new PointD(b[0] * aspect, b[1]); ballConf[i] = 1; }
            }
            foreach (var (lo, hi) in segs)
            {
                var good = Enumerable.Range(lo, hi - lo).Where(i => ballRaw[i] != null).ToList();
                foreach (var i in Enumerable.Range(lo, hi - lo).Where(i => ballRaw[i] == null))
                {
                    int a = -1, b = -1;
                    foreach (var g in good) { if (g < i) a = g; else { b = g; break; } }
                    if (a >= 0 && b > 0 && b - a - 1 <= 8)
                        ballRaw[i] = Lerp(ballRaw[a]!.Value, ballRaw[b]!.Value, (double)(i - a) / (b - a));
                }
            }
            var ball = new PointD[n];
            var vis = new double[n];
            PointD? lastSeen = null;
            for (int i = 0; i < n; i++)
            {
                if (ballRaw[i] != null) { ball[i] = ballRaw[i]!.Value; lastSeen = ball[i]; vis[i] = 1; }
                else ball[i] = lastSeen ?? new PointD(rwri[i].X, rwri[i].Y - unit[i] * 0.07);
            }
            // 可见度 5 帧均值平滑（淡入淡出，避免瞬现瞬失）
            var visRaw = ballRaw.Select(p => p != null ? 1.0 : 0.0).ToArray();
            for (int i = 0; i < n; i++)
            {
                double s = 0; int c = 0;
                for (int k = -2; k <= 2; k++) { int j = i + k; if (j >= 0 && j < n) { s += visRaw[j]; c++; } }
                vis[i] = s / c;
            }
            HasBall = vis.Max() > 0.5;

            // 分段平滑（腕踝动得快 radius=1 保脆劲；余 2），球 radius=1
            for (int j = 0; j < 17; j++)
            {
                int r = (j == Lwri || j == Rwri || j == Lank || j == Rank) ? 1 : 2;
                foreach (var (lo, hi) in segs) SmoothInPlace(all[j], lo, hi, r);
            }
            foreach (var (lo, hi) in segs) SmoothPts(ball, lo, hi, 1);

            // 地面：1s 窗内脚踝最低处（跳起时地面不跟着上去）+ 盒平滑
            var ground = new double[n];
            for (int i = 0; i < n; i++)
            {
                int lo = Math.Max(0, i - win), hi = Math.Min(n - 1, i + win);
                double m = double.MaxValue;
                for (int k = lo; k <= hi; k++) m = Math.Min(m, Math.Min(lank[k].Y, rank[k].Y));
                ground[i] = m;
            }
            BoxSmooth(ground, win / 2);

            // 换算「身高单位、地面原点」：x 以 root 中位数为轴居中
            double centerX = root.Select(p => p.X).OrderBy(x => x).ElementAt(n / 2);
            for (int j = 0; j < 17; j++)
                for (int i = 0; i < n; i++)
                    all[j][i] = new PointD((all[j][i].X - centerX) / unit[i], (all[j][i].Y - (ground[i] - unit[i] * 0.03)) / unit[i]);
            for (int i = 0; i < n; i++) ball[i] = new PointD((ball[i].X - centerX) / unit[i], (ball[i].Y - (ground[i] - unit[i] * 0.03)) / unit[i]);

            // 站立校准：头顶 p90 + 0.085 ≈ 1 个身高
            var headY = new double[n];
            for (int i = 0; i < n; i++) headY[i] = (all[Nose][i].Y + all[Lear][i].Y + all[Rear][i].Y) / 3;
            double standing = Percentile(headY, 0.9) + 0.085;
            double calib = standing > 0.3 ? 1 / standing : 1;
            tracks = new PointD[17][];
            for (int j = 0; j < 17; j++)
                tracks[j] = all[j].Select(p => new PointD(p.X * calib, p.Y * calib)).ToArray();
            ballTrack = ball.Select(p => new PointD(p.X * calib, p.Y * calib)).ToArray();
            ballVis = vis;

            // 幅度统计（跳起取真实最大，横向取常态 p97+安全边——偶发甩出由舞台边界兜住）
            var topY = new double[n]; var absX = new double[n]; var localX = new double[n];
            double rx = 0;
            for (int i = 0; i < n; i++)
            {
                double ty = 0, ax = 0, lx = 0;
                for (int j = 0; j < 17; j++)
                {
                    ty = Math.Max(ty, tracks[j][i].Y);
                    ax = Math.Max(ax, Math.Abs(tracks[j][i].X));
                    lx = Math.Max(lx, Math.Abs(tracks[j][i].X - tracks[Root][i].X));
                }
                if (vis[i] > 0.5)
                {
                    ax = Math.Max(ax, Math.Abs(ballTrack[i].X)); ty = Math.Max(ty, ballTrack[i].Y);
                    lx = Math.Max(lx, Math.Abs(ballTrack[i].X - tracks[Root][i].X));
                }
                topY[i] = ty; absX[i] = ax; localX[i] = lx;
                rx = Math.Max(rx, Math.Abs(tracks[Root][i].X));
            }
            MaxY = Math.Max(topY.Max(), 1.0) + 0.10;
            MaxAbsX = Percentile(absX, 0.97) + 0.08;
            MaxLocalX = Percentile(localX, 0.97) + 0.08;
            MaxRootX = rx;
        }

        PointD[] Solid(PointD?[] pts) => Array.ConvertAll(pts, p => p!.Value);
        static PointD Lerp(PointD a, PointD b, double k) => new(a.X + (b.X - a.X) * k, a.Y + (b.Y - a.Y) * k);
        static double Dist(PointD a, PointD b) { double dx = a.X - b.X, dy = a.Y - b.Y; return Math.Sqrt(dx * dx + dy * dy); }

        static void SmoothInPlace(PointD[] t, int lo, int hi, int radius)
        {
            if (radius <= 0) return;
            var src = (PointD[])t.Clone();
            for (int i = lo; i < hi; i++)
            {
                double sx = 0, sy = 0, w = 0;
                for (int k = -radius; k <= radius; k++)
                {
                    int j = Math.Clamp(i + k, lo, hi - 1);
                    double wt = radius + 1 - Math.Abs(k);
                    sx += src[j].X * wt; sy += src[j].Y * wt; w += wt;
                }
                t[i] = new PointD(sx / w, sy / w);
            }
        }
        static void SmoothPts(PointD[] t, int lo, int hi, int radius) => SmoothInPlace(t, lo, hi, radius);

        static double Percentile(double[] v, double p)
        {
            var s = v.OrderBy(x => x).ToList();
            return s[Math.Min(s.Count - 1, (int)(s.Count * p))];
        }
        void BoxSmooth(double[] v, int r)
        {
            if (r <= 0) return;
            var src = (double[])v.Clone();
            for (int i = 0; i < v.Length; i++)
            {
                int lo = Math.Max(0, i - r), hi = Math.Min(v.Length - 1, i + r);
                double s = 0; for (int k = lo; k <= hi; k++) s += src[k];
                v[i] = s / (hi - lo + 1);
            }
        }

        MotionSample FrameAt(double f)
        {
            f = Math.Clamp(f, 0, count - 1);
            int i = (int)f;
            int j = Math.Min(i + 1, count - 1);
            if (Array.IndexOf(cutFrames, j) >= 0) j = i;         // 不跨镜头插值
            double k = f - i;
            return new MotionSample
            {
                Joints = tracks.Select(t => Lerp(t[i], t[j], k)).ToArray(),
                Ball = Lerp(ballTrack[i], ballTrack[j], k),
                BallAlpha = ballVis[i] + (ballVis[j] - ballVis[i]) * k,
            };
        }

        /// <summary>取 t 秒姿态；循环播放，镜头切换/首尾 0.2s 交叉淡化（快动作而非瞬移）。</summary>
        public MotionSample Sample(double time)
        {
            double t = time % Duration;
            if (t < 0) t += Duration;
            double f = t / dt;
            var cur = FrameAt(f);
            double blend = 0.2 / dt;
            int cut = -1;
            foreach (var c in cutFrames) if (c <= f && f - c < blend) cut = c;
            if (cut >= 0)
            {
                double w = Smooth01((f - cut) / blend);
                return Blend(FrameAt(cut - 1), cur, w);
            }
            if (t > Duration - 0.2)
            {
                double w = Smooth01((t - (Duration - 0.2)) / 0.2);
                return Blend(cur, FrameAt(0), w);
            }
            return cur;
        }
        static double Smooth01(double x) { x = Math.Clamp(x, 0, 1); return x * x * (3 - 2 * x); }
        static MotionSample Blend(MotionSample a, MotionSample b, double w)
        {
            var joints = new PointD[a.Joints.Length];
            for (int i = 0; i < joints.Length; i++) joints[i] = Lerp(a.Joints[i], b.Joints[i], w);
            return new MotionSample
            {
                Joints = joints,
                Ball = a.BallAlpha < 0.05 ? b.Ball : (b.BallAlpha < 0.05 ? a.Ball : Lerp(a.Ball, b.Ball, w)),
                BallAlpha = a.BallAlpha + (b.BallAlpha - a.BallAlpha) * w,
            };
        }

        // ---- 平均姿势与幅度夸张（§8.14 对齐 Mac means/growth）：幅度把每一刻姿势相对
        //      「平均姿势」放大（走位不变、下蹲/挥臂放大）；排版用 Growth 把放大后的
        //      最高点/最宽处换算成倍数，只在真的顶到边时才缩 ----

        (PointD Root, PointD[] Offs, PointD Ball)? means;
        int meansBallN;

        /// <summary>整段动作的平均姿势：root 平均位置 + 各关节相对 root 的平均偏移 + 球平均偏移。</summary>
        public (PointD Root, PointD[] Offs, PointD Ball) Means
        {
            get
            {
                if (means.HasValue) return means.Value;
                int m = Math.Max(2, (int)(Duration * 20));
                var acc = new PointD[17];
                var root = new PointD(0, 0); var ball = new PointD(0, 0);
                for (int i = 0; i < m; i++)
                {
                    var smp = Sample(Duration * i / m);
                    root = new PointD(root.X + smp.Joints[Root].X, root.Y + smp.Joints[Root].Y);
                    for (int j = 0; j < 17; j++)
                        acc[j] = new PointD(acc[j].X + smp.Joints[j].X - smp.Joints[Root].X,
                                            acc[j].Y + smp.Joints[j].Y - smp.Joints[Root].Y);
                    if (smp.BallAlpha > 0.5) { ball = new PointD(ball.X + smp.Ball.X - smp.Joints[Root].X, ball.Y + smp.Ball.Y - smp.Joints[Root].Y); meansBallN++; }
                }
                var offs = new PointD[17];
                for (int j = 0; j < 17; j++) offs[j] = new PointD(acc[j].X / m, acc[j].Y / m);
                means = (new PointD(root.X / m, root.Y / m), offs,
                         meansBallN > 0 ? new PointD(ball.X / meansBallN, ball.Y / meansBallN) : new PointD(0, 0));
                return means.Value;
            }
        }

        readonly Dictionary<int, (double Y, double X)> growthCache = new();

        /// <summary>幅度放大 ex 倍后「最高点」「肢体最宽处」相对原样的倍数（≥1，按 ex*50 缓存）。</summary>
        public (double Y, double X) Growth(double ex)
        {
            int key = (int)Math.Round(ex * 50);
            if (growthCache.TryGetValue(key, out var v)) return v;
            var mm = Means;
            (double Y, double X) Extent(double e)
            {
                double my = 0.001, mx = 0.001;
                int m = Math.Max(2, (int)(Duration * 20));
                for (int i = 0; i < m; i++)
                {
                    var smp = Sample(Duration * i / m);
                    double r0x = smp.Joints[Root].X, r0y = smp.Joints[Root].Y;
                    double r1y = mm.Root.Y + (r0y - mm.Root.Y) * e;
                    for (int j = 0; j < 17; j++)
                    {
                        double px = r0x + mm.Offs[j].X + (smp.Joints[j].X - r0x - mm.Offs[j].X) * e;
                        double py = r1y + mm.Offs[j].Y + (smp.Joints[j].Y - r0y - mm.Offs[j].Y) * e;
                        my = Math.Max(my, py);
                        mx = Math.Max(mx, Math.Abs(px - r0x));      // 横向只看肢体伸多开，走位不变
                    }
                }
                return (my, mx);
            }
            var a = Extent(1); var b = Extent(ex);
            v = (Math.Max(1, b.Y / a.Y), Math.Max(1, b.X / a.X));
            growthCache[key] = v;
            return v;
        }
    }

    /// <summary>
    /// 内置动作片段库（§8.13 收窄）：仅嵌入资源闪身步（用户自有提取产物），
    /// 懒加载缓存；加载失败返回 null → 程序化步态静默回落。
    /// </summary>
    public static class MotionLibrary
    {
        internal const string BuiltinResource = "DeskHush.motions.flash-step-motion.json";
        const string BuiltinKey = "";

        static readonly Dictionary<string, MotionClip?> cache = new();

        /// <summary>内置片段（懒加载缓存；失败回落 null → 程序化步态）。</summary>
        public static MotionClip? Builtin
        {
            get
            {
                if (!cache.TryGetValue(BuiltinKey, out var c)) { c = MotionClip.LoadEmbedded(BuiltinResource); cache[BuiltinKey] = c; }
                return c;
            }
        }

        /// <summary>自检注入：替换内置片段（测完置回 null 恢复真实加载）。</summary>
        internal static void InjectBuiltinForTest(MotionClip? c) => cache[BuiltinKey] = c;
    }
}
