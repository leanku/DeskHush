using System;
using System.Collections.Generic;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;

namespace DeskHush
{
    /// <summary>
    /// 启动台窗（M6.6 重构）：模糊+压暗底图 + 顶部搜索框 + 布局区。
    /// 布局区按 Settings.LayoutMode 分派 ILauncherLayout（grid/蜂窝/圆环/搁架/星球，
    /// 见 Layouts.cs）；内容按 DisplayMode 过滤（全部/仅应用/仅文件）。
    /// 单击/Enter 启动；Esc 退出。经典应用 Process.Start，UWP 走激活管理器（AUMID 即 key）。
    /// </summary>
    public sealed class LauncherView : Window
    {
        readonly int pxW, pxH;
        readonly TextBox search = new();
        TextBlock searchPlaceholder = null!;   // 搜索占位符（文本为空时显示）
        FrameworkElement organizing = null!;   // 索引中骨架屏占位（Entries 空且 IsBuilding，§8.27 方案 A）
        readonly ContentControl host = new();
        /// <summary>§9.20 W1：压暗面纱（盖在模糊底图上、内容之下）——压暗滑杆只改这里的不透明度，
        /// 不再触发全屏位图重合成（GPU 合成，零 CPU）。</summary>
        readonly System.Windows.Controls.Border dimVeil = new()
        {
            Background = System.Windows.Media.Brushes.Black,
            Opacity = 0,
        };
        ILauncherLayout? layout;
        readonly List<IndexEntry> shown = new();
        Point? blankDown;   // 布局区空白处按下位置（null = 点在格子上，非空白点击）

        /// <summary>用户请求退出启动台（Esc）。Controller 负责整体撤场。</summary>
        public event Action? ExitRequested;

        public LauncherView(int pxW, int pxH, double dipX, double dipY, double dipW, double dipH)
        {
            this.pxW = pxW;
            this.pxH = pxH;
            WindowStyle = WindowStyle.None;
            ResizeMode = ResizeMode.NoResize;
            ShowInTaskbar = false;
            ShowActivated = true;
            Topmost = true;
            WindowStartupLocation = WindowStartupLocation.Manual;
            Left = dipX;
            Top = dipY;
            Width = dipW;
            Height = dipH;

            // 模糊+压暗底图（启动台专属外观；底下收拢层是纯壁纸，两层语义分离）
            ApplyBackground();

            // 搜索栏：对齐 Mac（Panel.swift makeLauncherLayer）——240×28 圆角胶囊、字号 13、
            // 文字居中、占位符「搜索」、无放大镜图标（Mac 用 NSTextField roundedBezel，非 NSSearchField）
            // 模板重置：TextBox 默认模板自带内层边框，与外层胶囊描边叠成双框不协调——
            // 只保留文字/光标（PART_ContentHost），视觉全部由外层胶囊负责
            search.Template = new ControlTemplate(typeof(TextBox))
            {
                VisualTree = new FrameworkElementFactory(typeof(ScrollViewer), "PART_ContentHost"),
            };
            search.FocusVisualStyle = null;
            search.Background = Brushes.Transparent;
            search.BorderBrush = Brushes.Transparent;
            search.Foreground = Brushes.White;
            search.CaretBrush = Brushes.White;
            search.FontSize = 13;
            search.HorizontalAlignment = HorizontalAlignment.Stretch;
            search.HorizontalContentAlignment = HorizontalAlignment.Center;
            search.VerticalContentAlignment = VerticalAlignment.Center;
            search.Margin = new Thickness(0);

            searchPlaceholder = new TextBlock
            {
                Text = Strings.T("Launcher.Search"),
                FontSize = 13,
                Foreground = new SolidColorBrush(Color.FromArgb(140, 255, 255, 255)),
                TextAlignment = TextAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
                IsHitTestVisible = false,
            };
            var searchPill = new Border
            {
                Width = 240,
                Height = 28,
                CornerRadius = new CornerRadius(14),
                Background = new SolidColorBrush(Color.FromArgb(32, 255, 255, 255)),
                BorderBrush = new SolidColorBrush(Color.FromArgb(80, 255, 255, 255)),
                BorderThickness = new Thickness(1),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Top,
                Margin = new Thickness(0, 24, 0, 12),   // Mac topAnchor 24
                Child = new Grid(),
            };
            ((Grid)searchPill.Child).Children.Add(search);
            ((Grid)searchPill.Child).Children.Add(searchPlaceholder);

            var fill = new Grid();
            fill.Children.Add(host);
            // 骨架屏占位（§8.27 方案 A）：Entries 空且后台重建中 → 2×4 淡灰圆角方块呼吸，
            // 预告「内容即将铺满这里」、加载完零跳变；索引 Changed 后自动消失
            organizing = BuildSkeleton();
            fill.Children.Add(organizing);
            var root = new DockPanel { LastChildFill = true };
            DockPanel.SetDock(searchPill, Dock.Top);
            root.Children.Add(searchPill);
            root.Children.Add(fill);
            // §9.20 W1：面纱垫在内容 Grid 之下、Window 背景之上（Grid 子元素顺序 = 绘制顺序）
            var wrap = new System.Windows.Controls.Grid();
            wrap.Children.Add(dimVeil);
            wrap.Children.Add(root);
            Content = wrap;

            search.TextChanged += (_, _) =>
            {
                searchPlaceholder.Visibility = search.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
                Rebuild();
            };
            PreviewKeyDown += OnKey;

            // 点布局区空白收起启动台（对齐 Mac 点外部撤销；撤场走 ExitRequested → 回收拢态）：
            // 点在格子上不算空白（圆环选中/网格轻点语义不变）；位移大于阈值是拖拽不收起；
            // 布局拖拽会捕获鼠标，host 收不到 Up，天然不会误触
            host.MouseLeftButtonDown += (_, e) => blankDown = IsInsideCell(e.OriginalSource) ? null : e.GetPosition(host);
            host.MouseLeftButtonUp += (_, e) =>
            {
                if (blankDown == null) return;
                var p = e.GetPosition(host);
                var d = blankDown.Value;
                blankDown = null;
                if (Math.Abs(p.X - d.X) < 8 && Math.Abs(p.Y - d.Y) < 8) ExitRequested?.Invoke();
            };
            // 失焦即收起（对齐 Mac：点其他应用时启动台自动撤场）；
            // 但新前台是本进程（设置窗/托盘菜单/flyout）不退出——支持启动台开着时打开设置。
            // ExitLauncher 幂等，与启动/Esc 路径叠加安全。
            Deactivated += (_, _) => { if (!ForegroundIsOurs()) ExitRequested?.Invoke(); };

            // 设置改动即时生效（排列/内容/图标大小/模糊/压暗）——对齐 Mac 即改即生效；
            // 索引重建（后台重扫完成）也刷新网格
            Settings.Changed += OnSettingsChanged;
            AppIndex.Changed += OnIndexChanged;
            Closed += (_, _) => { Settings.Changed -= OnSettingsChanged; AppIndex.Changed -= OnIndexChanged; };

            // 过渡入场：首帧渲染完成（布局坐标就绪）后按设置播放（对齐 Mac Panel show 效果层）
            ContentRendered += (_, _) =>
                Transitions.Show(Settings.Current.TransitionEffect, (FrameworkElement)Content!, layout?.VisibleCells);

            Loaded += (_, _) =>
            {
                search.Focus();
                EnsureIndex();
            };
        }

        /// <summary>命中点是否在格子（LayoutCell）内部——向上走可视树判断。</summary>
        static bool IsInsideCell(object source)
        {
            for (var d = source as DependencyObject; d != null; d = VisualTreeHelper.GetParent(d))
                if (d is LayoutCell) return true;
            return false;
        }

        void ApplyBackground()
        {
            try
            {
                var s = Settings.Current;
                // §9.20 W1：Compose 只出模糊位图（压暗滑杆拖动=缓存命中零合成）；压暗画面纱
                var curtain = Wallpaper.Compose(pxW, pxH, s.BlurRadius, s.BackgroundDim);
                if (curtain.Bitmap != null)
                    Background = new ImageBrush(curtain.Bitmap) { Stretch = Stretch.Fill };
                else
                    Background = new SolidColorBrush(curtain.Fallback);
                dimVeil.Opacity = curtain.Dim;
            }
            catch { Background = SystemColors.WindowBrush; }
        }

        void OnSettingsChanged()
        {
            // 触发源可能在后台线程（重扫完成回写 schema），切回 UI 线程
            if (!Dispatcher.CheckAccess()) { Dispatcher.BeginInvoke(new Action(OnSettingsChanged)); return; }
            ApplyBackground();   // 压暗/模糊滑杆实时反馈
            EnsureLayout();      // 排列模式变化重建布局实例
            searchPlaceholder.Text = Strings.T("Launcher.Search");   // 语言切换即时生效
            Rebuild();
            UpdateOrganizing();
        }

        void OnIndexChanged()
        {
            if (!Dispatcher.CheckAccess()) { Dispatcher.BeginInvoke(new Action(OnIndexChanged)); return; }
            Rebuild();
            UpdateOrganizing();
        }

        /// <summary>索引未就绪 → 占位层可见（Entries 空且后台重建中；两者其一不满足即隐藏）。</summary>
        void UpdateOrganizing() =>
            organizing.Visibility = AppIndex.Entries.Count == 0 && AppIndex.IsBuilding
                ? Visibility.Visible : Visibility.Collapsed;

        /// <summary>骨架屏（§8.27 方案 A）：2×4 图标格（圆角方块 + 名称条），透明度呼吸 1.2s、
        /// 每格错峰 0.15s、AutoReverse 循环。半透明白在压暗/模糊壁纸上呈淡灰。</summary>
        FrameworkElement BuildSkeleton()
        {
            var grid = new System.Windows.Controls.Primitives.UniformGrid { Rows = 2, Columns = 4 };
            var storyboard = new System.Windows.Media.Animation.Storyboard();
            for (int i = 0; i < 8; i++)
            {
                var cell = new StackPanel
                {
                    Width = 96,
                    Margin = new Thickness(10, 10, 10, 10),
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center,
                    IsHitTestVisible = false,
                    Opacity = 0,
                };
                cell.Children.Add(new Border
                {
                    Width = 64,
                    Height = 64,
                    CornerRadius = new CornerRadius(16),
                    Background = new SolidColorBrush(Color.FromArgb(110, 255, 255, 255)),
                    HorizontalAlignment = HorizontalAlignment.Center,
                });
                cell.Children.Add(new Border
                {
                    Width = 48,
                    Height = 8,
                    CornerRadius = new CornerRadius(4),
                    Background = new SolidColorBrush(Color.FromArgb(80, 255, 255, 255)),
                    Margin = new Thickness(0, 10, 0, 0),
                    HorizontalAlignment = HorizontalAlignment.Center,
                });
                var anim = new System.Windows.Media.Animation.DoubleAnimation
                {
                    From = 0.35,
                    To = 0.75,
                    Duration = new Duration(TimeSpan.FromSeconds(1.2)),
                    AutoReverse = true,
                    RepeatBehavior = System.Windows.Media.Animation.RepeatBehavior.Forever,
                    BeginTime = TimeSpan.FromSeconds(i * 0.15),
                    EasingFunction = new System.Windows.Media.Animation.SineEase { EasingMode = System.Windows.Media.Animation.EasingMode.EaseInOut },
                };
                storyboard.Children.Add(anim);
                System.Windows.Media.Animation.Storyboard.SetTarget(anim, cell);
                System.Windows.Media.Animation.Storyboard.SetTargetProperty(anim, new PropertyPath("Opacity"));
                grid.Children.Add(cell);
            }
            var host = new Grid
            {
                IsHitTestVisible = false,
                Visibility = Visibility.Collapsed,
            };
            host.Children.Add(grid);
            storyboard.Begin(host, true);
            return host;
        }

        /// <summary>索引为空或 schema 过期时后台重建（首启冷路径 / 缓存语义升级），完成前网格先空、搜索框占位提示。</summary>
        void EnsureIndex()
        {
            if (AppIndex.Entries.Count > 0 && Settings.Current.IndexSchema == AppIndex.SchemaVersion) { Rebuild(); return; }
            search.Text = "";
            organizing.Visibility = Visibility.Visible;   // 冷路径：重建开始前后台即忙，先显示占位
            System.Threading.ThreadPool.QueueUserWorkItem(_ =>
            {
                try { AppIndex.Rebuild(); }
                catch { Dispatcher.BeginInvoke(new Action(() => UpdateOrganizing())); }
                // 完成后经 AppIndex.Changed 自动刷新（OnIndexChanged 已切 UI 线程）
            });
        }

        /// <summary>按当前设置构建布局（模式变化时切换实例）。</summary>
        void EnsureLayout()
        {
            string mode = LauncherModel.NormalizeLayoutMode(Settings.Current.LayoutMode);
            if (layout != null && layout.ModeName == mode) return;
            if (layout != null)
            {
                layout.ActivateRequested -= OnActivate;
                layout.Dispose();
            }
            layout = MakeLayout(mode);
            layout.ActivateRequested += OnActivate;
            host.Content = layout.Root;
        }

        /// <summary>布局工厂（启动台/桌面钉选层共用，对齐 Mac Panel/Tidy 同款工厂）。</summary>
        internal static ILauncherLayout MakeLayout(string mode) => mode switch
        {
            "honeycomb" => new HoneycombLayout(),
            "ring" => new RingLayout(),
            "shelf" => new ShelfLayout(),
            "sphere" => new SphereLayout(),
            _ => new GridLayout(),
        };

        bool closeStarted;

        /// <summary>
        /// 过渡退场：播完 Hide 动画再真关窗（对齐 Mac 整层淡出/反向动画）。
        /// 防重入：退场动画期间再次退出直接忽略（窗口即将关闭）；窗口已被外力关闭则直接补关。
        /// </summary>
        public void CloseWithTransition()
        {
            if (closeStarted) return;
            closeStarted = true;
            if (!IsLoaded)
            {
                try { Close(); } catch { /* 已关 */ }
                return;
            }
            try
            {
                Transitions.Hide(Settings.Current.TransitionEffect, (FrameworkElement)Content!, layout?.VisibleCells, () =>
                {
                    try { Close(); } catch (Exception ex) { CrashLog.Write("启动台过渡关闭", ex); }
                });
            }
            catch (Exception ex)
            {
                CrashLog.Write("启动台过渡退场", ex);
                try { Close(); } catch { }
            }
        }

        void Rebuild()
        {
            var items = LauncherModel.FilterByDisplayMode(AppIndex.Entries, Settings.Current.DisplayMode);
            if (Settings.Current.HideNoShortcutApps) items = LauncherModel.HideNoShortcut(items);
            items = LauncherModel.Filter(items, search.Text);
            shown.Clear();
            shown.AddRange(items);
            EnsureLayout();
            if (layout == null) return;
            layout.Update(shown);
            layout.FocusEntry(0);   // 星球：搜索命中转正面；其余 no-op
        }

        void OnActivate(IndexEntry e) => Launch(e);

        /// <summary>前台窗口是否属于本进程（设置窗/托盘菜单/flyout）——是则失焦不退出启动台。</summary>
        static bool ForegroundIsOurs()
        {
            try
            {
                IntPtr fg = Native.GetForegroundWindow();
                if (fg == IntPtr.Zero) return false;
                Native.GetWindowThreadProcessId(fg, out uint pid);
                return pid == (uint)Environment.ProcessId;
            }
            catch { return false; }
        }

        static readonly Dictionary<string, ImageSource> iconCache = new();

        internal static ImageSource? LoadIcon(string path, int decodePx = 128)
        {
            if (string.IsNullOrEmpty(path) || !File.Exists(path)) return null;
            if (iconCache.TryGetValue(path, out var cached)) return cached;
            try
            {
                var bmp = new System.Windows.Media.Imaging.BitmapImage();
                bmp.BeginInit();
                bmp.CacheOption = System.Windows.Media.Imaging.BitmapCacheOption.OnLoad;
                bmp.UriSource = new Uri(path);
                bmp.DecodePixelWidth = decodePx;
                bmp.EndInit();
                bmp.Freeze();
                iconCache[path] = bmp;
                return bmp;
            }
            catch { return null; }
        }

        void OnKey(object sender, KeyEventArgs e)
        {
            switch (e.Key)
            {
                case Key.Escape:
                    e.Handled = true;
                    ExitRequested?.Invoke();
                    break;
                case Key.Enter:
                    e.Handled = true;
                    layout?.ActivateSelected();
                    break;
                case Key.Left: e.Handled = true; layout?.MoveSelection(-1, 0); break;
                case Key.Right: e.Handled = true; layout?.MoveSelection(1, 0); break;
                case Key.Up: e.Handled = true; layout?.MoveSelection(0, -1); break;
                case Key.Down: e.Handled = true; layout?.MoveSelection(0, 1); break;
                case Key.PageUp: e.Handled = true; (layout as GridLayout)?.FlipPageKey(-1); break;
                case Key.PageDown: e.Handled = true; (layout as GridLayout)?.FlipPageKey(1); break;
            }
        }

        void Launch(IndexEntry e)
        {
            try
            {
                if (LauncherModel.IsUwpKey(e.Key))
                {
                    Shell.ActivateUwp(e.Key);
                }
                else if (File.Exists(e.Key) || e.Key.EndsWith(".lnk", StringComparison.OrdinalIgnoreCase))
                {
                    System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo
                    {
                        FileName = e.Key,
                        UseShellExecute = true,
                    });
                }
                else
                {
                    // key 既非 AUMID 也非存在的路径——尝试按 shell 解析名启动（部分商店/系统条目）
                    if (!Shell.ActivateUwp(e.Key))
                        System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo
                        {
                            FileName = "explorer.exe",
                            Arguments = $"shell:{e.Key}",
                            UseShellExecute = true,
                        });
                }
                ExitRequested?.Invoke();   // 启动即撤场（对齐 Mac 启动台语义）
            }
            catch
            {
                // 启动失败不撤场，保留网格让用户重试
            }
        }
    }
}
