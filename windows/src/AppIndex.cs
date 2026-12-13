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
    /// <summary>
    /// 启动台条目（M6.2）。key 与 Mac 版 Entry 语义对齐：AppsFolder 解析名（UWP=AUMID，经典=路径）。
    /// Kind（M6.6）：app / desktopFile——旧 index.json 缺键回落 app（向后兼容）。
    /// </summary>
    public sealed class IndexEntry
    {
        public string Name { get; set; } = "";
        public string Key { get; set; } = "";
        public bool IsUwp { get; set; }
        public string IconPath { get; set; } = "";
        public string Kind { get; set; } = "app";
        /// <summary>开始菜单/桌面存在指向此 AUMID 的 .lnk（仅 UWP 有意义；旧索引缺键默认 true 不过滤）。</summary>
        public bool HasShortcut { get; set; } = true;
        [System.Text.Json.Serialization.JsonIgnore]
        public bool IsDesktopFile => Kind == "desktopFile";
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
        /// <summary>图标提取像素（128 = Mac 大档，DIP 档位 96~112 显示不糊）。</summary>
        public const int IconPx = 128;

        static readonly string IconDir =
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "DeskHush", "icons");
        public static readonly string IndexPath =
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "DeskHush", "index.json");

        static List<IndexEntry>? current;
        public static List<IndexEntry> Entries => current ??= LoadIndex();

    /// <summary>索引 schema 版本：v3 = hasShortcut 收窄为「有桌面快捷方式」（v2 含开始菜单，
    /// 用户心智是桌面镜像，真机反馈定案）；v1 全部条目缺省 true 无法区分——schema 不符时启动/勾选均强制重扫。</summary>
    public const int SchemaVersion = 3;

        /// <summary>索引重建完成（可能来自后台线程，订阅方需自行切 UI 线程）。</summary>
        public static event Action? Changed;

        /// <summary>索引正在构建（启动台据此显示「正在整理应用…」占位，v1.0 P0）。</summary>
        public static bool IsBuilding { get; private set; }

        /// <summary>最近一次 Rebuild 的图标统计（自检/诊断用）。</summary>
        public static (int Cached, int Extracted, int Failed) LastIconStats { get; private set; }

        static readonly string[] SkipWords =
        {
            "uninstall", "卸载", "readme", "read me", "help", "帮助", "manual", "手册",
            "documentation", "文档", "license", "许可", "website", "网站", "release notes",
            "更新日志", "反馈", "feedback", "修复", "repair", "getting started", "入门",
            "welcome", "欢迎",
        };

        /// <summary>清洗规则：与 DesktopDance GoodGuestName 对齐（词表 + 长度上限 + 扩展名黑名单）。
        /// @{…} 为资源未解析的原始包名（VCLibs 等运行库/组件包）——纯垃圾，无条件过滤。</summary>
        public static bool GoodName(string name)
        {
            if (string.IsNullOrWhiteSpace(name) || name.Length > 60) return false;
            if (name.StartsWith("@{")) return false;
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
            IsBuilding = true;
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

                // 2.5) 快捷方式收集（「隐藏无快捷方式的应用」依据，2026-12-10 语义定案）：
                // 只扫**桌面**的 .lnk → 解析目标分两路收进集合：
                //   AUMID（UWP 目标）/ 路径集合（.lnk 自身路径 + 经典目标文件路径）。
                // 语义 = 「有桌面快捷方式」：开始菜单-only 的应用（用户从未在桌面放过）勾选后隐藏——
                // 与 DesktopDance 的「启动台 = 桌面内容镜像」心智一致（真机三轮反馈定案）。
                // AppsFolder 经典项的 key 是 .lnk 路径或目标 exe 路径，两路都查；
                // 系统虚拟项（::{CLSID} 开头）不收 = 勾选开关后被隐藏。
                var shortcutAumids = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                var shortcutPaths = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                {
                    // §9.30：用户桌面 + 公用桌面并集（安装器快捷方式多落公用桌面，只扫用户桌面会误判「无快捷方式」）
                    var lnkDirs = new[]
                    {
                        Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory),
                        Environment.GetFolderPath(Environment.SpecialFolder.CommonDesktopDirectory),
                    };
                    var lnkOpts = new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true };
                    int aumids = 0;
                    foreach (string dir in lnkDirs)
                    {
                        if (string.IsNullOrEmpty(dir) || !Directory.Exists(dir)) continue;
                        try
                        {
                            foreach (string lnk in Directory.EnumerateFiles(dir, "*.lnk", lnkOpts))
                            {
                                shortcutPaths.Add(lnk);
                                string t = Shell.LinkTargetParsingName(lnk);
                                if (t.Length == 0) continue;
                                if (t.Contains('!') && !Path.IsPathRooted(t)) { if (shortcutAumids.Add(t)) aumids++; }
                                else if (Path.IsPathRooted(t)) shortcutPaths.Add(t);
                            }
                        }
                        catch { /* 单目录失败不致命 */ }
                    }
                    L($"快捷方式：AUMID {aumids} / .lnk+目标 {shortcutPaths.Count}");
                }
                // 标记（统一语义：应用条目「存在指向它的 .lnk」才有快捷方式；桌面文件不参与过滤）
                foreach (var e in entries)
                {
                    if (e.IsDesktopFile) continue;
                    if (e.IsUwp) e.HasShortcut = shortcutAumids.Contains(e.Key);
                    else if (e.Key.StartsWith("::")) e.HasShortcut = false;   // 系统虚拟项（此电脑/控制面板等）
                    else e.HasShortcut = shortcutPaths.Contains(e.Key);
                }

                // 3) 桌面文件（M6.6）：用户桌面 ∪ 公用桌面（§9.30）非隐藏文件（含 .lnk——对齐 Mac
                //    「桌面 .app 也当桌面文件」；文件夹不收，desktop.ini 跳过）。key=完整路径。
                //    §9.30 应用目标去重：桌面 .lnk 解析目标命中已索引应用（AUMID/目标路径）→ 不生成
                //    desktopFile 条目（否则公用桌面并入后安装器快捷方式全部与应用条目双显；
                //    用户桌面 .lnk 同语义，顺带消除潜在双显）。
                int beforeDesk = entries.Count;
                var appKeys = new HashSet<string>(
                    entries.Where(e => !e.IsDesktopFile).Select(e => e.Key),
                    StringComparer.OrdinalIgnoreCase);
                foreach (string f in EnumerateDesktopFiles())
                {
                    if (!seen.Add(f)) continue;   // 路径维度去重（跨目录同名已在 EnumerateDesktopFiles 处理）
                    if (f.EndsWith(".lnk", StringComparison.OrdinalIgnoreCase))
                    {
                        string t = Shell.LinkTargetParsingName(f);
                        if (t.Length > 0 && appKeys.Contains(t)) continue;   // 已有应用条目代表它
                    }
                    entries.Add(new IndexEntry
                    {
                        Name = Path.GetFileNameWithoutExtension(f),
                        Key = f,
                        IsUwp = false,
                        Kind = "desktopFile",
                    });
                }
                L($"桌面文件 {entries.Count - beforeDesk}");

                // 4) 图标提取（缓存命中即跳过——增量刷新核心）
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

                // 5) 排序 + 落盘：应用按名在前，桌面文件按名随后（对齐 Mac apps + files 拼接）
                entries.Sort((a, b) =>
                {
                    int ka = a.IsDesktopFile ? 1 : 0, kb = b.IsDesktopFile ? 1 : 0;
                    if (ka != kb) return ka - kb;
                    return string.Compare(a.Name, b.Name, StringComparison.CurrentCultureIgnoreCase);
                });
                current = Sanitize(entries);
                SaveIndex(current);
                L($"index.json 已写入（{current.Count} 条）");
                if (Settings.Current.IndexSchema != SchemaVersion)
                {
                    var s = Settings.Current;
                    s.IndexSchema = SchemaVersion;
                    Settings.Save(s);   // 触发 Settings.Changed → UI 刷新
                }
            }
            finally
            {
                // 每个 RCW 恰好释放一次：字典里的 AppsFolder 项 + 临时项
                foreach (var it in itemByKey.Values) Shell.Release(it);
                foreach (var it in tempItems) Shell.Release(it);
                IsBuilding = false;   // 异常路径也要复位（占位层不悬死）
            }
            Changed?.Invoke();
            return (entries, diag);
        }

        /// <summary>
        /// 桌面文件枚举（M6.6）：桌面非隐藏文件（不含子目录、不含文件夹）。
        /// 隐藏/系统文件由 AttributesToSkip 天然排除，desktop.ini 再显式跳过。
        /// §9.30：补公用桌面（CommonDesktopDirectory）——Windows 桌面真实内容 = 用户桌面 ∪ 公用桌面
        /// 并集，大量安装器把 .lnk 写到公用桌面（§9.30 盲区修复）；按完整文件名去重、用户桌面优先。
        /// </summary>
        public static List<string> EnumerateDesktopFiles()
        {
            var list = new List<string>();
            var dirs = new[]
            {
                Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory),
                Environment.GetFolderPath(Environment.SpecialFolder.CommonDesktopDirectory),
            };
            var seenNames = new HashSet<string>(StringComparer.OrdinalIgnoreCase);   // §9.30 跨目录同名去重
            foreach (string dir in dirs)
            {
                if (string.IsNullOrEmpty(dir) || !Directory.Exists(dir)) continue;
                try
                {
                    foreach (string f in Directory.EnumerateFiles(dir))
                    {
                        string name = Path.GetFileName(f);
                        if (name.Equals("desktop.ini", StringComparison.OrdinalIgnoreCase)) continue;
                        if (!seenNames.Add(name)) continue;   // 同名：用户桌面已收录，公用桌面跳过
                        list.Add(f);
                    }
                }
                catch { /* 单目录失败不致命 */ }
            }
            return list;
        }

        /// <summary>图标缓存路径（key 的 SHA1 + 提取尺寸——尺寸升级时旧缓存自动失效重提取）。</summary>
        public static string IconFile(string key)
        {
            using var sha = SHA1.Create();
            string hash = Convert.ToHexString(sha.ComputeHash(System.Text.Encoding.UTF8.GetBytes(key))).ToLowerInvariant();
            return Path.Combine(IconDir, hash[..16] + "-" + IconPx + ".png");
        }

        /// <summary>索引清洗（§9.33）：剔除空 key、按 key 去重（保首个）。坏缓存/异常数据
        /// 不得流入呈现层——DesktopShelfHost.Refresh 的 byKey 字典遇重复键会 ArgumentException 崩 UI。</summary>
        public static List<IndexEntry> Sanitize(List<IndexEntry> entries)
        {
            var seen = new HashSet<string>(StringComparer.Ordinal);
            var list = new List<IndexEntry>(entries.Count);
            foreach (var e in entries)
            {
                if (string.IsNullOrEmpty(e.Key) || !seen.Add(e.Key)) continue;
                list.Add(e);
            }
            return list;
        }

        /// <summary>索引读取（坏文件回落空表，不崩——对齐 Mac try? decode）。</summary>
        static List<IndexEntry> LoadIndex()
        {
            try
            {
                if (!File.Exists(IndexPath)) return new List<IndexEntry>();
                return Sanitize(JsonSerializer.Deserialize<List<IndexEntry>>(File.ReadAllText(IndexPath)) ?? new List<IndexEntry>());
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
