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
    /// 覆盖窗控制器：每屏一窗，铺「纯壁纸快照」（只藏图标文件，不模糊不压暗——对齐 Mac 收拢语义）。
    /// Z 序（M6.6 修复，对齐 DesktopDance Stage.cs）：遮罩**不用 Topmost**——Topmost 会盖住所有
    /// 普通窗口（Mac 收拢态应用照常可见，属对齐偏差）；改为 HWND_BOTTOM 钉底 + WM_WINDOWPOSCHANGING
    /// 强制回底 + 层级自检（被桌面图标层盖住时插到其正上方）——落在「桌面图标之上、一切应用之下」。
    /// </summary>
    public sealed class OverlayController
    {
        readonly List<OverlayTidyWindow> windows = new();
        volatile bool visible;

        public bool Visible => visible;

        /// <summary>显示收拢遮罩：每屏一窗。</summary>
        public void ShowTidy(IReadOnlyList<(int pxW, int pxH, double dipX, double dipY, double dipW, double dipH)> screens)
        {
            if (visible) return;
            foreach (var sc in screens)
            {
                // 收拢态 = 壁纸原样覆盖（blur=0/dim=0）；模糊+压暗是启动台专属（Mac §7.3 的外观项归启动台）
                var snap = Wallpaper.Compose(sc.pxW, sc.pxH, blurRadius: 0, dim: 0);

                var win = new OverlayTidyWindow
                {
                    WindowStyle = WindowStyle.None,
                    ResizeMode = ResizeMode.NoResize,
                    ShowInTaskbar = false,
                    ShowActivated = false,
                    WindowStartupLocation = WindowStartupLocation.Manual,
                    Left = sc.dipX,
                    Top = sc.dipY,
                    Width = sc.dipW,
                    Height = sc.dipH,
                };
                // 底图：有快照贴图，没有就纯色；之上叠桌面钉选层（收拢时显示钉选条目）
                var shelf = new DesktopShelfHost();
                win.Shelf = shelf;
                if (snap.Bitmap != null)
                {
                    win.Content = new System.Windows.Controls.Grid
                    {
                        Children =
                        {
                            new System.Windows.Controls.Image
                            {
                                Source = snap.Bitmap,
                                Stretch = System.Windows.Media.Stretch.Fill,
                            },
                            shelf,
                        },
                    };
                }
                else
                {
                    win.Background = new System.Windows.Media.SolidColorBrush(snap.Fallback);
                    win.Content = shelf;
                }

                // Esc 兜底（窗偶获焦点时）；正常退出走收拢热键 / 托盘 toggle（M6.5 对齐 Mac 点击无动作）
                win.PreviewKeyDown += (_, e) =>
                {
                    if (e.Key == Key.Escape) { e.Handled = true; TidyExitRequested?.Invoke(); }
                };

                win.Open();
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

        /// <summary>用户要退出收拢态（Esc 兜底）。</summary>
        public event Action? TidyExitRequested;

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

    /// <summary>
    /// 收拢遮罩窗（M6.6 重构，机制对标 DesktopDance Stage.cs，实现独立编写）：
    /// Z 序落在「桌面图标层之上、一切普通窗口之下」——收拢只藏图标，应用照常可见（Mac 语义）。
    /// 三件套：①SetWindowPos(HWND_BOTTOM) 压底 ②WM_WINDOWPOSCHANGING 钩住任何上提强制回底
    /// ③层级自检：若被桌面 host（Progman/WorkerW）盖住，插到它正上方并停用钉底。
    /// WS_EX_TOOLWINDOW 不进 Alt+Tab；WM_MOUSEACTIVATE→MA_NOACTIVATE 点击不抢焦点。
    /// </summary>
    public sealed class OverlayTidyWindow : Window
    {
        IntPtr hwnd;
        bool pinnedAboveDesktop;

        /// <summary>桌面钉选层（收拢时壁纸之上显示钉选条目；总开关关 = Clear 不装载）。</summary>
        public DesktopShelfHost? Shelf { get; set; }

        /// <summary>创建窗口句柄 → 扩展样式 → 事件钩子 → 压底 → 自检层级。</summary>
        public void Open()
        {
            var helper = new WindowInteropHelper(this);
            hwnd = helper.EnsureHandle();
            long ex = Native.GetWindowStyle(hwnd, Native.GWL_EXSTYLE);
            Native.SetWindowStyle(hwnd, Native.GWL_EXSTYLE, ex | Native.WS_EX_TOOLWINDOW | Native.WS_EX_NOACTIVATE);
            HwndSource.FromHwnd(hwnd)?.AddHook(WndProc);
            // 右键转发给桌面图标层：系统原生桌面菜单照常弹出（左键仍无动作，M6.5 语义）
            MouseRightButtonUp += (_, _) => ForwardDesktopContextMenu();
            ToBottom();
            Show();
            ToBottom();
            CheckLayer();
            // 钉选层：首次装载 + 索引/设置/钉选清单变更即时刷新（后台线程事件切 UI 线程）
            OnShelfRefresh();
            AppIndex.Changed += OnShelfRefresh;
            Settings.Changed += OnShelfRefresh;
            DesktopStore.Changed += OnShelfRefresh;
            if (Shelf != null)
            {
                // 动效：遮挡判定（启动台探针全局 + 前台全屏他进程窗口覆盖本屏）随 1s 轮询重判
                Shelf.MotionExtraOcclusion = ComputeOccluded;
                // 上屏启动 / 下屏停止动效驱动（功耗状态机的窗口可见性维度）
                IsVisibleChanged += (_, e) =>
                {
                    if ((bool)e.NewValue) Shelf.OnShown(); else Shelf.OnHidden();
                };
            }
            Closed += (_, _) =>
            {
                AppIndex.Changed -= OnShelfRefresh;
                Settings.Changed -= OnShelfRefresh;
                DesktopStore.Changed -= OnShelfRefresh;
                Shelf?.OnHidden();
            };
        }

        /// <summary>前台全屏他进程窗口是否覆盖本遮罩窗（物理像素矩形包含判定，对齐 Mac 全屏应用遮挡）。</summary>
        bool ComputeOccluded()
        {
            var fw = Native.GetForegroundWindow();
            if (fw == IntPtr.Zero || fw == hwnd) return false;
            Native.GetWindowThreadProcessId(fw, out uint pid);
            if (pid == (uint)Environment.ProcessId) return false;   // 自家窗口不算遮挡（启动台有独立探针）
            if (!Native.GetWindowRect(fw, out var r) || !Native.GetWindowRect(hwnd, out var mine)) return false;
            return r.Left <= mine.Left && r.Top <= mine.Top && r.Right >= mine.Right && r.Bottom >= mine.Bottom;
        }

        void OnShelfRefresh()
        {
            if (Dispatcher.CheckAccess()) Shelf?.Refresh();
            else Dispatcher.BeginInvoke(new Action(() => Shelf?.Refresh()));
        }

        /// <summary>定位桌面图标列表（Progman/WorkerW → SHELLDLL_DefView → SysListView32）。</summary>
        static IntPtr FindDesktopListView()
        {
            IntPtr host = FindDesktopHost();
            if (host == IntPtr.Zero) return IntPtr.Zero;
            IntPtr defView = Native.FindWindowEx(host, IntPtr.Zero, "SHELLDLL_DefView", null);
            if (defView == IntPtr.Zero) return IntPtr.Zero;
            return Native.FindWindowEx(defView, IntPtr.Zero, "SysListView32", null);
        }

        /// <summary>把遮罩上的右键转成桌面列表的 WM_CONTEXTMENU（屏幕坐标）。
        /// 必须 PostMessage：SendMessage 会阻塞本线程直到菜单关闭——期间窗体无响应，菜单永远点不掉。</summary>
        void ForwardDesktopContextMenu()
        {
            try
            {
                IntPtr listview = FindDesktopListView();
                if (listview == IntPtr.Zero) return;
                if (!Native.GetCursorPos(out Native.POINT pt)) return;
                Native.PostMessage(listview, Native.WM_CONTEXTMENU, listview,
                    (IntPtr)((pt.Y << 16) | (pt.X & 0xFFFF)));
            }
            catch { /* 转发失败不致命 */ }
        }

        void ToBottom()
        {
            if (hwnd == IntPtr.Zero) return;
            Native.SetWindowPos(hwnd, Native.HWND_BOTTOM, 0, 0, 0, 0,
                Native.SWP_NOMOVE | Native.SWP_NOSIZE | Native.SWP_NOACTIVATE);
        }

        /// <summary>装着桌面图标的顶层窗口（通常 Progman；部分情况是 WorkerW）。只找不碰。</summary>
        static IntPtr FindDesktopHost()
        {
            IntPtr progman = Native.FindWindow("Progman", null);
            if (progman != IntPtr.Zero && Native.FindWindowEx(progman, IntPtr.Zero, "SHELLDLL_DefView", null) != IntPtr.Zero)
                return progman;
            IntPtr w = IntPtr.Zero;
            for (int guard = 0; guard < 200; guard++)
            {
                w = Native.FindWindowEx(IntPtr.Zero, w, "WorkerW", null);
                if (w == IntPtr.Zero) break;
                if (Native.FindWindowEx(w, IntPtr.Zero, "SHELLDLL_DefView", null) != IntPtr.Zero) return w;
            }
            return IntPtr.Zero;
        }

        /// <summary>a 是否压在 b 上面（沿 Z 序从 a 往下找 b）。</summary>
        static bool IsAbove(IntPtr a, IntPtr b)
        {
            IntPtr w = a;
            for (int guard = 0; guard < 5000 && w != IntPtr.Zero; guard++)
            {
                w = Native.GetWindow(w, Native.GW_HWNDNEXT);
                if (w == b) return true;
            }
            return false;
        }

        /// <summary>
        /// 确认遮罩在桌面图标之上。正常「压底」即「只比桌面高一层」；
        /// 若桌面窗口反而压住了遮罩，把自己插到它正上方并停用钉底（否则壁纸快照看不见，露出真桌面）。
        /// </summary>
        void CheckLayer()
        {
            try
            {
                IntPtr host = FindDesktopHost();
                if (host == IntPtr.Zero) return;   // 没找到桌面窗口，保持钉底策略
                if (!IsAbove(host, hwnd)) return;  // 遮罩在桌面之上 = 正常
                IntPtr prev = Native.GetWindow(host, Native.GW_HWNDPREV);
                if (prev != IntPtr.Zero && prev != hwnd)
                {
                    pinnedAboveDesktop = true;
                    Native.SetWindowPos(hwnd, prev, 0, 0, 0, 0,
                        Native.SWP_NOMOVE | Native.SWP_NOSIZE | Native.SWP_NOACTIVATE);
                }
            }
            catch { /* 层级检查失败不致命：保持当前 Z 序 */ }
        }

        IntPtr WndProc(IntPtr h, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
        {
            if (msg == Native.WM_WINDOWPOSCHANGING && lParam != IntPtr.Zero)
            {
                // 任何人想把它往上提，都改回压底（pinnedAboveDesktop 时放行——须留在桌面正上方）
                var wp = Marshal.PtrToStructure<Native.WINDOWPOS>(lParam);
                if (!pinnedAboveDesktop && (wp.flags & Native.SWP_NOZORDER) == 0
                    && wp.hwndInsertAfter != Native.HWND_BOTTOM)
                {
                    wp.hwndInsertAfter = Native.HWND_BOTTOM;
                    Marshal.StructureToPtr(wp, lParam, false);
                }
            }
            else if (msg == Native.WM_MOUSEACTIVATE)
            {
                handled = true;
                return new IntPtr(Native.MA_NOACTIVATE);
            }
            return IntPtr.Zero;
        }
    }
}
