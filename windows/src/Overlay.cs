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
        public sealed class ScreenSnapshot
        {
            public int PxW, PxH;             // 物理像素
            public Wallpaper.Curtain Curtain = new();
        }

        readonly List<Window> windows = new();
        volatile bool visible;

        public bool Visible => visible;

        /// <summary>显示收拢遮罩。dipW/dipH 等屏幕信息由调用方（SelfTest/Program）从 MONITORINFO 读出。</summary>
        public void ShowTidy(IReadOnlyList<(int pxW, int pxH, double dipX, double dipY, double dipW, double dipH)> screens)
        {
            if (visible) return;
            var s = Settings.Current;
            foreach (var sc in screens)
            {
                var snap = new ScreenSnapshot { PxW = sc.pxW, PxH = sc.pxH };
                snap.Curtain = Wallpaper.Compose(sc.pxW, sc.pxH, s.BlurRadius, s.BackgroundDim);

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
                if (snap.Curtain.Bitmap != null)
                {
                    win.Content = new System.Windows.Controls.Image
                    {
                        Source = snap.Curtain.Bitmap,
                        Stretch = System.Windows.Media.Stretch.Fill,
                    };
                }
                else
                {
                    win.Background = new System.Windows.Media.SolidColorBrush(snap.Curtain.Fallback);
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

        /// <summary>自检：读取全部屏幕信息（MONITORINFO + 物理像素）。</summary>
        public static List<(int pxW, int pxH, double dipX, double dipY, double dipW, double dipH)> ReadScreens()
        {
            var list = new List<(int pxW, int pxH, double dipX, double dipY, double dipW, double dipH)>();
            // M6.1 简化：按虚拟屏一扇窗（多屏逐屏枚举随 M6.3 网格一起做，tech-design §10.2）
            int virtW = Native.GetSystemMetrics(Native.SM_CXVIRTUALSCREEN);
            int virtH = Native.GetSystemMetrics(Native.SM_CYVIRTUALSCREEN);
            int x = Native.GetSystemMetrics(Native.SM_XVIRTUALSCREEN);
            int y = Native.GetSystemMetrics(Native.SM_YVIRTUALSCREEN);
            if (virtW <= 0 || virtH <= 0) { virtW = 1920; virtH = 1080; x = 0; y = 0; }
            // DPI：主屏比例（GetDpiForMonitor 需要 hMonitor，M6.3 逐屏时接入；先用 GDC 比例近似）
            double scale = DwmScale();
            list.Add((pxW: (int)Math.Round(virtW * scale), pxH: (int)Math.Round(virtH * scale),
                      dipX: x, dipY: y, dipW: virtW, dipH: virtH));
            return list;
        }

        /// <summary>取主屏 DPI 缩放（GDI 桌面 DC 的逻辑-物理换算，M6.3 换 GetDpiForMonitor 逐屏）。</summary>
        static double DwmScale()
        {
            try
            {
                IntPtr dc = GetDC(IntPtr.Zero);
                try
                {
                    int logicalW = GetDeviceCaps(dc, 8);    // HORZRES
                    int physicalW = GetDeviceCaps(dc, 118); // DESKTOPHORZRES
                    if (logicalW > 0 && physicalW > logicalW) return (double)physicalW / logicalW;
                }
                finally { ReleaseDC(IntPtr.Zero, dc); }
            }
            catch { }
            return 1.0;
        }

        [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr hWnd);
        [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr hWnd, IntPtr hDC);
        [DllImport("gdi32.dll")] static extern int GetDeviceCaps(IntPtr hdc, int index);
    }
}
