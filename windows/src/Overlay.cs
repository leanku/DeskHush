using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media.Imaging;

namespace DeskHush
{
    /// <summary>
    /// 覆盖窗控制器（M6.1 骨架）：每屏一个无边框 Topmost 窗，铺预模糊壁纸快照。
    /// WS_EX_TOOLWINDOW 不进 Alt+Tab、WS_EX_NOACTIVATE 点击不抢焦点（tech-design §3/§10.1）。
    /// M6.3 启动台网格会作为内容层加入同一批窗——本类只管窗口生命周期与底图。
    /// </summary>
    public sealed class OverlayController
    {
        readonly List<Window> windows = new();
        volatile bool visible;

        public bool Visible => visible;

        /// <summary>显示收拢遮罩：每屏一窗，铺「纯壁纸快照」（只藏图标文件，不模糊不压暗——对齐 Mac 收拢语义）。</summary>
        public void ShowTidy(IReadOnlyList<(int pxW, int pxH, double dipX, double dipY, double dipW, double dipH)> screens)
        {
            if (visible) return;
            foreach (var sc in screens)
            {
                // 收拢态 = 壁纸原样覆盖（blur=0/dim=0）；模糊+压暗是启动台专属（Mac §7.3 的外观项归启动台）
                var snap = Wallpaper.Compose(sc.pxW, sc.pxH, blurRadius: 0, dim: 0);

                var win = new Window
                {
                    WindowStyle = WindowStyle.None,
                    ResizeMode = ResizeMode.NoResize,
                    ShowInTaskbar = false,
                    ShowActivated = false,
                    Topmost = true,
                    WindowStartupLocation = WindowStartupLocation.Manual,
                    Left = sc.dipX,
                    Top = sc.dipY,
                    Width = sc.dipW,
                    Height = sc.dipH,
                };
                // 底图：有快照贴图，没有就纯色
                if (snap.Bitmap != null)
                {
                    win.Content = new System.Windows.Controls.Image
                    {
                        Source = snap.Bitmap,
                        Stretch = System.Windows.Media.Stretch.Fill,
                    };
                }
                else
                {
                    win.Background = new System.Windows.Media.SolidColorBrush(snap.Fallback);
                }

                win.SourceInitialized += (_, _) => ApplyToolWindowStyles(win);
                // Esc 收起（失焦收起由 Controller 统一监视，M6.1 先做 Esc + 点击遮罩）
                win.PreviewKeyDown += (_, e) =>
                {
                    if (e.Key == Key.Escape) { e.Handled = true; TidyExitRequested?.Invoke(); }
                };
                win.MouseDown += (_, _) => TidyExitRequested?.Invoke();

                win.Show();
                windows.Add(win);
            }
            visible = true;
        }

        public void HideTidy()
        {
            foreach (var w in windows) w.Close();
            windows.Clear();
            visible = false;
        }

        /// <summary>用户要退出收拢态（Esc / 点击遮罩）。</summary>
        public event Action? TidyExitRequested;

        void ApplyToolWindowStyles(Window win)
        {
            var hwnd = new WindowInteropHelper(win).Handle;
            long ex = Native.GetWindowStyle(hwnd, Native.GWL_EXSTYLE);
            Native.SetWindowStyle(hwnd, Native.GWL_EXSTYLE, ex | Native.WS_EX_TOOLWINDOW | Native.WS_EX_NOACTIVATE);
        }

        /// <summary>自检：确认每扇窗都带 TOOLWINDOW 扩展样式。</summary>
        public bool AllToolWindows()
        {
            foreach (var w in windows)
            {
                var hwnd = new WindowInteropHelper(w).Handle;
                if (hwnd == IntPtr.Zero) return false;
                long ex = Native.GetWindowStyle(hwnd, Native.GWL_EXSTYLE);
                if ((ex & Native.WS_EX_TOOLWINDOW) == 0) return false;
            }
            return true;
        }

        /// <summary>自检：读取全部屏幕信息。</summary>
        /// 逐屏 EnumDisplayMonitors + rcWork（系统算好的工作区，天然避开任务栏）+ GetDpiForMonitor 真实 DPI。
        /// （上一版用 GetDeviceCaps 估 DPI + SM_* 虚拟屏：PerMonitorV2 感知进程里两者单位不一致，任务栏判断失效——已废弃。）
        public static List<(int pxW, int pxH, double dipX, double dipY, double dipW, double dipH)> ReadScreens()
        {
            var list = new List<(int pxW, int pxH, double dipX, double dipY, double dipW, double dipH)>();
            collecting = list;
            try
            {
                EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, OnMonitorEnum, IntPtr.Zero);
            }
            finally { collecting = null; }

            if (list.Count == 0)
            {
                // 枚举失败兜底：按 1080p 全屏（极少走到）
                list.Add((pxW: 1920, pxH: 1080, dipX: 0, dipY: 0, dipW: 1920, dipH: 1080));
            }
            return list;
        }

        [ThreadStatic] static List<(int pxW, int pxH, double dipX, double dipY, double dipW, double dipH)>? collecting;

        /// <summary>EnumDisplayMonitors 回调（C# 12 lambda 不支持 ref 参数，用静态方法 + 临时收集表）。</summary>
        static bool OnMonitorEnum(IntPtr hMonitor, IntPtr hdc, ref Native.RECT rect, IntPtr lp)
        {
            var list = collecting;
            if (list == null) return true;
            var mi = new MONITORINFO { cbSize = Marshal.SizeOf<MONITORINFO>() };
            if (!GetMonitorInfo(hMonitor, ref mi)) return true;   // 跳过失败屏
            double scale = MonitorScale(hMonitor);
            int pxW = mi.rcWork.Right - mi.rcWork.Left;
            int pxH = mi.rcWork.Bottom - mi.rcWork.Top;
            list.Add((
                pxW: pxW,
                pxH: pxH,
                dipX: mi.rcWork.Left / scale,
                dipY: mi.rcWork.Top / scale,
                dipW: pxW / scale,
                dipH: pxH / scale));
            return true;   // 继续枚举
        }

        /// <summary>显示器有效 DPI（MDT_EFFECTIVE_DPI）→ 缩放系数。拿不到按 96。</summary>
        static double MonitorScale(IntPtr hMonitor)
        {
            try
            {
                if (GetDpiForMonitor(hMonitor, MDT_EFFECTIVE_DPI, out uint dx, out _) == 0 && dx > 0)
                    return dx / 96.0;
            }
            catch { }   // Win8.1 之前无 shcore 入口
            return 1.0;
        }

        const uint MDT_EFFECTIVE_DPI = 0;

        [StructLayout(LayoutKind.Sequential)]
        struct MONITORINFO
        {
            public int cbSize;
            public Native.RECT rcMonitor;
            public Native.RECT rcWork;
            public uint dwFlags;
        }

        delegate bool MonitorEnumProc(IntPtr hMonitor, IntPtr hdc, ref Native.RECT rect, IntPtr lp);

        [DllImport("user32.dll")]
        static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr clip, MonitorEnumProc proc, IntPtr lp);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        static extern bool GetMonitorInfo(IntPtr hMonitor, ref MONITORINFO lpmi);

        [DllImport("Shcore.dll")]
        static extern int GetDpiForMonitor(IntPtr hMonitor, uint dpiType, out uint dpiX, out uint dpiY);
    }
}
