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

        [STAThread]
        public static int Main(string[] args)
        {
            // 自检：DeskHush.exe --selftest [输出目录]
            if (args.Length >= 1 && args[0] == "--selftest")
                return SelfTest.Run(args.Length >= 2 ? args[1] : "selftest-out");

            // 单实例：第二个实例直接退出
            using var mutex = new Mutex(true, MutexName, out bool first);
            if (!first)
            {
                MessageBox.Show("DeskHush 已在运行。", "DeskHush", MessageBoxButton.OK, MessageBoxImage.Information);
                return 0;
            }

            var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
            var controller = new Controller(Dispatcher.CurrentDispatcher);
            var hotkeys = new HotKeys();
            System.Windows.Forms.NotifyIcon? tray = null;

            bool ExitTidyAndCleanup()
            {
                controller.Shutdown();
                return true;
            }

            void BuildTray()
            {
                tray = new System.Windows.Forms.NotifyIcon
                {
                    Icon = System.Drawing.SystemIcons.Application,
                    Text = "DeskHush",
                    Visible = true,
                };
                var menu = new System.Windows.Forms.ContextMenuStrip();
                menu.Items.Add("收拢桌面", null, (_, _) => controller.Dispatcher.BeginInvoke(new Action(() => controller.EnterTidy())));
                menu.Items.Add("启动台", null, (_, _) => controller.Dispatcher.BeginInvoke(new Action(() => controller.EnterLauncher())));
                menu.Items.Add("设置…", null, (_, _) => { /* M6.4 */ }).Enabled = false;
                menu.Items.Add(new System.Windows.Forms.ToolStripSeparator());
                menu.Items.Add("退出", null, (_, _) => app.Dispatcher.BeginInvoke(new Action(() => app.Shutdown())));
                tray.ContextMenuStrip = menu;
                // 左键单击托盘 = 呼出/收起启动台（M6.3）
                tray.MouseClick += (_, e) =>
                {
                    if (e.Button == System.Windows.Forms.MouseButtons.Left)
                        controller.Dispatcher.BeginInvoke(new Action(() =>
                        {
                            if (controller.State == Controller.AppState.Launcher) controller.ExitLauncher();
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
    }
}
