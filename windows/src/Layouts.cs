using System;
using System.Collections.Generic;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;

namespace DeskHush
{
    /// <summary>
    /// 启动台布局层（M6.6 第一片，对齐 Mac Layout.swift §8.1）。
    /// 统一 ILauncherLayout 接口：grid（WrapPanel 自流）+ 蜂窝/圆环/搁架/星球四种
    /// Canvas 自由布局；几何与动画常数照抄 Mac 实现。
    /// 格子统一 LayoutCell（图标 + 名称，RenderTransform 缩放整格）；
    /// 自由布局动画驱动 CompositionTarget.Rendering（Step 内自查目标差，稳态不重排）。
    /// 常用度排序随 usage 存储 defer，暂用索引原序。
    /// </summary>
    public interface ILauncherLayout : IDisposable
    {
        string ModeName { get; }
        FrameworkElement Root { get; }
        void Update(List<IndexEntry> entries);
        void MoveSelection(int dx, int dy);
        void ActivateSelected();
        /// <summary>搜索命中转正面（星球专用；其余 no-op）。</summary>
        void FocusEntry(int index);
        /// <summary>当前可见格子（过渡效果的作用对象；网格 = 当前页）。</summary>
        IReadOnlyList<FrameworkElement> VisibleCells { get; }
        /// <summary>桌面钉选语境：单击只选中、双击才激活（对齐 Mac cellContext desktop）。</summary>
        bool DesktopContext { get; set; }
        /// <summary>桌面层名称标签开关（desktopShelfLabels，独立于启动台 ShowAppNames）。</summary>
        bool DesktopShowLabels { get; set; }
        event Action<IndexEntry>? ActivateRequested;
    }

    /// <summary>
    /// 统一格子：图标 + 名称，尺寸跟随图标档位设置（Mac 公式：cellW=icon+78 / cellH=icon+88），
    /// 缩放用 RenderTransform（不触发布局）。
    /// </summary>
    public sealed class LayoutCell : Border
    {
        public static double IconSize => Settings.Current.LauncherIconSize;
        public static double CellWidth => IconSize + 78;
        public static double CellHeight => IconSize + 88;

        static readonly Brush SelectedBg = new SolidColorBrush(Color.FromArgb(110, 255, 255, 255));
        static readonly Brush SelectedBorder = new SolidColorBrush(Color.FromArgb(150, 255, 255, 255));
        public readonly IndexEntry Entry;
        public readonly TextBlock Label;

        public LayoutCell(IndexEntry e, Action<LayoutCell> clicked)
        {
            Entry = e;
            Width = CellWidth;
            Height = CellHeight;
            CornerRadius = new CornerRadius(8);
            Background = Brushes.Transparent;
            Cursor = Cursors.Hand;
            RenderTransformOrigin = new Point(0.5, 0.5);

            // 变换合成：layoutScale 由 Apply()（布局/选中态）驱动，transScale/transMove 由过渡效果
            // （Transitions.cs）驱动，互不覆盖——蜂窝/圆环/搁架 Step() 每帧调 Apply，过渡动画
            // 若直接写 RenderTransform 会被布局覆写打架
            layoutScale = new ScaleTransform(1, 1);
            transScale = new ScaleTransform(1, 1);
            transMove = new TranslateTransform();
            motionScale = new ScaleTransform(1, 1);
            motionRotate = new RotateTransform(0);
            motionMove = new TranslateTransform();
            // 顺序即复合顺序：缩放/旋转绕格子中心（RenderTransformOrigin 0.5,0.5），最后平移
            RenderTransform = new TransformGroup { Children = { layoutScale, transScale, transMove, motionScale, motionRotate, motionMove } };

            var img = new Image
            {
                Width = IconSize,
                Height = IconSize,
                Margin = new Thickness(0, 6, 0, 2),
                Source = LauncherView.LoadIcon(e.IconPath, 128),
            };
            Label = new TextBlock
            {
                Text = e.Name,
                FontSize = 12,
                Foreground = Brushes.White,
                TextAlignment = TextAlignment.Center,
                TextTrimming = TextTrimming.CharacterEllipsis,
                TextWrapping = TextWrapping.Wrap,
                MaxHeight = 28,
            };
            var stack = new StackPanel();
            stack.Children.Add(img);
            stack.Children.Add(Label);
            Child = stack;

            // 点击触发时机：Down 即触发（默认，蜂窝 pendingTap 机制依赖）或 Up 且位移小于系统拖拽阈值
            // （网格拖拽翻页需要——按下即启动会误触发）
            MouseLeftButtonDown += (_, e) =>
            {
                pressed = true;
                downAt = e.GetPosition(this);
                if (e.ClickCount >= 2) DoubleClicked?.Invoke(this);   // 桌面语境双击打开
                if (!ClickOnUp) clicked(this);
            };
            MouseLeftButtonUp += (_, e) =>
            {
                if (!pressed || !ClickOnUp) { pressed = false; return; }
                pressed = false;
                var p = e.GetPosition(this);
                if (Math.Abs(p.X - downAt.X) <= SystemParameters.MinimumHorizontalDragDistance
                    && Math.Abs(p.Y - downAt.Y) <= SystemParameters.MinimumVerticalDragDistance)
                    clicked(this);
            };
            MouseLeave += (_, _) => pressed = false;   // 按住拖出格子取消点击意图
        }

        /// <summary>true = 松手且位移小于拖拽阈值才触发点击（网格拖拽翻页用）；false = 按下即触发（默认）。</summary>
        public bool ClickOnUp { get; set; }
        /// <summary>桌面语境：双击事件（DesktopShelf 接线为激活；启动台不订阅）。</summary>
        public event Action<LayoutCell>? DoubleClicked;
        /// <summary>桌面钉选语境标记（由所属布局的 DesktopContext 传播，控制标签来源与点击语义）。</summary>
        public bool DesktopMode { get; set; }
        /// <summary>桌面层名称标签开关（DesktopMode=true 时生效）。</summary>
        public bool DesktopShowLabels { get; set; } = true;
        Point downAt;
        bool pressed;

        readonly ScaleTransform layoutScale, transScale;
        readonly TranslateTransform transMove;
        readonly ScaleTransform motionScale;      // 桌面呈现：编舞缩放（DanceStage 逐帧驱动）
        readonly RotateTransform motionRotate;    // 桌面呈现：编舞旋转
        readonly TranslateTransform motionMove;   // 桌面呈现：编舞位移
        double lastOpacity = 1;

        /// <summary>过渡效果专用透明度（0~1），与布局透明度相乘合成——Apply 每帧写 Opacity，
        /// 过渡若直接改 Opacity 会被缓动布局覆写。</summary>
        public static readonly DependencyProperty TransitionOpacityProperty = DependencyProperty.Register(
            nameof(TransitionOpacity), typeof(double), typeof(LayoutCell),
            new FrameworkPropertyMetadata(1.0, (d, _) => ((LayoutCell)d).UpdateOpacity()));
        public double TransitionOpacity { get => (double)GetValue(TransitionOpacityProperty); set => SetValue(TransitionOpacityProperty, value); }

        /// <summary>过渡效果专用缩放变换（Transitions 直接 BeginAnimation 其 ScaleX/Y）。</summary>
        public ScaleTransform TransitionScale => transScale;
        /// <summary>过渡效果专用平移变换（Transitions 直接 BeginAnimation 其 X/Y）。</summary>
        public TranslateTransform TransitionMove => transMove;
        /// <summary>桌面呈现专用缩放（DanceStage 逐帧写，复位写回 1）。</summary>
        public ScaleTransform MotionScale => motionScale;
        /// <summary>桌面呈现专用旋转（DanceStage 逐帧写，复位写回 0）。</summary>
        public RotateTransform MotionRotate => motionRotate;
        /// <summary>桌面呈现专用平移（编舞位移，复位写回 0）。</summary>
        public TranslateTransform MotionMove => motionMove;

        void UpdateOpacity() => Opacity = lastOpacity * TransitionOpacity;

        /// <summary>一次应用布局结果：缩放 / 透明度 / 名称可见性 / 选中态。</summary>
        public void Apply(double scale, double opacity, bool showLabel, bool selected)
        {
            layoutScale.ScaleX = scale;
            layoutScale.ScaleY = scale;
            lastOpacity = opacity;
            UpdateOpacity();
            // 名称显示 = 布局语义 + 名称开关（桌面语境读 desktopShelfLabels，启动台读 showAppNames）
            bool namesOn = DesktopMode ? DesktopShowLabels : Settings.Current.ShowAppNames;
            Label.Visibility = showLabel && namesOn ? Visibility.Visible : Visibility.Collapsed;
            Background = selected ? SelectedBg : Brushes.Transparent;
            BorderBrush = selected ? SelectedBorder : null;
            BorderThickness = selected ? new Thickness(1) : new Thickness(0);
        }

        // ---- 双击启动飞出（§8.8：图标飞向屏幕中心淡出后复位，再真正启动） ----

        /// <summary>
        /// 格子飞向宿主中心（平移 + 缩 0.3 + 淡出，0.35s easeIn）后执行 activate。
        /// 用过渡变换段（transScale/transMove/TransitionOpacity），与布局/编舞段互不冲突；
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

    /// <summary>
    /// 自由布局基类：Canvas + CompositionTarget.Rendering 帧驱动。
    /// Loaded/Unloaded 挂摘帧回调；子类 Step() 每帧自查目标差、稳态直接返回。
    /// </summary>
    public abstract class AnimLayout : Canvas, ILauncherLayout
    {
        protected readonly List<IndexEntry> Entries = new();
        protected readonly List<LayoutCell> Cells = new();
        bool ticking;
        bool pendingLayout;

        public abstract string ModeName { get; }
        public FrameworkElement Root => this;
        public IReadOnlyList<FrameworkElement> VisibleCells => Cells;
        public bool DesktopContext { get; set; }
        public bool DesktopShowLabels { get; set; } = true;
        public event Action<IndexEntry>? ActivateRequested;

        protected AnimLayout()
        {
            // Background 默认 null = 空白区不可命中测试，滚轮/拖拽只在格子上生效（事件穿透）；
            // 置透明使整个布局区接收鼠标事件（圆环滚轮/蜂窝与星球拖拽均全局生效）
            Background = Brushes.Transparent;
            ClipToBounds = true;   // 平移/球面溢出裁剪（对齐 Mac 视口裁剪）
            Loaded += (_, _) => Start();
            Unloaded += (_, _) => Stop();
            // 首次 Update 早于布局轮次（ActualWidth=0）时挂起，等本回调补排——
            // 否则稳态 Step 早退，格子永远停在默认位置（堆在左上角）
            LayoutUpdated += (_, _) =>
            {
                if (pendingLayout && ActualWidth > 1 && ActualHeight > 1)
                {
                    pendingLayout = false;
                    LayoutNow();
                }
            };
        }

        /// <summary>请求一次布局：尺寸未就绪则挂起（LayoutUpdated 补排）。</summary>
        protected void InvalidateLayout()
        {
            if (ActualWidth > 1 && ActualHeight > 1) LayoutNow();
            else pendingLayout = true;
        }

        protected void Start()
        {
            if (ticking) return;
            CompositionTarget.Rendering += OnFrame;
            ticking = true;
        }

        protected void Stop()
        {
            if (!ticking) return;
            CompositionTarget.Rendering -= OnFrame;
            ticking = false;
        }

        void OnFrame(object? sender, EventArgs e) => Step();

        /// <summary>每帧步进：缓动追赶目标，需要重排时调 LayoutCells()。</summary>
        protected abstract void Step();

        /// <summary>Update 后立即布局一次（不等下一帧——首帧出现不能空白）。</summary>
        protected abstract void LayoutNow();

        public virtual void Update(List<IndexEntry> entries)
        {
            Children.Clear();
            Cells.Clear();
            Entries.Clear();
            Entries.AddRange(entries);
            foreach (var e in Entries)
            {
                var c = new LayoutCell(e, OnCellClick);
                c.DesktopMode = DesktopContext;
                c.DesktopShowLabels = DesktopShowLabels;
                // §8.26R 真机 bug：网格布局不对每格逐帧 Apply（只有 Select 时），Label 默认可见
                // → 名称开关（desktopShelfLabels/showAppNames）从未生效，名称一直显示。
                // 创建时即按开关 gate 一次（其余视觉由 Select/逐帧 Apply 驱动）
                c.Apply(1, 1, true, false);
                c.DoubleClicked += cc => { if (DesktopContext) FireActivate(cc.Entry); };   // 桌面语境双击打开
                Cells.Add(c);
                Children.Add(c);
            }
        }

        protected abstract void OnCellClick(LayoutCell c);
        public abstract void MoveSelection(int dx, int dy);
        public abstract void ActivateSelected();
        public virtual void FocusEntry(int index) { }

        public virtual void Dispose() => Stop();

        protected void FireActivate(IndexEntry e) => ActivateRequested?.Invoke(e);
    }

    // ---------------- 网格（M6.3 迁入 + M6.6 对齐 Mac：每页 7×5 分页、页点、密度同款） ----------------

    public sealed class GridLayout : Grid, ILauncherLayout
    {
        public bool DesktopContext { get; set; }
        public bool DesktopShowLabels { get; set; } = true;

        // Mac GridView.Const：每页固定 5 行 × 7 列（对齐原生启动台密度）
        const int MaxCols = 7, MaxRows = 5;
        const double Pad = 30, MinGapX = 20, MinGapY = 16, MaxGapX = 66, MaxGapY = 44;
        const double DotSize = 8, DotPitch = 22, DotsBottomMargin = 24;

        public string ModeName => "grid";
        public FrameworkElement Root => this;
        public event Action<IndexEntry>? ActivateRequested;

        readonly ScrollViewer scroll = new()
        {
            HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Focusable = false,
        };
        readonly StackPanel pagesHost = new() { Orientation = Orientation.Horizontal };
        readonly StackPanel dotsHost = new()
        {
            Orientation = Orientation.Horizontal,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Bottom,
            Margin = new Thickness(0, 0, 0, DotsBottomMargin),
        };
        readonly List<IndexEntry> shown = new();
        readonly List<LayoutCell> cells = new();
        readonly List<System.Windows.Shapes.Ellipse> dots = new();
        int selected = -1;
        int page;

        int capacity;
        int PageCount
        {
            get
            {
                int cap = Math.Max(1, capacity);   // BuildPages 前容量未定，防除零
                return Math.Max(1, (shown.Count + cap - 1) / cap);
            }
        }

        public GridLayout()
        {
            Background = Brushes.Transparent;   // Grid 空白区可命中测试——拖拽翻页从任意空白处都能开始
            scroll.Content = pagesHost;
            Children.Add(scroll);
            Children.Add(dotsHost);
            // 首轮/呼出时视口尺寸就绪后才量得出分页几何（Loaded 早于 layout pass 的情况兜底重建）
            scroll.SizeChanged += (_, _) => BuildWhenReady();
            scroll.LayoutUpdated += (_, _) => BuildWhenReady();
            PreviewMouseWheel += (_, e) => { e.Handled = true; FlipPage(e.Delta > 0 ? -1 : 1); };
            AttachDragFlip();
        }

        // ---- 拖拽翻页（对齐 Mac 网格/触控板横滑）：live 跟手 + 松手按位移翻页/回弹 ----
        Point? dragStart;
        double dragStartOffset;
        bool dragCaptured;

        void AttachDragFlip()
        {
            MouseLeftButtonDown += (_, e) =>
            {
                if (PageCount <= 1) return;
                dragStart = e.GetPosition(this);
                dragStartOffset = scroll.HorizontalOffset;
                dragCaptured = false;
            };
            MouseMove += (_, e) =>
            {
                if (dragStart == null) return;
                double dx = e.GetPosition(this).X - dragStart.Value.X;
                if (!dragCaptured)
                {
                    if (Math.Abs(dx) < SystemParameters.MinimumHorizontalDragDistance * 2) return;
                    dragCaptured = true;
                    CaptureMouse();
                }
                scroll.ScrollToHorizontalOffset(Math.Max(0,
                    Math.Min((PageCount - 1) * Math.Max(1, scroll.ViewportWidth), dragStartOffset - dx)));
            };
            MouseLeftButtonUp += (_, e) =>
            {
                if (dragStart == null) return;
                double dx = e.GetPosition(this).X - dragStart.Value.X;
                dragStart = null;
                if (!dragCaptured) return;
                dragCaptured = false;
                ReleaseMouseCapture();
                double threshold = Math.Max(80, scroll.ViewportWidth / 3);
                if (dx < -threshold) FlipTo(page + 1);
                else if (dx > threshold) FlipTo(page - 1);
                else FlipTo(page);   // 回弹
            };
        }

        bool pendingBuild;

        void BuildWhenReady()
        {
            if (!pendingBuild || scroll.ViewportWidth <= 200 || scroll.ViewportHeight <= 200) return;
            pendingBuild = false;
            BuildPages();
            page = Math.Min(page, PageCount - 1);
            if (shown.Count > 0) Select(0, quiet: true);
        }

        /// <summary>分页几何（照抄 Mac currentGeometry：容量上限 7×5，gap 自适应向中心收拢）。</summary>
        (int cols, int rows, int cap, double gapX, double gapY, double startX, double startY) Geometry()
        {
            double icon = LayoutCell.IconSize;
            double cellW = icon + 78, cellH = icon + 88;
            double w = scroll.ViewportWidth, h = scroll.ViewportHeight;
            int cols = Math.Min(MaxCols, Math.Max(1, (int)((w - 2 * Pad + MinGapX) / (cellW + MinGapX))));
            int rows = Math.Min(MaxRows, Math.Max(1, (int)((h - 2 * Pad + MinGapY) / (cellH + MinGapY))));
            int cap = cols * rows;
            double colsSpan = cols * cellW + (cols - 1) * MinGapX;
            double gapX = Math.Min(MaxGapX, Math.Max(MinGapX, (w - 2 * Pad - colsSpan) / Math.Max(1, cols - 1)));
            double rowsSpan = rows * cellH + (rows - 1) * MinGapY;
            double gapY = Math.Min(MaxGapY, Math.Max(MinGapY, (h - 2 * Pad - rowsSpan) / Math.Max(1, rows - 1)));
            double gridW = cols * cellW + (cols - 1) * gapX;
            double gridH = rows * cellH + (rows - 1) * gapY;
            return (cols, rows, cap, gapX, gapY, (w - gridW) / 2, Math.Max(Pad, (h - gridH) / 2));
        }

        public void Update(List<IndexEntry> entries)
        {
            shown.Clear();
            cells.Clear();
            shown.AddRange(entries);
            selected = -1;
            page = 0;
            if (scroll.ViewportWidth > 200 && scroll.ViewportHeight > 200)
            {
                BuildPages();
                if (shown.Count > 0) Select(0, quiet: true);
            }
            else
            {
                pendingBuild = true;   // 视口未就绪：等 LayoutUpdated/SizeChanged 补建
            }
        }

        void BuildPages()
        {
            var g = Geometry();
            capacity = g.cap;
            pagesHost.Children.Clear();
            dotsHost.Children.Clear();
            dots.Clear();
            int pages = PageCount;
            for (int p = 0; p < pages; p++)
            {
                pagesHost.Children.Add(new Canvas
                {
                    Width = scroll.ViewportWidth,
                    Height = scroll.ViewportHeight,
                });
                var dot = new System.Windows.Shapes.Ellipse
                {
                    Width = DotSize,
                    Height = DotSize,
                    Fill = new SolidColorBrush(Color.FromArgb(160, 255, 255, 255)),
                    Margin = new Thickness(DotPitch / 2.0, 0, DotPitch / 2.0, 0),
                    Cursor = Cursors.Hand,
                };
                int pp = p;
                dot.MouseLeftButtonDown += (_, ev) => { ev.Handled = true; FlipTo(pp); };   // Handled：不冒泡为空白点击
                dots.Add(dot);
                dotsHost.Children.Add(dot);
            }
            RefreshDots();

            for (int i = 0; i < shown.Count; i++)
            {
                var canvas = (Canvas)pagesHost.Children[i / capacity];
                int idx = i % capacity;
                int col = idx % g.cols, row = idx / g.cols;
                // 闭包必须捕获本轮局部变量：for 的循环变量 i 是单一变量，
                // lambda 若直接引用 i，点击时读到的是循环结束值（= shown.Count）→ 越界崩溃（2026-12-10 真机）
                var entry = shown[i];
                int index0 = i;
                var c = new LayoutCell(entry, _ =>
                {
                    Select(index0);
                    if (!DesktopContext) ActivateRequested?.Invoke(entry);   // 桌面语境：单击只选中，双击打开
                });
                c.DesktopMode = DesktopContext;
                c.DesktopShowLabels = DesktopShowLabels;
                // §8.26R 真机 bug：网格布局不对每格逐帧 Apply（只有 Select 时），Label 默认可见
                // → 名称开关（desktopShelfLabels/showAppNames）从未生效，名称一直显示。
                // 创建时即按开关 gate 一次（其余视觉由 Select/逐帧 Apply 驱动）
                c.Apply(1, 1, true, false);
                c.DoubleClicked += _ => { if (DesktopContext) ActivateRequested?.Invoke(entry); };
                c.ClickOnUp = true;   // 配合拖拽翻页：按下即启动会误触发，松手且位移小才算点击
                c.MouseEnter += (_, _) => Select(index0, quiet: true);
                Canvas.SetLeft(c, g.startX + col * (LayoutCell.CellWidth + g.gapX));
                Canvas.SetTop(c, g.startY + row * (LayoutCell.CellHeight + g.gapY));
                canvas.Children.Add(c);
                cells.Add(c);
            }
        }

        void RefreshDots()
        {
            for (int i = 0; i < dots.Count; i++)
                dots[i].Fill = new SolidColorBrush(
                    i == page ? Color.FromArgb(235, 255, 255, 255) : Color.FromArgb(110, 255, 255, 255));
        }

        void FlipTo(int p)
        {
            page = Math.Clamp(p, 0, PageCount - 1);
            double vw = Math.Max(1, scroll.ViewportWidth);
            scroll.ScrollToHorizontalOffset(page * vw);
            RefreshDots();
        }

        void FlipPage(int delta) => FlipTo(page + delta);

        /// <summary>PageUp/PageDown 键盘翻页（LauncherView 转发）。</summary>
        public void FlipPageKey(int delta) => FlipPage(delta);

        void Select(int index, bool quiet = false)
        {
            // 视口未就绪时 BuildPages 尚未执行（SizeChanged 兜底后才建页）——cells 为空必须直接返回
            if (cells.Count == 0) { selected = -1; return; }
            index = Math.Clamp(index, 0, Math.Min(shown.Count, cells.Count) - 1);
            if (selected >= 0 && selected < cells.Count)
                cells[selected].Apply(1, 1, true, false);
            selected = index;
            int targetPage = index / Math.Max(1, capacity);
            if (!quiet && targetPage != page) FlipTo(targetPage);
            cells[selected].Apply(1, 1, true, true);
        }

        public void MoveSelection(int dx, int dy)
        {
            if (shown.Count == 0 || selected < 0) return;
            var g = Geometry();
            // 全局线性索引移动：dx 逐格、dy 跳一行（cols 格）；跨页由 Select 自动翻页
            int idx = Math.Clamp(selected + dx + dy * g.cols, 0, shown.Count - 1);
            Select(idx);
        }

        public void ActivateSelected()
        {
            if (selected >= 0 && selected < shown.Count) ActivateRequested?.Invoke(shown[selected]);
        }

        public void FocusEntry(int index)
        {
            if (shown.Count > 0) Select(index);
        }

        public IReadOnlyList<FrameworkElement> VisibleCells => cells;
        public void Dispose() { /* 无帧驱动 */ }
    }

    // ---------------- 蜂窝（Mac HoneycombView：六边形环状 + 距屏心缩放衰减 + 平移） ----------------

    public sealed class HoneycombLayout : AnimLayout
    {
        double panX, panY, targetX, targetY;   // 平移当前/目标（缓动追赶）
        Point dragStart;
        Vector panAtDragStart;
        Vector velocity;                        // 松手惯性（像素/帧）
        bool dragging;

        public override string ModeName => "honeycomb";
        double RingPitch => LayoutCell.CellHeight * 0.78;

        static int FirstOfRing(int r) => r == 0 ? 0 : 1 + 3 * r * (r - 1);

        static int RingOf(int i)
        {
            int r = 0;
            while (FirstOfRing(r + 1) <= i) r++;
            return r;
        }

        double ContentRadius
        {
            get
            {
                if (Cells.Count == 0) return 0;
                return RingOf(Cells.Count - 1) * RingPitch + LayoutCell.CellHeight / 2;
            }
        }

        double PanLimit => Math.Max(0, ContentRadius - Math.Min(ActualWidth, ActualHeight) * 0.25);

        double ClampPan(double v)
        {
            double limit = PanLimit;
            return Math.Clamp(v, -limit, limit);
        }

        protected override void OnCellClick(LayoutCell c)
        {
            // 不立即启动：按下可能是一次拖拽的开始。松手时位移小于阈值才算点击（tap）。
            // 桌面语境：单击无动作（双击打开走 LayoutCell.DoubleClicked）。
            if (DesktopContext) return;
            pendingTap = c;
        }

        LayoutCell? pendingTap;
        Point lastDragPos;

        const double TapThreshold = 8;   // DIP：小于此位移视为点击而非拖拽

        public override void Update(List<IndexEntry> entries)
        {
            base.Update(entries);
            targetX = targetY = panX = panY = 0;
            pendingTap = null;
            InvalidateLayout();
        }

        protected override void LayoutNow() => LayoutCells();

        protected override void Step()
        {
            bool dirty = false;
            if (!dragging)
            {
                // 松手惯性：速度衰减归零（Mac 0.949@120Hz 简化为 0.93/帧）
                targetX = ClampPan(targetX + velocity.X * 0.5);
                targetY = ClampPan(targetY + velocity.Y * 0.5);
                velocity *= 0.93;
                if (Math.Abs(velocity.X) < 0.05) velocity.X = 0;
                if (Math.Abs(velocity.Y) < 0.05) velocity.Y = 0;
                dirty |= velocity.X != 0 || velocity.Y != 0;
            }
            double dx = targetX - panX, dy = targetY - panY;
            if (Math.Abs(dx) > 0.5 || Math.Abs(dy) > 0.5)
            {
                panX += dx * 0.1054;
                panY += dy * 0.1054;
                dirty = true;
            }
            if (dirty) LayoutCells();
        }

        void LayoutCells()
        {
            if (ActualWidth <= 0 || ActualHeight <= 0 || Cells.Count == 0) return;
            double cx = ActualWidth / 2 + panX, cy = ActualHeight / 2 + panY;
            double vcx = ActualWidth / 2, vcy = ActualHeight / 2;
            double pitch = RingPitch, falloff = pitch * 3.4;

            for (int i = 0; i < Cells.Count; i++)
            {
                int ring = RingOf(i);
                int posInRing = i - FirstOfRing(ring);
                double angleDeg = ring == 0 ? 0 : posInRing * (360.0 / (6 * ring)) + ring * 30;
                double rad = angleDeg * Math.PI / 180;
                double radius = ring * pitch;
                double bx = cx + Math.Sin(rad) * radius;
                double by = cy - Math.Cos(rad) * radius;
                // 蜂窝效果核心：大小/透明度由到屏幕中心的实时距离决定
                double dist = Math.Sqrt((bx - vcx) * (bx - vcx) + (by - vcy) * (by - vcy));
                double scale = Math.Max(0.45, 1 - dist / falloff);
                var cell = Cells[i];
                Canvas.SetLeft(cell, bx - cell.Width * scale / 2);
                Canvas.SetTop(cell, by - cell.Height * scale / 2);
                cell.Apply(scale, Math.Max(0.45, scale), scale >= 0.7, false);
            }
        }

        public HoneycombLayout()
        {
            MouseLeftButtonDown += (_, e) =>
            {
                dragging = true;
                velocity = new Vector(0, 0);
                dragStart = e.GetPosition(this);
                lastDragPos = dragStart;
                panAtDragStart = new Vector(targetX, targetY);
                CaptureMouse();
            };
            MouseMove += (_, e) =>
            {
                if (!dragging) return;
                var p = e.GetPosition(this);
                targetX = ClampPan(panAtDragStart.X + (p.X - dragStart.X));
                targetY = ClampPan(panAtDragStart.Y + (p.Y - dragStart.Y));
                velocity = new Vector(p.X - lastDragPos.X, p.Y - lastDragPos.Y);
                lastDragPos = p;
            };
            MouseLeftButtonUp += (_, e) =>
            {
                bool wasDragging = dragging;
                dragging = false;
                ReleaseMouseCapture();
                if (!wasDragging) return;
                var p = e.GetPosition(this);
                double moved = Math.Sqrt(Math.Pow(p.X - dragStart.X, 2) + Math.Pow(p.Y - dragStart.Y, 2));
                // 位移小于阈值 = 点击意图：命中格子则启动（对齐 Mac 蜂窝点按启动语义）
                if (moved < TapThreshold && pendingTap != null) FireActivate(pendingTap.Entry);
                pendingTap = null;
            };
            MouseWheel += (_, e) => { targetY = ClampPan(targetY - e.Delta * 0.5); };
        }

        /// <summary>方向键 = 平移半屏（Mac moveSelection 同义）。</summary>
        public override void MoveSelection(int dx, int dy)
        {
            targetX = ClampPan(targetX + dx * ActualWidth * 0.25);
            targetY = ClampPan(targetY + dy * ActualHeight * 0.25);
        }

        public override void ActivateSelected() { /* 蜂窝无键盘选中，点击即启动 */ }
    }

    // ---------------- 圆环（Mac RingView：焦点放大 1.45x 转到正上方，角度缓动吸附） ----------------

    public sealed class RingLayout : AnimLayout
    {
        // 焦点入圆心（Windows 特化，2026-12-09 定案）：选中项从环上抬升飞入圆心放大展示，
        // 环旋转让空档位保持在正上方；彻底避开顶部搜索行（Mac 焦点在正上方被搜索框遮挡）。
        const double FocusScale = 1.55;      // 圆心焦点缩放
        const double RingDim = 0.55;         // 环上非焦点透明度

        int focus;
        double currentAngle, targetAngle;
        double[] lift = Array.Empty<double>();   // 每格抬升进度 0(环上)→1(圆心)

        public override string ModeName => "ring";

        double[] Angles()
        {
            int n = Math.Max(1, Entries.Count);
            var a = new double[n];
            for (int i = 0; i < n; i++) a[i] = i * 360.0 / n;
            return a;
        }

        void Align()
        {
            var angles = Angles();
            if (focus < angles.Length) targetAngle = -angles[focus];
        }

        protected override void OnCellClick(LayoutCell c)
        {
            int idx = Cells.IndexOf(c);
            if (idx < 0) return;
            if (DesktopContext) { focus = idx; Align(); return; }   // 桌面语境：单击只对焦，双击打开
            if (idx == focus && lift.Length > idx && lift[idx] > 0.8) FireActivate(c.Entry);   // 圆心项再点 = 启动
            else { focus = idx; Align(); }
        }

        public override void Update(List<IndexEntry> entries)
        {
            base.Update(entries);
            focus = 0;
            currentAngle = 0;
            lift = new double[Entries.Count];
            Align();
            InvalidateLayout();
        }

        protected override void LayoutNow() => LayoutCells();

        protected override void Step()
        {
            bool dirty = false;
            if (Math.Abs(currentAngle - targetAngle) > 0.05)
            {
                currentAngle += (targetAngle - currentAngle) * 0.2;
                dirty = true;
            }
            for (int i = 0; i < lift.Length; i++)
            {
                double t = i == focus ? 1 : 0;
                double d = t - lift[i];
                if (Math.Abs(d) > 0.004) { lift[i] += d * 0.22; dirty = true; }
            }
            if (dirty) LayoutCells();
        }

        void LayoutCells()
        {
            if (ActualWidth <= 0 || ActualHeight <= 0 || Cells.Count == 0) return;
            double cx = ActualWidth / 2, cy = ActualHeight / 2;
            double shortSide = Math.Min(ActualWidth, ActualHeight);
            // 半径自适应：条目多时按「格宽刚好排满一圈」放大半径缓解重叠，上限短边 0.34
            double rFit = Entries.Count > 0 ? Entries.Count * LayoutCell.CellWidth / (2 * Math.PI) : 0;
            double radius = Math.Min(shortSide * 0.34, Math.Max(shortSide * 0.30, rFit));
            var angles = Angles();
            for (int i = 0; i < Cells.Count; i++)
            {
                double rad = (angles[i] + currentAngle - 90) * Math.PI / 180;
                double rx = cx + Math.Cos(rad) * radius;
                double ry = cy + Math.Sin(rad) * radius;
                double l = i < lift.Length ? lift[i] : 0;
                // 抬升插值：环上位置 → 圆心；scale/透明度/标签随 l 联动
                double x = rx + (cx - rx) * l;
                double y = ry + (cy - ry) * l;
                double scale = 1 + (FocusScale - 1) * l;
                var cell = Cells[i];
                Canvas.SetLeft(cell, x - cell.Width * scale / 2);
                Canvas.SetTop(cell, y - cell.Height * scale / 2);
                cell.Apply(scale, RingDim + (1 - RingDim) * l, l > 0.5, i == focus);
            }
        }

        public RingLayout()
        {
            MouseWheel += (_, e) => { if (Math.Abs(e.Delta) > 1) Rotate(e.Delta > 0 ? -1 : 1); };
        }

        void Rotate(int delta)
        {
            if (Entries.Count == 0) return;
            focus = (focus + delta + Entries.Count) % Entries.Count;
            Align();
        }

        public override void MoveSelection(int dx, int dy)
        {
            if (dx != 0) Rotate(dx);
            if (dy != 0) Rotate(dy);
        }

        public override void ActivateSelected()
        {
            if (focus >= 0 && focus < Entries.Count) FireActivate(Entries[focus]);
        }
    }

    // ---------------- 搁架（Mac ShelfView：单行大图标横滚，聚焦项放大 1.4x） ----------------

    public sealed class ShelfLayout : AnimLayout
    {
        int focus;
        double displayIndex;   // 连续插值位置，缓动追赶 focusIndex

        public override string ModeName => "shelf";

        protected override void OnCellClick(LayoutCell c)
        {
            int idx = Cells.IndexOf(c);
            if (idx < 0) return;
            if (DesktopContext) { focus = idx; return; }   // 桌面语境：单击只对焦，双击打开
            if (idx == focus) FireActivate(c.Entry);
            else focus = idx;
        }

        public override void Update(List<IndexEntry> entries)
        {
            base.Update(entries);
            focus = 0;
            displayIndex = 0;
            InvalidateLayout();
        }

        protected override void LayoutNow() => LayoutCells();

        protected override void Step()
        {
            double diff = focus - displayIndex;
            if (Math.Abs(diff) <= 0.002) return;
            displayIndex += diff * 0.22;
            LayoutCells();
        }

        void LayoutCells()
        {
            if (ActualWidth <= 0 || ActualHeight <= 0 || Cells.Count == 0) return;
            double baseSize = LayoutCell.IconSize;          // 搁架基准图标（Mac effIconSize）
            double focusSize = baseSize * 1.4;              // 聚焦放大 1.4x
            double pitch = focusSize + 44;
            double midX = ActualWidth / 2, midY = ActualHeight / 2;
            for (int i = 0; i < Cells.Count; i++)
            {
                double d = i - displayIndex;
                double proximity = Math.Max(0, 1 - Math.Min(Math.Abs(d), 1));
                double iconSize = baseSize + (focusSize - baseSize) * proximity;
                double scale = iconSize / baseSize;
                var cell = Cells[i];
                Canvas.SetLeft(cell, midX + d * pitch - cell.Width * scale / 2);
                Canvas.SetTop(cell, midY - cell.Height * scale / 2);
                cell.Apply(scale, 0.65 + 0.35 * proximity, proximity >= 0.85, i == focus);
            }
        }

        public ShelfLayout()
        {
            MouseWheel += (_, e) => MoveFocus(e.Delta > 0 ? -1 : 1);
        }

        void MoveFocus(int delta)
        {
            if (Entries.Count == 0) return;
            focus = Math.Clamp(focus + delta, 0, Entries.Count - 1);
        }

        public override void MoveSelection(int dx, int dy)
        {
            if (dx != 0) MoveFocus(dx);
            if (dy != 0) MoveFocus(dy);
        }

        public override void ActivateSelected()
        {
            if (focus >= 0 && focus < Entries.Count) FireActivate(Entries[focus]);
        }
    }

    // ---------------- 星球（Mac SphereView：斐波那契球面 + 纯 2D 透视投影，拖拽转动） ----------------

    public sealed class SphereLayout : AnimLayout
    {
        const double PitchLimit = 72;      // 两极透视畸变，pitch 上限（度）
        const double FocusScale = 2.2;     // f = 球半径倍数
        const double MinAlpha = 0.22;      // 背面最暗
        const double CullZ = -0.45;        // 背面深处剔除
        const double BaseScale = 0.52;     // 基准 = 网格格子的 52%
        const double MaxScale = 1.3;       // 正面透视上限
        const double LabelFrontZ = 0.88;   // 足够靠前才显示名称

        double yaw, pitch, targetYaw, targetPitch, velYaw, velPitch;
        bool dragging;
        Point dragStart;
        Vector lastDelta;
        double dragAccum;
        int selected;

        public override string ModeName => "sphere";

        static double ClampedPitch(double degrees) => Math.Clamp(degrees, -PitchLimit, PitchLimit);

        /// <summary>斐波那契球面均匀布点（黄金角 137.5°）。</summary>
        static (double X, double Y, double Z) SpherePoint(int index, int n)
        {
            n = Math.Max(1, n);
            double k = (index + 0.5) / n;
            double phi = Math.Acos(1 - 2 * k);
            double theta = index * 2.399963229728653;
            double sinPhi = Math.Sin(phi);
            return (sinPhi * Math.Cos(theta), sinPhi * Math.Sin(theta), Math.Cos(phi));
        }

        protected override void OnCellClick(LayoutCell c)
        {
            int idx = Cells.IndexOf(c);
            if (idx < 0 || !c.IsVisible) return;
            if (DesktopContext) { FocusEntry(idx); return; }   // 桌面语境：单击只对焦，双击打开
            if (idx == selected) FireActivate(c.Entry);
            else FocusEntry(idx);
        }

        public override void Update(List<IndexEntry> entries)
        {
            base.Update(entries);
            yaw = pitch = targetYaw = targetPitch = velYaw = velPitch = 0;
            selected = 0;
            InvalidateLayout();
        }

        protected override void LayoutNow() => LayoutCells();

        protected override void Step()
        {
            bool dirty = false;
            if (!dragging)
            {
                // 松手惯性：角速度逐帧衰减
                targetYaw += velYaw * 0.5;
                targetPitch = ClampedPitch(targetPitch + velPitch * 0.5);
                velYaw *= 0.959;
                velPitch *= 0.959;
                if (Math.Abs(velYaw) < 0.00025) velYaw = 0;
                if (Math.Abs(velPitch) < 0.00025) velPitch = 0;
                dirty |= velYaw != 0 || velPitch != 0;
            }
            double dy = targetYaw - yaw, dp = targetPitch - pitch;
            if (Math.Abs(dy) > 0.0004 || Math.Abs(dp) > 0.0004)
            {
                yaw += dy * 0.1054;
                pitch += dp * 0.1054;
                dirty = true;
            }
            if (dirty) LayoutCells();
        }

        void LayoutCells()
        {
            if (ActualWidth <= 0 || ActualHeight <= 0 || Cells.Count == 0) return;
            double radius = Math.Min(ActualWidth, ActualHeight) * 0.33;
            double f = radius * FocusScale;
            double cx = ActualWidth / 2, cy = ActualHeight / 2;
            double yawRad = yaw * Math.PI / 180, pitchRad = pitch * Math.PI / 180;
            double cyaw = Math.Cos(yawRad), syaw = Math.Sin(yawRad);
            double cpitch = Math.Cos(pitchRad), spitch = Math.Sin(pitchRad);

            int front = -1;
            double frontZ = double.NegativeInfinity;

            for (int i = 0; i < Cells.Count; i++)
            {
                var p = SpherePoint(i, Entries.Count);
                // 先绕竖直轴 yaw，再绕水平轴 pitch
                double x1 = p.X * cyaw + p.Z * syaw;
                double z1 = -p.X * syaw + p.Z * cyaw;
                double y2 = p.Y * cpitch - z1 * spitch;
                double z2 = p.Y * spitch + z1 * cpitch;   // 正面 = +1

                var cell = Cells[i];
                if (z2 <= CullZ)
                {
                    cell.Visibility = Visibility.Collapsed;
                    continue;
                }
                cell.Visibility = Visibility.Visible;

                // 透视投影：scale = f / (f + z·radius)
                double zDepth = -z2 * radius;
                double scale = Math.Clamp(f / Math.Max(f * 0.4, f + zDepth), 0.35, MaxScale);
                double s2 = scale * BaseScale;
                Canvas.SetLeft(cell, cx + x1 * radius * scale - cell.Width * s2 / 2);
                Canvas.SetTop(cell, cy - y2 * radius * scale - cell.Height * s2 / 2);

                double t = Math.Clamp((z2 - CullZ) / (1 - CullZ), 0, 1);
                double s = t * t * (3 - 2 * t);   // smoothstep
                cell.Apply(s2, MinAlpha + (1 - MinAlpha) * s, z2 >= LabelFrontZ || i == selected, i == selected);
                Panel.SetZIndex(cell, (int)(z2 * 1000));   // 深度排序 = 遮挡层级

                if (z2 > frontZ) { frontZ = z2; front = i; }
            }
            if (front >= 0) selected = front;   // 正面最前 = 选中项
        }

        /// <summary>搜索命中：把第 index 个条目转到正面（逆解 yaw/pitch）。</summary>
        public override void FocusEntry(int index)
        {
            if (index < 0 || index >= Entries.Count) return;
            var p = SpherePoint(index, Entries.Count);
            double z1 = Math.Sqrt(p.X * p.X + p.Z * p.Z);
            double target = Math.Atan2(-p.X, p.Z) * 180 / Math.PI;
            target += 360 * Math.Round((yaw - target) / 360);   // 取离当前 yaw 最近的等价角
            targetYaw = target;
            targetPitch = ClampedPitch(Math.Atan2(p.Y, Math.Max(0.0001, z1)) * 180 / Math.PI);
            velYaw = velPitch = 0;
        }

        public SphereLayout()
        {
            MouseLeftButtonDown += (_, e) =>
            {
                dragging = false;
                dragAccum = 0;
                velYaw = velPitch = 0;
                dragStart = e.GetPosition(this);
                CaptureMouse();
            };
            MouseMove += (_, e) =>
            {
                if (Mouse.LeftButton != MouseButtonState.Pressed) return;
                var p = e.GetPosition(this);
                double dx = p.X - dragStart.X, dyp = p.Y - dragStart.Y;
                // 拖动 = 抓住球面转动（0.005 弧度/像素）
                targetYaw += dx * 0.005 * 180 / Math.PI;
                targetPitch = ClampedPitch(targetPitch - dyp * 0.005 * 180 / Math.PI);
                lastDelta = new Vector(dx, dyp);
                dragStart = p;
                dragAccum += Math.Sqrt(dx * dx + dyp * dyp);
                if (dragAccum > 4) dragging = true;
            };
            MouseLeftButtonUp += (_, _) => { dragging = false; ReleaseMouseCapture(); };
            MouseWheel += (_, e) =>
            {
                const double k = 0.004;
                targetYaw -= e.Delta * k * 180 / Math.PI;
                targetPitch = ClampedPitch(targetPitch - e.Delta * k * 180 / Math.PI);
                velYaw = velPitch = 0;
            };
        }

        public override void MoveSelection(int dx, int dy)
        {
            // 方向键 = 转动球体（转过来的图标自动成为选中项）
            targetYaw += dx * 22;
            targetPitch = ClampedPitch(targetPitch - dy * 16);
            velYaw = velPitch = 0;
        }

        public override void ActivateSelected()
        {
            if (selected >= 0 && selected < Entries.Count) FireActivate(Entries[selected]);
        }
    }
}
