using System;
using System.Collections.Generic;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;

namespace DeskHush
{
    /// <summary>
    /// 桌面图标真实顺序读取（tech-design 2026-12-10 定案）：让桌面钉选层的条目顺序
    /// 与原桌面一致。桌面图标本质 = Explorer 进程里的 SysListView32 列表控件
    /// （Progman → SHELLDLL_DefView → FolderView，壁纸轮换等场景挂在 WorkerW 下需兜底枚举）。
    /// 做法：跨进程 LVM_GETITEMPOSITION（图标坐标）+ LVM_GETITEMTEXTW（名称文本），
    /// 行优先（y 聚簇成行 → x 升序）还原真实阅读顺序，返回标签序列。
    /// 任一环节失败（句柄找不到 / 打不开进程 / 消息超时 200ms）→ 返回 null，调用方回落默认序。
    /// 结果缓存 10s（图标坐标不会高频变化，避免每次 Refresh 都跨进程扫）。
    /// </summary>
    public static class DesktopIconReader
    {
        const uint MsgTimeoutMs = 200;
        const int TextCch = 260;
        static readonly DateTime Epoch = default;
        static List<string>? cache;
        static DateTime cachedAt = Epoch;

        /// <summary>当前桌面图标的标签序列（行优先阅读顺序）；失败返回 null。带 10s 缓存。</summary>
        public static List<string>? ReadLabels()
        {
            var now = DateTime.UtcNow;
            if (cache != null && (now - cachedAt).TotalSeconds < 10) return cache;

            List<string>? result = null;
            try
            {
                var items = ReadItems();
                result = items != null ? OrderByRows(items.Select(i => (i.Label, i.X, i.Y)).ToList()) : null;
            }
            catch { /* 静默回落 */ }

            cache = result;
            cachedAt = now;
            return result;
        }

        /// <summary>清缓存（索引重建/设置变更后强制重读）。</summary>
        public static void Invalidate() => cache = null;

        // ---- 跨进程枚举：坐标 + 标签 ----

        struct IconItem { public string Label; public int X, Y; }

        static List<IconItem>? ReadItems()
        {
            IntPtr list = FindDesktopListView();
            if (list == IntPtr.Zero) return null;

            IntPtr result;
            if (Native.SendMessageTimeout(list, Native.LVM_GETITEMCOUNT, IntPtr.Zero, IntPtr.Zero,
                    Native.SMTO_ABORTIFHUNG, MsgTimeoutMs, out result) == IntPtr.Zero)
                return null;
            int count = (int)result;
            if (count <= 0 || count > 512) return null;   // 上限防御：桌面图标不会过千

            Native.GetWindowThreadProcessId(list, out uint pid);
            IntPtr proc = Native.OpenProcess(
                Native.PROCESS_VM_OPERATION | Native.PROCESS_VM_READ | Native.PROCESS_QUERY_INFORMATION,
                false, pid);
            if (proc == IntPtr.Zero) return null;

            // 远端内存布局：POINT(16B) | LVITEMW(偏移64) | 文本缓冲(偏移512, 260 WCHAR)
            IntPtr remote = Native.VirtualAllocEx(proc, IntPtr.Zero, (IntPtr)1040,
                Native.MEM_COMMIT | Native.MEM_RESERVE, Native.PAGE_READWRITE);
            if (remote == IntPtr.Zero) { Native.CloseHandle(proc); return null; }

            var textBuf = new byte[TextCch * 2];
            var lvitemBuf = new byte[Marshal.SizeOf<Native.LVITEMW>()];
            var pointBuf = new byte[16];
            var items = new List<IconItem>(count);

            try
            {
                for (int i = 0; i < count; i++)
                {
                    // ① 坐标：LVM_GETITEMPOSITION 往远端 POINT 写 {x,y}
                    if (Native.SendMessageTimeout(list, Native.LVM_GETITEMPOSITION, (IntPtr)i,
                            remote, Native.SMTO_ABORTIFHUNG, MsgTimeoutMs, out _) == IntPtr.Zero)
                        return null;
                    if (!Native.ReadProcessMemory(proc, remote, pointBuf, (IntPtr)16, out _))
                        return null;
                    int x = BitConverter.ToInt32(pointBuf, 0), y = BitConverter.ToInt32(pointBuf, 4);

                    // ② 标签：远端 LVITEMW(mask=LVIF_TEXT, pszText=远端文本缓冲) → LVM_GETITEMTEXTW
                    var li = new Native.LVITEMW
                    {
                        mask = Native.LVIF_TEXT,
                        iItem = i,
                        iSubItem = 0,
                        pszText = IntPtr.Add(remote, 512),
                        cchTextMax = TextCch,
                    };
                    var tmp = Marshal.AllocHGlobal(lvitemBuf.Length);
                    try
                    {
                        Marshal.StructureToPtr(li, tmp, false);
                        Marshal.Copy(tmp, lvitemBuf, 0, lvitemBuf.Length);
                    }
                    finally { Marshal.FreeHGlobal(tmp); }
                    if (!Native.WriteProcessMemory(proc, IntPtr.Add(remote, 64), lvitemBuf,
                            (IntPtr)lvitemBuf.Length, out _))
                        return null;
                    if (Native.SendMessageTimeout(list, Native.LVM_GETITEMTEXTW, (IntPtr)i,
                            IntPtr.Add(remote, 64), Native.SMTO_ABORTIFHUNG, MsgTimeoutMs, out _) == IntPtr.Zero)
                        return null;
                    if (!Native.ReadProcessMemory(proc, IntPtr.Add(remote, 512), textBuf,
                            (IntPtr)textBuf.Length, out _))
                        return null;
                    string label = Encoding.Unicode.GetString(textBuf, 0, TextCch * 2);
                    int nul = label.IndexOf('\0');
                    if (nul >= 0) label = label[..nul];

                    items.Add(new IconItem { Label = label, X = x, Y = y });
                }
            }
            finally
            {
                Native.VirtualFreeEx(proc, remote, IntPtr.Zero, Native.MEM_RELEASE);
                Native.CloseHandle(proc);
            }

            return items;
        }

        /// <summary>找桌面图标列表控件句柄：Progman → SHELLDLL_DefView → SysListView32；
        /// SHELLDLL_DefView 不在 Progman 下（壁纸轮换/部分 Win11 场景挂 WorkerW）时兜底枚举。</summary>
        static IntPtr FindDesktopListView()
        {
            IntPtr progman = Native.FindWindow("Progman", null);
            IntPtr defView = progman != IntPtr.Zero
                ? Native.FindWindowEx(progman, IntPtr.Zero, "SHELLDLL_DefView", null)
                : IntPtr.Zero;
            if (progman != IntPtr.Zero && defView != IntPtr.Zero)
                return Native.FindWindowEx(defView, IntPtr.Zero, "SysListView32", "FolderView");

            IntPtr worker = IntPtr.Zero;
            while ((worker = Native.FindWindowEx(IntPtr.Zero, worker, "WorkerW", null)) != IntPtr.Zero)
            {
                defView = Native.FindWindowEx(worker, IntPtr.Zero, "SHELLDLL_DefView", null);
                if (defView != IntPtr.Zero)
                    return Native.FindWindowEx(defView, IntPtr.Zero, "SysListView32", "FolderView");
            }
            return IntPtr.Zero;
        }

        // ---- 行优先排序（纯函数，SelfTest 直测）----

        /// <summary>按「行优先：y 聚簇成行 → 行内 x 升序」还原桌面阅读顺序，返回标签序列。
        /// 行判定：y 相差 ≤ 24px（网格对齐下同行波动极小；拖歪一格仍在容差内）视为同一行。</summary>
        public static List<string> OrderByRows(List<(string Label, int X, int Y)> items)
        {
            var sorted = new List<(string Label, int X, int Y)>(items);
            sorted.Sort((a, b) => a.Y != b.Y ? a.Y.CompareTo(b.Y) : a.X.CompareTo(b.X));

            var result = new List<string>(sorted.Count);
            int rowY = int.MinValue;
            var row = new List<(string Label, int X, int Y)>();
            foreach (var it in sorted)
            {
                if (row.Count > 0 && it.Y - rowY > 24) { FlushRow(row, result); row.Clear(); }
                if (row.Count == 0) rowY = it.Y;
                row.Add(it);
            }
            FlushRow(row, result);
            return result;
        }

        static void FlushRow(List<(string Label, int X, int Y)> row, List<string> result)
        {
            row.Sort((a, b) => a.X.CompareTo(b.X));
            foreach (var it in row) result.Add(it.Label);
        }
    }
}
