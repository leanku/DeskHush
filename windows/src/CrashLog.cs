using System;
using System.IO;
using System.Windows;

namespace DeskHush
{
    /// <summary>
    /// 崩溃记录（M6.5 补）：UI 线程未接异常 → 写 crash.log + 弹窗提示（不再无声闪退）；
    /// 非界面线程未接异常 → 写 crash.log。日志在 %LocalAppData%\DeskHush\crash.log。
    /// 对齐 DesktopDance 的 DispatcherUnhandledException 模式（真机验证过）。
    /// </summary>
    public static class CrashLog
    {
        public static string LogDir =>
            System.IO.Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "DeskHush");
        static readonly string Path =
            System.IO.Path.Combine(LogDir, "crash.log");

        public static void Attach(Application app)
        {
            app.DispatcherUnhandledException += (_, e) =>
            {
                Write("UI线程", e.Exception);
                try
                {
                    MessageBox.Show(
                        string.Format(Strings.T("Crash.Message"), Path, e.Exception.Message),
                        "DeskHush", MessageBoxButton.OK, MessageBoxImage.Warning);
                }
                catch { }
                e.Handled = true;   // 不闪退：拦住异常继续跑
            };
            AppDomain.CurrentDomain.UnhandledException += (_, e) =>
                Write("进程", e.ExceptionObject as Exception);
        }

        public static void Write(string source, Exception? ex)
        {
            try
            {
                Directory.CreateDirectory(System.IO.Path.GetDirectoryName(Path)!);
                File.AppendAllText(Path,
                    $"[{DateTime.Now:yyyy-MM-dd HH:mm:ss}] [{source}] {ex}\n\n");
            }
            catch { }
        }
    }
}
