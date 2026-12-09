using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;

namespace DeskHush
{
    /// <summary>
    /// 设置窗口（M6.4 首切片，tech-design §10.2）：纯代码构建（与工程无 XAML 风格一致）。
    /// 三组：通用（开机启动/启动时收拢）· 启动台（压暗滑杆/模糊强度/重新扫描）· 快捷键（两枚热键录制）。
    /// 所有改动即时保存即时生效（对齐 Mac，无"确定/应用"）。
    /// </summary>
    public sealed class SettingsWindow : Window
    {
        /// <summary>热键被修改（含键码或修饰键）。Program 侧重注册全局热键。</summary>
        public event Action? HotkeysChanged;

        HotkeyBox launcherKeyBox = null!;
        HotkeyBox tidyKeyBox = null!;

        public SettingsWindow()
        {
            Title = "DeskHush 设置";
            Width = 500;
            // 高度自适应内容（M6.6 加了内容/排列/图标大小/索引/名称开关 5 行后 480 已装不下，
            // 滑杆行会被滚动视口底边截断成"半截滑块"）；固定 Width + SizeToContent=Height 安全组合
            SizeToContent = SizeToContent.Height;
            MinHeight = 420;
            ResizeMode = ResizeMode.CanMinimize;
            WindowStartupLocation = WindowStartupLocation.CenterScreen;
            ShowInTaskbar = false;
            Topmost = true;   // 收拢/启动台态从托盘打开时压在遮罩之上（对齐 Mac：设置窗 level 高于壁纸层）

            var s = Settings.Current;

            var root = new StackPanel { Margin = new Thickness(28, 20, 28, 20) };

            // ---- 通用 ----
            root.Children.Add(Section("通用"));
            var autostart = new CheckBox { Content = "开机启动（当前用户登录项）", IsChecked = AutoStart.IsEnabled(), Margin = RowMargin };
            autostart.Checked += (_, _) => Safe(() => AutoStart.SetEnabled(true));
            autostart.Unchecked += (_, _) => Safe(() => AutoStart.SetEnabled(false));
            root.Children.Add(autostart);
            var tidyLaunch = new CheckBox { Content = "启动时直接进入收拢态", IsChecked = s.TidyOnLaunch, Margin = RowMargin };
            tidyLaunch.Checked += (_, _) => Save(x => x.TidyOnLaunch = true);
            tidyLaunch.Unchecked += (_, _) => Save(x => x.TidyOnLaunch = false);
            root.Children.Add(tidyLaunch);

            // ---- 启动台 ----
            root.Children.Add(Section("启动台"));

            var displayMode = new ComboBox { MinWidth = 120 };
            foreach (var (label, val) in new[] { ("全部", "all"), ("仅应用", "appsOnly"), ("仅文件", "filesOnly") })
                displayMode.Items.Add(new ComboBoxItem { Content = label, Tag = val });
            displayMode.SelectedIndex = s.DisplayMode switch { "appsOnly" => 1, "filesOnly" => 2, _ => 0 };
            displayMode.SelectionChanged += (_, _) =>
                Save(x => x.DisplayMode = (string)((ComboBoxItem)displayMode.SelectedItem).Tag!);
            root.Children.Add(Field("内容", displayMode));

            var hideNoLnk = new CheckBox { Content = "隐藏无快捷方式的应用", IsChecked = s.HideNoShortcutApps, Margin = RowMargin };
            hideNoLnk.Checked += (_, _) => { Save(x => x.HideNoShortcutApps = true); ReindexIfLegacy(); };
            hideNoLnk.Unchecked += (_, _) => Save(x => x.HideNoShortcutApps = false);
            root.Children.Add(hideNoLnk);

            var showNames = new CheckBox { Content = "显示应用名称", IsChecked = s.ShowAppNames, Margin = RowMargin };
            showNames.Checked += (_, _) => Save(x => x.ShowAppNames = true);
            showNames.Unchecked += (_, _) => Save(x => x.ShowAppNames = false);
            root.Children.Add(showNames);

            var layoutMode = new ComboBox { MinWidth = 120 };
            foreach (var (label, val) in new[]
            {
                ("网格", "grid"), ("蜂窝", "honeycomb"), ("圆环", "ring"), ("搁架", "shelf"), ("星球", "sphere"),
            })
                layoutMode.Items.Add(new ComboBoxItem { Content = label, Tag = val });
            layoutMode.SelectedIndex = LauncherModel.NormalizeLayoutMode(s.LayoutMode) switch
            {
                "honeycomb" => 1, "ring" => 2, "shelf" => 3, "sphere" => 4, _ => 0,
            };
            layoutMode.SelectionChanged += (_, _) =>
                Save(x => x.LayoutMode = (string)((ComboBoxItem)layoutMode.SelectedItem).Tag!);
            root.Children.Add(Field("排列", layoutMode));

            var transition = new ComboBox { MinWidth = 120 };
            foreach (var (label, val) in new[] { ("面纱", "veil"), ("纵深", "zoom"), ("折叠", "blinds"), ("屏息", "hush") })
                transition.Items.Add(new ComboBoxItem { Content = label, Tag = val });
            transition.SelectedIndex = Transitions.Normalize(s.TransitionEffect) switch
            {
                "zoom" => 1, "blinds" => 2, "hush" => 3, _ => 0,
            };
            transition.SelectionChanged += (_, _) =>
                Save(x => x.TransitionEffect = (string)((ComboBoxItem)transition.SelectedItem).Tag!);
            root.Children.Add(Field("过渡", transition));

            var iconSize = new ComboBox { MinWidth = 120 };
            foreach (var (label, val) in new[] { ("小", "small"), ("中", "medium"), ("大", "large") })
                iconSize.Items.Add(new ComboBoxItem { Content = label, Tag = val });
            iconSize.SelectedIndex = s.IconSize switch { "small" => 0, "large" => 2, _ => 1 };
            iconSize.SelectionChanged += (_, _) =>
                Save(x => x.IconSize = (string)((ComboBoxItem)iconSize.SelectedItem).Tag!);
            root.Children.Add(Field("图标大小", iconSize));

            var dimRow = new Grid { Margin = RowMargin };
            dimRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            dimRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var dim = new Slider
            {
                Minimum = 0,
                Maximum = 0.40,
                Value = s.BackgroundDim,
                TickFrequency = 0.05,
                IsSnapToTickEnabled = true,
                IsMoveToPointEnabled = true,   // 点轨道直接跳到该位置（默认只能拖滑块）
                MinWidth = 160,
                VerticalAlignment = VerticalAlignment.Center,
            };
            var dimLabel = new TextBlock { Text = Math.Round(s.BackgroundDim * 100) + "%", VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 0, 0, 0), MinWidth = 38 };
            dim.ValueChanged += (_, _) =>
            {
                dimLabel.Text = Math.Round(dim.Value * 100) + "%";
                Save(x => x.BackgroundDim = dim.Value, debounceSave: true);
            };
            Grid.SetColumn(dim, 0);
            Grid.SetColumn(dimLabel, 1);
            dimRow.Children.Add(dim);
            dimRow.Children.Add(dimLabel);
            root.Children.Add(Field("背景压暗", dimRow));

            var blur = new ComboBox { MinWidth = 120 };
            foreach (var (label, val) in new[] { ("轻", "light"), ("中", "medium"), ("重", "heavy") })
                blur.Items.Add(new ComboBoxItem { Content = label, Tag = val });
            blur.SelectedIndex = s.BackgroundBlur switch { "light" => 0, "heavy" => 2, _ => 1 };
            blur.SelectionChanged += (_, _) =>
                Save(x => x.BackgroundBlur = (string)((ComboBoxItem)blur.SelectedItem).Tag!);
            root.Children.Add(Field("背景模糊", blur));

            var rescan = new Button { Content = "重新扫描应用与图标", Padding = new Thickness(10, 4, 10, 4) };
            rescan.Click += (_, _) =>
            {
                rescan.IsEnabled = false;
                rescan.Content = "扫描中…";
                new System.Threading.Thread(() =>
                {
                    try { AppIndex.Rebuild(); } catch { }
                    Dispatcher.BeginInvoke(new Action(() =>
                    {
                        rescan.IsEnabled = true;
                        rescan.Content = "重新扫描应用与图标";
                    }));
                }) { IsBackground = true }.Start();
            };
            root.Children.Add(Field("索引", rescan));

            // ---- 桌面（钉选层，对齐 Mac desktopShelf* 四项） ----
            root.Children.Add(Section("桌面"));
            var shelfEnabled = new CheckBox { Content = "收拢时显示钉选条目", IsChecked = s.DesktopShelfEnabled, Margin = RowMargin };
            shelfEnabled.Checked += (_, _) => Save(x => x.DesktopShelfEnabled = true);
            shelfEnabled.Unchecked += (_, _) => Save(x => x.DesktopShelfEnabled = false);
            root.Children.Add(shelfEnabled);

            var shelfLayout = new ComboBox { MinWidth = 120 };
            foreach (var (label, val) in new[]
            {
                ("跟随启动台", "follow"), ("网格", "grid"), ("蜂窝", "honeycomb"), ("圆环", "ring"), ("搁架", "shelf"), ("星球", "sphere"),
            })
                shelfLayout.Items.Add(new ComboBoxItem { Content = label, Tag = val });
            shelfLayout.SelectedIndex = s.DesktopShelfLayout switch
            {
                "grid" => 1, "honeycomb" => 2, "ring" => 3, "shelf" => 4, "sphere" => 5, _ => 0,
            };
            shelfLayout.SelectionChanged += (_, _) =>
                Save(x => x.DesktopShelfLayout = (string)((ComboBoxItem)shelfLayout.SelectedItem).Tag!);
            root.Children.Add(Field("桌面排列", shelfLayout));

            var shelfLabels = new CheckBox { Content = "显示名称标签", IsChecked = s.DesktopShelfLabels, Margin = RowMargin };
            shelfLabels.Checked += (_, _) => Save(x => x.DesktopShelfLabels = true);
            shelfLabels.Unchecked += (_, _) => Save(x => x.DesktopShelfLabels = false);
            root.Children.Add(shelfLabels);

            var shelfShowAll = new CheckBox { Content = "显示全部应用与文件（免逐个钉选）", IsChecked = s.DesktopShelfShowAll, Margin = RowMargin };
            shelfShowAll.Checked += (_, _) => Save(x => x.DesktopShelfShowAll = true);
            shelfShowAll.Unchecked += (_, _) => Save(x => x.DesktopShelfShowAll = false);
            root.Children.Add(shelfShowAll);

            // 桌面动效（Mac desktopMotion* 两项）：呼吸漂浮 + 鼠标扰动，默认关
            var motionEnabled = new CheckBox { Content = "桌面动效（呼吸漂浮 / 鼠标扰动）", IsChecked = s.DesktopMotionEnabled, Margin = RowMargin };
            motionEnabled.Checked += (_, _) => Save(x => x.DesktopMotionEnabled = true);
            motionEnabled.Unchecked += (_, _) => Save(x => x.DesktopMotionEnabled = false);
            root.Children.Add(motionEnabled);

            var motionIntensity = new ComboBox { MinWidth = 120 };
            foreach (var (label, val) in new[] { ("轻", "light"), ("中", "medium"), ("强", "strong") })
                motionIntensity.Items.Add(new ComboBoxItem { Content = label, Tag = val });
            motionIntensity.SelectedIndex = s.DesktopMotionIntensity switch
            {
                "light" => 0, "strong" => 2, _ => 1,
            };
            motionIntensity.SelectionChanged += (_, _) =>
                Save(x => x.DesktopMotionIntensity = (string)((ComboBoxItem)motionIntensity.SelectedItem).Tag!);
            root.Children.Add(Field("动效强度", motionIntensity));

            // ---- 快捷键 ----
            root.Children.Add(Section("快捷键"));
            launcherKeyBox = new HotkeyBox(s.LauncherKeyCode, s.LauncherModifiers);
            launcherKeyBox.Committed += () => Save(x =>
            {
                x.LauncherKeyCode = launcherKeyBox.KeyCode;
                x.LauncherModifiers = launcherKeyBox.Modifiers;
                HotkeysChanged?.Invoke();
            });
            root.Children.Add(Field("启动台热键", launcherKeyBox));

            tidyKeyBox = new HotkeyBox(s.TidyKeyCode, s.TidyModifiers);
            tidyKeyBox.Committed += () => Save(x =>
            {
                x.TidyKeyCode = tidyKeyBox.KeyCode;
                x.TidyModifiers = tidyKeyBox.Modifiers;
                HotkeysChanged?.Invoke();
            });
            root.Children.Add(Field("收拢热键", tidyKeyBox));

            var note = new TextBlock
            {
                Text = "所有改动即时保存生效；点击热键框后按下新组合键完成录制，Esc 取消。",
                FontSize = 11,
                Foreground = Brushes.Gray,
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 14, 0, 0),
            };
            root.Children.Add(note);

            Content = new ScrollViewer { Content = root, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        }

        static Thickness RowMargin => new(0, 0, 0, 12);

        /// <summary>防抖保存（滑杆拖动高频触发）：先改内存，落盘可延迟合并。</summary>
        DispatcherTimer? debounce;
        /// <summary>勾选「隐藏无快捷方式」时：旧 schema 索引无统一标记，后台强制重扫
        /// （完成后 AppIndex.Changed → 启动台自动刷新；重扫内部会把索引 schema 升到当前版本）。</summary>
        void ReindexIfLegacy()
        {
            if (Settings.Current.IndexSchema == AppIndex.SchemaVersion) return;
            new System.Threading.Thread(() => { try { AppIndex.Rebuild(); } catch { } }) { IsBackground = true }.Start();
        }

        void Save(Action<SettingsSchema> mutate, bool debounceSave = false)        {
            mutate(Settings.Current);
            if (!debounceSave) { Settings.Save(Settings.Current); return; }
            if (debounce == null)
            {
                debounce = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(300) };
                debounce.Tick += (_, _) => { debounce!.Stop(); Settings.Save(Settings.Current); };
            }
            debounce.Stop();
            debounce.Start();
        }

        static void Safe(Action a) { try { a(); } catch { } }

        static TextBlock Section(string text) => new()
        {
            Text = text,
            FontSize = 12,
            FontWeight = FontWeights.Bold,
            Foreground = Brushes.DimGray,
            Margin = new Thickness(0, 4, 0, 8),
        };

        static DockPanel Field(string label, FrameworkElement control)
        {
            var panel = new DockPanel { Margin = RowMargin, LastChildFill = false };
            var l = new TextBlock { Text = label, VerticalAlignment = VerticalAlignment.Center, MinWidth = 90 };
            DockPanel.SetDock(l, Dock.Left);
            panel.Children.Add(l);
            panel.Children.Add(control);
            return panel;
        }

        /// <summary>
        /// 热键录制框：单击进入录制态，PreviewKeyDown 捕获修饰键+主键，Esc 取消，失焦还原。
        /// 校验：必须含修饰键且主键不是纯修饰键（对齐 Mac RecordKeyView 规则）。
        /// </summary>
        public sealed class HotkeyBox : Border
        {
            readonly TextBlock text = new() { TextAlignment = TextAlignment.Center };
            public int KeyCode { get; private set; }
            public int Modifiers { get; private set; }

            /// <summary>录制成功提交（键位已更新）。</summary>
            public event Action? Committed;

            bool recording;

            public HotkeyBox(int keyCode, int modifiers)
            {
                KeyCode = keyCode;
                Modifiers = modifiers;
                Child = text;
                MinWidth = 170;
                Padding = new Thickness(8, 5, 8, 5);
                CornerRadius = new CornerRadius(4);
                Background = new SolidColorBrush(Color.FromRgb(245, 245, 245));
                BorderBrush = Brushes.Gray;
                BorderThickness = new Thickness(1);
                Cursor = Cursors.Hand;
                Focusable = false;
                Refresh();
                MouseLeftButtonDown += (_, _) =>
                {
                    recording = true;
                    Focusable = true;
                    Focus();
                    text.Text = "按下新组合键…";
                    text.Foreground = Brushes.Gray;
                };
                LostKeyboardFocus += (_, _) => { recording = false; Focusable = false; Refresh(); };
                PreviewKeyDown += OnKey;
            }

            void OnKey(object sender, KeyEventArgs e)
            {
                if (!recording) return;
                e.Handled = true;
                if (e.Key == Key.Escape) { recording = false; Focusable = false; Refresh(); return; }

                Key key = e.Key == Key.System ? e.SystemKey : e.Key;
                int mods = ((Keyboard.Modifiers & ModifierKeys.Control) != 0 ? (int)Native.MOD_CONTROL : 0)
                         | ((Keyboard.Modifiers & ModifierKeys.Alt) != 0 ? (int)Native.MOD_ALT : 0)
                         | ((Keyboard.Modifiers & ModifierKeys.Shift) != 0 ? (int)Native.MOD_SHIFT : 0)
                         | ((Keyboard.Modifiers & ModifierKeys.Windows) != 0 ? (int)Native.MOD_WIN : 0);
                int code = KeyInterop.VirtualKeyFromKey(key);

                // 纯修饰键/无修饰键拒绝（与 Mac 一致）
                if (key is Key.LeftCtrl or Key.RightCtrl or Key.LeftAlt or Key.RightAlt
                    or Key.LeftShift or Key.RightShift or Key.LWin or Key.RWin) return;
                if (mods == 0) { text.Text = "需含 Ctrl/Alt/Shift/Win 修饰键"; text.Foreground = Brushes.OrangeRed; return; }

                KeyCode = code;
                Modifiers = mods;
                recording = false;
                Focusable = false;
                Refresh();
                Committed?.Invoke();
            }

            void Refresh() => text.Text = Describe(KeyCode, Modifiers);

            /// <summary>键位描述（自检可断言的纯函数）。</summary>
            public static string Describe(int code, int mods)
            {
                int mCtrl = (int)Native.MOD_CONTROL, mAlt = (int)Native.MOD_ALT;
                int mShift = (int)Native.MOD_SHIFT, mWin = (int)Native.MOD_WIN;
                string m = "";
                if ((mods & mCtrl) != 0) m += "Ctrl+";
                if ((mods & mAlt) != 0) m += "Alt+";
                if ((mods & mShift) != 0) m += "Shift+";
                if ((mods & mWin) != 0) m += "Win+";
                string k = code switch
                {
                    0x20 => "Space",
                    _ => ((Key)KeyInterop.KeyFromVirtualKey(code)).ToString(),
                };
                return m + k;
            }
        }
    }
}
