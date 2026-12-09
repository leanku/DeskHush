using System;
using System.Collections.Generic;
using System.IO;
using System.Windows;
using System.Windows.Threading;

namespace DeskHush
{
    /// <summary>
    /// --livetest（tech-design §10.2）：真机脚本化验证。
    /// 依次：进收拢→验遮罩→稳态→退→呼启动台→验状态→退→写报告退出。
    /// 结论以桌面复核为准：脚本只断言状态机与窗口生命周期，视觉效果仍需人眼。
    /// </summary>
    public static class LiveTest
    {
        public static int Run(string outDir)
        {
            Directory.CreateDirectory(outDir);
            var lines = new List<string>();
            int pass = 0, fail = 0;
            void Line(string s) { lines.Add(s); Console.WriteLine(s); }
            void Check(string name, bool ok, string detail = "")
            {
                if (ok) { pass++; Line($"  ✓ {name}{(detail.Length > 0 ? "（" + detail + "）" : "")}"); }
                else { fail++; Line($"  ✗ {name}{(detail.Length > 0 ? "（" + detail + "）" : "")}"); }
            }

            var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
            var controller = new Controller(Dispatcher.CurrentDispatcher);
            var steps = new (double at, string label, Action step)[]
            {
                (1.5, "进收拢", () =>
                {
                    bool ok = controller.EnterTidy();
                    Check("收拢进入", ok && controller.State == Controller.AppState.Tidy && controller.OverlayVisible);
                }),
                (5.0, "收拢稳态", () =>
                {
                    Check("遮罩稳态 3.5s", controller.OverlayVisible && controller.State == Controller.AppState.Tidy);
                    controller.ExitTidy();
                    Check("收拢退出", controller.State == Controller.AppState.Normal && !controller.OverlayVisible);
                }),
                (7.0, "呼启动台", () =>
                {
                    bool ok = controller.EnterLauncher();
                    Check("启动台进入", ok && controller.State == Controller.AppState.Launcher && controller.LauncherVisible);
                }),
                (11.0, "退启动台", () =>
                {
                    controller.ExitLauncher(backToTidy: false);
                    Check("启动台退出", controller.State == Controller.AppState.Normal
                        && !controller.OverlayVisible && !controller.LauncherVisible);
                }),
                (12.0, "收尾", () =>
                {
                    Line("");
                    Line(pass + " 过 / " + fail + " 败 — " + (fail == 0 ? "LIVE-TEST PASS" : "LIVE-TEST FAIL"));
                    Line("完成时间：" + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss"));
                    File.WriteAllLines(Path.Combine(outDir, "livetest-report.txt"), lines);
                    app.Shutdown();
                }),
            };

            int index = 0;
            void RunNext()
            {
                if (index >= steps.Length) return;
                var (at, label, step) = steps[index++];
                var timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(at - (index > 1 ? steps[index - 2].at : 0)) };
                Line("[" + label + "]");
                timer.Tick += (_, _) => { timer.Stop(); step(); RunNext(); };
                timer.Start();
            }
            Line("DeskHush --livetest 开始（全程约 12 秒，请勿操作）");
            controller.Dispatcher.BeginInvoke(new Action(RunNext), DispatcherPriority.ApplicationIdle);

            app.Run();
            return fail == 0 ? 0 : 1;
        }
    }
}
