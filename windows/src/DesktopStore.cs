using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;

namespace DeskHush
{
    /// <summary>
    /// 桌面钉选层本地存储（对齐 Mac DesktopVisibleStore + DesktopShelfOrder 的
    /// UserDefaults 分离语义：独立于 settings.json 的 desktop.json）。
    /// visibleKeys = 逐个钉选清单（ShowAll 关时生效）；order = 桌面层 Grid 独立顺序键
    /// （首版预留，启动台拖拽排序落地后接线）。变更广播 Changed 供遮罩层即时刷新。
    /// </summary>
    public static class DesktopStore
    {
        sealed class Data
        {
            public List<string> visibleKeys { get; set; } = new();
            public List<string> order { get; set; } = new();
        }

        /// <summary>自检注入点：非 null 时存储重定向到临时目录，不碰真实文件。</summary>
        public static string? TestDir;

        static string Dir => TestDir
            ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "DeskHush");
        static string Path_ => Path.Combine(Dir, "desktop.json");

        static Data data = Load();

        /// <summary>清单或顺序变更（即改即存后发出；后台线程触发，订阅方需切 UI 线程）。</summary>
        public static event Action? Changed;

        public static IReadOnlyList<string> VisibleKeys => data.visibleKeys;
        public static IReadOnlyList<string> Order => data.order;

        public static bool ContainsVisible(string key) => data.visibleKeys.Contains(key);

        public static void AddVisible(string key)
        {
            if (data.visibleKeys.Contains(key)) return;
            data.visibleKeys.Add(key);
            Save();
        }

        public static void RemoveVisible(string key)
        {
            if (!data.visibleKeys.Remove(key)) return;
            Save();
        }

        /// <summary>剔除已不存在的条目（卸载/桌面文件删除后，索引扫描完成时接线调用）。</summary>
        public static void Cleanup(IEnumerable<string> validKeys)
        {
            var ok = validKeys.ToHashSet();
            var before = data.visibleKeys.Count + data.order.Count;
            data.visibleKeys = data.visibleKeys.Where(ok.Contains).ToList();
            data.order = data.order.Where(ok.Contains).ToList();
            if (data.visibleKeys.Count + data.order.Count != before) Save();
        }

        /// <summary>以桌面层顺序重排：order 内的在前，其余按默认顺序追加（对齐 Mac applied(to:)）。</summary>
        public static List<string> Applied(List<string> allKeys)
        {
            var ordered = data.order.Where(allKeys.Contains).ToList();
            var rest = allKeys.Where(k => !data.order.Contains(k)).ToList();
            return ordered.Concat(rest).ToList();
        }

        static Data Load()
        {
            try
            {
                if (!File.Exists(Path_)) return new Data();
                return JsonSerializer.Deserialize<Data>(File.ReadAllText(Path_)) ?? new Data();
            }
            catch { return new Data(); }   // 坏文件不崩，回落空（与 settings.json 一致）
        }

        static void Save()
        {
            try
            {
                Directory.CreateDirectory(Dir);
                File.WriteAllText(Path_, JsonSerializer.Serialize(data));
                Changed?.Invoke();
            }
            catch { /* 存储失败不致命 */ }
        }

        /// <summary>自检：重置到空数据（TestDir 先行注入）。</summary>
        public static void ResetForTest()
        {
            data = new Data();
            try { if (File.Exists(Path_)) File.Delete(Path_); } catch { }
        }

        /// <summary>自检注入：写 order 排序键（测 Applied 重排/剔除；测完置回空恢复）。</summary>
        public static void SetOrderForTest(IEnumerable<string> keys) => data.order = keys.ToList();
    }
}
