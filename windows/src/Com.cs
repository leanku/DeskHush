using System;
using System.Runtime.InteropServices;

namespace DeskHush
{
    /// <summary>
    /// Shell COM 互操作（M6.2 应用索引，tech-design §10.1/§10.2）。
    /// 声明与用法同 DesktopDance 已验证实现：只调用「读」的方法，
    /// 会改东西的方法留 _ 前缀占位（从不调用），保证 vtable 位置正确。
    /// </summary>
    internal static class ShellGuids
    {
        public static readonly Guid BHID_EnumItems = new Guid("94f60519-2850-4924-aa5a-d15e84868039");
        public const uint SIGDN_NORMALDISPLAY = 0;
        public const uint SIGDN_DESKTOPABSOLUTEPARSING = 0x80028000;
        public const int SIIGBF_RESIZETOFIT = 0, SIIGBF_ICONONLY = 4;
    }

    [ComImport, Guid("43826d1e-e718-42ee-bc55-a1e261c37bfe"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IShellItem
    {
        [PreserveSig] int BindToHandler(IntPtr pbc, ref Guid bhid, ref Guid riid, [MarshalAs(UnmanagedType.IUnknown)] out object? ppv);
        [PreserveSig] int GetParent([MarshalAs(UnmanagedType.Interface)] out IShellItem? ppsi);
        [PreserveSig] int GetDisplayName(uint sigdnName, out IntPtr ppszName);
        [PreserveSig] int GetAttributes(uint sfgaoMask, out uint psfgaoAttribs);
        [PreserveSig] int Compare([MarshalAs(UnmanagedType.Interface)] IShellItem psi, uint hint, out int piOrder);
    }

    [ComImport, Guid("bcc18b79-ba16-442f-80c4-8a59c30c463b"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IShellItemImageFactory
    {
        [PreserveSig] int GetImage(Native.SIZE size, int flags, out IntPtr phbm);
    }

    [ComImport, Guid("70629033-e363-4a28-a567-0db78006e6d7"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IEnumShellItems
    {
        [PreserveSig] int Next(uint celt, [MarshalAs(UnmanagedType.Interface)] out IShellItem? rgelt, out uint pceltFetched);
        [PreserveSig] int Skip(uint celt);
        [PreserveSig] int Reset();
        [PreserveSig] int Clone([MarshalAs(UnmanagedType.Interface)] out IEnumShellItems? ppenum);
    }

    /// <summary>Shell 互操作辅助（只读）。</summary>
    internal static class Shell
    {
        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        static extern int SHCreateItemFromParsingName(string pszPath, IntPtr pbc, ref Guid riid, [MarshalAs(UnmanagedType.Interface)] out IShellItem? ppv);

        [DllImport("gdi32.dll")]
        public static extern bool DeleteObject(IntPtr hObject);

        [DllImport("gdi32.dll", EntryPoint = "GetObjectW")]
        public static extern int GetObject(IntPtr h, int c, out Native.BITMAP pv);

        [DllImport("gdi32.dll")]
        public static extern int GetDIBits(IntPtr hdc, IntPtr hbm, uint start, uint cLines, [Out] byte[] lpvBits, ref Native.BITMAPINFO lpbmi, uint usage);

        [DllImport("user32.dll")]
        public static extern IntPtr GetDC(IntPtr hWnd);

        [DllImport("user32.dll")]
        public static extern int ReleaseDC(IntPtr hWnd, IntPtr hDC);

        public static IShellItem? ItemFromPath(string path)
        {
            try
            {
                Guid iid = typeof(IShellItem).GUID;
                return SHCreateItemFromParsingName(path, IntPtr.Zero, ref iid, out IShellItem? si) == 0 ? si : null;
            }
            catch { return null; }
        }

        public static void Release(object? com)
        {
            if (com == null || !Marshal.IsComObject(com)) return;
            try { Marshal.ReleaseComObject(com); }
            catch { /* RCW 已断开等异常不致命——释放语义只保证尽力而为 */ }
        }

        public static string DisplayName(IShellItem item, uint sigdn = ShellGuids.SIGDN_NORMALDISPLAY)
        {
            if (item.GetDisplayName(sigdn, out IntPtr p) != 0 || p == IntPtr.Zero) return "";
            try { return Marshal.PtrToStringUni(p) ?? ""; }
            finally { Marshal.FreeCoTaskMem(p); }
        }

        // ---- .lnk 目标解析（M6.6「隐藏无快捷方式的应用」：UWP 快捷方式的目标是 AUMID）----

        [ComImport, Guid("00021401-0000-0000-C000-000000000046")]
        internal class ShellLinkRCW { }   // CLSID_ShellLink

        [ComImport, Guid("000214F9-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        internal interface IShellLinkW
        {
            // vtable 前两方法按序声明（GetPath → GetIDList），只调 GetIDList
            [PreserveSig] int GetPath(System.Text.StringBuilder pszFile, int cch, IntPtr pfd, uint fFlags);
            [PreserveSig] int GetIDList(out IntPtr ppidl);
        }

        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        static extern int SHCreateItemFromIDList(IntPtr pidl, ref Guid riid, [MarshalAs(UnmanagedType.Interface)] out IShellItem? ppv);

        [DllImport("ole32.dll")]
        static extern void CoTaskMemFree(IntPtr pv);

        /// <summary>解析 .lnk 目标的解析名：UWP=AUMID，经典=完整路径；失败返回 ""。</summary>
        public static string LinkTargetParsingName(string lnkPath)
        {
            try
            {
                object? obj = Activator.CreateInstance(typeof(ShellLinkRCW));
                if (obj == null || !Marshal.IsComObject(obj)) return "";
                try
                {
                    var persist = (System.Runtime.InteropServices.ComTypes.IPersistFile)obj;
                    persist.Load(lnkPath, 0);   // STGM_READ
                    var link = (IShellLinkW)obj;
                    if (link.GetIDList(out IntPtr pidl) != 0 || pidl == IntPtr.Zero) return "";
                    try
                    {
                        Guid iid = typeof(IShellItem).GUID;
                        return SHCreateItemFromIDList(pidl, ref iid, out IShellItem? item) == 0 && item != null
                            ? DisplayName(item, ShellGuids.SIGDN_DESKTOPABSOLUTEPARSING)
                            : "";
                    }
                    finally { CoTaskMemFree(pidl); }
                }
                finally { Release(obj); }
            }
            catch { return ""; }
        }

        // ---- UWP 启动（M6.3）：CLSID_ApplicationActivationManager / IID_IApplicationActivationManager ----

        public static readonly Guid CLSID_ApplicationActivationManager = new Guid("45BA127D-10A8-46EA-8AB7-56790876028E");

        [ComImport, Guid("2e941141-7f97-4072-ba69-af0f47d4bcfc"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        public interface IApplicationActivationManager
        {
            // 只需要第一个方法，首方法前置声明子集是安全的（vtable 顺序不变）
            [PreserveSig] int ActivateApplication(string appUserModelId, string arguments, int options, out uint processId);
        }

        /// <summary>按 AUMID 激活 UWP 应用。返回是否成功（PID > 0）。</summary>
        public static bool ActivateUwp(string aumid)
        {
            try
            {
                var type = Type.GetTypeFromCLSID(CLSID_ApplicationActivationManager);
                if (type == null) return false;
                var mgr = (IApplicationActivationManager?)Activator.CreateInstance(type);
                if (mgr == null) return false;
                try
                {
                    return mgr.ActivateApplication(aumid, "", 0, out uint pid) == 0 && pid != 0;
                }
                finally { Release(mgr); }
            }
            catch { return false; }
        }
    }
}
