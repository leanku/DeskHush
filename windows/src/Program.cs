using System;
using System.IO;
using System.Threading;
using System.Windows;
using System.Windows.Threading;

namespace DeskHush
{
    /// <summary>
    /// 入口（M6.1 骨架）：单实例互斥 + 托盘 + 热键接线 + 状态机驱动。
    /// 对照 Mac 版 main.swift 的角色。M6.3 起在此追加启动台态与索引初始化。
    /// </summary>
    public static class Program
    {
        const string MutexName = "DeskHush.SingleInstance";
        const string ActivateEventName = "DeskHush.Activate";

        [STAThread]
        public static int Main(string[] args)
        {
            // 自检：DeskHush.exe --selftest [输出目录]
            if (args.Length >= 1 && args[0] == "--selftest")
                return SelfTest.Run(args.Length >= 2 ? args[1] : "selftest-out");

            // 活体测试：DeskHush.exe --livetest [输出目录]（真机脚本化收拢/呼出验证）
            if (args.Length >= 1 && args[0] == "--livetest")
                return LiveTest.Run(args.Length >= 2 ? args[1] : "livetest-out");

            // 单实例：第二个实例不弹框，唤醒前台实例呼出/收起启动台（M6.6——
            // 任务栏固定图标再点击/重复启动都走此路径，等价托盘左键）。
            // §9.33：上实例被强杀时互斥锁进入 abandoned 态。构造时若抢所有权
            // （initiallyOwned=true），内部 WaitOne 抛 AbandonedMutexException 且
            // 异常发生在 CrashLog.Attach 之前——不接住就永远静默启动失败。
            // 因此构造只创建不等待（false），所有权用显式 WaitOne(TimeSpan.Zero)
            // 抢占；abandoned 抛异常时等待已完成、所有权落到本进程，视为首实例。
            using var mutex = new Mutex(false, MutexName, out bool createdNew);
            bool first = createdNew;
            if (!first)
            {
                try
                {
                    first = mutex.WaitOne(TimeSpan.Zero);
                }
                catch (AbandonedMutexException)
                {
                    first = true;   // 上实例强杀遗留 abandoned 锁，所有权已归本进程
                }
            }
            if (!first)
            {
                for (int i = 0; i < 20; i++)   // 首实例可能还没建好事件，100ms×20s 重试
                {
                    try
                    {
                        using var evt = EventWaitHandle.OpenExisting(ActivateEventName);
                        evt.Set();
                        return 0;
                    }
                    catch (WaitHandleCannotBeOpenedException) { Thread.Sleep(100); }
                }
                return 0;
            }

            var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
            CrashLog.Attach(app);   // 任何 UI 线程异常：记录 + 提示，不再无声闪退
            var controller = new Controller(Dispatcher.CurrentDispatcher);

            // 唤醒事件（M6.6）：第二实例 Set → 前台实例 toggle 启动台（与托盘左键同语义）
            using var activateEvent = new EventWaitHandle(false, EventResetMode.AutoReset, ActivateEventName);
            new Thread(() =>
            {
                while (activateEvent.WaitOne())
                    controller.Dispatcher.BeginInvoke(new Action(() =>
                    {
                        if (controller.State == Controller.AppState.Launcher)
                            controller.ExitLauncher(backToTidy: true);
                        else
                            controller.EnterLauncher();
                    }));
            })
            { IsBackground = true, Name = "deskhush-activate" }.Start();
            var hotkeys = new HotKeys();
            System.Windows.Forms.NotifyIcon? tray = null;
            SettingsWindow? settingsWindow = null;

            bool ExitTidyAndCleanup()
            {
                controller.Shutdown();
                return true;
            }

            void BuildTray()
            {
                tray = new System.Windows.Forms.NotifyIcon
                {
                    Icon = LoadTrayIcon() ?? System.Drawing.SystemIcons.Application,
                    Text = "DeskHush",
                    Visible = true,
                };

                void OpenSettings()
                {
                    if (settingsWindow != null)
                    {
                        // 已开着（可能在启动台底下不可见）：Topmost 开关强制重排 Z 序 + 激活
                        settingsWindow.Topmost = false;
                        settingsWindow.Topmost = true;
                        settingsWindow.Activate();
                        return;
                    }
                    settingsWindow = new SettingsWindow();
                    // 启动台开着时挂 Owner 主从：从窗恒在主窗之上，不依赖激活时序（否则设置窗可能落在启动台底下）
                    if (controller.LauncherVisible && controller.LauncherWindow is Window owner)
                        settingsWindow.Owner = owner;
                    settingsWindow.HotkeysChanged += () =>
                    {
                        // 改键即时重注册（Stop 后用新配置 Start；Pressed 回调已在 Start 时挂接）
                        var s2 = Settings.Current;
                        hotkeys.Stop();
                        hotkeys.Start((s2.LauncherKeyCode, s2.LauncherModifiers), (s2.TidyKeyCode, s2.TidyModifiers));
                    };
                    settingsWindow.Closed += (_, _) => settingsWindow = null;
                    settingsWindow.Show();
                    settingsWindow.Activate();
                }

                // §8.26R4 托盘菜单换 WPF ContextMenu：WinForms ToolStripDropDownMenu 布局内建限制
                // （Padding 每次布局被强制覆写回 DefaultPadding / 首选宽内建 trim / ShowMenuFocusCues 虚线）
                // 无法满足样式诉求——WPF 模板全可控：白卡圆角抗锯齿、顶底内边距、悬停整行贯穿、无焦点虚线。
                // 菜单每次右键重建 → 语言切换即时生效（与旧实现同语义）
                tray.MouseUp += (_, e) =>
                {
                    if (e.Button != System.Windows.Forms.MouseButtons.Right) return;
                    controller.Dispatcher.BeginInvoke(new Action(() =>
                    {
                        var menu = BuildTrayMenu(OpenSettings);
                        menu.Placement = System.Windows.Controls.Primitives.PlacementMode.MousePoint;
                        menu.PlacementRectangle = new Rect(0, 0, 0, 0);
                        menu.PlacementTarget = controller.LauncherWindow;
                        menu.HorizontalOffset = -10;   // 弹层模板左右阴影留白 10px，让菜单左缘对齐光标
                        menu.IsOpen = true;
                    }));
                };

                // 左键单击托盘 = 呼出/收起启动台（M6.3）
                tray.MouseClick += (_, e) =>
                {
                    if (e.Button == System.Windows.Forms.MouseButtons.Left)
                        controller.Dispatcher.BeginInvoke(new Action(() =>
                        {
                            if (controller.State == Controller.AppState.Launcher) controller.ExitLauncher(backToTidy: true);
                            else controller.EnterLauncher();
                        }));
                };
            }

            static System.Windows.Media.SolidColorBrush Brush(byte r, byte g, byte b) =>
                new(System.Windows.Media.Color.FromRgb(r, g, b));

            /// <summary>构建托盘菜单（WPF ContextMenu，§8.26R4）。模板懒构建一次（语言无关）；
            /// 文本项每次新建（语言切换即时生效）。外点自动关闭/点击项关闭为 ContextMenu 内建语义。</summary>
            System.Windows.Controls.ContextMenu BuildTrayMenu(Action openSettings)
            {
                const string MenuTemplateXaml = """
                    <ControlTemplate xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' TargetType='ContextMenu'>
                      <Grid Margin='10,0,10,10'>
                        <Border Background='#FFFFFF' BorderBrush='#E2E5EA' BorderThickness='1' CornerRadius='8' Padding='0,6,0,6'>
                          <Border.Effect>
                            <DropShadowEffect BlurRadius='14' ShadowDepth='2' Opacity='0.25'/>
                          </Border.Effect>
                          <StackPanel IsItemsHost='True'/>
                        </Border>
                      </Grid>
                    </ControlTemplate>
                    """;
                const string ItemTemplateXaml = """
                    <ControlTemplate xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation'
                                     xmlns:x='http://schemas.microsoft.com/winfx/2006/xaml' TargetType='MenuItem'>
                      <Border x:Name='bd' Background='Transparent' Height='32' Padding='14,0,14,0'>
                        <ContentPresenter ContentSource='Header' VerticalAlignment='Center' TextElement.FontSize='12'/>
                      </Border>
                      <ControlTemplate.Triggers>
                        <Trigger Property='IsHighlighted' Value='True'>
                          <Setter TargetName='bd' Property='Background' Value='#F2F3F5'/>
                        </Trigger>
                      </ControlTemplate.Triggers>
                    </ControlTemplate>
                    """;
                const string SeparatorTemplateXaml = """
                    <ControlTemplate xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' TargetType='Separator'>
                      <Border Height='1' Background='#EEF0F3' Margin='12,4,12,4'/>
                    </ControlTemplate>
                    """;
                var menuTemplate = (System.Windows.Controls.ControlTemplate)System.Windows.Markup.XamlReader.Parse(MenuTemplateXaml);
                var itemTemplate = (System.Windows.Controls.ControlTemplate)System.Windows.Markup.XamlReader.Parse(ItemTemplateXaml);
                var separatorTemplate = (System.Windows.Controls.ControlTemplate)System.Windows.Markup.XamlReader.Parse(SeparatorTemplateXaml);

                var textBrush = Brush(0x3A, 0x3F, 0x47);
                var dangerBrush = Brush(0xC4, 0x2B, 0x1C);   // 退出项红色警示（Win11 惯例：破坏性动作红字）

                System.Windows.Controls.MenuItem Item(string text, Action click, bool danger = false)
                {
                    var mi = new System.Windows.Controls.MenuItem
                    {
                        Header = text,
                        Foreground = danger ? dangerBrush : textBrush,
                        Template = itemTemplate,
                    };
                    mi.Click += (_, _) => click();
                    return mi;
                }

                var menu = new System.Windows.Controls.ContextMenu
                {
                    MinWidth = 208,
                    Template = menuTemplate,
                };
                // 收拢键语义与热键一致（toggle：Normal→收拢，覆盖态→全还原）
                menu.Items.Add(Item(Strings.T("Tray.Tidy"), () =>
                    controller.Dispatcher.BeginInvoke(new Action(() => controller.OnHotKey(HotKeys.IdTidy)))));
                menu.Items.Add(Item(Strings.T("Tray.Launcher"), () =>
                    controller.Dispatcher.BeginInvoke(new Action(() => controller.EnterLauncher()))));
                menu.Items.Add(Item(Strings.T("Tray.PinGuide"), () =>
                    controller.Dispatcher.BeginInvoke(new Action(() => new TrayGuideWindow().Show()))));
                menu.Items.Add(Item(Strings.T("Tray.Settings"), () =>
                    controller.Dispatcher.BeginInvoke(openSettings)));
                menu.Items.Add(new System.Windows.Controls.Separator { Template = separatorTemplate });
                menu.Items.Add(Item(Strings.T("Tray.Quit"), () =>
                    app.Dispatcher.BeginInvoke(new Action(() => app.Shutdown())), danger: true));
                return menu;
            }

            void RegisterHotkeys()
            {
                var s = Settings.Current;
                hotkeys.Start((s.LauncherKeyCode, s.LauncherModifiers), (s.TidyKeyCode, s.TidyModifiers));
                hotkeys.Pressed += id => controller.Dispatcher.BeginInvoke(new Action(() => controller.OnHotKey(id)));
            }

            app.Startup += (_, _) =>
            {
                BuildTray();
                RegisterHotkeys();
                // M6.2：后台预构建应用索引（枚举 + 图标缓存落盘），M6.3 启动台网格直接消费
                new Thread(() => { try { AppIndex.Rebuild(); } catch { } })
                { IsBackground = true, Name = "deskhush-index" }.Start();
                // 对齐 Mac 语义：tidyOnLaunch → 启动即进入收拢态（延后一拍等窗口环境就绪）
                if (Settings.Current.TidyOnLaunch)
                    controller.Dispatcher.BeginInvoke(new Action(() => controller.EnterTidy()), DispatcherPriority.ApplicationIdle);
            };
            app.Exit += (_, _) =>
            {
                ExitTidyAndCleanup();
                hotkeys.Stop();
                if (tray != null) { tray.Visible = false; tray.Dispose(); }
            };

            app.Run();
            return 0;
        }

        /// <summary>托盘图标：读内嵌资源 logo.ico 的 16px 帧（单文件发布下资源流仍可用）；失败回落系统图标。</summary>
        static System.Drawing.Icon? LoadTrayIcon()
        {
            try
            {
                using var s = typeof(Program).Assembly.GetManifestResourceStream("DeskHush.assets.logo.ico");
                if (s == null) return null;
                using var raw = new System.Drawing.Icon(s);
                return new System.Drawing.Icon(raw, 16, 16);   // 托盘取小尺寸帧，高 DPI 下系统自动放大
            }
            catch { return null; }
        }
    }

}
