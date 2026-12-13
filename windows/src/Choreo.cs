using System;
using System.Collections.Generic;
using System.Linq;

namespace DeskHush
{
    /// <summary>
    /// 编舞引擎（tech-design §8.10 桌面呈现，2026-12-10 定稿）：桌面钉选层「跳舞」的独立呈现。
    /// 概念参照 DesktopDance 的编舞体系（PolyForm NC，仅概念参照、代码自研）。
    /// 全部模式为**确定性函数**：Pose = f(n, tempo, homes)——无内部状态，模式切换零过渡成本，
    /// 遮挡暂停后按当前 Beat 恢复无缝续跳。
    /// 节拍源首版 = BeatClock 内置 120 BPM 节拍器；IEnergySource 预留系统音频 loopback（defer）。
    /// </summary>
    public struct Tempo
    {
        public double Beat;     // 连续拍数（整数处是重拍）
        public double DBeat;    // 这一帧前进了多少拍
        public double Dt;
        public double Energy;   // 0~1 音乐强度（内置节拍恒 0.55）
        public double Pulse;    // 鼓点脉冲，击中时 1 随后衰减
    }

    /// <summary>单帧姿势：舞台坐标（DIP，原点左上）+ 旋转（度）+ 均匀缩放 + 透明度。
    /// Z = 深度遮挡序（§8.12）：拼形类按段给定（腿后/臂前/头最前），其余模式 0
    /// （DanceStage 会按屏幕 y 重排）。</summary>
    public struct Pose
    {
        public PointD Pos;
        public double RotDeg;
        public double Scale;
        public double Alpha;
        public int Z;

        public static Pose AtHome(PointD home) => new() { Pos = home, RotDeg = 0, Scale = 1, Alpha = 1 };
    }

    public struct PointD
    {
        public double X, Y;
        public PointD(double x, double y) { X = x; Y = y; }
    }

    /// <summary>节拍时钟：把时间推进成连续拍号 + 鼓点脉冲。无音频时即 120 BPM 节拍器。</summary>
    public sealed class BeatClock
    {
        public const double DefaultBpm = 120;   // 0.5s 一拍

        public double Bpm { get; }
        public double Beat { get; private set; }
        public double Energy { get; } = 0.55;
        public double Pulse { get; private set; }

        public BeatClock(double bpm = DefaultBpm) => Bpm = bpm > 0 ? bpm : DefaultBpm;

        /// <summary>推进 dt 秒，返回本帧 Tempo（整数拍越过时 Pulse=1，随后指数衰减）。</summary>
        public Tempo Advance(double dt)
        {
            double dBeat = dt * Bpm / 60.0;
            int b0 = (int)Math.Floor(Beat), b1 = (int)Math.Floor(Beat + dBeat);
            Beat += dBeat;
            Pulse = b1 > b0 ? 1.0 : Pulse * Math.Exp(-dt * 6);   // 过拍点燃，随后衰减
            return new Tempo { Beat = Beat, DBeat = dBeat, Dt = dt, Energy = Energy, Pulse = Pulse };
        }

        /// <summary>暂停恢复：直接快进到当前时刻（不掉队形——确定性模式按 Beat 续跳）。</summary>
        public Tempo CatchUp(double dt) => Advance(dt);
    }

    /// <summary>舞动作定义：确定性姿势函数 + 是否使用 home 位（律动类在原位跳，列队类编舞全权）。</summary>
    public sealed class DanceModeDef
    {
        public required string Key { get; init; }
        public required string TitleKey { get; init; }      // Strings key
        public required bool UsesHomes { get; init; }
        public required Func<int, Tempo, PointD[]?, Pose[]> Step { get; init; }
    }

    public static class DanceModes
    {
        static readonly Dictionary<string, DanceModeDef> all = new();
        public const string DefaultKey = "line";

        public static IEnumerable<DanceModeDef> All
        {
            get
            {
                EnsureRegistered();
                return all.Values;
            }
        }

        /// <summary>解析动作名（未知/空回落默认列队——对齐 layoutMode 解析模式）。</summary>
        public static DanceModeDef Resolve(string? key)
        {
            EnsureRegistered();
            return key != null && all.TryGetValue(key, out var m) ? m : all[DefaultKey];
        }

        static void EnsureRegistered()
        {
            if (all.Count > 0) return;
            Register(new DanceModeDef
            {
                Key = "line", TitleKey = "Dance.Line", UsesHomes = false, Step = Line,
            });
            Register(new DanceModeDef
            {
                Key = "wave", TitleKey = "Dance.Wave", UsesHomes = true, Step = Wave,
            });
            Register(new DanceModeDef
            {
                Key = "popping", TitleKey = "Dance.Popping", UsesHomes = true, Step = Popping,
            });
            Register(new DanceModeDef
            {
                Key = "flash", TitleKey = "Dance.Flash", UsesHomes = false, Step = Flash,
            });
            // 桌面游戏 v1（§8.20）：有状态模式——贪吃蛇（呈现 game 专用，舞动作下拉里过滤不外露）
            Register(new DanceModeDef
            {
                Key = "snake", TitleKey = "Dance.Snake", UsesHomes = false, Step = (n, t, _) => SnakeGame.Step(n, t),
            });
            // 桌面游戏 v2（§9.25 Mac / §9.28 Windows 移植）：俄罗斯方块（同样 game 专用不外露）
            Register(new DanceModeDef
            {
                Key = "tetris", TitleKey = "Dance.Tetris", UsesHomes = false, Step = (n, t, _) => TetrisGame.Step(n, t),
            });
        }

        static void Register(DanceModeDef m) => all[m.Key] = m;

        // ---- 列队：图标沿椭圆轨道绕舞台行进（跟队间距一致），重拍整体弹一下 ----

        static Pose[] Line(int n, Tempo t, PointD[]? homes)
        {
            if (n <= 0) return Array.Empty<Pose>();
            // 舞台取格子的容器尺寸——由 DanceStage 在调用前写入（ homes 参数不用）
            var st = Stage;
            double cx = st.W / 2, cy = st.H / 2;
            double rx = Math.Max(80, st.W / 2 - LayoutCell.CellWidth);
            double ry = Math.Max(60, st.H / 2 - LayoutCell.CellHeight);
            double advance = t.Beat * 0.35;                       // 每拍前进 0.35 弧度
            double spacing = 2 * Math.PI / Math.Max(n, 6);        // 队伍均匀分布
            double pop = 1 + t.Pulse * 0.12;                      // 重拍整体弹
            var poses = new Pose[n];
            for (int i = 0; i < n; i++)
            {
                double a = advance - i * spacing;
                double x = cx + Math.Cos(a) * rx;
                double y = cy + Math.Sin(a) * ry * 0.7;
                // 朝向 = 轨道切线方向的小幅倾斜，跟队感
                double tx = -Math.Sin(a), ty = Math.Cos(a) * 0.7;
                double rot = Math.Atan2(ty, tx) * 180 / Math.PI * 0.12;
                poses[i] = new Pose { Pos = new PointD(x, y), RotDeg = rot, Scale = pop, Alpha = 1 };
            }
            return poses;
        }

        // ---- 人浪：正弦波沿「行×列」相位差扫过整个 home 网格，波峰弹起、波谷压扁（对齐桌面网格心智）----

        static Pose[] Wave(int n, Tempo t, PointD[]? homes)
        {
            if (n <= 0) return Array.Empty<Pose>();
            var poses = new Pose[n];
            double phPerPx = Math.PI / 3 / 170;       // 约六列一个波周期（170 ≈ 格距 px）
            for (int i = 0; i < n; i++)
            {
                var home = homes != null && i < homes.Length ? homes[i] : new PointD((i % 8) * 170, (i / 8) * 170);
                double ph = (home.X + home.Y * 0.6) * phPerPx;   // 斜向波前，左上→右下扫
                double w = Math.Sin(t.Beat * 2 * Math.PI - ph);
                double lift = Math.Max(0, w);                     // 只有波峰抬升，波谷原地压扁
                poses[i] = new Pose
                {
                    Pos = new PointD(home.X, home.Y - lift * 30),
                    RotDeg = w * 3,
                    Scale = 1 - 0.10 * lift + t.Pulse * 0.06,
                    Alpha = 1,
                };
            }
            return poses;
        }

        // ---- 机械舞：姿势按拍量化定格（唯一非连续风格）——每拍从姿势表轮换，
        //      拍内前 12% 快速插值到位后保持（snap-then-hold），奇偶格错位编排 ----

        static Pose[] Popping(int n, Tempo t, PointD[]? homes)
        {
            if (n <= 0) return Array.Empty<Pose>();
            // 姿势表（dx, dy, rot, scale）：定格 / 跳起 / 左倾 / 压扁
            static (double dx, double dy, double rot, double s) PoseOf(int k) => k switch
            {
                1 => (0, -18, 0, 1.06),
                2 => (-6, 0, -8, 1.0),
                3 => (0, 8, 0, 0.92),
                _ => (0, 0, 0, 1.0),
            };
            double beat = t.Beat;
            int idx = (int)Math.Floor(beat);
            double frac = Math.Min(1, (beat - idx) / 0.12);       // 拍内前 12% 到位
            frac = 1 - (1 - frac) * (1 - frac);                   // easeOut：快起慢停，机械感
            var poses = new Pose[n];
            for (int i = 0; i < n; i++)
            {
                var home = homes != null && i < homes.Length ? homes[i] : new PointD(0, 0);
                var cur = PoseOf((i + idx) % 4);
                var prev = PoseOf((i + idx + 3) % 4);
                double dx = prev.dx + (cur.dx - prev.dx) * frac;
                double dy = prev.dy + (cur.dy - prev.dy) * frac;
                double rot = prev.rot + (cur.rot - prev.rot) * frac;
                double s = prev.s + (cur.s - prev.s) * frac + t.Pulse * 0.04;
                poses[i] = new Pose
                {
                    Pos = new PointD(home.X + dx, home.Y + dy),
                    RotDeg = rot,
                    Scale = s,
                    Alpha = 1,
                };
            }
            return poses;
        }

        // ---- 闪身步：动作片段优先（§8.11 视频动作完整复刻），无片段回落程序化步态 ----

        static Pose[] Flash(int n, Tempo t, PointD[]? homes)
        {
            if (n < 10) return FlashIcons(n, t, homes);         // 图标太少拼不成形：观众席脉冲优先
            var clip = MotionLibrary.Builtin;   // §8.13：闪身步固定内置视频片段（入口已收窄）
            if (clip != null) return FlashClip(n, clip, t);
            return FlashProcedural(n, t);                       // 片段加载失败：程序化步态静默回落
        }

        /// <summary>视频动作回放（图标拼形）：关节直接来自 MotionClip.Sample（身高单位、
        /// 地面原点），复用分段分配 + 折线采样拼成小人；带球的片段预留 1 个图标当球。</summary>
        static Pose[] FlashClip(int n, MotionClip clip, Tempo t)
        {
            var st = Stage;
            // 幅度 = ex 相对「平均姿势」夸张（§8.14 对齐 Mac）：走位不变、下蹲/挥臂放大
            double amp = Math.Clamp(Amp, 0.3, 2.5);
            double ex = amp <= 1 ? Math.Max(amp, 0.3) : 1 + (Math.Min(amp, 2) - 1) * 0.7;
            bool exaggerate = Math.Abs(ex - 1) > 0.01;
            var (growY, growX) = exaggerate ? clip.Growth(ex) : (1.0, 1.0);

            // 身高像素：撑满 98% 舞台高；横向走位 travel 压缩（肢体幅度原样），仅肢体伸展
            // 本身超半屏才缩 h——旧版按 MaxAbsX 整体缩 H 会把动作一起吃掉（Mac 同款策略）
            double h = st.H * 0.98 / Math.Max(clip.MaxY * growY, 0.3);
            double halfW = st.W * 0.5;
            double reachX = clip.MaxLocalX * growX;
            double travel = 1;
            if ((clip.MaxRootX + reachX) * h > halfW)
            {
                travel = clip.MaxRootX > 0.001 ? Math.Clamp((halfW / h - reachX) / clip.MaxRootX, 0, 1) : 0;
                if (reachX * h > halfW) h = halfW / reachX;
            }
            double groundY = st.H * 0.94;
            double clipT = t.Beat * 0.5;                          // 120 BPM → 每拍 0.5s
            var s = clip.Sample(clipT);
            var s0 = clip.Sample(clipT - 0.1);                    // 0.1s 前帧：头部看路/末端甩动差分速度
            var J = s.Joints;                                     // Sample 每帧新分配，可原地变换
            var ballP = s.Ball;
            bool withBall = clip.HasBall && s.BallAlpha > 0.5 && n >= 12;
            int bodyN = withBall ? n - 1 : n;
            if (bodyN < 6) return Array.Empty<Pose>();

            // 幅度夸张：root 纵向相对平均根位放大；各关节/球相对「root + 平均偏移」放大
            if (exaggerate)
            {
                var mm = clip.Means;
                double r0x = J[8].X, r0y = J[8].Y;
                double r1y = mm.Root.Y + (r0y - mm.Root.Y) * ex;
                for (int j = 0; j < J.Length; j++)
                    J[j] = new PointD(
                        r0x + mm.Offs[j].X + (J[j].X - r0x - mm.Offs[j].X) * ex,
                        r1y + mm.Offs[j].Y + (J[j].Y - r0y - mm.Offs[j].Y) * ex);
                if (withBall)
                    ballP = new PointD(
                        r0x + mm.Ball.X + (ballP.X - r0x - mm.Ball.X) * ex,
                        r1y + mm.Ball.Y + (ballP.Y - r0y - mm.Ball.Y) * ex);
            }
            // 走位压缩：root 横移整体收 travel 倍（肢体相对位置不变，小人不会走出画面）
            if (travel < 1)
            {
                double shift = J[8].X * (travel - 1);
                for (int j = 0; j < J.Length; j++) J[j] = new PointD(J[j].X + shift, J[j].Y);
                ballP = new PointD(ballP.X + shift, ballP.Y);
            }

            PointD nose = J[0], neck = J[1], root = J[8];
            PointD shL = J[2], elL = J[4], wrL = J[6];
            PointD shR = J[3], elR = J[5], wrR = J[7];
            PointD hpL = J[9], knL = J[11], anL = J[13];
            PointD hpR = J[10], knR = J[12], anR = J[14];

            // 固定分段权重（§8.14 分段稳定不逐帧抖；§8.19 头=方形周长 8×0.06、躯干=双列 2×列长）
            double[] weights = { 0.48, 0.58, 0.40, 0.40, 0.43, 0.43 };
            int[] counts = Allocate(bodyN, weights);
            double spacing = weights.Sum() * h / bodyN;
            double k = Math.Clamp(spacing / LayoutCell.CellWidth * 1.15, 0.34, 1.0);

            PointD Scr(PointD p) => new PointD(st.W / 2 + p.X * h, groundY - p.Y * h);
            // 躯干/头倾斜角（相对竖直）
            double torsoDeg = Math.Atan2(root.X - neck.X, neck.Y - root.Y) * 180 / Math.PI;

            var poses = new List<Pose>(n);
            // 头（§8.18 方形轮廓 + 活起来）：看路 = 水平偏移∝root 横速；点头 = 按拍正弦微沉
            const double hr = 0.060;
            double vx = (J[8].X - s0.Joints[8].X) / 0.1;
            var headC = new PointD(
                nose.X + Math.Clamp(vx * 0.12, -0.4 * hr, 0.4 * hr),
                nose.Y - Math.Sin((t.Beat - Math.Floor(t.Beat)) * Math.PI) * 0.2 * hr);
            int hc = counts[0];
            for (int j = 0; j < hc; j++)
            {
                var p = hc < 3 ? headC : SquareRing(headC, hr, j, hc);
                poses.Add(new Pose { Pos = Scr(p), RotDeg = torsoDeg * 0.6, Scale = k, Alpha = 1, Z = 900 + j });
            }
            void AddLine(PointD[] pts, int c, double rot, int z, double endTilt = 0)
            {
                for (int j = 0; j < c; j++)
                {
                    var p = SamplePolyline(pts, (j + 0.5) / c);
                    double rr = j == c - 1 && endTilt != 0 ? endTilt : rot;   // §8.18 末端甩动
                    poses.Add(new Pose { Pos = Scr(p), RotDeg = rr, Scale = k, Alpha = 1, Z = z + j });
                }
            }
            // 躯干两列竖排（§8.18）：沿轴向两列各弧长均分，列距 ±0.032（身高单位）
            void AddTorso(PointD a, PointD b, int c, double rot, int z)
            {
                double ddx = b.X - a.X, ddy = b.Y - a.Y;
                double len = Math.Sqrt(ddx * ddx + ddy * ddy);
                double px = len > 1e-6 ? -ddy / len : 1, py = len > 1e-6 ? ddx / len : 0;
                double w = 0.032;
                int c1 = (c + 1) / 2;
                var ab = new[] { a, b };
                for (int j = 0; j < c; j++)
                {
                    bool left = j < c1;
                    int jj = left ? j : j - c1, cc = Math.Max(left ? c1 : c - c1, 1);
                    var baseP = SamplePolyline(ab, (jj + 0.5) / cc);
                    var p = new PointD(baseP.X + px * (left ? -w : w), baseP.Y + py * (left ? -w : w));
                    poses.Add(new Pose { Pos = Scr(p), RotDeg = rot, Scale = k, Alpha = 1, Z = z + j });
                }
            }
            // 髋部中心补位（§8.20 方案 A）：两列等宽，root 处加 1 图标填裆
            int torsoC = counts[1];
            if (torsoC >= 3)
            {
                AddTorso(neck, root, torsoC - 1, torsoDeg * 0.6, 500);
                poses.Add(new Pose { Pos = Scr(root), RotDeg = torsoDeg * 0.6, Scale = k, Alpha = 1, Z = 520 });
            }
            else AddTorso(neck, root, torsoC, torsoDeg * 0.6, 500);
            double tiltL = Math.Clamp((J[6].X - s0.Joints[6].X) * 400, -25, 25);
            double tiltR = Math.Clamp((J[7].X - s0.Joints[7].X) * 400, -25, 25);
            double tiltAL = Math.Clamp((J[13].X - s0.Joints[13].X) * 400, -25, 25);
            double tiltAR = Math.Clamp((J[14].X - s0.Joints[14].X) * 400, -25, 25);
            AddLine(new[] { shL, elL, wrL }, counts[2], 0, 1000, tiltL);
            AddLine(new[] { shR, elR, wrR }, counts[3], 0, 1100, tiltR);
            AddLine(new[] { hpL, knL, anL }, counts[4], 0, 300, tiltAL);
            AddLine(new[] { hpR, knR, anR }, counts[5], 0, 200, tiltAR);

            if (withBall)
                poses.Add(new Pose { Pos = Scr(ballP), RotDeg = 0, Scale = Math.Clamp(k * 0.7, 0.3, 0.9), Alpha = 1, Z = 2000 });

            // 接触阴影锚点（§8.12）：双脚踝中点贴地；腾空度 = 脚踝离地高度（跳起阴影缩小变淡）
            var anLs = Scr(anL); var anRs = Scr(anR);
            double lift = Math.Clamp((groundY - Math.Max(anLs.Y, anRs.Y)) / (h * 0.35), 0, 1);
            Ground = ((anLs.X + anRs.X) / 2, groundY, h * 0.5, lift);

            var result = new Pose[n];
            for (int i = 0; i < n; i++) result[i] = poses[Math.Min(i, poses.Count - 1)];
            return result;
        }

        /// <summary>程序化闪身步（无动作片段时的回落）：图标拼形 + 手写步态。</summary>
        static Pose[] FlashProcedural(int n, Tempo t)
        {

            var st = Stage;
            double amp = Math.Clamp(Amp, 0.3, 2.5);
            double H = Math.Min(st.H * 0.9, st.W * 0.62);          // 身高像素
            double groundY = st.H * 0.94;                          // 地面屏幕 y
            double stepW = 0.26 * amp;                             // 每拍横移（身高单位）
            double halfW = Math.Max(0, st.W / 2 - H * 0.18);       // 身体中心可动半径
            int maxSteps = Math.Max(1, (int)Math.Floor(halfW / (stepW * H)));
            double beat = t.Beat;

            // 三角波往返路径：第 idx 拍时身体从 col(idx) 移向 col(idx+1)
            int Col(int i)
            {
                int period = 2 * maxSteps;
                int m = ((i % period) + period) % period;
                return m <= maxSteps ? m : period - m;
            }

            // 路径连续值（步数单位）：每拍 u∈[0.1,0.6] smoothstep 移动窗，其余定格
            double Path(double b)
            {
                int i = (int)Math.Floor(b);
                double u = b - Math.Floor(b);
                double uM = Math.Clamp((u - 0.1) / 0.5, 0, 1);
                double e = uM * uM * (3 - 2 * uM);                 // smoothstep
                int c0 = Col(i), c1 = Col(i + 1);
                int dir = Math.Sign(c1 - c0);
                return c0 + dir * e;
            }

            double sBody = Path(beat);                             // 身体（=双脚中点）
            double sA = Path(beat - 0.18);                         // 脚 A：延迟 0.18 拍（迈步）
            double sB = Path(beat - 0.36);                         // 脚 B：延迟 0.36 拍（收脚）
            double uMove = Math.Clamp((beat - Math.Floor(beat) - 0.1) / 0.5, 0, 1);
            double bump = Math.Sin(Math.PI * uMove);               // 移动窗内的起落包络
            double dip = Math.Min(0.12, 0.05 * amp) * bump;        // 下蹲
            double lean = Math.Sign(Col((int)beat + 1) - Col((int)beat)) * Math.Min(0.2, 0.09 * amp) * bump;   // 朝移动方向倾斜

            // 骨架（单位坐标；屏幕转换 scr()）
            double bx = sBody * stepW;
            var hip = new PointD(bx, 0.40 - dip);
            var up = new PointD(Math.Sin(lean), Math.Cos(lean));
            var right = new PointD(Math.Cos(lean), -Math.Sin(lean));
            var neck = new PointD(hip.X + up.X * 0.30, hip.Y + up.Y * 0.30);
            var head = new PointD(neck.X + Math.Sin(lean * 1.3) * 0.115, neck.Y + Math.Cos(lean * 1.3) * 0.115);
            var shA = new PointD(neck.X + right.X * 0.09 - up.X * 0.015, neck.Y + right.Y * 0.09 - up.Y * 0.015);
            var shB = new PointD(neck.X - right.X * 0.09 - up.X * 0.015, neck.Y - right.Y * 0.09 - up.Y * 0.015);
            // 双手：闪身步时甩向移动反方向（平衡感）+ 静态微张
            var handA = new PointD(bx + 0.20 - Math.Sign(lean) * 0.12 * bump, 0.46 + 0.03 * bump);
            var handB = new PointD(bx - 0.20 - Math.Sign(lean) * 0.12 * bump, 0.46 - 0.03 * bump);
            var hipA = new PointD(hip.X + right.X * 0.05, hip.Y + right.Y * 0.05);
            var hipB = new PointD(hip.X - right.X * 0.05, hip.Y - right.Y * 0.05);
            var footA = new PointD(sA * stepW, 0);
            var footB = new PointD(sB * stepW, 0);

            var armA = Ik(shA, handA, 0.155, 0.155, 1);
            var armB = Ik(shB, handB, 0.155, 0.155, -1);
            var legA = Ik(hipA, footA, 0.215, 0.215, 1);
            var legB = Ik(hipB, footB, 0.215, 0.215, -1);

            PointD Scr(PointD p) => new PointD(st.W / 2 + p.X * H, groundY - p.Y * H);
            double leanDeg = lean * 180 / Math.PI;

            // 分段分配：段长权重（头方形周长 8×0.06/躯干双列/双臂/双腿，§8.19），最大余数法保证总数
            double[] weights = { 0.48, 0.58, 0.40, 0.40, 0.43, 0.43 };
            int[] counts = Allocate(n, weights);
            double spacing = weights.Sum() * H / n;
            double k = Math.Clamp(spacing / LayoutCell.CellWidth * 1.15, 0.34, 1.0);

            var poses = new List<Pose>(n);
            // 头（§8.18 方形轮廓 + 活起来）：看路∝身体横速；点头按拍微沉（不足 3 个叠头心）
            const double hr = 0.060;
            double vx = (sBody - Path(beat - 0.1)) * stepW / 0.05;   // 0.1 拍 = 0.05s
            var headC = new PointD(
                head.X + Math.Clamp(vx * 0.12, -0.4 * hr, 0.4 * hr),
                head.Y - Math.Sin((beat - Math.Floor(beat)) * Math.PI) * 0.2 * hr);
            int hc = counts[0];
            for (int j = 0; j < hc; j++)
            {
                var p = hc < 3 ? headC : SquareRing(headC, hr, j, hc);
                poses.Add(new Pose { Pos = Scr(p), RotDeg = leanDeg * 0.6, Scale = k, Alpha = 1, Z = 900 + j });
            }
            // 躯干/四肢：折线均匀采样；z 序（§8.12）：腿后/躯干/臂前（摆动时前后遮挡）
            void AddLine(PointD[] pts, int count, double rot, int z, double endTilt = 0)
            {
                for (int j = 0; j < count; j++)
                {
                    var p = SamplePolyline(pts, (j + 0.5) / count);
                    double rr = j == count - 1 && endTilt != 0 ? endTilt : rot;
                    poses.Add(new Pose { Pos = Scr(p), RotDeg = rr, Scale = k, Alpha = 1, Z = z + j });
                }
            }
            // 躯干两列竖排（§8.18）：同片段路径
            void AddTorso(PointD a, PointD b, int c, double rot, int z)
            {
                double ddx = b.X - a.X, ddy = b.Y - a.Y;
                double len = Math.Sqrt(ddx * ddx + ddy * ddy);
                double px = len > 1e-6 ? -ddy / len : 1, py = len > 1e-6 ? ddx / len : 0;
                double w = 0.032;
                int c1 = (c + 1) / 2;
                var ab = new[] { a, b };
                for (int j = 0; j < c; j++)
                {
                    bool left = j < c1;
                    int jj = left ? j : j - c1, cc = Math.Max(left ? c1 : c - c1, 1);
                    var baseP = SamplePolyline(ab, (jj + 0.5) / cc);
                    var p = new PointD(baseP.X + px * (left ? -w : w), baseP.Y + py * (left ? -w : w));
                    poses.Add(new Pose { Pos = Scr(p), RotDeg = rot, Scale = k, Alpha = 1, Z = z + j });
                }
            }
            // 髋部中心补位（§8.20 方案 A）：同片段路径
            int torsoC = counts[1];
            if (torsoC >= 3)
            {
                AddTorso(neck, hip, torsoC - 1, leanDeg * 0.6, 500);
                poses.Add(new Pose { Pos = Scr(hip), RotDeg = leanDeg * 0.6, Scale = k, Alpha = 1, Z = 520 });
            }
            else AddTorso(neck, hip, torsoC, leanDeg * 0.6, 500);
            double handTilt = Math.Clamp(-lean * 80, -25, 25) * bump;            // 手甩向移动反方向
            double footVA = (sA - Path(beat - 0.1)) * stepW / 0.05;
            double footVB = (sB - Path(beat - 0.1)) * stepW / 0.05;
            AddLine(new[] { neck, shA, armA.joint, armA.end }, counts[2], 0, 1000, handTilt);
            AddLine(new[] { neck, shB, armB.joint, armB.end }, counts[3], 0, 1100, handTilt);
            AddLine(new[] { hipA, legA.joint, legA.end }, counts[4], 0, 300, Math.Clamp(footVA * 400, -25, 25));
            AddLine(new[] { hipB, legB.joint, legB.end }, counts[5], 0, 200, Math.Clamp(footVB * 400, -25, 25));

            // 接触阴影锚点：双脚中点贴地（闪身步双脚始终贴地 → lift=0）
            var fA = Scr(footA); var fB = Scr(footB);
            Ground = ((fA.X + fB.X) / 2, groundY, H * 0.5, 0);

            var result = new Pose[n];
            for (int i = 0; i < n; i++) result[i] = poses[Math.Min(i, poses.Count - 1)];
            return result;
        }

        /// <summary>观众席回落（n&lt;10）：home 位静止 + 重拍微脉冲。</summary>
        static Pose[] FlashIcons(int n, Tempo t, PointD[]? homes)
        {
            if (n <= 0) return Array.Empty<Pose>();
            var poses = new Pose[n];
            for (int i = 0; i < n; i++)
            {
                var home = homes != null && i < homes.Length ? homes[i] : new PointD(0, 0);
                poses[i] = new Pose
                {
                    Pos = home,
                    RotDeg = 0,
                    Scale = 1 + t.Pulse * 0.05,   // 观众席：重拍微弹，其余静止
                    Alpha = 1,
                };
            }
            return poses;
        }

        /// <summary>两段等长 IK：给定起点/目标/两段长/弯向，回传关节与端点；
        /// 距离超两段和时拉直到达（脚永远贴地、手永远够到目标）。</summary>
        static (PointD joint, PointD end) Ik(PointD a, PointD target, double l1, double l2, double bend)
        {
            double dx = target.X - a.X, dy = target.Y - a.Y;
            double dist = Math.Sqrt(dx * dx + dy * dy);
            double maxD = l1 + l2 - 0.001;
            if (dist > maxD)
            {
                double f = maxD / dist;
                dx *= f; dy *= f; dist = maxD;
                target = new PointD(a.X + dx, a.Y + dy);
            }
            double h = Math.Sqrt(Math.Max(0, l1 * l1 - (dist / 2) * (dist / 2)));
            double ux = dx / Math.Max(dist, 1e-6), uy = dy / Math.Max(dist, 1e-6);
            var joint = new PointD(a.X + dx / 2 - uy * h * bend, a.Y + dy / 2 + ux * h * bend);
            return (joint, target);
        }

        /// <summary>方形头轮廓采样（§8.18）：从顶边中点顺时针沿周长均分，r=半边长（单位坐标）。</summary>
        static PointD SquareRing(PointD c, double r, int j, int hc)
        {
            double d = (j + 0.5) / Math.Max(hc, 4) * (8 * r);
            if (d < 2 * r) return new PointD(c.X - r + d, c.Y + r);
            d -= 2 * r;
            if (d < 2 * r) return new PointD(c.X + r, c.Y + r - d);
            d -= 2 * r;
            if (d < 2 * r) return new PointD(c.X + r - d, c.Y - r);
            d -= 2 * r;
            return new PointD(c.X - r, c.Y - r + d);
        }

        /// <summary>折线均匀采样：t∈[0,1] 按累计弧长取点。</summary>
        static PointD SamplePolyline(PointD[] pts, double t)
        {
            double[] seg = new double[pts.Length - 1];
            double total = 0;
            for (int i = 0; i < pts.Length - 1; i++)
            {
                double dx = pts[i + 1].X - pts[i].X, dy = pts[i + 1].Y - pts[i].Y;
                seg[i] = Math.Sqrt(dx * dx + dy * dy);
                total += seg[i];
            }
            double want = Math.Clamp(t, 0, 1) * total;
            for (int i = 0; i < seg.Length; i++)
            {
                if (want <= seg[i] || i == seg.Length - 1)
                {
                    double f = seg[i] > 1e-6 ? Math.Clamp(want / seg[i], 0, 1) : 0;
                    return new PointD(pts[i].X + (pts[i + 1].X - pts[i].X) * f, pts[i].Y + (pts[i + 1].Y - pts[i].Y) * f);
                }
                want -= seg[i];
            }
            return pts[^1];
        }

        /// <summary>按权重把 total 分成 counts（最大余数法，各段至少 1）。</summary>
        static int[] Allocate(int total, double[] weights)
        {
            int parts = weights.Length;
            double sum = weights.Sum();
            var raw = weights.Select(w => w / sum * total).ToArray();
            var counts = raw.Select(r => (int)Math.Floor(r)).ToArray();
            int rest = total - counts.Sum();
            var order = Enumerable.Range(0, parts).OrderByDescending(i => raw[i] - Math.Floor(raw[i]));
            foreach (var i in order)
            {
                if (rest <= 0) break;
                counts[i]++; rest--;
            }
            // 保证每段至少 1（从最大段借）
            for (int i = 0; i < parts && rest < 0; i++)
                if (counts[i] == 0) { counts[i] = 1; rest++; }
            while (rest < 0)
            {
                int big = 0;
                for (int i = 1; i < parts; i++) if (counts[i] > counts[big]) big = i;
                counts[big]--; rest++;
            }
            return counts;
        }


        /// <summary>舞台尺寸（DanceStage 每帧前写入；自检直接赋值）。</summary>
        public static (double W, double H) Stage = (800, 600);

        /// <summary>幅度倍率（DanceStage 每帧前写入）：拼形模式（flash）用它缩放步距/下蹲/
        /// 倾斜——位置是骨架本身，不能按锚点缩放（会把人形炸开）。</summary>
        public static double Amp = 1.0;

        /// <summary>拼形接触阴影锚点（§8.12）：Flash 系 Step 每帧回传
        /// （x, y=地线, w=阴影全宽, lift=腾空度 0~1）；非拼形模式不使用。</summary>
        public static (double X, double Y, double W, double Lift) Ground = (0, 0, 0, 0);
    }
}
