using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;

namespace DeskHush
{
    /// <summary>
    /// 设置窗口（M6.4 首切片，tech-design §10.2）：纯代码构建（与工程无 XAML 风格一致）。
    /// 四组卡片：通用（开机启动/启动时收拢/语言/日志目录）· 启动台 · 桌面 · 快捷键（热键录制）。
    /// 视觉（2026-12-10 优化）：卡片分组（浅灰底窗 + 白卡 + 强调色组标题）、标签左/控件右两栏对齐、
    /// 内容超高自动滚动（MaxHeight 兜底，滑杆不再截断）。
    /// 所有改动即时保存即时生效（对齐 Mac，无"确定/应用"）。
    /// 文案经 Strings 本地化（v1.0 P0）；语言切换 = BuildUI() 整体重建（免全量动态绑定）。
    /// </summary>
    public sealed class SettingsWindow : Window
    {
        /// <summary>热键被修改（含键码或修饰键）。Program 侧重注册全局热键。</summary>
        public event Action? HotkeysChanged;

        HotkeyBox launcherKeyBox = null!;
        HotkeyBox tidyKeyBox = null!;

        public SettingsWindow()
        {
            Title = Strings.T("Settings.Title");
            Width = 640;   // §8.25 左侧导航版式：左栏 172 + 内容区
            // 高度自适应内容，但不超过工作区（内容多时 ScrollViewer 出滚动条——
            // 单纯 SizeToContent 会让窗口超出屏幕把滑杆挤出可视区）
            MaxHeight = SystemParameters.WorkArea.Height - 48;
            // §8.26 固定高度（切换导航页不再变化；内容超高走 ScrollViewer），钳到工作区
            Height = Math.Min(520, SystemParameters.WorkArea.Height - 48);
            MinHeight = 320;
            ResizeMode = ResizeMode.CanMinimize;
            WindowStartupLocation = WindowStartupLocation.CenterScreen;
            ShowInTaskbar = false;
            Topmost = true;   // 收拢/启动台态从托盘打开时压在遮罩之上（对齐 Mac：设置窗 level 高于壁纸层）
            Background = new SolidColorBrush(Color.FromRgb(0xF4, 0xF5, 0xF7));
            BuildUI();
        }

        /// <summary>构建全部 UI（语言切换时整体重建，重建过程复用窗口实例）。</summary>
        void BuildUI()
        {
            var s = Settings.Current;
            // §8.25 左侧导航（Win11 设置风，取代 §8.22 顶部选项卡——TabItem 固定 Width=130，
            // 英文 Header 加窗口边距一行放不下 → TabPanel 折行乱掉）：左栏 172px 应用名+四导航项，
            // 右侧内容区按选中页切换；各卡内控件与级联/Save 逻辑零改动。
            pages = new();
            navItems = new();
            navBars = new();
            contentHost = new Grid();

            StackPanel Panel(string title, string glyph)
            {
                var p = new StackPanel { Margin = new Thickness(18, 14, 18, 16) };
                var sv = new ScrollViewer { Content = p, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
                pages!.Add((title, glyph, sv, p));
                contentHost!.Children.Add(sv);
                sv.Visibility = Visibility.Collapsed;
                return p;
            }
            var pGeneral = Panel(Strings.T("Section.General"), "\uE713");    // Segoe MDL2 Assets：设置齿轮
            var pDesktop = Panel(Strings.T("Section.Desktop"), "\uE7F8");    // 磁贴（桌面）
            var pLauncher = Panel(Strings.T("Section.Launcher"), "\uE71D");  // 全部应用（启动台）
            var pHotkeys = Panel(Strings.T("Section.Hotkeys"), "\uE765");    // 键盘
            var pAbout = Panel(Strings.T("Section.About"), "\uE946");       // 信息图标（§8.26 关于页）
            pGeneral.SetValue(TextElement.FontSizeProperty, 13.0);
            pDesktop.SetValue(TextElement.FontSizeProperty, 13.0);
            pLauncher.SetValue(TextElement.FontSizeProperty, 13.0);
            pHotkeys.SetValue(TextElement.FontSizeProperty, 13.0);

            // ---- 通用 ----
            var general = Card(pGeneral, null);
            var autostart = new CheckBox { Content = Strings.T("General.Autostart"), IsChecked = AutoStart.IsEnabled(), Margin = RowMargin };
            autostart.Checked += (_, _) => Safe(() => AutoStart.SetEnabled(true));
            autostart.Unchecked += (_, _) => Safe(() => AutoStart.SetEnabled(false));
            general.Children.Add(autostart);
            var tidyLaunch = new CheckBox { Content = Strings.T("General.TidyOnLaunch"), IsChecked = s.TidyOnLaunch, Margin = RowMargin };
            tidyLaunch.Checked += (_, _) => Save(x => x.TidyOnLaunch = true);
            tidyLaunch.Unchecked += (_, _) => Save(x => x.TidyOnLaunch = false);
            general.Children.Add(tidyLaunch);

            // 语言（auto/zh/en）：切换即时保存并整体重建本窗口
            var language = new ComboBox { MinWidth = 140 };
            foreach (var (label, val) in new[]
            {
                (Strings.T("Language.Auto"), "auto"), ("中文", "zh"), ("English", "en"),
            })
                language.Items.Add(new ComboBoxItem { Content = label, Tag = val });
            language.SelectedIndex = s.Language switch { "zh" => 1, "en" => 2, _ => 0 };
            language.SelectionChanged += (_, _) =>
            {
                Save(x => x.Language = (string)((ComboBoxItem)language.SelectedItem).Tag!);
                Title = Strings.T("Settings.Title");
                BuildUI();   // 重建取新语言文案
            };
            general.Children.Add(Field(Strings.T("General.Language"), language));

            // 日志目录（v1.0 P0）：crash.log 自助排查入口
            var logs = new Button { Content = Strings.T("General.OpenLogs"), Padding = new Thickness(10, 4, 10, 4) };
            logs.Click += (_, _) => Safe(() =>
            {
                Directory.CreateDirectory(CrashLog.LogDir);
                System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo
                {
                    FileName = "explorer.exe",
                    Arguments = $"\"{CrashLog.LogDir}\"",
                    UseShellExecute = true,
                });
            });
            general.Children.Add(Field(Strings.T("General.Logs"), logs));

            // 自检（§8.15）：独立子进程跑全量自检——进程内跑会污染全局状态
            //（Settings 被切到临时目录 / DanceStage.LauncherVisible 被临时 Controller 覆写 / 热键重复注册）
            var selfTestBtn = new Button { Content = Strings.T("General.SelfTest"), Padding = new Thickness(10, 4, 10, 4), MinWidth = 90 };
            selfTestBtn.Click += (_, _) =>
            {
                selfTestBtn.IsEnabled = false;
                selfTestBtn.Content = Strings.T("General.SelfTestRunning");
                string outDir = CrashLog.LogDir;
                string reportFile = Path.Combine(outDir, "selftest-report.txt");
                new System.Threading.Thread(() =>
                {
                    string report;
                    try
                    {
                        var psi = new System.Diagnostics.ProcessStartInfo
                        {
                            FileName = Environment.ProcessPath ?? "DeskHush.exe",
                            Arguments = "--selftest \"" + outDir + "\"",
                            UseShellExecute = false,
                            CreateNoWindow = true,
                        };
                        using var p = System.Diagnostics.Process.Start(psi);
                        p?.WaitForExit(120_000);
                    }
                    catch { /* 启动失败走下方读文件兜底 */ }
                    try { report = File.ReadAllText(reportFile); }
                    catch { report = "自检进程启动失败，未生成报告：" + reportFile; }
                    Dispatcher.BeginInvoke(new Action(() =>
                    {
                        selfTestBtn.IsEnabled = true;
                        selfTestBtn.Content = Strings.T("General.SelfTest");
                        ShowSelfTestReport(report, reportFile);
                    }));
                }) { IsBackground = true }.Start();
            };
            general.Children.Add(Field(Strings.T("General.SelfTest"), selfTestBtn));

            // 一键复原默认配置（§8.26R2）：写回全新默认 schema（Settings.Save 触发 Changed 全链刷新），
            // 热键重注册 + 设置窗整体重建（对齐语言切换的重建路径，所有控件回到默认选中值）
            var restoreBtn = new Button { Content = Strings.T("General.ResetDefaults"), Padding = new Thickness(10, 4, 10, 4), MinWidth = 90 };
            restoreBtn.Click += (_, _) =>
            {
                if (MessageBox.Show(Strings.T("General.ResetConfirm"), "DeskHush",
                    MessageBoxButton.YesNo, MessageBoxImage.Question) != MessageBoxResult.Yes) return;
                Safe(() =>
                {
                    Settings.Save(new SettingsSchema());
                    HotkeysChanged?.Invoke();
                    BuildUI();
                });
            };
            general.Children.Add(Field(Strings.T("General.ResetDefaults"), restoreBtn));

            // ---- 启动台 ----
            var launcher = Card(pLauncher, null);

            var displayMode = new ComboBox { MinWidth = 140 };
            foreach (var (label, val) in new[]
            {
                (Strings.T("DisplayMode.All"), "all"),
                (Strings.T("DisplayMode.AppsOnly"), "appsOnly"),
                (Strings.T("DisplayMode.FilesOnly"), "filesOnly"),
            })
                displayMode.Items.Add(new ComboBoxItem { Content = label, Tag = val });
            displayMode.SelectedIndex = s.DisplayMode switch { "appsOnly" => 1, "filesOnly" => 2, _ => 0 };
            displayMode.SelectionChanged += (_, _) =>
                Save(x => x.DisplayMode = (string)((ComboBoxItem)displayMode.SelectedItem).Tag!);
            launcher.Children.Add(Field(Strings.T("Launcher.Content"), displayMode));

            var hideNoLnk = new CheckBox { Content = Strings.T("Launcher.HideNoShortcut"), IsChecked = s.HideNoShortcutApps, Margin = RowMargin };
            hideNoLnk.Checked += (_, _) => { Save(x => x.HideNoShortcutApps = true); ReindexIfLegacy(); };
            hideNoLnk.Unchecked += (_, _) => Save(x => x.HideNoShortcutApps = false);
            launcher.Children.Add(hideNoLnk);

            var showNames = new CheckBox { Content = Strings.T("Launcher.ShowAppNames"), IsChecked = s.ShowAppNames, Margin = RowMargin };
            showNames.Checked += (_, _) => Save(x => x.ShowAppNames = true);
            showNames.Unchecked += (_, _) => Save(x => x.ShowAppNames = false);
            launcher.Children.Add(showNames);

            var layoutMode = new ComboBox { MinWidth = 140 };
            foreach (var (label, val) in new[]
            {
                (Strings.T("Layout.Grid"), "grid"), (Strings.T("Layout.Honeycomb"), "honeycomb"),
                (Strings.T("Layout.Ring"), "ring"), (Strings.T("Layout.Shelf"), "shelf"), (Strings.T("Layout.Sphere"), "sphere"),
            })
                layoutMode.Items.Add(new ComboBoxItem { Content = label, Tag = val });
            layoutMode.SelectedIndex = LauncherModel.NormalizeLayoutMode(s.LayoutMode) switch
            {
                "honeycomb" => 1, "ring" => 2, "shelf" => 3, "sphere" => 4, _ => 0,
            };
            layoutMode.SelectionChanged += (_, _) =>
                Save(x => x.LayoutMode = (string)((ComboBoxItem)layoutMode.SelectedItem).Tag!);
            launcher.Children.Add(Field(Strings.T("Launcher.Layout"), layoutMode));

            var transition = new ComboBox { MinWidth = 140 };
            foreach (var (label, val) in new[]
            {
                (Strings.T("Transition.Veil"), "veil"), (Strings.T("Transition.Zoom"), "zoom"),
                (Strings.T("Transition.Blinds"), "blinds"), (Strings.T("Transition.Hush"), "hush"),
            })
                transition.Items.Add(new ComboBoxItem { Content = label, Tag = val });
            transition.SelectedIndex = Transitions.Normalize(s.TransitionEffect) switch
            {
                "zoom" => 1, "blinds" => 2, "hush" => 3, _ => 0,
            };
            transition.SelectionChanged += (_, _) =>
                Save(x => x.TransitionEffect = (string)((ComboBoxItem)transition.SelectedItem).Tag!);
            launcher.Children.Add(Field(Strings.T("Launcher.Transition"), transition));

            var iconSize = new ComboBox { MinWidth = 140 };
            foreach (var (label, val) in new[]
            {
                (Strings.T("Size.Small"), "small"), (Strings.T("Size.Medium"), "medium"), (Strings.T("Size.Large"), "large"),
            })
                iconSize.Items.Add(new ComboBoxItem { Content = label, Tag = val });
            iconSize.SelectedIndex = s.IconSize switch { "small" => 0, "large" => 2, _ => 1 };
            iconSize.SelectionChanged += (_, _) =>
                Save(x => x.IconSize = (string)((ComboBoxItem)iconSize.SelectedItem).Tag!);
            launcher.Children.Add(Field(Strings.T("Launcher.IconSize"), iconSize));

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
            launcher.Children.Add(Field(Strings.T("Launcher.BackgroundDim"), dimRow));

            var blur = new ComboBox { MinWidth = 140 };
            foreach (var (label, val) in new[]
            {
                (Strings.T("Blur.Light"), "light"), (Strings.T("Blur.Medium"), "medium"), (Strings.T("Blur.Heavy"), "heavy"),
            })
                blur.Items.Add(new ComboBoxItem { Content = label, Tag = val });
            blur.SelectedIndex = s.BackgroundBlur switch { "light" => 0, "heavy" => 2, _ => 1 };
            blur.SelectionChanged += (_, _) =>
                Save(x => x.BackgroundBlur = (string)((ComboBoxItem)blur.SelectedItem).Tag!);
            launcher.Children.Add(Field(Strings.T("Launcher.BackgroundBlur"), blur));

            var rescan = new Button { Content = Strings.T("Launcher.Rescan"), Padding = new Thickness(10, 4, 10, 4) };
            rescan.Click += (_, _) =>
            {
                rescan.IsEnabled = false;
                rescan.Content = Strings.T("Launcher.Scanning");
                new System.Threading.Thread(() =>
                {
                    try { AppIndex.Rebuild(); } catch { }
                    Dispatcher.BeginInvoke(new Action(() =>
                    {
                        rescan.IsEnabled = true;
                        rescan.Content = Strings.T("Launcher.Rescan");
                    }));
                }) { IsBackground = true }.Start();
            };
            launcher.Children.Add(Field(Strings.T("Launcher.Index"), rescan));

            // ---- 桌面（钉选层） ----
            var desktop = Card(pDesktop, null);
            var shelfEnabled = new CheckBox { Content = Strings.T("Desktop.ShelfEnabled"), IsChecked = s.DesktopShelfEnabled, Margin = RowMargin };
            shelfEnabled.Checked += (_, _) => Save(x => x.DesktopShelfEnabled = true);
            shelfEnabled.Unchecked += (_, _) => Save(x => x.DesktopShelfEnabled = false);
            desktop.Children.Add(shelfEnabled);

            // §8.26R3：名称标签/显示全部紧跟钉选开关（同一主题聚在一起，末尾不显眼）
            var shelfLabels = new CheckBox { Content = Strings.T("Desktop.Labels"), IsChecked = s.DesktopShelfLabels, Margin = RowMargin };
            shelfLabels.Checked += (_, _) => Save(x => x.DesktopShelfLabels = true);
            shelfLabels.Unchecked += (_, _) => Save(x => x.DesktopShelfLabels = false);
            desktop.Children.Add(shelfLabels);

            var shelfShowAll = new CheckBox { Content = Strings.T("Desktop.ShowAll"), IsChecked = s.DesktopShelfShowAll, Margin = RowMargin };
            shelfShowAll.Checked += (_, _) => Save(x => x.DesktopShelfShowAll = true);
            shelfShowAll.Unchecked += (_, _) => Save(x => x.DesktopShelfShowAll = false);
            desktop.Children.Add(shelfShowAll);

            // 桌面呈现三选一（§8.10/§8.20）：静态排列 / 跳舞 / 游戏，互斥
            var presentation = new ComboBox { MinWidth = 140 };
            foreach (var (label, val) in new[]
            {
                (Strings.T("Desktop.PresentationLayout"), "layout"),
                (Strings.T("Desktop.PresentationDance"), "dance"),
                (Strings.T("Desktop.PresentationGame"), "game"),
            })
                presentation.Items.Add(new ComboBoxItem { Content = label, Tag = val });
            presentation.SelectedIndex = s.DesktopPresentation switch
            {
                "dance" => 1, "game" => 2, _ => 0,
            };
            desktop.Children.Add(Field(Strings.T("Desktop.Presentation"), presentation));

            // 静态排列：桌面排列下拉（跟随启动台 + 五模式）——仅 layout 呈现时显示
            var shelfLayout = new ComboBox { MinWidth = 140 };
            foreach (var (label, val) in new[]
            {
                (Strings.T("Layout.Follow"), "follow"), (Strings.T("Layout.Grid"), "grid"),
                (Strings.T("Layout.Honeycomb"), "honeycomb"), (Strings.T("Layout.Ring"), "ring"),
                (Strings.T("Layout.Shelf"), "shelf"), (Strings.T("Layout.Sphere"), "sphere"),
            })
                shelfLayout.Items.Add(new ComboBoxItem { Content = label, Tag = val });
            shelfLayout.SelectedIndex = s.DesktopShelfLayout switch
            {
                "grid" => 1, "honeycomb" => 2, "ring" => 3, "shelf" => 4, "sphere" => 5, _ => 0,
            };
            shelfLayout.SelectionChanged += (_, _) =>
                Save(x => x.DesktopShelfLayout = (string)((ComboBoxItem)shelfLayout.SelectedItem).Tag!);
            var shelfLayoutRow = Field(Strings.T("Desktop.Layout"), shelfLayout);
            desktop.Children.Add(shelfLayoutRow);

            // 跳舞：舞动作下拉（注册表驱动，可扩展）——仅 dance 呈现时显示；
            // snake/tetris 是游戏呈现专用模式，不外露（§8.20/§9.28）
            var danceMode = new ComboBox { MinWidth = 140 };
            foreach (var m in DanceModes.All)
            {
                if (m.Key == "snake" || m.Key == "tetris") continue;
                danceMode.Items.Add(new ComboBoxItem { Content = Strings.T(m.TitleKey), Tag = m.Key });
            }
            var resolved = DanceModes.Resolve(s.DesktopDanceMode);
            danceMode.SelectedIndex = danceMode.Items.Cast<ComboBoxItem>()
                .ToList().FindIndex(it => (string)it.Tag! == resolved.Key);
            if (danceMode.SelectedIndex < 0) danceMode.SelectedIndex = 0;
            danceMode.SelectionChanged += (_, _) =>
                Save(x => x.DesktopDanceMode = (string)((ComboBoxItem)danceMode.SelectedItem).Tag!);
            var danceModeRow = Field(Strings.T("Desktop.DanceMode"), danceMode);
            desktop.Children.Add(danceModeRow);

            // 游戏选择（§9.28 对齐 Mac 设置页）：贪吃蛇 / 俄罗斯方块——仅 game 呈现时显示
            var gameMode = new ComboBox { MinWidth = 140 };
            foreach (var (label, val) in new[]
            {
                (Strings.T("Game.Snake"), "snake"), (Strings.T("Game.Tetris"), "tetris"),
            })
                gameMode.Items.Add(new ComboBoxItem { Content = label, Tag = val });
            gameMode.SelectedIndex = s.DesktopGameMode == "tetris" ? 1 : 0;
            gameMode.SelectionChanged += (_, _) =>
                Save(x => x.DesktopGameMode = (string)((ComboBoxItem)gameMode.SelectedItem).Tag!);
            var gameModeRow = Field(Strings.T("Desktop.GameMode"), gameMode);
            desktop.Children.Add(gameModeRow);

            // 操作方式（§8.21/§9.25）：AI 演示 / 自己玩（tetris 的 ai 下键盘随时接管）——仅 game 呈现时显示
            var snakePlay = new ComboBox { MinWidth = 140 };
            foreach (var (label, val) in new[]
            {
                (Strings.T("Snake.PlayAI"), "ai"), (Strings.T("Snake.PlayHuman"), "human"),
            })
                snakePlay.Items.Add(new ComboBoxItem { Content = label, Tag = val });
            snakePlay.SelectedIndex = s.DesktopSnakePlay == "human" ? 1 : 0;
            snakePlay.SelectionChanged += (_, _) =>
                Save(x => x.DesktopSnakePlay = (string)((ComboBoxItem)snakePlay.SelectedItem).Tag!);
            var snakePlayRow = Field(Strings.T("Snake.PlayMode"), snakePlay);
            desktop.Children.Add(snakePlayRow);

            // 图标大小（0.5~1.5x）与个数（0=全部）
            var iconSizeRow = MakeDanceSlider(s.DesktopDanceIconSize, 0.5, 1.5, 0.05, v =>
            {
                Save(x => x.DesktopDanceIconSize = v, debounceSave: true);
                return Math.Round(v * 100) / 100 + "x";
            });
            var iconSizeWrap = Field(Strings.T("Dance.IconSize"), iconSizeRow);
            desktop.Children.Add(iconSizeWrap);

            var iconCountRow = MakeDanceSlider(Math.Max(0, s.DesktopDanceIconCount), 0, 96, 1, v =>
            {
                int n = (int)Math.Round(v);
                Save(x => x.DesktopDanceIconCount = n, debounceSave: true);
                return n == 0 ? Strings.T("Dance.CountAll") : n.ToString();
            });
            var iconCountWrap = Field(Strings.T("Dance.IconCount"), iconCountRow);
            desktop.Children.Add(iconCountWrap);

            // 跳舞控制组（2026-12-10 控制定案）：幅度/速度滑块 + 暂停/继续 + 还原——仅 dance 呈现时显示
            var ampRow = MakeDanceSlider(s.DesktopDanceAmplitude, 0.5, 2.0, 0.1, v =>
            {
                Save(x => x.DesktopDanceAmplitude = v, debounceSave: true);
                return Math.Round(v * 10) / 10 + "x";
            });
            var ampRowWrap = Field(Strings.T("Dance.Amplitude"), ampRow);
            desktop.Children.Add(ampRowWrap);

            var speedRow = MakeDanceSlider(s.DesktopDanceSpeed, 0.5, 2.0, 0.1, v =>
            {
                Save(x => x.DesktopDanceSpeed = v, debounceSave: true);
                return Math.Round(v * 10) / 10 + "x";
            });
            var speedRowWrap = Field(Strings.T("Dance.Speed"), speedRow);
            desktop.Children.Add(speedRowWrap);

            var pauseBtn = new Button
            {
                Content = s.DesktopDancePaused ? Strings.T("Dance.Resume") : Strings.T("Dance.Pause"),
                Padding = new Thickness(10, 4, 10, 4),
                MinWidth = 90,
            };
            var resetBtn = new Button { Content = Strings.T("Dance.Reset"), Padding = new Thickness(10, 4, 10, 4), MinWidth = 90 };
            // 暂停文案联动（§8.14）：还原也会置暂停位，两处入口共用一个事实源
            void SyncPauseLabel()
            {
                if (!Dispatcher.CheckAccess()) { Dispatcher.BeginInvoke(new Action(SyncPauseLabel)); return; }
                pauseBtn.Content = Settings.Current.DesktopDancePaused ? Strings.T("Dance.Resume") : Strings.T("Dance.Pause");
            }
            Settings.Changed += SyncPauseLabel;
            Closed += (_, _) => Settings.Changed -= SyncPauseLabel;
            pauseBtn.Click += (_, _) => Save(x => x.DesktopDancePaused = !Settings.Current.DesktopDancePaused);
            // 还原 = 回收拢态干净桌面（§8.17）：先置暂停停帧，再清场隐藏图标——
            // 遮罩保持干净壁纸；取消暂停（继续）经入场动画重新汇聚
            resetBtn.Click += (_, _) =>
            {
                Save(x => x.DesktopDancePaused = true);
                DanceStage.RequestReset();
            };
            // §9.28：跳舞/游戏名称标签独立开关（对齐 Mac §9.19 desktopDanceLabels，默认关）——
            // 仅跳舞/游戏呈现可见（danceLike 级联）
            var danceLabels = new CheckBox { Content = Strings.T("Dance.Labels"), IsChecked = s.DesktopDanceLabels, Margin = RowMargin };
            danceLabels.Checked += (_, _) => Save(x => x.DesktopDanceLabels = true);
            danceLabels.Unchecked += (_, _) => Save(x => x.DesktopDanceLabels = false);
            desktop.Children.Add(danceLabels);
            var danceBtnRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = RowMargin };
            danceBtnRow.Children.Add(pauseBtn);
            danceBtnRow.Children.Add(new Border { Width = 10 });
            danceBtnRow.Children.Add(resetBtn);
            desktop.Children.Add(danceBtnRow);   // 按钮组：无标题行（按钮自释语义）

            // 级联：三种呈现的专属配置互斥显示（§8.20 游戏复用跳舞的大小/个数/速度/控制组，
            // 隐藏排列/舞动作/幅度）
            void UpdateCascade()
            {
                var tag = (string)((ComboBoxItem)presentation.SelectedItem).Tag!;
                bool isDance = tag == "dance", isGame = tag == "game", danceLike = isDance || isGame;
                shelfLayoutRow.Visibility = danceLike ? Visibility.Collapsed : Visibility.Visible;
                danceModeRow.Visibility = isDance ? Visibility.Visible : Visibility.Collapsed;
                gameModeRow.Visibility = isGame ? Visibility.Visible : Visibility.Collapsed;
                snakePlayRow.Visibility = isGame ? Visibility.Visible : Visibility.Collapsed;
                ampRowWrap.Visibility = isDance ? Visibility.Visible : Visibility.Collapsed;
                speedRowWrap.Visibility = danceLike ? Visibility.Visible : Visibility.Collapsed;
                iconSizeWrap.Visibility = danceLike ? Visibility.Visible : Visibility.Collapsed;
                iconCountWrap.Visibility = danceLike ? Visibility.Visible : Visibility.Collapsed;
                danceLabels.Visibility = danceLike ? Visibility.Visible : Visibility.Collapsed;
                danceBtnRow.Visibility = danceLike ? Visibility.Visible : Visibility.Collapsed;
            }
            presentation.SelectionChanged += (_, _) =>
            {
                Save(x => x.DesktopPresentation = (string)((ComboBoxItem)presentation.SelectedItem).Tag!);
                UpdateCascade();
            };
            danceMode.SelectionChanged += (_, _) => UpdateCascade();
            UpdateCascade();

            // ---- 快捷键 ----
            var hotkeys = Card(pHotkeys, null);
            launcherKeyBox = new HotkeyBox(s.LauncherKeyCode, s.LauncherModifiers);
            launcherKeyBox.Committed += () => Save(x =>
            {
                x.LauncherKeyCode = launcherKeyBox.KeyCode;
                x.LauncherModifiers = launcherKeyBox.Modifiers;
                HotkeysChanged?.Invoke();
            });
            hotkeys.Children.Add(Field(Strings.T("Hotkeys.Launcher"), launcherKeyBox));

            tidyKeyBox = new HotkeyBox(s.TidyKeyCode, s.TidyModifiers);
            tidyKeyBox.Committed += () => Save(x =>
            {
                x.TidyKeyCode = tidyKeyBox.KeyCode;
                x.TidyModifiers = tidyKeyBox.Modifiers;
                HotkeysChanged?.Invoke();
            });
            hotkeys.Children.Add(Field(Strings.T("Hotkeys.Tidy"), tidyKeyBox));

            var note = new TextBlock
            {
                Text = Strings.T("Hotkeys.Note"),
                FontSize = 11,
                Foreground = new SolidColorBrush(Color.FromRgb(0x8A, 0x8A, 0x8A)),
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 12, 0, 6),
            };
            hotkeys.Children.Add(note);

            // ---- 关于（§8.26）：字段值在 Strings About.*（用户自行填写）----
            var about = Card(pAbout, null);
            var hero = new StackPanel { Margin = new Thickness(0, 4, 0, 14) };
            hero.Children.Add(new TextBlock
            {
                Text = "DeskHush",
                FontSize = 22,
                FontWeight = FontWeights.SemiBold,
                Foreground = TitleBrush,
            });
            hero.Children.Add(new TextBlock
            {
                Text = Strings.T("About.Tagline"),
                FontSize = 13,
                Foreground = LabelBrush,
                Margin = new Thickness(0, 4, 0, 0),
            });
            about.Children.Add(hero);
            var ver = typeof(SettingsWindow).Assembly.GetName().Version;
            about.Children.Add(Field(Strings.T("About.Version"),
                new TextBlock { Text = ver == null ? "" : $"v{ver.Major}.{ver.Minor}.{ver.Build}", VerticalAlignment = VerticalAlignment.Center, Foreground = LabelBrush }));
            about.Children.Add(Field(Strings.T("About.Author"),
                new TextBlock { Text = Strings.T("About.AuthorValue"), VerticalAlignment = VerticalAlignment.Center, Foreground = LabelBrush }));
            var home = new TextBlock
            {
                Text = Strings.T("About.HomepageValue"),
                Foreground = AccentBrush,
                Cursor = Cursors.Hand,
                VerticalAlignment = VerticalAlignment.Center,
            };
            home.MouseLeftButtonDown += (_, _) => Safe(() => System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo
            {
                FileName = home.Text,
                UseShellExecute = true,
            }));
            about.Children.Add(Field(Strings.T("About.Homepage"), home));
            about.Children.Add(Field(Strings.T("About.Contact"),
                new TextBlock { Text = Strings.T("About.ContactValue"), VerticalAlignment = VerticalAlignment.Center, Foreground = LabelBrush }));
            about.Children.Add(Field(Strings.T("About.License"),
                new TextBlock { Text = Strings.T("About.LicenseValue"), VerticalAlignment = VerticalAlignment.Center, Foreground = LabelBrush }));
            about.Children.Add(new TextBlock
            {
                Text = Strings.T("About.Copyright"),
                FontSize = 12,
                Foreground = LabelBrush,
                Margin = new Thickness(0, 10, 0, 4),
            });

            // §8.25 组装版式：左栏导航（页面列表此时已齐）+ 右侧内容区
            var navPanel = new StackPanel { Margin = new Thickness(0, 6, 0, 0) };
            navPanel.Children.Add(new TextBlock
            {
                Text = "DeskHush",
                FontSize = 15,
                FontWeight = FontWeights.SemiBold,
                Foreground = TitleBrush,
                Margin = new Thickness(18, 10, 16, 10),
            });
            // 导航项样式：默认透明，悬停浅灰底（选中项用本地白底覆盖，悬停样式对选中项不生效——可接受）
            var navItemStyle = new Style(typeof(Border));
            navItemStyle.Setters.Add(new Setter(Border.BackgroundProperty, Brushes.Transparent));
            var hover = new Trigger { Property = Border.IsMouseOverProperty, Value = true };
            hover.Setters.Add(new Setter(Border.BackgroundProperty, new SolidColorBrush(Color.FromRgb(0xE9, 0xED, 0xF3))));
            navItemStyle.Triggers.Add(hover);
            for (int i = 0; i < pages!.Count; i++)
            {
                int idx = i;
                var g = new Grid();
                g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(14) });
                g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                var bar = new System.Windows.Shapes.Rectangle
                {
                    Width = 3, Height = 18, RadiusX = 1.5, RadiusY = 1.5,
                    Fill = AccentBrush, HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center, Visibility = Visibility.Collapsed,
                };
                var icon = new TextBlock
                {
                    Text = pages[i].Glyph,
                    FontFamily = new FontFamily("Segoe MDL2 Assets"),
                    FontSize = 14,
                    VerticalAlignment = VerticalAlignment.Center,
                    Margin = new Thickness(0, 0, 10, 0),
                    Foreground = LabelBrush,
                };
                var label = new TextBlock
                {
                    Text = pages[i].Title,
                    FontSize = 13,
                    VerticalAlignment = VerticalAlignment.Center,
                    Foreground = TitleBrush,
                };
                Grid.SetColumn(bar, 0);
                Grid.SetColumn(icon, 1);
                Grid.SetColumn(label, 2);
                g.Children.Add(bar);
                g.Children.Add(icon);
                g.Children.Add(label);
                var item = new Border
                {
                    Child = g,
                    Height = 40,
                    CornerRadius = new CornerRadius(6),
                    Margin = new Thickness(10, 2, 10, 2),
                    Cursor = Cursors.Hand,
                    Style = navItemStyle,   // 背景（透明/悬停浅灰）由样式驱动；本地值会压掉悬停触发器，故不本地设透明
                };
                item.MouseLeftButtonDown += (_, _) => ShowPage(idx);
                navItems!.Add(item);
                navBars!.Add(bar);
                navPanel.Children.Add(item);
            }

            // §8.25R 修复：必须显式声明两列（172 左栏 + star 内容区）——Grid 无列定义时是单列布局，
            // 内容区会整个叠在导航栏上方把导航盖住（真机：只见内容卡片，导航不可见不可点）
            var rootGrid = new Grid();
            rootGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(172) });
            rootGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            rootGrid.Children.Add(navPanel);
            rootGrid.Children.Add(contentHost);
            Grid.SetColumn(contentHost, 1);
            Content = rootGrid;
            ShowPage(0);
        }

        /// <summary>切换选中导航页（§8.25）：内容区 Visibility 切换 + 导航项选中态（白底+左侧强调条）+ 高度自适应。</summary>
        void ShowPage(int idx)
        {
            selectedPage = idx;
            if (pages == null || navItems == null || navBars == null) return;
            for (int i = 0; i < pages.Count; i++)
            {
                bool sel = i == idx;
                pages[i].Sv.Visibility = sel ? Visibility.Visible : Visibility.Collapsed;
                navBars[i].Visibility = sel ? Visibility.Visible : Visibility.Collapsed;
                // 选中=本地白底；未选中清除本地值恢复样式驱动（透明+悬停浅灰触发器可用）
                if (sel) navItems[i].Background = Brushes.White;
                else navItems[i].ClearValue(Border.BackgroundProperty);
            }
        }

        static Thickness RowMargin => new(0, 0, 0, 10);

        /// <summary>防抖保存（滑杆拖动高频触发）：先改内存，落盘可延迟合并。</summary>
        DispatcherTimer? debounce;
        /// <summary>勾选「隐藏无快捷方式」时：旧 schema 索引无统一标记，后台强制重扫
        /// （完成后 AppIndex.Changed → 启动台自动刷新；重扫内部会把索引 schema 升到当前版本）。</summary>
        void ReindexIfLegacy()
        {
            if (Settings.Current.IndexSchema == AppIndex.SchemaVersion) return;
            new System.Threading.Thread(() => { try { AppIndex.Rebuild(); } catch { } }) { IsBackground = true }.Start();
        }

        void Save(Action<SettingsSchema> mutate, bool debounceSave = false)
        {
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

        /// <summary>自检报告窗（§8.15）：只读全文 + 打开报告文件。Owner 置顶免被遮罩盖住。</summary>
        void ShowSelfTestReport(string report, string reportFile)
        {
            var win = new Window
            {
                Title = Strings.T("SelfTest.Title"),
                Width = 560,
                Height = 480,
                MinWidth = 420,
                MinHeight = 320,
                WindowStartupLocation = WindowStartupLocation.CenterOwner,
                Owner = this,
                ShowInTaskbar = false,
                Background = new SolidColorBrush(Color.FromRgb(0xF4, 0xF5, 0xF7)),
            };
            var text = new TextBox
            {
                Text = report,
                IsReadOnly = true,
                IsReadOnlyCaretVisible = true,
                TextWrapping = TextWrapping.NoWrap,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
                FontFamily = new System.Windows.Media.FontFamily("Consolas, Menlo, monospace"),
                FontSize = 12,
                Margin = new Thickness(16, 16, 16, 0),
            };
            var openBtn = new Button
            {
                Content = Strings.T("SelfTest.OpenFile"),
                Padding = new Thickness(10, 4, 10, 4),
                Margin = new Thickness(0, 10, 8, 12),
            };
            openBtn.Click += (_, _) => Safe(() =>
            {
                Directory.CreateDirectory(Path.GetDirectoryName(reportFile)!);
                System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo
                {
                    FileName = "explorer.exe",
                    Arguments = $"/select,\"{reportFile}\"",
                    UseShellExecute = true,
                });
            });
            var closeBtn = new Button
            {
                Content = Strings.T("SelfTest.Close"),
                Padding = new Thickness(10, 4, 10, 4),
                Margin = new Thickness(0, 10, 0, 12),
                IsCancel = true,
            };
            var btnRow = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
            btnRow.Children.Add(openBtn);
            btnRow.Children.Add(closeBtn);
            var root = new Grid();
            root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            Grid.SetRow(text, 0);
            Grid.SetRow(btnRow, 1);
            root.Children.Add(text);
            root.Children.Add(btnRow);
            win.Content = root;
            win.Loaded += (_, _) => { text.ScrollToEnd(); };
            win.ShowDialog();
        }

        /// <summary>跳舞滑块（幅度/速度共用）：0.1 步进 + 倍率标签；onValue 保存并返回标签文本。</summary>
        Grid MakeDanceSlider(double initial, double min, double max, double tick, Func<double, string> onValue)
        {
            var row = new Grid { Margin = RowMargin };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var slider = new Slider
            {
                Minimum = min,
                Maximum = max,
                Value = initial,
                TickFrequency = tick,
                IsSnapToTickEnabled = true,
                IsMoveToPointEnabled = true,
                MinWidth = 160,
                VerticalAlignment = VerticalAlignment.Center,
            };
            var label = new TextBlock
            {
                Text = onValue(initial),
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(8, 0, 0, 0),
                MinWidth = 38,
            };
            slider.ValueChanged += (_, _) => label.Text = onValue(slider.Value);
            Grid.SetColumn(slider, 0);
            Grid.SetColumn(label, 1);
            row.Children.Add(slider);
            row.Children.Add(label);
            return row;
        }

        static readonly SolidColorBrush AccentBrush = new(Color.FromRgb(0x35, 0x74, 0xE0));
        static readonly SolidColorBrush TitleBrush = new(Color.FromRgb(0x33, 0x33, 0x33));
        static readonly SolidColorBrush LabelBrush = new(Color.FromRgb(0x55, 0x55, 0x55));
        static readonly SolidColorBrush CardLineBrush = new(Color.FromRgb(0xE4, 0xE6, 0xEA));
        // §8.25 左侧导航（取代 §8.22 顶部选项卡——TabItem 固定 Width=130 英文 Header 折行乱掉）
        List<(string Title, string Glyph, ScrollViewer Sv, StackPanel Panel)>? pages;
        List<Border>? navItems;
        List<System.Windows.Shapes.Rectangle>? navBars;
        Grid? contentHost;
        int selectedPage;

        /// <summary>卡片分组：卡内行容器（§8.22 选项卡化后组标题由选项卡头表达，title 传 null）。</summary>
        static StackPanel Card(StackPanel root, string? title)
        {
            var body = new StackPanel();

            var card = new Border
            {
                Child = body,
                CornerRadius = new CornerRadius(8),
                Background = Brushes.White,
                BorderBrush = CardLineBrush,
                BorderThickness = new Thickness(1),
                Padding = new Thickness(16, 12, 16, 6),
                Margin = new Thickness(0, 0, 0, 16),
            };
            root.Children.Add(card);
            return body;
        }

        /// <summary>标签左 / 控件右的两栏行（控件右对齐——下拉/按钮边缘齐卡内边距，视觉更整齐）。</summary>
        static DockPanel Field(string label, FrameworkElement control)
        {
            var panel = new DockPanel { Margin = RowMargin, LastChildFill = false };
            var l = new TextBlock { Text = label, VerticalAlignment = VerticalAlignment.Center, MinWidth = 110, Foreground = LabelBrush };
            DockPanel.SetDock(l, Dock.Left);
            panel.Children.Add(l);
            DockPanel.SetDock(control, Dock.Right);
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
                    text.Text = Strings.T("Hotkeys.Recording");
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
                if (mods == 0) { text.Text = Strings.T("Hotkeys.NeedModifier"); text.Foreground = Brushes.OrangeRed; return; }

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
