using System;
using System.Diagnostics;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Effects;
using Microsoft.Win32;

namespace DeskHush
{
    /// <summary>
    /// 托盘飞出卡片（M6.5 固定指南）：锚定工作区右下角的小型 flyout——
    /// 无标题栏圆角卡片、失焦即关（Windows 11 托盘 flyout 规范行为）、Esc 关闭。
    /// 内容：两步指引 + 「打开任务栏设置」按钮（ms-settings:taskbar 深链直达）。
    /// 深浅色跟随系统（AppsUseLightTheme）。
    /// </summary>
    public sealed class TrayGuideWindow : Window
    {
        bool closing;

        public TrayGuideWindow()
        {
            WindowStyle = WindowStyle.None;
            ResizeMode = ResizeMode.NoResize;
            ShowInTaskbar = false;
            Topmost = true;
            ShowActivated = true;
            Width = 380;
            SizeToContent = SizeToContent.Height;   // 高度按内容、宽度固定（WidthAndHeight 与显式 Width 并存会引发布局怪象）
            Deactivated += (_, _) => CloseSafe();

            bool dark = IsDarkTheme();
            Color cardBg = dark ? Color.FromRgb(43, 43, 43) : Colors.White;
            Color textFg = dark ? Color.FromRgb(240, 240, 240) : Color.FromRgb(26, 26, 26);
            Color subFg = dark ? Color.FromRgb(170, 170, 170) : Color.FromRgb(96, 96, 96);
            Color accent = Color.FromRgb(0, 103, 192);   // Windows 强调蓝

            var stack = new StackPanel { Margin = new Thickness(20, 16, 20, 16) };

            stack.Children.Add(new TextBlock
            {
                Text = "把 DeskHush 固定到任务栏",
                FontSize = 15,
                FontWeight = FontWeights.SemiBold,
                Foreground = new SolidColorBrush(textFg),
                Margin = new Thickness(0, 0, 0, 10),
            });

            // 文案定案（2026-12-09 真机反馈）：托盘图标拖不成左侧应用按钮（任何 Windows 版本均不支持），
            // 主路径改为「固定 exe」；拖拽托盘图标仅 Win11 有效且只能落在时钟右侧托盘区，注明以免误导。
            stack.Children.Add(Step("1",
                "在资源管理器中找到 DeskHush.exe，右键选择「固定到任务栏」（或把 exe 文件直接拖到任务栏上松手）——和固定 Chrome 等应用一样。之后点击任务栏图标即启动 DeskHush；已在运行时再点击 = 呼出 / 收起启动台。",
                textFg, subFg));
            stack.Children.Add(Step("2",
                "若想让运行图标常驻右下角托盘：点任务栏右下角的 ^（隐藏图标区），按住 DeskHush 图标拖到时钟右侧的托盘区松手（仅 Windows 11，不能拖到左侧应用区）；或打开 Windows 设置 → 个性化 → 任务栏 → 其他系统托盘图标，把 DeskHush 设为「开」。",
                textFg, subFg));

            var buttons = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                HorizontalAlignment = HorizontalAlignment.Right,
                Margin = new Thickness(0, 14, 0, 0),
            };

            var openSettings = new Button
            {
                Content = "打开任务栏设置",
                Padding = new Thickness(12, 5, 12, 5),
                Background = new SolidColorBrush(accent),
                Foreground = Brushes.White,
                BorderThickness = new Thickness(0),
                Cursor = Cursors.Hand,
            };
            openSettings.Click += (_, _) =>
            {
                try
                {
                    Process.Start(new ProcessStartInfo("ms-settings:taskbar") { UseShellExecute = true });
                    CloseSafe();
                }
                catch { /* 深链失败（老系统）让用户走步骤 2 */ }
            };
            buttons.Children.Add(openSettings);

            var dismiss = new Button
            {
                Content = "知道了",
                Padding = new Thickness(12, 5, 12, 5),
                Margin = new Thickness(8, 0, 0, 0),
                Cursor = Cursors.Hand,
            };
            dismiss.Click += (_, _) => CloseSafe();
            buttons.Children.Add(dismiss);
            stack.Children.Add(buttons);

            var card = new Border
            {
                Background = new SolidColorBrush(cardBg),
                CornerRadius = new CornerRadius(10),
                BorderBrush = new SolidColorBrush(dark ? Color.FromRgb(70, 70, 70) : Color.FromRgb(210, 210, 210)),
                BorderThickness = new Thickness(1),
                Child = stack,
                Effect = new DropShadowEffect { BlurRadius = 18, ShadowDepth = 2, Opacity = 0.35 },
            };

            Content = card;

            // 锚定工作区右下角（工作区已避开任务栏，M6.5 同款语义）
            SourceInitialized += (_, _) =>
            {
                var wa = SystemParameters.WorkArea;
                Left = wa.Right - ActualWidth - 16;
                Top = wa.Bottom - ActualHeight - 16;
            };
            PreviewKeyDown += (_, e) => { if (e.Key == Key.Escape) CloseSafe(); };
        }

        /// <summary>关闭重入防护（Deactivated 与按钮 Click 可能同时触发 Close）。</summary>
        void CloseSafe()
        {
            if (closing) return;
            closing = true;
            try { Close(); } catch (Exception ex) { CrashLog.Write("TrayGuide 关闭", ex); }
        }

        static UIElement Step(string num, string text, Color fg, Color sub)
        {
            var row = new DockPanel { Margin = new Thickness(0, 0, 0, 8), LastChildFill = true };
            var badge = new Border
            {
                Width = 20,
                Height = 20,
                CornerRadius = new CornerRadius(10),
                Background = new SolidColorBrush(Color.FromRgb(0, 103, 192)),
                Child = new TextBlock
                {
                    Text = num,
                    Foreground = Brushes.White,
                    FontSize = 11,
                    TextAlignment = TextAlignment.Center,
                },
                VerticalAlignment = VerticalAlignment.Top,
                Margin = new Thickness(0, 2, 8, 0),
            };
            DockPanel.SetDock(badge, Dock.Left);
            row.Children.Add(badge);
            row.Children.Add(new TextBlock
            {
                Text = text,
                FontSize = 12.5,
                TextWrapping = TextWrapping.Wrap,
                Foreground = new SolidColorBrush(fg),
                LineHeight = 18,
            });
            return row;
        }

        /// <summary>系统深浅色（HKCU AppsUseLightTheme，0=深色）。读不到按浅色。</summary>
        static bool IsDarkTheme()
        {
            try
            {
                return Registry.GetValue(@"HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
                    "AppsUseLightTheme", 1) is int v && v == 0;
            }
            catch { return false; }
        }
    }
}
