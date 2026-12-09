using System;
using System.IO;
using Microsoft.Win32;

namespace DeskHush
{
    /// <summary>
    /// 开机启动（tech-design §10.4 暂缓项清单里标注"M6.4 顺手加"）：
    /// HKCU\Software\Microsoft\Windows\CurrentVersion\Run 写 exe 路径（当前用户级，无需管理员）。
    /// valueName 可注入以便自检用独立键名往返、不碰真实开机项。
    /// </summary>
    public static class AutoStart
    {
        const string KeyPath = @"Software\Microsoft\Windows\CurrentVersion\Run";
        const string ValueName = "DeskHush";

        /// <summary>当前是否已注册开机启动。</summary>
        public static bool IsEnabled(string? valueName = null) => Read(valueName ?? ValueName) != null;

        /// <summary>启用/禁用开机启动。路径取当前进程 exe（Environment.ProcessPath）。</summary>
        public static void SetEnabled(bool on, string? valueName = null)
        {
            using var key = Registry.CurrentUser.CreateSubKey(KeyPath, writable: true);
            string name = valueName ?? ValueName;
            if (on)
            {
                // 单文件发布下 ProcessPath 恒有效；BaseDirectory 仅作非单文件兜底
                string exe = Environment.ProcessPath
                    ?? Path.Combine(AppContext.BaseDirectory, "DeskHush.exe");
                if (string.IsNullOrEmpty(exe)) throw new InvalidOperationException("无法确定 exe 路径");
                key.SetValue(name, "\"" + exe + "\"", RegistryValueKind.String);
            }
            else
            {
                key.DeleteValue(name, throwOnMissingValue: false);
            }
        }

        /// <summary>读取注册的命令行（自检断言用）。</summary>
        public static string? Read(string valueName)
        {
            using var key = Registry.CurrentUser.OpenSubKey(KeyPath, writable: false);
            return key?.GetValue(valueName) as string;
        }
    }
}
