using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;

namespace DeskHush
{
    /// <summary>
    /// 舞蹈舞台（tech-design §8.10）：桌面呈现 = 跳舞时的格子宿主，与启动台五布局彻底解耦。
    /// 自持 LayoutCell 绝对定位（Canvas 0,0 + motion 变换段），CompositionTarget.Rendering 逐帧
    /// 把编舞 Pose 写进格子。home = 舞台网格（居中铺排），律动类动作在 home 上跳。
    /// 功耗策略（简化自原呼吸引擎）：仅「遮罩可见且无遮挡且系统未开启减少动效」时跑帧；
    /// 遮挡/隐藏 → 停帧；恢复 → BeatClock 快进续跳（确定性模式无缝衔接）。
    /// </summary>
    public sealed class DanceStage : Canvas
    {
        public DanceStage()
        {
            ResetRequested += OnReset;
            // 贪吃蛇自己玩·鼠标拖动转向（§8.21）：按住拖过阈值取主轴方向；遮罩窗 NOACTIVATE
            // 但 WPF 鼠标事件照常收（右键转发已在用）。snake 模式下格子不命中测试（见 Rebuild）
            PreviewMouseLeftButtonDown += OnDragDown;
            PreviewMouseMove += OnDragMove;
            PreviewMouseLeftButtonUp += OnDragUp;
        }

        // ---- 贪吃蛇自己玩·输入（§8.21）----

        Point? dragAt;
        const double DragThreshold = 24;   // 拖动超过此像素才转向（防误触）

        /// <summary>游戏呈现（§8.20 贪吃蛇 / §9.28 俄罗斯方块）：棋盘类共用分支（透明背景/
        /// 格子不命中/幅度不参与/图标中心对齐/无阴影）。</summary>
        bool IsGameMode => mode.Key == "snake" || mode.Key == "tetris";

        bool SnakeInputActive =>
            mode.Key == "snake"
            && Settings.Current.DesktopSnakePlay == "human";

        void OnDragDown(object sender, System.Windows.Input.MouseButtonEventArgs e)
        {
            if (!SnakeInputActive) return;
            dragAt = e.GetPosition(this);
            CaptureMouse();
        }

        void OnDragMove(object sender, System.Windows.Input.MouseEventArgs e)
        {
            if (dragAt is not Point p) return;
            var q = e.GetPosition(this);
            var d = new PointD(q.X - p.X, q.Y - p.Y);
            if (Math.Abs(d.X) < DragThreshold && Math.Abs(d.Y) < DragThreshold) return;
            if (Math.Abs(d.X) >= Math.Abs(d.Y)) SnakeGame.SetDir(Math.Sign(d.X), 0);
            else SnakeGame.SetDir(0, Math.Sign(d.Y));
            dragAt = q;   // 以转向点为新起点：一次按住可连续转向
        }

        void OnDragUp(object sender, System.Windows.Input.MouseButtonEventArgs e)
        {
            dragAt = null;
            if (IsMouseCaptured) ReleaseMouseCapture();
        }

        /// <summary>键盘钩子生命周期：仅游戏态+跑帧中挂钩（遮罩 NOACTIVATE 收不到键盘）。
        /// snake：自己玩才挂（拖动转向另路）；tetris：ai 模式也挂——键盘输入=随时接管（§9.25）。</summary>
        void UpdateSnakeInput()
        {
            SnakeKeys.SetActive(SnakeInputActive && loopRunning);
            TetrisKeys.SetActive(mode.Key == "tetris" && loopRunning);
        }

        void OnReset() => ClearStage();

        /// <summary>启动台可见性探针（Controller 注入：启动台可见即视为遮挡桌面层）。</summary>
        public static Func<bool>? LauncherVisible;

        /// <summary>附加遮挡判定（遮罩窗注入：前台全屏他进程窗口覆盖本屏）。</summary>
        public Func<bool>? ExtraOcclusion;

        readonly List<LayoutCell> cells = new();
        PointD[] homes = Array.Empty<PointD>();
        readonly BeatClock beatClock = new();
        readonly Stopwatch sw = Stopwatch.StartNew();
        DanceModeDef mode = DanceModes.Resolve(null);
        double lastTick;
        bool visible;
        bool loopRunning;
        bool occluded;
        DispatcherTimer? occlusionTimer;
        string lastSignature = "";                        // 免重建签名（滑块微调不重摆格子）
        // 帧写入防抖（2026-12-10 流畅度定案）：变化小于阈值不写 → 消掉脉冲衰减尾段等
        // 近静止帧的无效重绘（DP 同值写入本身无失效，但连续微变仍触发整窗重绘）
        double[] lastS = Array.Empty<double>(), lastR = Array.Empty<double>(),
                 lastX = Array.Empty<double>(), lastY = Array.Empty<double>();
        // 软件渲染降帧（2026-12-10 二段丝滑措施）：Tier<2（远程会话/驱动降级）跳帧到
        // ~30fps——稳定的半帧率比不齐的满帧率观感更顺
        static readonly bool SoftwareRender = (RenderCapability.Tier >> 16) < 2;
        long frameSkip;
        // 立体增强（§8.12）：接触阴影池（flash 仅用 [0]）+ z 序缓存——阴影走 RenderTransform
        // 免布局，z 序变化才写（避免 N 次 z 序失效/帧）
        readonly List<System.Windows.Shapes.Ellipse> shadows = new();
        double[] lastShX = Array.Empty<double>(), lastShY = Array.Empty<double>(),
                 lastShS = Array.Empty<double>(), lastShO = Array.Empty<double>();
        int[] lastZ = Array.Empty<int>();

        public event Action<IndexEntry>? ActivateRequested;

        /// <summary>还原请求（设置窗「还原」按钮）：一次性命令，广播给当前舞台实例清场。
        /// 事件本身仅类型内可触发；外部经 RequestReset()。</summary>
        public static event Action? ResetRequested;
        public static void RequestReset() => ResetRequested?.Invoke();

        // 入场动画（§8.17/§8.18）：拼形汇聚——图标从 home（含抖动）飞向当前拍拼形位，
        // 按离舞台重心距离错落起步（躯干先成形→四肢→头部），1.2s ease-out quint
        const double EntranceDur = 1.2, EntranceStagger = 0.3;
        double entranceStart = -1;
        PointD[] entranceFrom = Array.Empty<PointD>();
        double[] entranceDelay = Array.Empty<double>();
        string lastModeKey = "";
        // 还原态（§8.17）：清场后图标隐藏，直至再次开跳（取消暂停）经入场重新汇聚
        bool cleared;

        /// <summary>遮罩窗可见性变化（上屏开始跳 / 下屏停帧）。</summary>
        public void SetVisible(bool on)
        {
            visible = on;
            if (on) { StartOcclusionPoll(); UpdateLoop(); }
            else StopLoop();
        }

        /// <summary>重建舞台（条目/动作/标签变更；UI 线程）。签名未变（幅度/速度/暂停等
        /// 设置微调）时跳过格子重摆，避免滑块拖动打断编舞。</summary>
        public void Rebuild(List<IndexEntry> entries, string danceMode, bool labels)
        {
            mode = DanceModes.Resolve(danceMode);
            // 游戏（§8.23/§9.28）：舞台可命中 + 格子不命中测试——鼠标事件直达舞台做拖动转向
            // （snake），点击不误选图标。其余模式保持 null：空区点击落遮罩窗原语义（右键桌面菜单等）
            Background = IsGameMode ? System.Windows.Media.Brushes.Transparent : null;
            double size = Math.Clamp(Settings.Current.DesktopDanceIconSize, 0.5, 1.5);
            var sig = $"{mode.Key}|{labels}|{entries.Count}|{size}|{string.Join(",", entries.Select(e => e.Key))}";
            if (sig == lastSignature && cells.Count == entries.Count)
            {
                UpdateLoop();   // 签名未变（幅度/速度/暂停微调）：不重摆格子，只刷运行状态
                return;
            }
            lastSignature = sig;
            foreach (var c in cells)
                c.DoubleClicked -= FireActivate;
            cells.Clear();
            Children.Clear();
            foreach (var e in entries)
            {
                var c = new LayoutCell(e, OnCellClick)
                {
                    DesktopMode = true,
                    DesktopShowLabels = labels,
                    ClickOnUp = false,   // 无拖拽翻页语义：按下即选中（桌面语境单击选中）
                    // 流畅度定案（2026-12-10）：格子内容栅格化一次成纹理，逐帧缩放/旋转/平移走 GPU
                    // 合成——文字/图标不再每帧重栅格化（代价：放大 ~1.15x 轻微模糊，停帧归位恢复）
                    CacheMode = new BitmapCache(1.0),
                };
                c.DoubleClicked += FireActivate;
                // 游戏（§8.21/§9.28）：格子不命中测试——鼠标事件直达舞台，点击不误选图标
                if (IsGameMode) c.IsHitTestVisible = false;
                Canvas.SetLeft(c, 0);
                Canvas.SetTop(c, 0);
                cells.Add(c);
                Children.Add(c);
            }
            // §8.26R：舞台不逐帧 Apply（仅点击处理时对格子调）——构建时即按标签开关 gate 名称可见性，
            // 否则 Label 默认可见，「显示名称标签」开关在跳舞/游戏呈现下无效（同网格布局修复）
            foreach (var c in cells) c.Apply(1, 1, true, false);
            homesDirty = true;
            lastS = lastR = lastX = lastY = new double[entries.Count];
            lastZ = new int[entries.Count];
            EnsureShadows(entries.Count, size);
            ApplyHome();
            if (mode.Key != lastModeKey)
            {
                lastModeKey = mode.Key;
                // 入场只在运行态触发；暂停/清场态重建不定格入场（清场保持隐藏，暂停走定格恢复）
                if (!cleared && !Settings.Current.DesktopDancePaused) StartEntrance();
            }
            // 暂停中重建（§8.19 修复）：以 Advance(0) 取当前拍定格恢复姿势，不推进节拍——
            // 否则落到 home 网格并被冻结，出现「停止时改个数 → 桌面图标排列」
            if (!cleared && Settings.Current.DesktopDancePaused)
                WritePoses(sw.Elapsed.TotalSeconds, beatClock.Advance(0));
            UpdateLoop();
        }

        /// <summary>启动入场（§8.17/§8.18）：记录起点（home+确定性抖动）、按离舞台重心距离
        /// 归一化的错落延迟，先把格子摆到起点并隐藏，OnRendering 首帧起插值汇聚。</summary>
        void StartEntrance()
        {
            EnsureHomes();
            entranceStart = sw.Elapsed.TotalSeconds;
            entranceFrom = new PointD[cells.Count];
            entranceDelay = new double[cells.Count];
            var rnd = new Random(0x5A5A1234);   // 固定种子：确定性散布
            var center = new PointD(ActualWidth / 2, ActualHeight * 0.55);
            double maxD = 1;
            for (int i = 0; i < cells.Count; i++)
            {
                var h = i < homes.Length ? homes[i] : center;
                entranceFrom[i] = new PointD(
                    h.X + (rnd.NextDouble() - 0.5) * 160,
                    h.Y + (rnd.NextDouble() - 0.5) * 160);
                maxD = Math.Max(maxD, Math.Abs(entranceFrom[i].X - center.X) + Math.Abs(entranceFrom[i].Y - center.Y));
            }
            for (int i = 0; i < cells.Count; i++)   // 离重心越近越先动（躯干先成形）
                entranceDelay[i] = (Math.Abs(entranceFrom[i].X - center.X) + Math.Abs(entranceFrom[i].Y - center.Y)) / maxD * EntranceStagger;
            for (int i = 0; i < lastS.Length && i < cells.Count; i++)
                lastS[i] = lastR[i] = lastX[i] = lastY[i] = double.NaN;   // 强制首帧写
            for (int i = 0; i < cells.Count; i++)
            {
                var cell = cells[i];
                cell.MotionRotate.Angle = 0;
                cell.MotionMove.X = entranceFrom[i].X - LayoutCell.CellWidth / 2;
                cell.MotionMove.Y = entranceFrom[i].Y - LayoutCell.CellHeight / 2;
                cell.TransitionOpacity = 0;
            }
            for (int i = 0; i < shadows.Count; i++) SetShadow(i, -9999, -9999, 0.001, 0);
        }

        /// <summary>接触阴影池（§8.12）：尺寸/透明度全走 RenderTransform + Opacity，免布局。</summary>
        void EnsureShadows(int count, double size)
        {
            foreach (var s in shadows) Children.Remove(s);
            shadows.Clear();
            double baseW = LayoutCell.CellWidth * size;
            for (int i = 0; i < count; i++)
            {
                var e = new System.Windows.Shapes.Ellipse
                {
                    Width = baseW,
                    Height = baseW * 0.28,
                    Fill = System.Windows.Media.Brushes.Black,
                    Opacity = 0,
                    IsHitTestVisible = false,
                    RenderTransformOrigin = new Point(0.5, 0.5),
                    RenderTransform = new TransformGroup
                    {
                        Children = { new ScaleTransform(1, 1), new TranslateTransform() },
                    },
                };
                Panel.SetZIndex(e, -1);
                Children.Add(e);
                shadows.Add(e);
            }
            lastShX = lastShY = lastShS = lastShO = new double[count];
        }

        /// <summary>写一个阴影：中心 (x,y)、宽度因子 wf（腾空收窄）、透明度 o。变化才写。</summary>
        void SetShadow(int i, double x, double y, double wf, double opacity)
        {
            if (i >= shadows.Count) return;
            var e = shadows[i];
            if (Math.Abs(x - lastShX[i]) < 0.5 && Math.Abs(y - lastShY[i]) < 0.5
                && Math.Abs(wf - lastShS[i]) < 0.01 && Math.Abs(opacity - lastShO[i]) < 0.01) return;
            lastShX[i] = x; lastShY[i] = y; lastShS[i] = wf; lastShO[i] = opacity;
            var tg = (TransformGroup)e.RenderTransform!;
            var sc = (ScaleTransform)tg.Children[0];
            var tr = (TranslateTransform)tg.Children[1];
            sc.ScaleX = sc.ScaleY = wf;
            tr.X = x - e.Width / 2;
            tr.Y = y - e.Height / 2;
            e.Opacity = opacity;
        }

        public void Dispose()
        {
            ResetRequested -= OnReset;
            StopLoop();
            occlusionTimer?.Stop();
            occlusionTimer = null;
            cells.Clear();
            shadows.Clear();
            Children.Clear();
        }

        /// <summary>找同键格子（双击飞出用）。</summary>
        public LayoutCell? FindCell(string key) => cells.FirstOrDefault(c => c.Entry.Key == key);

        // ---- home 位：舞台网格（居中铺排，DesktopDance 桌面网格心智） ----

        bool homesDirty = true;

        void EnsureHomes()
        {
            if (!homesDirty && ActualWidth > 200) return;
            homesDirty = false;
            double size = Math.Clamp(Settings.Current.DesktopDanceIconSize, 0.5, 1.5);
            double w = Math.Max(ActualWidth, 800), h = Math.Max(ActualHeight, 600);
            double cellW = LayoutCell.CellWidth * size, cellH = LayoutCell.CellHeight * size;   // 大小倍率同步缩放间距
            double gapX = 28, gapY = 36, pad = 60;
            int cols = Math.Max(1, Math.Min(cells.Count, (int)((w - 2 * pad + gapX) / (cellW + gapX))));
            int rows = Math.Max(1, (cells.Count + cols - 1) / cols);
            double gridW = cols * cellW + (cols - 1) * gapX;
            double gridH = rows * cellH + (rows - 1) * gapY;
            double x0 = (w - gridW) / 2 + cellW / 2;
            double y0 = Math.Max(pad + cellH / 2, (h - gridH) / 2 + cellH / 2);
            homes = new PointD[cells.Count];
            for (int i = 0; i < cells.Count; i++)
                homes[i] = new PointD(x0 + (i % cols) * (cellW + gapX), y0 + (i / cols) * (cellH + gapY));
        }

        // ---- 遮挡轮询（1s）：启动台可见 / 全屏他进程 / 减少动效 → 停帧 ----

        void StartOcclusionPoll()
        {
            if (occlusionTimer != null) return;
            occlusionTimer = new DispatcherTimer(DispatcherPriority.Background) { Interval = TimeSpan.FromSeconds(1) };
            occlusionTimer.Tick += (_, _) => UpdateLoop();
            occlusionTimer.Start();
        }

        void UpdateLoop()
        {
            // 暂停（2026-12-10 控制组定案）：冻结在当前姿势——区别于遮挡停帧的归位 home
            if (Settings.Current.DesktopDancePaused) { Freeze(); return; }
            // 还原态恢复（§8.17）：取消暂停即再次开跳，经入场动画重新汇聚
            if (cleared) { cleared = false; StartEntrance(); }

            bool blocked = !visible
                || !SystemParameters.ClientAreaAnimation
                || (LauncherVisible?.Invoke() ?? false)
                || (ExtraOcclusion?.Invoke() ?? false);
            occluded = blocked;
            if (blocked) StopLoop();
            else StartLoop();
            UpdateSnakeInput();
        }

        /// <summary>冻结：只摘帧驱动，不归位（暂停语义；恢复由 StartLoop 续跳）。
        /// §8.28：暂停态重新上屏（还原→再收拢）时 loopRunning 已被下屏 StopLoop+ApplyHome
        /// 归位——早退前补一次定格姿势恢复，否则图标停在 home 排列直到「继续舞步」。</summary>
        void Freeze()
        {
            if (!loopRunning)
            {
                WritePoses(sw.Elapsed.TotalSeconds, beatClock.Advance(0));
                UpdateSnakeInput();
                return;
            }
            loopRunning = false;
            CompositionTarget.Rendering -= OnRendering;
            UpdateSnakeInput();   // 暂停期间游戏不走格：键盘钩子一并摘除
        }

        void StartLoop()
        {
            if (loopRunning) return;
            loopRunning = true;
            lastTick = 0;
            CompositionTarget.Rendering += OnRendering;
        }

        void StopLoop()
        {
            if (!loopRunning) return;
            loopRunning = false;
            CompositionTarget.Rendering -= OnRendering;
            UpdateSnakeInput();   // 遮挡停帧：键盘钩子一并摘除
            ApplyHome();   // 停帧回 home 静态（确定性问题不存在；跳舞图标归位）
        }

        // ---- 帧驱动：节拍推进 → 模式函数 → 写格子变换 ----

        void OnRendering(object? sender, EventArgs e)
        {
            if (cells.Count == 0) return;
            if (SoftwareRender && (++frameSkip) % 2 == 0) return;   // 软渲染降半帧率
            double now = sw.Elapsed.TotalSeconds;
            double dt = lastTick == 0 ? 0 : Math.Min(now - lastTick, 0.1);   // 首帧/长卡顿钳制
            lastTick = now;
            if (dt <= 0) return;
            double speed = Math.Clamp(Settings.Current.DesktopDanceSpeed, 0.5, 2.0);
            WritePoses(now, beatClock.Advance(dt * speed));
        }

        /// <summary>把当前拍姿势写入格子（OnRendering 帧体；暂停中重建亦用——
        /// Advance(0) 定格恢复，不推进节拍）。</summary>
        void WritePoses(double now, Tempo tempo)
        {
            EnsureHomes();
            var s = Settings.Current;
            double amp = Math.Clamp(s.DesktopDanceAmplitude, 0.5, 2.0);
            double size = Math.Clamp(s.DesktopDanceIconSize, 0.5, 1.5);
            DanceModes.Stage = (ActualWidth, ActualHeight);
            DanceModes.Amp = amp;
            var poses = mode.Step(cells.Count, tempo, mode.UsesHomes ? homes : null);

            // 幅度倍率（2026-12-10 控制组定案）：对 Pose 做相对锚点缩放——home 类锚各自
            // home，列队类锚舞台中心；位移/旋转/缩放偏移等比放大，静态值不受影响。
            // flash 拼形例外：位置是骨架本身，幅度已在 Flash 内作用于步距/下蹲/倾斜；
            // 游戏例外（§8.20/§9.28）：位置是网格坐标，幅度不参与
            if (mode.Key != "flash" && !IsGameMode)
            {
                double cx = ActualWidth / 2, cy = ActualHeight / 2;
                for (int i = 0; i < poses.Length; i++)
                {
                    var anchor = mode.UsesHomes && i < homes.Length ? homes[i] : new PointD(cx, cy);
                    var p = poses[i];
                    p.Pos = new PointD(
                        anchor.X + (p.Pos.X - anchor.X) * amp,
                        anchor.Y + (p.Pos.Y - anchor.Y) * amp);
                    p.RotDeg *= amp;
                    p.Scale = 1 + (p.Scale - 1) * amp;
                    poses[i] = p;
                }
            }

            double stageH = Math.Max(ActualHeight, 1);
            bool isFigure = mode.Key == "flash";
            bool isGame = IsGameMode;

            // 入场插值（§8.17/§8.18）：渲染时钟计（不受暂停/速度影响），1.2s ease-out quint
            // + 按离重心距离错落 0~0.3s 起步；目标位每帧随动作更新，淡入=各自身程前 35%
            if (entranceStart >= 0)
            {
                double et = now - entranceStart;
                if (et >= EntranceDur + EntranceStagger) { entranceStart = -1; }
                else
                {
                    for (int i = 0; i < poses.Length && i < entranceFrom.Length; i++)
                    {
                        var p = poses[i];
                        double delay = i < entranceDelay.Length ? entranceDelay[i] : 0;
                        double ti = Math.Clamp((et - delay) / EntranceDur, 0, 1);
                        if (ti <= 0) { p.Alpha = 0; poses[i] = p; continue; }
                        double ease = 1 - (1 - ti) * (1 - ti) * (1 - ti) * (1 - ti) * (1 - ti);
                        double fade = Math.Clamp(ti / 0.35, 0, 1);
                        var f = entranceFrom[i];
                        p.Pos = new PointD(f.X + (p.Pos.X - f.X) * ease, f.Y + (p.Pos.Y - f.Y) * ease);
                        p.RotDeg *= ease;
                        p.Scale = 1 + (p.Scale - 1) * ease;
                        p.Alpha = Math.Min(p.Alpha, fade);
                        poses[i] = p;
                    }
                }
            }

            for (int i = 0; i < cells.Count && i < poses.Length; i++)
            {
                var cell = cells[i];
                var p = poses[i];
                // 2.5D 深度场（§8.12）：靠上微缩（远）靠下微放大（近）——全模式通用
                double s25 = 0.94 + 0.12 * Math.Clamp(p.Pos.Y / stageH, 0, 1);
                double sc = p.Scale * size * s25;
                // 防抖：四段变化都低于感知阈值（0.25px / 0.05° / 0.001 倍）→ 整格跳过，免无效重绘
                if (i < lastS.Length
                    && Math.Abs(sc - lastS[i]) < 0.001 && Math.Abs(p.RotDeg - lastR[i]) < 0.05
                    && Math.Abs(p.Pos.X - lastX[i]) < 0.25 && Math.Abs(p.Pos.Y - lastY[i]) < 0.25)
                    continue;
                lastS[i] = sc; lastR[i] = p.RotDeg; lastX[i] = p.Pos.X; lastY[i] = p.Pos.Y;
                // 图标大小倍率（§8.11）：编舞缩放 × 基准大小 × 2.5D 深度缩放
                cell.MotionScale.ScaleX = cell.MotionScale.ScaleY = sc;
                cell.MotionRotate.Angle = p.RotDeg;
                if (isGame)
                {
                    // 游戏图标中心对齐（§8.23）：图标在格子盒内顶部对齐（StackPanel：图标
                    // 6+IconSize+2，标签在下）——视觉中心距格心 dy=(CellHeight/2-6-IconSize/2)·s；
                    // 蛇头绕格心转 ±90°/180° 时视觉中心被甩到侧面（身体不转看不出来）。
                    // 反解旋转后的图标中心偏移 v'=(dy·sinθ, −dy·cosθ)，把「图标视觉中心」钉在 Pos
                    double rad = p.RotDeg * Math.PI / 180;
                    double dy = (LayoutCell.CellHeight / 2 - (6 + LayoutCell.IconSize / 2)) * sc;
                    cell.MotionMove.X = p.Pos.X - dy * Math.Sin(rad) - LayoutCell.CellWidth / 2;
                    cell.MotionMove.Y = p.Pos.Y + dy * Math.Cos(rad) - LayoutCell.CellHeight / 2;
                }
                else
                {
                    cell.MotionMove.X = p.Pos.X - LayoutCell.CellWidth / 2;
                    cell.MotionMove.Y = p.Pos.Y - LayoutCell.CellHeight / 2;
                }
                if (Math.Abs(p.Alpha - 1) > 0.001 || cell.TransitionOpacity != 1)
                    cell.TransitionOpacity = p.Alpha;
                // 深度遮挡（§8.12）：拼形用编舞段 z（腿后/臂前/头最前），其余按屏幕 y 排——变化才写
                int z = isFigure ? p.Z : (int)p.Pos.Y;
                if (i < lastZ.Length && lastZ[i] != z) { lastZ[i] = z; Panel.SetZIndex(cell, z); }
                // 接触阴影（§8.12）：锚在地面（home 底边 / 舞台底线），图标腾空 → 阴影收窄变淡
                // 游戏（§8.20/§9.28）：网格俯视语义无地面锚，不画阴影
                if (!isFigure && !isGame)
                {
                    double gw = LayoutCell.CellWidth * size;
                    double gy = mode.UsesHomes && i < homes.Length
                        ? homes[i].Y + LayoutCell.CellHeight * size / 2
                        : stageH * 0.92;
                    double lift = Math.Max(0, gy - (p.Pos.Y + LayoutCell.CellHeight * size / 2));
                    double wf = Math.Clamp(1 - lift / (gw * 1.2), 0.35, 1);
                    SetShadow(i, p.Pos.X, gy, wf, ShadowOpacity * wf);   // §8.17：淡化
                }
            }

            // 拼形单阴影（双脚/双踝中点，编舞回传 Ground），其余阴影隐藏
            if (isFigure)
            {
                var g = DanceModes.Ground;
                double bw = LayoutCell.CellWidth * size;
                SetShadow(0, g.X, g.Y, Math.Clamp(g.W / Math.Max(bw, 1), 0.2, 3), ShadowOpacity * (1 - 0.5 * g.Lift));
                for (int i = 1; i < shadows.Count; i++) SetShadow(i, -9999, -9999, 0.001, 0);
            }
            else if (isGame)
            {
                for (int i = 0; i < shadows.Count; i++) SetShadow(i, -9999, -9999, 0.001, 0);
            }
        }

        /// <summary>接触阴影淡度（§8.17 用户反馈去掉/淡化：0.20/0.22 → 0.07，保留极轻落地感）。</summary>
        const double ShadowOpacity = 0.07;

        /// <summary>复位到 home 静态姿势（停帧/重建时）。</summary>
        void ApplyHome()
        {
            EnsureHomes();
            double size = Math.Clamp(Settings.Current.DesktopDanceIconSize, 0.5, 1.5);
            for (int i = 0; i < cells.Count; i++)
            {
                var cell = cells[i];
                var home = i < homes.Length ? homes[i] : new PointD(0, 0);
                cell.MotionScale.ScaleX = cell.MotionScale.ScaleY = size;
                cell.MotionRotate.Angle = 0;
                cell.MotionMove.X = home.X - LayoutCell.CellWidth / 2;
                cell.MotionMove.Y = home.Y - LayoutCell.CellHeight / 2;
                cell.TransitionOpacity = cleared ? 0 : 1;
            }
            // 还原态（§8.17）：图标隐藏 = 干净桌面，阴影一并清零
            if (cleared)
            {
                for (int i = 0; i < shadows.Count; i++) SetShadow(i, -9999, -9999, 0.001, 0);
                return;
            }
            // 阴影归位（§8.12）：home 底边全尺寸；拼形放编舞 Ground（无值则舞台底线中心）
            bool isFigure = mode.Key == "flash";
            double gy0 = Math.Max(ActualHeight, 600) * 0.92;
            for (int i = 0; i < shadows.Count; i++)
            {
                if (isFigure)
                {
                    if (i == 0)
                    {
                        var g = DanceModes.Ground;
                        double bw = LayoutCell.CellWidth * size;
                        bool ok = g.W > 0;
                        SetShadow(0, ok ? g.X : Math.Max(ActualWidth, 800) / 2,
                            ok ? g.Y : gy0, ok ? Math.Clamp(g.W / Math.Max(bw, 1), 0.2, 3) : 1, ShadowOpacity);
                    }
                    else SetShadow(i, -9999, -9999, 0.001, 0);
                }
                else if (i < homes.Length)
                {
                    double gy = mode.UsesHomes ? homes[i].Y + LayoutCell.CellHeight * size / 2 : gy0;
                    SetShadow(i, homes[i].X, gy, 1, ShadowOpacity);
                }
            }
        }

        /// <summary>还原清场（§8.17）：回收拢态干净桌面——归位后整体隐藏并停帧；
        /// 取消暂停（再次开跳）经 UpdateLoop 触发入场动画重新汇聚。</summary>
        void ClearStage()
        {
            cleared = true;
            entranceStart = -1;
            Freeze();
            ApplyHome();
            for (int i = 0; i < shadows.Count; i++) SetShadow(i, -9999, -9999, 0.001, 0);
        }

        // ---- 交互：单击选中高亮 / 双击激活（桌面语境） ----

        void OnCellClick(LayoutCell c)
        {
            foreach (var other in cells) other.Apply(1, 1, true, other == c);
        }

        void FireActivate(LayoutCell c) => ActivateRequested?.Invoke(c.Entry);
    }
}
