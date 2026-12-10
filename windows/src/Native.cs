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

        // ---- 原生菜单收起（遮罩左键点击时关闭 Explorer 打开的桌面右键菜单，#32768 弹层）----
        public const int WM_CANCELMODE = 0x001F;
        public const int WM_KEYDOWN = 0x0100;
        public const int WM_KEYUP = 0x0101;
        public const int VK_ESCAPE = 0x1B;

        // ---- 低级鼠标钩子（菜单弹出期间观察外部点击——菜单持有鼠标捕获，普通窗口收不到点击）----
        public const int WH_MOUSE_LL = 14;
        // ---- 低级键盘钩子（贪吃蛇自己玩：遮罩窗 NOACTIVATE 收不到键盘焦点，全局钩取方向键）----
        public const int WH_KEYBOARD_LL = 13;
        public const int WM_LBUTTONDOWN = 0x0201;
        public const int WM_RBUTTONDOWN = 0x0204;

        [StructLayout(LayoutKind.Sequential)]
        public struct KBDLLHOOKSTRUCT
        {
            public uint vkCode;
            public uint scanCode;
            public uint flags;
            public uint time;
            public IntPtr extraInfo;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct MSLLHOOKSTRUCT
        {
            public POINT pt;
            public uint mouseData;
            public uint flags;
            public uint time;
            public IntPtr extraInfo;
        }

        public delegate IntPtr HookProc(int code, IntPtr wParam, IntPtr lParam);

        [DllImport("user32.dll")]
        public static extern IntPtr SetWindowsHookEx(int idHook, HookProc proc, IntPtr hMod, uint threadId);

        [DllImport("user32.dll")]
        public static extern bool UnhookWindowsHookEx(IntPtr hhk);

        [DllImport("user32.dll")]
        public static extern IntPtr CallNextHookEx(IntPtr hhk, int code, IntPtr wParam, IntPtr lParam);

        [DllImport("user32.dll")]
        public static extern bool IsWindowVisible(IntPtr hWnd);

        [DllImport("user32.dll")]
        public static extern bool GetCursorPos(out POINT pt);

        [DllImport("user32.dll")]
        public static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, IntPtr lParam);

        [DllImport("user32.dll")]
        public static extern bool PostMessage(IntPtr hWnd, int msg, IntPtr wParam, IntPtr lParam);

        // ---- 失焦退出判定（前台窗口是否本进程：设置窗/托盘菜单不触发启动台退出）----
        [DllImport("user32.dll")]
        public static extern IntPtr GetForegroundWindow();

        // ---- 桌面右键菜单「正主化」：转发 WM_CONTEXTMENU 前把桌面宿主设为前台，
        // 否则菜单以后台线程形态弹出——不会因外部点击而消失（Raymond Chen 经典结论）----
        [DllImport("user32.dll")]
        public static extern bool SetForegroundWindow(IntPtr hWnd);

        public const uint GA_ROOT = 2;

        [DllImport("user32.dll")]
        public static extern IntPtr GetAncestor(IntPtr hWnd, uint gaFlags);

        // ---- 注入真实键盘输入（菜单收起兜底：PostMessage 的 ESC 会被菜单循环忽略，
        // 真实输入进入系统输入流，菜单模式激活时键盘捕获方就是菜单循环）----
        [StructLayout(LayoutKind.Sequential)]
        public struct INPUT
        {
            public uint type;          // 1 = INPUT_KEYBOARD
            public KeyboardInput u;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct KeyboardInput
        {
            public ushort wVk;
            public ushort wScan;
            public uint dwFlags;       // 2 = KEYEVENTF_KEYUP
            public uint time;
            public IntPtr dwExtraInfo;
        }

        public const uint INPUT_KEYBOARD = 1;
        public const uint KEYEVENTF_KEYUP = 0x0002;

        [DllImport("user32.dll", SetLastError = true)]
        public static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);

        [DllImport("user32.dll")]
        public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);

        [DllImport("user32.dll")]
        public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);

        // ---- 桌面图标真实顺序（跨进程读 Explorer 的 SysListView32，DesktopIconReader 用）----
        public const int LVM_GETITEMCOUNT = 0x1004;
        public const int LVM_GETITEMPOSITION = 0x1010;      // LVM_FIRST+16
        public const int LVM_GETITEMTEXTW = 0x1073;         // LVM_FIRST+115
        public const uint LVIF_TEXT = 0x0001;
        public const uint PROCESS_VM_OPERATION = 0x0008;
        public const uint PROCESS_VM_READ = 0x0010;
        public const uint PROCESS_QUERY_INFORMATION = 0x0400;
        public const uint MEM_COMMIT = 0x1000;
        public const uint MEM_RESERVE = 0x2000;
        public const uint PAGE_READWRITE = 0x04;
        public const uint MEM_RELEASE = 0x8000;
        public const uint SMTO_ABORTIFHUNG = 0x0002;

        /// <summary>带超时的同步消息（目标线程挂起时不阻塞调用方——Explorer 忙时兜底）。</summary>
        [DllImport("user32.dll", SetLastError = true)]
        public static extern IntPtr SendMessageTimeout(IntPtr hWnd, int msg, IntPtr wParam, IntPtr lParam,
            uint fuFlags, uint uTimeout, out IntPtr lpdwResult);

        [StructLayout(LayoutKind.Sequential)]
        public struct LVITEMW
        {
            public uint mask;
            public int iItem;
            public uint iSubItem;
            public uint state;
            public uint stateMask;
            public IntPtr pszText;
            public int cchTextMax;
            public int iImage;
            public IntPtr lParam;
            public ushort iIndent;
            public uint iGroupId;
            public uint cColumns;
            public IntPtr puColumns;
            public IntPtr piColFmt;
            public int iGroup;
        }

        [DllImport("kernel32.dll")]
        public static extern IntPtr OpenProcess(uint access, bool inheritHandle, uint processId);

        [DllImport("kernel32.dll")]
        public static extern IntPtr VirtualAllocEx(IntPtr hProcess, IntPtr address, IntPtr size, uint type, uint protect);

        [DllImport("kernel32.dll")]
        public static extern bool VirtualFreeEx(IntPtr hProcess, IntPtr address, IntPtr size, uint freeType);

        [DllImport("kernel32.dll")]
        public static extern bool ReadProcessMemory(IntPtr hProcess, IntPtr baseAddress, byte[] buffer, IntPtr size, out IntPtr read);

        [DllImport("kernel32.dll")]
        public static extern bool WriteProcessMemory(IntPtr hProcess, IntPtr baseAddress, byte[] buffer, IntPtr size, out IntPtr written);

        [DllImport("kernel32.dll")]
        public static extern bool CloseHandle(IntPtr hObject);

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
