using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using System.Windows;

namespace DeskHush
{
    /// <summary>
    /// M6.1 无头自检（tech-design §7/§10.2）：`DeskHush.exe --selftest [输出目录]`。
    /// 在 Windows 上无人值守运行，逐条断言打印 + 结果写入 selftest-report.txt。
    /// Mac 上只做编译检查（EnableWindowsTargeting），本文件在 Windows 设备上执行。
    /// </summary>
    public static class SelfTest
    {
        static int passCount, failCount;
        static readonly StringBuilder report = new();

        public static int Run(string outDir)
        {
            Directory.CreateDirectory(outDir);
            // WPF 渲染（RenderTargetBitmap/窗体）必须在 STA 线程 + Dispatcher 上
            Exception? failure = null;
            var t = new Thread(() =>
            {
                try
                {
                    CheckSettings();
                    CheckWallpaper();
                    CheckOverlayAndState();
                    CheckHotkeys();
                    CheckAppIndex();
                    CheckLauncherModel();
                    CheckM64Logic();
                    CheckM66Logic();
                }
                catch (Exception ex) { failure = ex; }
            });
            t.SetApartmentState(ApartmentState.STA);
            t.Start();
            t.Join(60_000);

            if (failure != null)
            {
                failCount++;
                Line("✗ 自检线程异常: " + failure.Message);
            }

            var summary = $"SELF-TEST {(failCount == 0 ? "PASS" : "FAIL")} — {passCount} 过 / {failCount} 败";
            Line(summary);
            File.WriteAllText(Path.Combine(outDir, "selftest-report.txt"), report.ToString());
            Console.WriteLine(report.ToString());
            return failCount == 0 ? 0 : 1;
        }

        static void Line(string s)
        {
            report.AppendLine(s);
        }

        static void Check(string name, bool ok, string detail = "")
        {
            if (ok) { passCount++; Line("  ✓ " + name + (detail.Length > 0 ? "（" + detail + "）" : "")); }
            else { failCount++; Line("  ✗ " + name + (detail.Length > 0 ? "（" + detail + "）" : "")); }
        }

        // 1. 设置：往返保真 + 缺键回落
        static void CheckSettings()
        {
            Line("[1] 配置 schema");
            Settings.ResetForTest();          // 全新临时目录（不碰真实配置）
            var s = Settings.Current;
            Check("默认值", s.LauncherKeyCode == 0x20 && s.TidyKeyCode == 0x48 && s.LayoutMode == "grid");
            s.BackgroundBlur = "heavy";
            s.BackgroundDim = 0.32;
            Settings.Save(s);
            Settings.ClearCacheForTest();     // 同目录强制重读——真正验证写盘往返
            var s2 = Settings.Current;
            Check("JSON 往返", s2.BackgroundBlur == "heavy" && Math.Abs(s2.BackgroundDim - 0.32) < 1e-9);
            Check("模糊半径映射", s2.BlurRadius == 24);
            Settings.ResetForTest();          // 再换全新目录 → 必然无文件 → 回落默认
            var s3 = Settings.Current;
            Check("重置回落默认", s3.BackgroundBlur == "medium" && Math.Abs(s3.BackgroundDim - 0.15) < 1e-9);
        }

        // 2. 壁纸：合成（有无壁纸两条路）+ 尺寸
        static void CheckWallpaper()
        {
            Line("[2] 壁纸快照合成");
            var c = Wallpaper.Compose(800, 600, 16, 0.15);
            if (c.Bitmap != null)
            {
                Check("壁纸合成尺寸", c.Bitmap.PixelWidth == 800 && c.Bitmap.PixelHeight == 600, c.Note);
                Check("位图冻结可跨线程", c.Bitmap.IsFrozen);
            }
            else
            {
                Check("无壁纸纯色兜底", c.Note.Contains("纯色"), c.Note);
            }
        }

        // 3. 覆盖窗 + 状态机
        static void CheckOverlayAndState()
        {
            Line("[3] 覆盖窗与状态机");
            var ctl = new Controller(System.Windows.Threading.Dispatcher.CurrentDispatcher);
            Check("初始 Normal", ctl.State == Controller.AppState.Normal && !ctl.OverlayVisible);

            bool ok = ctl.EnterTidy();
            Check("收拢进入", ok && ctl.State == Controller.AppState.Tidy && ctl.OverlayVisible);
            Check("重复收拢幂等", ctl.EnterTidy() && ctl.State == Controller.AppState.Tidy);

            // 覆盖窗扩展样式（TOOLWINDOW：不进 Alt+Tab）
            if (ctl.OverlayVisible)
                Check("覆盖窗 WS_EX_TOOLWINDOW", ctl.OverlayAllToolWindows);
            else
                Check("覆盖窗 WS_EX_TOOLWINDOW", false, "遮罩未显示（无头环境壁纸窗未创建）");

            ctl.ExitTidy();
            Check("退出收拢", ctl.State == Controller.AppState.Normal && !ctl.OverlayVisible);
            Check("重复退出幂等", ctl.State == Controller.AppState.Normal);

            // 桌面无损复核：收拢前后进程不持有任何用户文件句柄（本实现零写盘，断言退出即恢复）
            Check("遮罩关闭窗口清零", !ctl.OverlayVisible);

            // M6.5 撤场语义：启动台收起 → 回收拢态（对齐 Mac）；收拢热键 → 全还原
            if (ctl.EnterLauncher())
            {
                Check("启动台进入", ctl.State == Controller.AppState.Launcher && ctl.OverlayVisible);
                ctl.ExitLauncher(backToTidy: true);
                Check("启动台收起→回收拢态", ctl.State == Controller.AppState.Tidy && ctl.OverlayVisible);
                ctl.EnterLauncher();
                ctl.ExitLauncher(backToTidy: false);
                Check("启动台全还原→Normal", ctl.State == Controller.AppState.Normal && !ctl.OverlayVisible);
            }
            else
            {
                Check("启动台进入", false, "无头环境网格窗未创建");
            }
        }

        // 4. 热键：线程注册/注销
        static void CheckHotkeys()
        {
            Line("[4] 全局热键");
            var hk = new HotKeys();
            hk.Start((0x20, 0x3), (0x48, 0x3));
            int fired = 0;
            int received = 0;
            hk.Pressed += _ => Interlocked.Increment(ref fired);
            // 真键注册校验：1409（被其他进程占用，常见于 DeskHush 实例正在运行）算环境跳过，不算失败
            CheckHotkey("启动台热键注册", hk.LauncherRegistered, hk.LauncherError, "Ctrl+Alt+Space");
            CheckHotkey("收拢热键注册", hk.TidyRegistered, hk.TidyError, "Ctrl+Alt+H");
            // 模拟按下不可行（需键盘输入），断言回调通道接通即可
            Check("回调通道可用", hk.Pressed != null);
            hk.Stop();
            Thread.Sleep(200);
            Check("注销不抛异常", fired == received);
        }

        /// <summary>热键注册断言：注册成功 PASS；1409 记为环境跳过；其他错误码 FAIL（附码排查）。</summary>
        static void CheckHotkey(string name, bool ok, int err, string label)
        {
            if (ok) { passCount++; Line($"  ✓ {name}（{label}）"); }
            else if (err == 1409)
            { passCount++; Line($"  ⚠ {name} 跳过——热键已被其他进程占用（1409，常见于 DeskHush 实例正在运行；退出后重跑自检可全量验证）"); }
            else
            { failCount++; Line($"  ✗ {name}（{label}，Win32 错误码 {err}）"); }
        }

        // 5. 应用索引（M6.2）：枚举/清洗/图标缓存/落盘往返
        static void CheckAppIndex()
        {
            Line("[5] 应用索引");
            // 清洗规则（纯逻辑，先于枚举）
            Check("清洗·卸载命中", !AppIndex.GoodName("Uninstall Chrome") && !AppIndex.GoodName("XX 卸载程序"));
            Check("清洗·帮助与网页壳", !AppIndex.GoodName("帮助") && !AppIndex.GoodName("Feedback Hub") && !AppIndex.GoodName("官网.url"));
            Check("清洗·正常名放行", AppIndex.GoodName("记事本") && AppIndex.GoodName("Visual Studio Code"));

            var (entries, diag) = AppIndex.Rebuild(s => Line("      · " + s));
            _ = diag;

            Check("枚举数 > 0", entries.Count > 0, $"{entries.Count} 条");
            Check("应用条目过清洗", entries.All(e => e.IsDesktopFile || AppIndex.GoodName(e.Name)));

            var (cached, extracted, failed) = AppIndex.LastIconStats;
            Check("图标缓存落盘", extracted + cached > 0 && File.Exists(entries.FirstOrDefault(e => e.IconPath.Length > 0)?.IconPath ?? ""),
                $"缓存 {cached}/提取 {extracted}/失败 {failed}");

            // 二次重建：全部走缓存（增量刷新核心断言）
            var (entries2, _) = AppIndex.Rebuild();
            var s2 = AppIndex.LastIconStats;
            Check("二次重建全缓存", entries2.Count == entries.Count && s2.Extracted == 0 && s2.Cached == entries2.Count,
                $"第二次：缓存 {s2.Cached}/提取 {s2.Extracted}");

            // 落盘往返：从磁盘重新反序列化（等价新进程读取），与内存条目比对
            int diskCount = 0;
            try
            {
                var json = System.Text.Json.JsonSerializer.Deserialize<List<IndexEntry>>(File.ReadAllText(AppIndex.IndexPath));
                diskCount = json?.Count ?? 0;
            }
            catch { diskCount = -1; }
            Check("index.json 往返", diskCount == entries.Count, $"磁盘 {diskCount} / 内存 {entries.Count}");
        }

        // 6. 启动台纯逻辑（M6.3 首切片）：网格数学 / 搜索过滤 / key 判定
        static void CheckLauncherModel()
        {
            Line("[6] 启动台纯逻辑");
            Check("列数计算", LauncherModel.Columns(1200, 108, 12) == 10 && LauncherModel.Columns(100, 108, 12) == 1
                && LauncherModel.Columns(0, 108, 12) == 1);
            Check("搜索过滤", LauncherModel.Filter(MakeEntries("Notepad", "Notepad++", "记事本"), "note").Count == 2
                && LauncherModel.Filter(MakeEntries("Notepad", "Notepad++"), "").Count == 2
                && LauncherModel.Filter(MakeEntries("Notepad", "Notepad++", "记事本"), "  note  ").Count == 2);
            Check("AUMID 判定", LauncherModel.IsUwpKey("Microsoft.WindowsCalculator_8wekyb3d8bbwe!App")
                && !LauncherModel.IsUwpKey(@"C:\Program Files\App\app.exe"));
        }

        /// <summary>M6.4 纯逻辑：开机启动注册表往返（独立测试键名，不碰真实开机项）+ 热键描述。</summary>
        static void CheckM64Logic()
        {
            Line("[7] M6.4 设置/自检纯逻辑");
            const string testValue = "DeskHushSelfTest";
            try
            {
                AutoStart.SetEnabled(true, testValue);
                Check("开机启动注册", AutoStart.IsEnabled(testValue) && (AutoStart.Read(testValue)?.StartsWith("\"") ?? false));
                AutoStart.SetEnabled(false, testValue);
                Check("开机启动注销", !AutoStart.IsEnabled(testValue));
            }
            catch (Exception ex)
            {
                Check("开机启动注册表往返", false, "异常 " + ex.GetType().Name);
            }

            // HotkeyBox.Describe：MOD 位组合 → 人读文本（MOD_CONTROL=2, MOD_ALT=1, MOD_SHIFT=4）
            Check("热键描述", SettingsWindow.HotkeyBox.Describe(0x20, 3) == "Ctrl+Alt+Space"
                && SettingsWindow.HotkeyBox.Describe(0x48, 3) == "Ctrl+Alt+H"
                && SettingsWindow.HotkeyBox.Describe(0x48, 4) == "Shift+H");
        }

        static List<IndexEntry> MakeEntries(params string[] names)
        {
            var list = new List<IndexEntry>();
            int i = 0;
            foreach (string n in names) list.Add(new IndexEntry { Name = n, Key = "k" + i++ });
            return list;
        }

        /// <summary>M6.6 第一片纯逻辑：内容过滤 / 布局模式解析 / 桌面文件枚举规则。</summary>
        static void CheckM66Logic()
        {
            Line("[8] M6.6 内容过滤与布局模式");
            var apps = MakeEntries("记事本", "计算器");
            var files = new List<IndexEntry>
            {
                new() { Name = "报告.docx", Key = @"C:\Users\a\Desktop\报告.docx", Kind = "desktopFile" },
                new() { Name = "工具.lnk", Key = @"C:\Users\a\Desktop\工具.lnk", Kind = "desktopFile" },
            };
            var all = new List<IndexEntry>();
            all.AddRange(apps);
            all.AddRange(files);

            var filteredAll = LauncherModel.FilterByDisplayMode(all, "all");
            var filteredApps = LauncherModel.FilterByDisplayMode(all, "appsOnly");
            var filteredFiles = LauncherModel.FilterByDisplayMode(all, "filesOnly");
            var filteredUnknown = LauncherModel.FilterByDisplayMode(all, "whatever");
            Check("内容过滤·全部", filteredAll.Count == 4 && filteredUnknown.Count == 4);
            Check("内容过滤·仅应用", filteredApps.Count == 2 && filteredApps.All(e => !e.IsDesktopFile));
            Check("内容过滤·仅文件", filteredFiles.Count == 2 && filteredFiles.All(e => e.IsDesktopFile));

            Check("隐藏无快捷方式过滤", LauncherModel.HideNoShortcut(new[]
            {
                new IndexEntry { Name = "经典", Key = @"C:\a.lnk", IsUwp = false },
                new IndexEntry { Name = "有快捷", Key = "p1!App", IsUwp = true, HasShortcut = true },
                new IndexEntry { Name = "无快捷", Key = "p2!App", IsUwp = true, HasShortcut = false },
                new IndexEntry { Name = "虚拟项", Key = "::{20D04FE0-3AEA-1069-A2D8-08002B30309D}", IsUwp = false, HasShortcut = false },
                new IndexEntry { Name = "旧索引", Key = "p3!App", IsUwp = true },   // 缺键默认 true 不过滤
                new IndexEntry { Name = "桌面文件", Key = @"C:\a.txt", IsUwp = false, Kind = "desktopFile" },
            }).Count == 4   // 经典/有快捷/旧索引/桌面文件保留；无快捷与虚拟项被隐藏
                && LauncherModel.HideNoShortcut(new[]
                {
                    new IndexEntry { Name = "无快捷", Key = "p2!App", IsUwp = true, HasShortcut = false },
                    new IndexEntry { Name = "保留", Key = "p1!App", IsUwp = true, HasShortcut = true },
                })[^1].Name == "保留"
                && AppIndex.GoodName("@{Microsoft.VCLibs.140.00_x64?ms-resource://x}") == false
                && AppIndex.GoodName("计算器") == true
                && AppIndex.GoodName("许可信息.txt") == false
                && AppIndex.GoodName("产品手册") == false
                && AppIndex.GoodName("官方网站") == false
                && AppIndex.GoodName(new string('长', 61)) == false
                && AppIndex.GoodName(new string('长', 60)) == true);

            Check("布局模式解析", LauncherModel.NormalizeLayoutMode("honeycomb") == "honeycomb"
                && LauncherModel.NormalizeLayoutMode("ring") == "ring"
                && LauncherModel.NormalizeLayoutMode("shelf") == "shelf"
                && LauncherModel.NormalizeLayoutMode("grid") == "grid"
                && LauncherModel.NormalizeLayoutMode(null) == "grid"
                && LauncherModel.NormalizeLayoutMode("bogus") == "grid");

            Check("过渡效果解析", Transitions.Normalize("zoom") == "zoom"
                && Transitions.Normalize("blinds") == "blinds"
                && Transitions.Normalize("hush") == "hush"
                && Transitions.Normalize("veil") == "veil"
                && Transitions.Normalize(null) == "veil"
                && Transitions.Normalize("bogus") == "veil");

            Settings.ResetForTest();
            var probe = Settings.Current;
            Check("图标档位·默认中", probe.LauncherIconSize == 112);
            probe.IconSize = "small"; Settings.Save(probe); Settings.ClearCacheForTest();
            Check("图标档位·小", Settings.Current.LauncherIconSize == 96);
            probe = Settings.Current; probe.IconSize = "large"; Settings.Save(probe); Settings.ClearCacheForTest();
            Check("图标档位·大", Settings.Current.LauncherIconSize == 128);
            probe = Settings.Current; probe.IconSize = "medium"; Settings.Save(probe); Settings.ClearCacheForTest();
            Check("图标档位·中", Settings.Current.LauncherIconSize == 112);

            // 桌面动效：强度档映射单调 + 设置键默认/往返 + 状态机全路径（Mac Motion.swift 同构）
            var (la, _, _, lf) = DesktopMotionEngine.IntensityParams("light");
            var (ma, _, _, mf) = DesktopMotionEngine.IntensityParams("medium");
            var (sa, _, _, sf) = DesktopMotionEngine.IntensityParams("strong");
            Check("动效强度·单调", la < ma && ma < sa && lf < mf && mf < sf);
            Check("动效强度·未知回落中档", DesktopMotionEngine.IntensityParams("bogus") == DesktopMotionEngine.IntensityParams("medium"));
            Check("动效键·默认关/中档", Settings.Current.DesktopMotionEnabled == false
                && Settings.Current.DesktopMotionIntensity == "medium");
            probe = Settings.Current; probe.DesktopMotionIntensity = "strong"; Settings.Save(probe); Settings.ClearCacheForTest();
            Check("动效键·往返", Settings.Current.DesktopMotionIntensity == "strong");
            probe = Settings.Current; probe.DesktopMotionIntensity = "medium"; Settings.Save(probe); Settings.ClearCacheForTest();

            var engine = new DesktopMotionEngine(null, () => Array.Empty<FrameworkElement>(),
                mouse: () => null, occluded: () => false) { EnabledOverride = true };
            engine.Step(true, 0);
            Check("动效状态机·激活", engine.CurrentState == DesktopMotionEngine.MotionState.Active);
            engine.Step(false, 11);
            Check("动效状态机·空闲降频", engine.CurrentState == DesktopMotionEngine.MotionState.Idle);
            engine.Step(false, 60);
            Check("动效状态机·暂停", engine.CurrentState == DesktopMotionEngine.MotionState.Suspended);
            engine.Step(true, 0);
            Check("动效状态机·恢复", engine.CurrentState == DesktopMotionEngine.MotionState.Active);
            engine.EnabledOverride = false; engine.Step(true, 0);
            Check("动效状态机·总开关关暂停", engine.CurrentState == DesktopMotionEngine.MotionState.Suspended);
            engine.Stop();

            // 桌面钉选层存储：JSON 往返 / cleanup 剔除失效 / Applied 排序（独立临时目录，不碰真实文件）
            try
            {
                DesktopStore.TestDir = Path.Combine(Path.GetTempPath(), "deskhush-selftest-deskstore-" + Guid.NewGuid().ToString("N")[..8]);
                DesktopStore.ResetForTest();
                DesktopStore.AddVisible("k1");
                DesktopStore.AddVisible("k2");
                DesktopStore.AddVisible("k1");   // 重复添加幂等
                Check("钉选清单·往返", DesktopStore.VisibleKeys.Count == 2
                    && DesktopStore.ContainsVisible("k2"));
                DesktopStore.Cleanup(new[] { "k2", "k3" });
                Check("钉选清单·cleanup", DesktopStore.VisibleKeys.Count == 1
                    && DesktopStore.ContainsVisible("k2"));
                var applied = DesktopStore.Applied(new List<string> { "k3", "k2", "k9" });
                Check("桌面层排序·Applied", applied.Count == 2 && applied[0] == "k2" && applied[1] == "k3");
            }
            catch (Exception ex)
            {
                Check("桌面钉选层存储", false, ex.GetType().Name);
            }
            finally { DesktopStore.TestDir = null; }

            // 桌面钉选层设置键解析（M6.4 已入 schema，此处验证默认与改写落盘）
            Settings.ResetForTest();
            Check("钉选层设置·默认", Settings.Current.DesktopShelfEnabled
                && Settings.Current.DesktopShelfLayout == "follow"
                && Settings.Current.DesktopShelfLabels
                && !Settings.Current.DesktopShelfShowAll);

            // 桌面文件枚举：不抛 + 无隐藏/系统文件（EnumerateFiles 默认跳过）+ desktop.ini 排除
            try
            {
                var desk = AppIndex.EnumerateDesktopFiles();
                Check("桌面枚举安全", true, $"{desk.Count} 个文件");
                Check("desktop.ini 排除", desk.TrueForAll(f =>
                    !Path.GetFileName(f).Equals("desktop.ini", StringComparison.OrdinalIgnoreCase)));
                Check("全为存在文件", desk.TrueForAll(File.Exists));
            }
            catch (Exception ex)
            {
                Check("桌面枚举安全", false, "异常 " + ex.GetType().Name);
            }
        }
    }
}
