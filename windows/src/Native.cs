using System;
using System.Runtime.InteropServices;

namespace DeskHush
{
    /// <summary>
    /// Win32 P/Invoke 子集（M6.1 骨架所需）。tech-design §10.1：
    /// 只声明用到的 API，后续里程碑（图标提取/桌面枚举）按需追加。
    /// </summary>
    public static class Native
    {
        // ---- 消息 ----
        public const uint WM_HOTKEY = 0x0312;
        public const uint WM_APP = 0x8000;

        // ---- 热键修饰键（RegisterHotKey 语义，与 Mac Carbon 位不同，平台各自存值）----
        public const uint MOD_ALT = 0x0001;
        public const uint MOD_CONTROL = 0x0002;
        public const uint MOD_SHIFT = 0x0004;
        public const uint MOD_WIN = 0x0008;
        public const uint MOD_NOREPEAT = 0x4000;

        // ---- 扩展窗口样式 ----
        public const int GWL_EXSTYLE = -20;
        public const int WS_EX_TOOLWINDOW = 0x0080;    // 不进 Alt+Tab
        public const int WS_EX_NOACTIVATE = 0x0800;    // 点击不抢焦点

        // ---- 全屏独占检测（SHQueryUserNotificationState）----
        public enum QUERY_USER_NOTIFICATION_STATE
        {
            QUNS_NOT_PRESENT = 1,
            QUNS_BUSY = 2,
            QUNS_RUNNING_D3D_FULL_SCREEN = 3,
            QUNS_PRESENTATION_MODE = 4,
            QUNS_ACCEPTS_NOTIFICATIONS = 5,
            QUNS_QUIET_TIME = 6,
            QUNS_APP = 7,
        }

        [DllImport("shell32.dll")]
        public static extern int SHQueryUserNotificationState(out QUERY_USER_NOTIFICATION_STATE state);

        // ---- 热键 ----
        [DllImport("user32.dll", SetLastError = true)]
        public static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);

        [DllImport("user32.dll", SetLastError = true)]
        public static extern bool UnregisterHotKey(IntPtr hWnd, int id);

        [DllImport("kernel32.dll")]
        public static extern uint GetCurrentThreadId();

        // ---- 消息循环 ----
        [StructLayout(LayoutKind.Sequential)]
        public struct MSG
        {
            public IntPtr hwnd;
            public uint message;
            public IntPtr wParam;
            public IntPtr lParam;
            public uint time;
            public POINT pt;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct POINT { public int X, Y; }

        [StructLayout(LayoutKind.Sequential)]
        public struct RECT { public int Left, Top, Right, Bottom; }

        [StructLayout(LayoutKind.Sequential)]
        public struct SIZE { public int CX, CY; }

        [StructLayout(LayoutKind.Sequential)]
        public struct BITMAP { public int bmType, bmWidth, bmHeight, bmWidthBytes; public ushort bmPlanes, bmBitsPixel; public IntPtr bmBits; }

        [StructLayout(LayoutKind.Sequential)]
        public struct BITMAPINFOHEADER { public uint biSize; public int biWidth, biHeight; public ushort biPlanes, biBitCount; public uint biCompression, biSizeImage, biXPelsPerMeter, biYPelsPerMeter; public uint biClrUsed, biClrImportant; }

        [StructLayout(LayoutKind.Sequential)]
        public struct BITMAPINFO { public BITMAPINFOHEADER biHeader; public uint biColors; }

        [DllImport("user32.dll", EntryPoint = "GetMessageW")]
        public static extern int GetMessage(out MSG msg, IntPtr hWnd, uint minFilter, uint maxFilter);

        [DllImport("user32.dll", EntryPoint = "PeekMessageW")]
        public static extern int PeekMessage(out MSG msg, IntPtr hWnd, uint minFilter, uint maxFilter, uint remove);

        [DllImport("user32.dll", EntryPoint = "PostThreadMessageW")]
        public static extern bool PostThreadMessage(uint threadId, uint msg, IntPtr wParam, IntPtr lParam);

        // ---- 窗口样式（覆盖窗：不进 Alt+Tab、不抢焦点）----
        [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")]
        public static extern IntPtr GetWindowLongPtr(IntPtr hWnd, int index);

        [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW")]
        public static extern IntPtr SetWindowLongPtr(IntPtr hWnd, int index, IntPtr newLong);

        // 32 位进程回退（DelAndRelocate 不做，直接声明 32 位版本在运行时选用）
        [DllImport("user32.dll", EntryPoint = "GetWindowLongW")]
        public static extern int GetWindowLong(IntPtr hWnd, int index);

        [DllImport("user32.dll", EntryPoint = "SetWindowLongW")]
        public static extern int SetWindowLong(IntPtr hWnd, int index, int newLong);

        // ---- Z 序控制（收拢遮罩钉底：桌面图标层之上、普通窗口之下；DesktopDance Stage.cs 已验证）----
        public const uint WM_WINDOWPOSCHANGING = 0x0046;
        public const uint WM_MOUSEACTIVATE = 0x0021;
        public const int MA_NOACTIVATE = 3;
        public static readonly IntPtr HWND_BOTTOM = new IntPtr(1);
        public const uint SWP_NOSIZE = 0x0001;
        public const uint SWP_NOMOVE = 0x0002;
        public const uint SWP_NOACTIVATE = 0x0010;
        public const uint SWP_NOZORDER = 0x0004;
        public const uint GW_HWNDNEXT = 2;
        public const uint GW_HWNDPREV = 3;

        [StructLayout(LayoutKind.Sequential)]
        public struct WINDOWPOS
        {
            public IntPtr hwnd;
            public IntPtr hwndInsertAfter;
            public int x, y, cx, cy;
            public uint flags;
        }

        [DllImport("user32.dll")]
        public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int x, int y, int cx, int cy, uint uFlags);

        [DllImport("user32.dll")]
        public static extern IntPtr GetWindow(IntPtr hWnd, uint cmd);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern IntPtr FindWindow(string lpClassName, string? lpWindowName);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string? className, string? windowName);

        // ---- 桌面右键菜单转发（遮罩右键 → 桌面图标层）----
        public const int WM_CONTEXTMENU = 0x007B;

        [DllImport("user32.dll")]
        public static extern bool GetCursorPos(out POINT pt);

        [DllImport("user32.dll")]
        public static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, IntPtr lParam);

        [DllImport("user32.dll")]
        public static extern bool PostMessage(IntPtr hWnd, int msg, IntPtr wParam, IntPtr lParam);

        // ---- 失焦退出判定（前台窗口是否本进程：设置窗/托盘菜单不触发启动台退出）----
        [DllImport("user32.dll")]
        public static extern IntPtr GetForegroundWindow();

        [DllImport("user32.dll")]
        public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);

        [DllImport("user32.dll")]
        public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);

        // ---- 壁纸路径（注册表之外的兜底：SPI_GETDESKWALLPAPER）----
        public const uint SPI_GETDESKWALLPAPER = 0x006B;

        [DllImport("user32.dll", EntryPoint = "SystemParametersInfoW", CharSet = CharSet.Unicode)]
        public static extern bool SystemParametersInfo(uint action, uint uiParam, System.Text.StringBuilder pvParam, uint fWinIni);

        // ---- 多屏与 DPI ----
        [StructLayout(LayoutKind.Sequential)]
        public struct MONITORINFO
        {
            public int cbSize;
            public RECT rcMonitor;
            public RECT rcWork;
            public uint dwFlags;
        }

        [DllImport("user32.dll")]
        public static extern IntPtr MonitorFromPoint(POINT pt, uint flags);

        [DllImport("user32.dll")]
        public static extern bool GetMonitorInfo(IntPtr hMonitor, ref MONITORINFO info);

        [DllImport("user32.dll")]
        public static extern int GetSystemMetrics(int index);

        public const int SM_XVIRTUALSCREEN = 76;
        public const int SM_YVIRTUALSCREEN = 77;
        public const int SM_CXVIRTUALSCREEN = 78;
        public const int SM_CYVIRTUALSCREEN = 79;

        /// <summary>32/64 位通用的窗口样式读写（x86 下走 GetWindowLongW）。</summary>
        public static long GetWindowStyle(IntPtr hWnd, int index)
        {
            return IntPtr.Size == 8 ? GetWindowLongPtr(hWnd, index).ToInt64() : GetWindowLong(hWnd, index);
        }

        public static void SetWindowStyle(IntPtr hWnd, int index, long value)
        {
            if (IntPtr.Size == 8) SetWindowLongPtr(hWnd, index, new IntPtr(value));
            else SetWindowLong(hWnd, index, (int)value);
        }
    }
}
