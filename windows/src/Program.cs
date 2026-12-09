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
            // 任务栏固定图标再点击/重复启动都走此路径，等价托盘左键）
            using var mutex = new Mutex(true, MutexName, out bool first);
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
                var menu = new System.Windows.Forms.ContextMenuStrip();
                // 收拢键语义与热键一致（toggle：Normal→收拢，覆盖态→全还原）
                menu.Items.Add("收拢 / 还原桌面", null, (_, _) => controller.Dispatcher.BeginInvoke(new Action(() => controller.OnHotKey(HotKeys.IdTidy))));
                menu.Items.Add("启动台", null, (_, _) => controller.Dispatcher.BeginInvoke(new Action(() => controller.EnterLauncher())));
                menu.Items.Add("固定到任务栏指南…", null, (_, _) => controller.Dispatcher.BeginInvoke(new Action(() =>
                    new TrayGuideWindow().Show())));
                menu.Items.Add("设置…", null, (_, _) => controller.Dispatcher.BeginInvoke(new Action(() =>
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
                })));
                menu.Items.Add(new System.Windows.Forms.ToolStripSeparator());
                menu.Items.Add("退出", null, (_, _) => app.Dispatcher.BeginInvoke(new Action(() => app.Shutdown())));
                tray.ContextMenuStrip = menu;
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
