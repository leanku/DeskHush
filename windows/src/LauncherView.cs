using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Threading;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;

namespace DeskHush
{
    /// <summary>
    /// 启动台网格窗（M6.3 首切片，tech-design §10.2）：
    /// 主屏一扇无边框可激活窗，盖在收拢遮罩之上。模糊+压暗底图（启动台专属，收拢层为纯壁纸）
    /// + 顶部搜索框（Dock 分层，不叠压网格）+ 自流式图标网格 + 键盘导航。
    /// 单击/Enter 启动；Esc 退出。经典应用 Process.Start，UWP 走激活管理器（AUMID 即 key）。
    /// 滚轮滚动翻页（滚动条隐藏）；显式分页/右键隐藏/常用度排序随 M6.3b。
    /// </summary>
    public sealed class LauncherView : Window
    {
        const double TileW = 108;      // 单格宽（DIP）
        const double TileH = 112;      // 单格高（图标 64 + 两行名，对齐 Mac 图标占比）
        const double Gap = 12;

        readonly TextBox search = new();
        readonly ScrollViewer scroll = new();
        readonly WrapPanel panel = new();
        readonly List<IndexEntry> shown = new();
        readonly List<Border> cells = new();
        int selected = -1;

        static readonly Dictionary<string, ImageSource> iconCache = new();

        /// <summary>用户请求退出启动台（Esc）。Controller 负责整体撤场。</summary>
        public event Action? ExitRequested;

        public LauncherView(int pxW, int pxH, double dipX, double dipY, double dipW, double dipH)
        {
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
            try
            {
                var s = Settings.Current;
                var curtain = Wallpaper.Compose(pxW, pxH, s.BlurRadius, s.BackgroundDim);
                if (curtain.Bitmap != null)
                    Background = new ImageBrush(curtain.Bitmap) { Stretch = Stretch.Fill };
                else
                    Background = new SolidColorBrush(curtain.Fallback);
            }
            catch { Background = SystemColors.WindowBrush; }

            // 搜索框 Dock 在顶部独立一行——网格从其下方开始，永不叠压
            search.Width = 420;
            search.Height = 34;
            search.Margin = new Thickness(0, 28, 0, 12);
            search.HorizontalAlignment = HorizontalAlignment.Center;
            search.FontSize = 15;

            panel.HorizontalAlignment = HorizontalAlignment.Center;
            panel.VerticalAlignment = VerticalAlignment.Top;
            panel.Margin = new Thickness(24, 4, 24, 24);

            scroll.Content = panel;
            scroll.VerticalScrollBarVisibility = ScrollBarVisibility.Hidden;   // 无滚动条，滚轮/键盘仍可滚
            scroll.Focusable = false;

            var root = new DockPanel { LastChildFill = true };
            DockPanel.SetDock(search, Dock.Top);
            root.Children.Add(search);
            root.Children.Add(scroll);
            Content = root;

            search.TextChanged += (_, _) => Rebuild();
            PreviewKeyDown += OnKey;
            MouseWheel += (_, e) => scroll.ScrollToVerticalOffset(scroll.VerticalOffset - e.Delta);

            Loaded += (_, _) =>
            {
                search.Focus();
                EnsureIndex();
            };
        }

        /// <summary>索引为空时后台重建（首启冷路径），完成前网格先空、搜索框占位提示。</summary>
        void EnsureIndex()
        {
            if (AppIndex.Entries.Count > 0) { Rebuild(); return; }
            search.Text = "";
            ThreadPool.QueueUserWorkItem(_ =>
            {
                try { AppIndex.Rebuild(); } catch { }
                Dispatcher.BeginInvoke(new Action(Rebuild));
            });
        }

        void Rebuild()
        {
            var items = LauncherModel.Filter(AppIndex.Entries, search.Text);
            shown.Clear();
            cells.Clear();
            panel.Children.Clear();
            selected = -1;

            foreach (var e in items)
            {
                shown.Add(e);
                panel.Children.Add(MakeCell(e));
            }
            if (shown.Count > 0) Select(0, quiet: true);
        }

        Border MakeCell(IndexEntry e)
        {
            var img = new Image { Width = 64, Height = 64, Margin = new Thickness(0, 6, 0, 2) };
            var src = LoadIcon(e.IconPath);
            if (src != null) img.Source = src;

            var text = new TextBlock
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
            stack.Children.Add(text);

            int index = shown.IndexOf(e);
            var border = new Border
            {
                Width = TileW,
                Height = TileH,
                Margin = new Thickness(Gap / 2, Gap / 2, Gap / 2, Gap / 2),
                Background = Brushes.Transparent,
                CornerRadius = new CornerRadius(8),
                Child = stack,
                Cursor = Cursors.Hand,
            };
            border.MouseLeftButtonDown += (_, _) => { Select(index); Launch(shown[index]); };
            border.MouseEnter += (_, _) => { if (selected != index) Select(index, quiet: true); };
            cells.Add(border);
            return border;
        }

        static ImageSource? LoadIcon(string path)
        {
            if (string.IsNullOrEmpty(path) || !File.Exists(path)) return null;
            if (iconCache.TryGetValue(path, out var cached)) return cached;
            try
            {
                var bmp = new System.Windows.Media.Imaging.BitmapImage();
                bmp.BeginInit();
                bmp.CacheOption = System.Windows.Media.Imaging.BitmapCacheOption.OnLoad;
                bmp.UriSource = new Uri(path);
                bmp.DecodePixelWidth = 64;
                bmp.EndInit();
                bmp.Freeze();
                iconCache[path] = bmp;
                return bmp;
            }
            catch { return null; }
        }

        void Select(int index, bool quiet = false)
        {
            if (shown.Count == 0) { selected = -1; return; }
            index = Math.Clamp(index, 0, shown.Count - 1);
            if (selected >= 0 && selected < cells.Count)
                cells[selected].Background = Brushes.Transparent;
            selected = index;
            if (!quiet)
                cells[selected].BringIntoView();
            cells[selected].Background = new SolidColorBrush(Color.FromArgb(70, 255, 255, 255));
        }

        void OnKey(object sender, KeyEventArgs e)
        {
            int cols = LauncherModel.Columns(ActualWidth - 48 - 24, TileW, Gap);
            switch (e.Key)
            {
                case Key.Escape:
                    e.Handled = true;
                    ExitRequested?.Invoke();
                    break;
                case Key.Enter:
                    e.Handled = true;
                    if (selected >= 0 && selected < shown.Count) Launch(shown[selected]);
                    break;
                case Key.Left: e.Handled = true; Select(selected - 1); break;
                case Key.Right: e.Handled = true; Select(selected + 1); break;
                case Key.Up: e.Handled = true; Select(selected - cols); break;
                case Key.Down: e.Handled = true; Select(selected + cols); break;
                case Key.PageUp: e.Handled = true; scroll.PageUp(); break;
                case Key.PageDown: e.Handled = true; scroll.PageDown(); break;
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
