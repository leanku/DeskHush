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

        /// <summary>key 是否为 UWP AUMID（形如 Package_…!App，非盘符路径）。</summary>
        public static bool IsUwpKey(string key)
            => !string.IsNullOrEmpty(key) && key.Contains('!') && !Path.IsPathRooted(key);
    }
}
