using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text.Json;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media.Imaging;

namespace DeskHush
{
    /// <summary>启动台条目（M6.2）。key 与 Mac 版 Entry 语义对齐：AppsFolder 解析名（UWP=AUMID，经典=路径）。</summary>
    public sealed class IndexEntry
    {
        public string Name { get; set; } = "";
        public string Key { get; set; } = "";
        public bool IsUwp { get; set; }
        public string IconPath { get; set; } = "";
    }

    /// <summary>
    /// 应用索引（tech-design §10.2 M6.2）：
    /// 主源 shell:AppsFolder（系统「所有应用」，含 UWP，系统侧已去重）；
    /// 不足 8 个时扫开始菜单 .lnk 兜底（%ProgramData% + %AppData%）。
    /// 清洗规则与 Mac 版对齐（卸载/帮助/网页壳/重名）。图标提取落盘缓存
    /// （%LocalAppData%\DeskHush\icons\&lt;sha1(key)&gt;.png）——增量刷新的关键：
    /// 重扫只重枚举（快），图标有缓存即跳过（慢的部分不重复）。
    /// 索引落盘 index.json，供 M6.3 启动台网格与搜索消费。
    /// </summary>
    public static class AppIndex
    {
        public const int IconPx = 64;

        static readonly string IconDir =
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "DeskHush", "icons");
        public static readonly string IndexPath =
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "DeskHush", "index.json");

        static List<IndexEntry>? current;
        public static List<IndexEntry> Entries => current ??= LoadIndex();

        /// <summary>最近一次 Rebuild 的图标统计（自检/诊断用）。</summary>
        public static (int Cached, int Extracted, int Failed) LastIconStats { get; private set; }

        static readonly string[] SkipWords =
        {
            "uninstall", "卸载", "help", "帮助", "readme", "自述", "反馈", "feedback",
            "getting started", "入门", "welcome", "欢迎",
        };

        /// <summary>清洗规则：与 Mac 版 AppIndex 命名过滤语义一致。</summary>
        public static bool GoodName(string name)
        {
            if (string.IsNullOrWhiteSpace(name)) return false;
            string lower = name.ToLowerInvariant();
            foreach (string w in SkipWords) if (lower.Contains(w)) return false;
            if (lower.Contains("http") || lower.EndsWith(".txt") || lower.EndsWith(".chm")
                || lower.EndsWith(".html") || lower.EndsWith(".url") || lower.EndsWith(".pdf")) return false;
            return true;
        }

        /// <summary>
        /// 全量重建：枚举 + 清洗 + 图标缓存（已有 png 跳过提取）+ 落盘 index.json。
        /// log 回调即时输出诊断（异常时也能看到推进到哪一步）。
        /// 释放语义：每个 COM RCW 恰好释放一次（双重释放 = InvalidComObjectException，已踩过）。
        /// </summary>
        public static (List<IndexEntry> entries, List<string> diag) Rebuild(Action<string>? log = null)
        {
            var diag = new List<string>();
            void L(string s) { log?.Invoke(s); diag.Add(s); }
            var entries = new List<IndexEntry>();
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var itemByKey = new Dictionary<string, IShellItem>(StringComparer.OrdinalIgnoreCase);   // key → AppsFolder 项
            var tempItems = new List<IShellItem>();   // ItemFromPath 的临时项，用完即释

            try
            {
                // 1) 主源：shell:AppsFolder
                IShellItem? folder = Shell.ItemFromPath("shell:AppsFolder");
                if (folder != null)
                {
                    try
                    {
                        Guid bhid = ShellGuids.BHID_EnumItems;
                        Guid iidEnum = typeof(IEnumShellItems).GUID;
                        if (folder.BindToHandler(IntPtr.Zero, ref bhid, ref iidEnum, out object? enObj) == 0 && enObj != null)
                        {
                            IEnumShellItems? en = null;
                            try
                            {
                                en = (IEnumShellItems)enObj;
                                for (int guard = 0; guard < 4000; guard++)
                                {
                                    if (en.Next(1, out IShellItem? it, out uint fetched) != 0 || fetched == 0 || it == null) break;
                                    try
                                    {
                                        string name = Shell.DisplayName(it);
                                        string key = Shell.DisplayName(it, ShellGuids.SIGDN_DESKTOPABSOLUTEPARSING);
                                        if (!GoodName(name) || key.Length == 0 || !seen.Add(key)) continue;
                                        bool isUwp = key.Contains('!') && !Path.IsPathRooted(key);
                                        entries.Add(new IndexEntry { Name = name, Key = key, IsUwp = isUwp });
                                        itemByKey[key] = it;   // 所有权移交字典，循环外统一释放
                                        continue;
                                    }
                                    catch (Exception ex) { L("条目异常跳过：" + ex.GetType().Name); }
                                    Shell.Release(it);   // 走到这说明没进字典，需要释放
                                }
                            }
                            finally { Shell.Release(en); enObj = null; }
                        }
                        else L("AppsFolder 枚举失败");
                    }
                    finally { Shell.Release(folder); }
                }
                else L("shell:AppsFolder 打不开");

                L($"AppsFolder 条目 {entries.Count}");

                // 2) 兜底：开始菜单 .lnk（%ProgramData% + %AppData%，含子目录）
                if (entries.Count < 8)
                {
                    int before = entries.Count;
                    var dirs = new[]
                    {
                        Environment.GetFolderPath(Environment.SpecialFolder.CommonPrograms),
                        Environment.GetFolderPath(Environment.SpecialFolder.Programs),
                    };
                    var opts = new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true };
                    foreach (string dir in dirs)
                    {
                        if (string.IsNullOrEmpty(dir) || !Directory.Exists(dir)) continue;
                        try
                        {
                            foreach (string lnk in Directory.EnumerateFiles(dir, "*.lnk", opts))
                            {
                                string name = Path.GetFileNameWithoutExtension(lnk);
                                if (!GoodName(name) || !seen.Add(lnk)) continue;
                                entries.Add(new IndexEntry { Name = name, Key = lnk, IsUwp = false });
                            }
                        }
                        catch { /* 单目录失败不致命 */ }
                    }
                    L($".lnk 兜底补 {entries.Count - before}");
                }

                // 3) 图标提取（缓存命中即跳过——增量刷新核心）
                Directory.CreateDirectory(IconDir);
                int extracted = 0, cached = 0, failed = 0;
                foreach (var e in entries)
                {
                    string png = IconFile(e.Key);
                    if (File.Exists(png)) { e.IconPath = png; cached++; continue; }
                    if (!itemByKey.TryGetValue(e.Key, out IShellItem? item))
                    {
                        item = Shell.ItemFromPath(e.Key);
                        if (item != null) tempItems.Add(item);
                    }
                    if (item == null) { failed++; continue; }
                    try
                    {
                        var bmp = LoadIcon(item);
                        if (bmp != null) { SavePng(bmp, png); e.IconPath = png; extracted++; }
                        else failed++;
                    }
                    catch (Exception ex) { failed++; L($"图标异常 {e.Name}：{ex.GetType().Name}"); }
                }
                L($"图标：缓存 {cached} / 新提取 {extracted} / 失败 {failed}");
                LastIconStats = (cached, extracted, failed);

                // 4) 排序 + 落盘
                entries.Sort((a, b) => string.Compare(a.Name, b.Name, StringComparison.CurrentCultureIgnoreCase));
                current = entries;
                SaveIndex(entries);
                L($"index.json 已写入（{entries.Count} 条）");
            }
            finally
            {
                // 每个 RCW 恰好释放一次：字典里的 AppsFolder 项 + 临时项
                foreach (var it in itemByKey.Values) Shell.Release(it);
                foreach (var it in tempItems) Shell.Release(it);
            }
            return (entries, diag);
        }

        /// <summary>图标缓存路径（key 的 SHA1，防非法文件名字符）。</summary>
        public static string IconFile(string key)
        {
            using var sha = SHA1.Create();
            string hash = Convert.ToHexString(sha.ComputeHash(System.Text.Encoding.UTF8.GetBytes(key))).ToLowerInvariant();
            return Path.Combine(IconDir, hash[..16] + ".png");
        }

        /// <summary>索引读取（坏文件回落空表，不崩——对齐 Mac try? decode）。</summary>
        static List<IndexEntry> LoadIndex()
        {
            try
            {
                if (!File.Exists(IndexPath)) return new List<IndexEntry>();
                return JsonSerializer.Deserialize<List<IndexEntry>>(File.ReadAllText(IndexPath)) ?? new List<IndexEntry>();
            }
            catch { return new List<IndexEntry>(); }
        }

        static void SaveIndex(List<IndexEntry> entries)
        {
            try
            {
                Directory.CreateDirectory(Path.GetDirectoryName(IndexPath)!);
                File.WriteAllText(IndexPath, JsonSerializer.Serialize(entries,
                    new JsonSerializerOptions { WriteIndented = true, PropertyNamingPolicy = JsonNamingPolicy.CamelCase }));
            }
            catch { /* 落盘失败不致命，下次重扫补 */ }
        }

        // ---------- 图标提取（DesktopDance 已验证双路：RESIZETOFIT → ICONONLY） ----------

        static BitmapSource? LoadIcon(IShellItem item)
        {
            IShellItemImageFactory factory;
            try { factory = (IShellItemImageFactory)item; }
            catch { return null; }
            var size = new Native.SIZE { CX = IconPx, CY = IconPx };
            int hr = -1;
            IntPtr hbm = IntPtr.Zero;
            try { hr = factory.GetImage(size, ShellGuids.SIIGBF_RESIZETOFIT, out hbm); } catch { hr = -1; hbm = IntPtr.Zero; }
            if (hr != 0 || hbm == IntPtr.Zero)
            {
                try { hr = factory.GetImage(size, ShellGuids.SIIGBF_ICONONLY, out hbm); } catch { hr = -1; hbm = IntPtr.Zero; }
            }
            if (hr != 0 || hbm == IntPtr.Zero) return null;
            try { return FromHBitmap(hbm); }
            finally { Shell.DeleteObject(hbm); }
        }

        /// <summary>HBITMAP → 保留透明度的位图（GetDIBits 32bpp 负高自上而下）。</summary>
        static BitmapSource? FromHBitmap(IntPtr hbm)
        {
            if (Shell.GetObject(hbm, System.Runtime.InteropServices.Marshal.SizeOf<Native.BITMAP>(), out Native.BITMAP bm) == 0) return null;
            int w = bm.bmWidth, h = Math.Abs(bm.bmHeight);
            if (w <= 0 || h <= 0 || w > 4096 || h > 4096) return null;
            var bi = new Native.BITMAPINFO();
            bi.biHeader.biSize = 40;
            bi.biHeader.biWidth = w;
            bi.biHeader.biHeight = -h;      // 负高度 = 自上而下
            bi.biHeader.biPlanes = 1;
            bi.biHeader.biBitCount = 32;
            bi.biHeader.biCompression = 0;
            var pixels = new byte[w * h * 4];
            IntPtr dc = Shell.GetDC(IntPtr.Zero);
            try
            {
                if (Shell.GetDIBits(dc, hbm, 0, (uint)h, pixels, ref bi, 0) == 0) return null;
            }
            finally { Shell.ReleaseDC(IntPtr.Zero, dc); }
            // GDI 的 32bpp 是 BGRA，WPF Bgra32 正好同序；透明通道由 GetDIBits 原样保留
            var bs = BitmapSource.Create(w, h, 96, 96, System.Windows.Media.PixelFormats.Bgra32, null, pixels, w * 4);
            bs.Freeze();   // 跨线程使用
            return bs;
        }

        static void SavePng(BitmapSource bmp, string path)
        {
            var enc = new PngBitmapEncoder();
            enc.Frames.Add(BitmapFrame.Create(bmp));
            using var fs = File.Create(path);
            enc.Save(fs);
        }
    }
}
