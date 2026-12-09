using System;
using System.Collections.Generic;
using System.IO;

namespace DeskHush
{
    /// <summary>
    /// 启动台纯逻辑（M6.3 首切片，可 --selftest 无头断言，不依赖 COM/窗口）。
    /// </summary>
    public static class LauncherModel
    {
        /// <summary>给定可用宽度，能放几列图标格（tileW 格宽、gap 列间距）。</summary>
        public static int Columns(double availWidth, double tileW, double gap)
        {
            if (availWidth <= 0 || tileW <= 0) return 1;
            return Math.Max(1, (int)((availWidth + gap) / (tileW + gap)));
        }

        /// <summary>搜索过滤：大小写不敏感子串匹配（拼音模糊随后续切片评估字表方案）。</summary>
        public static List<IndexEntry> Filter(IEnumerable<IndexEntry> entries, string query)
        {
            if (string.IsNullOrWhiteSpace(query)) return new List<IndexEntry>(entries);
            string q = query.Trim();
            var list = new List<IndexEntry>();
            foreach (var e in entries)
                if (e.Name.IndexOf(q, StringComparison.OrdinalIgnoreCase) >= 0) list.Add(e);
            return list;
        }

        /// <summary>
        /// 内容过滤（M6.6，对齐 Mac DisplayMode）：all=全部；appsOnly=仅应用；filesOnly=仅桌面文件。
        /// 未知值回落 all（向后兼容）。
        /// </summary>
        public static List<IndexEntry> FilterByDisplayMode(IEnumerable<IndexEntry> entries, string mode)
        {
            var all = new List<IndexEntry>(entries);
            if (mode == "appsOnly") return all.FindAll(e => !e.IsDesktopFile);
            if (mode == "filesOnly") return all.FindAll(e => e.IsDesktopFile);
            return all;
        }

        /// <summary>
        /// 「隐藏无快捷方式的应用」（M6.6 B 升级）：对**所有应用条目**按落盘的 hasShortcut 标记过滤——
        /// UWP=AUMID 命中 / 经典=.lnk 或目标路径命中 / 系统虚拟项恒无。
        /// 桌面文件不受开关影响；旧索引缺 hasShortcut 键时默认 true（不过滤，向后兼容）。
        /// </summary>
        public static List<IndexEntry> HideNoShortcut(IEnumerable<IndexEntry> entries)
        {
            var list = new List<IndexEntry>();
            foreach (var e in entries)
            {
                if (e.IsDesktopFile) { list.Add(e); continue; }
                if (e.HasShortcut) list.Add(e);
            }
            return list;
        }

        /// <summary>显示模式字符串 → 支持的布局名（未知回落 grid；与 Mac LayoutModeOption 同名值）。</summary>
        public static string NormalizeLayoutMode(string? mode)
            => mode is "honeycomb" or "ring" or "shelf" or "sphere" ? mode : "grid";

        /// <summary>key 是否为 UWP AUMID（形如 Package_…!App，非盘符路径）。</summary>
        public static bool IsUwpKey(string key)
            => !string.IsNullOrEmpty(key) && key.Contains('!') && !Path.IsPathRooted(key);
    }
}
