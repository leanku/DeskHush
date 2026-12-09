using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Windows;
using System.Windows.Media;
using System.Windows.Threading;

namespace DeskHush
{
    /// <summary>
    /// 桌面动效引擎（Mac Motion.swift DesktopMotionEngine 平移，tech-design §8.8）。
    /// 逐帧对桌面钉选层格子施加「闲置呼吸/漂浮 + 鼠标扰动力场」，只写 LayoutCell 的
    /// motion 变换段（与布局 Apply、过渡动画三段合成，互不污染），五排列自动全部生效。
    ///
    /// 功耗状态机：active(全速 vsync) → idle(鼠标 10s 未动，30Hz 降频) →
    /// suspended(60s 未动 / 启动台或全屏窗口遮挡 / 系统减少动效 / 总开关关) → 任一恢复条件即回 active。
    /// suspended 时停止帧订阅（等价 Mac ticker invalidate），常驻功耗趋近零。
    /// </summary>
    public sealed class DesktopMotionEngine
    {
        public enum MotionState { Active, Idle, Suspended }

        /// <summary>启动台可见性探针（Controller 注入：State == Launcher 即遮挡桌面层）。</summary>
        public static Func<bool>? LauncherVisible;

        /// <summary>幅度参数（Mac motionParams 照抄）：呼吸幅度 px / 呼吸缩放 / 扰动半径 px / 扰动力 px/s²。</summary>
        public static (double amp, double breath, double radius, double force) IntensityParams(string? intensity) =>
            intensity switch
            {
                "light" => (2, 0.010, 140, 350),
                "strong" => (5, 0.025, 260, 1000),
                _ => (3, 0.015, 200, 600),   // medium（默认）
            };

        const double IdleAfter = 10;        // 鼠标空闲降频阈值（s）
        const double SuspendAfter = 60;     // 鼠标空闲暂停阈值（s）
        const double BreathPeriod = 4.0;    // 呼吸周期（s）
        const double SpringK = 30;          // 扰动弹簧回复刚度（1/s²）
        const double Damping = 6;           // 扰动阻尼（1/s）
        const double MaxOffset = 60;        // 扰动位移上限（px，防失控）

        readonly Visual? reference;                              // 鼠标/格子坐标基准（钉选层宿主）
        readonly Func<IReadOnlyList<FrameworkElement>?> cells;   // 格子提供者（布局可能重建，实时取）
        readonly Func<bool> occludedBase;                        // 遮挡判定（启动台）
        readonly Dispatcher dispatcher;                          // 构造线程（UI）——事件切线程用
        Func<Point?>? mouseProvider;                             // 鼠标位置（布局坐标；自检可注入）

        /// <summary>测试注入点：非 null 覆盖总开关读取（自检不触真实设置）。</summary>
        public bool? EnabledOverride;
        /// <summary>附加遮挡判定（遮罩窗注入：前台全屏他进程窗口覆盖本屏）。</summary>
        public Func<bool>? ExtraOcclusion;
        /// <summary>自检注入点：当前状态（正常由状态机内部维护）。</summary>
        public MotionState CurrentState => state;

        MotionState state = MotionState.Suspended;
        double idleSeconds, clock, lastTick, lastRender;
        Point? lastMouse;
        bool occludedCached;
        readonly Stopwatch sw = Stopwatch.StartNew();
        DispatcherTimer? occlusionTimer;
        bool running;

        // 扰动物理：格子 → 位移/速度（px，半隐式欧拉积分）
        readonly Dictionary<FrameworkElement, Vector> offsets = new();
        readonly Dictionary<FrameworkElement, Vector> velocities = new();

        public DesktopMotionEngine(Visual? reference, Func<IReadOnlyList<FrameworkElement>?> cells,
            Func<Point?>? mouse = null, Func<bool>? occluded = null)
        {
            this.reference = reference;
            this.cells = cells;
            mouseProvider = mouse;
            dispatcher = Dispatcher.CurrentDispatcher;
            occludedBase = occluded ?? (() => LauncherVisible?.Invoke() == true);
        }

        // ---- 生命周期（UI 线程调用） ----

        /// <summary>开始驱动（钉选层上屏时调用；重复调用无害）。</summary>
        public void Start()
        {
            Stop();
            running = true;
            CompositionTarget.Rendering += OnRendering;
            occlusionTimer = new DispatcherTimer(DispatcherPriority.Background) { Interval = TimeSpan.FromSeconds(1) };
            occlusionTimer.Tick += (_, _) =>
            {
                occludedCached = IsOccluded();
                if (state != MotionState.Suspended) Step(mouseMoved: false, dt: 1);
            };
            occlusionTimer.Start();
            Settings.Changed += OnSettingsChanged;
            Step(mouseMoved: true, dt: 0);   // 初始状态判定
        }

        /// <summary>完全停止（钉选层下屏/销毁时调用）：停帧订阅 + 复位变换。</summary>
        public void Stop()
        {
            if (running)
            {
                CompositionTarget.Rendering -= OnRendering;
                occlusionTimer?.Stop();
                occlusionTimer = null;
                Settings.Changed -= OnSettingsChanged;
                running = false;
            }
            state = MotionState.Suspended;
            ResetTransforms();
        }

        void OnSettingsChanged()
        {
            // 开关/强度变化即时重判（suspended 时帧订阅已停，靠此唤醒）；
            // 事件可能由后台线程触发，统一切构造线程（UI）
            dispatcher.BeginInvoke(new Action(() => Step(true, 0)));
        }

        // ---- 状态机（自检可直调单步；occluded 为 1s 轮询缓存） ----

        public void Step(bool mouseMoved, double dt)
        {
            if (mouseMoved) idleSeconds = 0; else idleSeconds += dt;
            bool enabled = EnabledOverride ?? Settings.Current.DesktopMotionEnabled;
            bool reduceMotion = !SystemParameters.ClientAreaAnimation;
            var next =
                !enabled || reduceMotion || occludedCached || idleSeconds >= SuspendAfter ? MotionState.Suspended :
                idleSeconds >= IdleAfter ? MotionState.Idle : MotionState.Active;
            if (next != state)
            {
                state = next;
                if (next == MotionState.Suspended) ResetTransforms();
            }
            if (state == MotionState.Active || state == MotionState.Idle) Animate(dt);
        }

        bool IsOccluded() => occludedBase() || (ExtraOcclusion?.Invoke() ?? false);

        // ---- 帧驱动（CompositionTarget.Rendering = vsync 对齐；idle 态 30Hz 节流） ----

        void OnRendering(object? sender, EventArgs e)
        {
            double now = sw.Elapsed.TotalSeconds;
            if (state == MotionState.Idle && now - lastRender < 1.0 / 30.0) return;   // 降频：跳帧
            double dt = lastTick == 0 ? 0 : Math.Min(now - lastTick, 0.1);            // 首帧/长卡顿钳制
            lastTick = now;
            lastRender = now;

            var m = ReadMouse();
            bool moved = m != null && (lastMouse == null ||
                Math.Abs(m.Value.X - lastMouse.Value.X) > 0.5 || Math.Abs(m.Value.Y - lastMouse.Value.Y) > 0.5);
            lastMouse = m;
            Step(moved, dt);
        }

        /// <summary>鼠标位置 → reference 坐标（物理像素 → DIP；窗口不可见/失败返回 null）。</summary>
        Point? ReadMouse()
        {
            if (mouseProvider != null) return mouseProvider();
            if (reference == null || !Native.GetCursorPos(out var pt)) return null;
            try { return reference.PointFromScreen(new Point(pt.X, pt.Y)); }
            catch { return null; }
        }

        // ---- 逐帧动画（呼吸漂浮 + 扰动弹簧，Mac animate() 逐行平移） ----

        void Animate(double dt)
        {
            if (dt <= 0) return;
            var cs = cells();
            if (cs == null || cs.Count == 0) return;
            clock += dt;
            var p = IntensityParams(Settings.Current.DesktopMotionIntensity);
            var mouse = ReadMouse();

            for (int i = 0; i < cs.Count; i++)
            {
                if (cs[i] is not LayoutCell cell) continue;

                // 1) 闲置呼吸/漂浮：相位错开 phase = i·0.7，周期 4s（慢速 ω·0.6 缩放分量）
                double phase = i * 0.7;
                double breathY = p.amp * Math.Sin(clock * 2 * Math.PI / BreathPeriod + phase);
                double breathScale = 1 + p.breath * Math.Sin(clock * 2 * Math.PI / BreathPeriod * 0.6 + phase);

                // 2) 鼠标扰动力场：推开 + 弹簧回位 + 阻尼（半隐式欧拉积分）
                var off = offsets.TryGetValue(cell, out var o) ? o : default;
                var vel = velocities.TryGetValue(cell, out var v) ? v : default;
                if (mouse != null && reference != null)
                {
                    try
                    {
                        var center = cell.TransformToVisual(reference)
                            .Transform(new Point(cell.ActualWidth / 2, cell.ActualHeight / 2));
                        double dx = center.X - mouse.Value.X, dy = center.Y - mouse.Value.Y;
                        double d = Math.Sqrt(dx * dx + dy * dy);
                        if (d < p.radius && d > 0.5)
                        {
                            double f = p.force * (1 - d / p.radius);
                            vel = new Vector(vel.X + dx / d * f * dt, vel.Y + dy / d * f * dt);
                        }
                    }
                    catch { /* 格子尚未布局 */ }
                }
                vel = new Vector(vel.X * (1 - Damping * dt) - off.X * SpringK * dt,
                                 vel.Y * (1 - Damping * dt) - off.Y * SpringK * dt);
                off = new Vector(
                    Math.Clamp(off.X + vel.X * dt, -MaxOffset, MaxOffset),
                    Math.Clamp(off.Y + vel.Y * dt, -MaxOffset, MaxOffset));
                offsets[cell] = off;
                velocities[cell] = vel;

                cell.MotionMove.X = off.X;
                cell.MotionMove.Y = off.Y + breathY;
                cell.MotionScale.ScaleX = cell.MotionScale.ScaleY = breathScale;
            }

            // 回收已消失格子的物理状态（布局重建后键不泄漏）
            var alive = new HashSet<FrameworkElement>(cs);
            var dead = offsets.Keys.Where(k => !alive.Contains(k)).ToList();
            foreach (var k in dead) { offsets.Remove(k); velocities.Remove(k); }
        }

        void ResetTransforms()
        {
            clock = 0;
            offsets.Clear();
            velocities.Clear();
            var cs = cells();
            if (cs == null) return;
            foreach (var c in cs)
            {
                if (c is not LayoutCell cell) continue;
                cell.MotionMove.X = 0;
                cell.MotionMove.Y = 0;
                cell.MotionScale.ScaleX = cell.MotionScale.ScaleY = 1;
            }
        }

        // ---- 双击启动飞出（§8.8：图标飞向屏幕中心淡出后复位，再真正启动） ----

        /// <summary>
        /// 格子飞向宿主中心（平移 + 缩 0.3 + 淡出，0.35s easeIn）后执行 activate。
        /// 用过渡变换段（transScale/transMove/TransitionOpacity），与 motion 段互不冲突；
        /// 格子不匹配或系统减少动效 → 直接启动（对齐 Mac guard 退化）。
        /// </summary>
        public static void FlyOut(LayoutCell? cell, FrameworkElement host, Action activate)
        {
            if (cell == null || !SystemParameters.ClientAreaAnimation) { activate(); return; }
            try
            {
                var center = cell.TransformToVisual(host)
                    .Transform(new Point(cell.ActualWidth / 2, cell.ActualHeight / 2));
                var target = new Point(host.ActualWidth / 2, host.ActualHeight / 2);
                var ease = new System.Windows.Media.Animation.CubicEase { EasingMode = System.Windows.Media.Animation.EasingMode.EaseIn };
                var dur = new System.Windows.Duration(TimeSpan.FromSeconds(0.35));

                cell.TransitionMove.BeginAnimation(System.Windows.Media.TranslateTransform.XProperty,
                    new System.Windows.Media.Animation.DoubleAnimation(target.X - center.X, dur) { EasingFunction = ease });
                cell.TransitionMove.BeginAnimation(System.Windows.Media.TranslateTransform.YProperty,
                    new System.Windows.Media.Animation.DoubleAnimation(target.Y - center.Y, dur) { EasingFunction = ease });
                cell.TransitionScale.BeginAnimation(System.Windows.Media.ScaleTransform.ScaleXProperty,
                    new System.Windows.Media.Animation.DoubleAnimation(0.3, dur) { EasingFunction = ease });
                cell.TransitionScale.BeginAnimation(System.Windows.Media.ScaleTransform.ScaleYProperty,
                    new System.Windows.Media.Animation.DoubleAnimation(0.3, dur) { EasingFunction = ease });
                cell.TransitionOpacity = 1;
                cell.BeginAnimation(LayoutCell.TransitionOpacityProperty,
                    new System.Windows.Media.Animation.DoubleAnimation(0, dur) { EasingFunction = ease });

                var done = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(360) };
                done.Tick += (_, _) =>
                {
                    done.Stop();
                    // 动画完成复位：BeginAnimation(null) 回落本地显式值，显式写回默认（防半透明残留）
                    cell.TransitionMove.BeginAnimation(System.Windows.Media.TranslateTransform.XProperty, null);
                    cell.TransitionMove.BeginAnimation(System.Windows.Media.TranslateTransform.YProperty, null);
                    cell.TransitionMove.X = 0; cell.TransitionMove.Y = 0;
                    cell.TransitionScale.BeginAnimation(System.Windows.Media.ScaleTransform.ScaleXProperty, null);
                    cell.TransitionScale.BeginAnimation(System.Windows.Media.ScaleTransform.ScaleYProperty, null);
                    cell.TransitionScale.ScaleX = cell.TransitionScale.ScaleY = 1;
                    cell.BeginAnimation(LayoutCell.TransitionOpacityProperty, null);
                    cell.TransitionOpacity = 1;
                    activate();
                };
                done.Start();
            }
            catch { activate(); }
        }
    }
}
