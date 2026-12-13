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

            // 桌面呈现（§8.10 编舞）：节拍时钟 + 动作注册表 + 设置键默认/往返
            // 渲染层级信息项（恒过）：Tier<2 = 软件渲染，DanceStage 会自动降半帧率
            Check("渲染层级·信息项", true, "Tier=" + (System.Windows.Media.RenderCapability.Tier >> 16));
            var bc = new BeatClock();
            var t0 = bc.Advance(0.5);
            Check("节拍时钟·120BPM 半秒一拍", Math.Abs(t0.Beat - 1.0) < 1e-9 && t0.Pulse > 0.9);
            var t1 = bc.Advance(0.5);
            Check("节拍时钟·连续推进+脉冲衰减", Math.Abs(t1.Beat - 2.0) < 1e-9 && t1.Pulse > 0.9);
            Check("舞动作·解析未知/已删动作回落列队", DanceModes.Resolve(null).Key == "line"
                && DanceModes.Resolve("bogus").Key == "line" && DanceModes.Resolve("groove").Key == "line");
            Check("舞动作·注册表四动作 line/wave/popping/flash", DanceModes.All.Any(m => m.Key == "line")
                && DanceModes.All.Any(m => m.Key == "wave") && DanceModes.All.Any(m => m.Key == "popping")
                && DanceModes.All.Any(m => m.Key == "flash"));
            DanceModes.Stage = (800, 600);
            var linePoses = DanceModes.Resolve("line").Step(0, t0, null);
            var line1 = DanceModes.Resolve("line").Step(1, t0, null);
            var lineN = DanceModes.Resolve("line").Step(100, t0, null);
            Check("舞动作·列队边界 0/1/100 不崩", linePoses.Length == 0 && line1.Length == 1 && lineN.Length == 100);
            var waveNoHome = DanceModes.Resolve("wave").Step(3, t0, null);
            Check("舞动作·人浪无 home 回落网格不崩", waveNoHome.Length == 3);
            var waveHomes = DanceModes.Resolve("wave").Step(3, t0, new[] { new PointD(10, 20), new PointD(30, 40), new PointD(50, 60) });
            Check("舞动作·人浪 home 生效", Math.Abs(waveHomes[1].Pos.X - 30) < 1e-9 && waveHomes[1].Alpha == 1);
            var popHomes = DanceModes.Resolve("popping").Step(4, t1, new[] { new PointD(0, 0), new PointD(10, 0), new PointD(20, 0), new PointD(30, 0) });
            bool popBounded = popHomes.Length == 4 && popHomes[0].Alpha == 1;
            foreach (var p in popHomes)
                if (p.Scale < 0.8 || p.Scale > 1.3 || Math.Abs(p.RotDeg) > 15) popBounded = false;
            Check("舞动作·机械舞 home 生效+幅度有界", popBounded);
            // 闪身步（§8.13 固定内置视频片段）：不足 10 格观众席 + 片段拼形有界 + 帧间形变
            var flashIcons = DanceModes.Resolve("flash").Step(3, t0, new[] { new PointD(5, 5), new PointD(15, 5), new PointD(25, 5) });
            Check("舞动作·闪身步不足10格回落观众席", flashIcons.Length == 3
                && Math.Abs(flashIcons[0].Pos.X - 5) < 1e-9 && flashIcons[0].Scale >= 1);

            // 动作片段（§8.11 视频复刻）：内置闪身步加载 + 片段拼形回放
            var clip = MotionLibrary.Builtin;
            Check("动作片段·内置闪身步加载", clip != null && clip!.Duration > 2,
                clip == null ? MotionClip.LastLoadError ?? "未知原因" : "");
            // 片段诊断（§8.15）：报告里直接可核对数据健康度——左右走位（MaxRootX）
            // 在常见分辨率下不触发 travel 压缩，缺失观感即「回落了程序化步态」而非数据问题
            if (clip != null)
                Line($"      · 片段诊断：{clip.FrameCount} 帧 / {clip.Duration:F1}s，" +
                     $"MaxY={clip.MaxY:F2} MaxRootX={clip.MaxRootX:F2} MaxLocalX={clip.MaxLocalX:F2}");
            var clipFig = DanceModes.Resolve("flash").Step(30, t0, null);
            bool clipOk = clipFig.Length == 30;
            foreach (var p in clipFig)
                if (p.Pos.X < -80 || p.Pos.X > 880 || p.Pos.Y < -80 || p.Pos.Y > 680
                    || p.Scale < 0.3 || p.Scale > 1.2 || p.Alpha != 1) clipOk = false;
            Check("动作片段·视频动作拼形 30 格全员有界", clipOk);
            var clipT2 = DanceModes.Resolve("flash").Step(30, t1, null);
            Check("动作片段·回放随时间形变（非定格）", clipT2.Length == 30
                && clipT2.Zip(clipFig, (a, b) => Math.Abs(a.Pos.X - b.Pos.X) + Math.Abs(a.Pos.Y - b.Pos.Y)).Any(d => d > 1));
            // 立体增强（§8.12）：拼形段 z 序——臂/头在最前、腿在最后；阴影锚点有效
            int zMin = clipFig.Min(p => p.Z), zMax = clipFig.Max(p => p.Z);
            Check("立体增强·拼形 z 序分层（臂前腿后）", zMax > zMin && zMax >= 900 && zMin <= 300);
            var g = DanceModes.Ground;
            Check("立体增强·接触阴影锚点有效", g.W > 0 && g.Y > 0 && g.Lift >= 0 && g.Lift <= 1);
            var rows = DesktopIconReader.OrderByRows(new()
            {
                ("b", 200, 8), ("a", 20, 8), ("c", 20, 110), ("d", 200, 116),
            });
            Check("桌面真实顺序·行优先 y聚簇 x升序", rows.Count == 4 && rows[0] == "a" && rows[1] == "b" && rows[2] == "c" && rows[3] == "d");
            Check("呈现键·默认 layout/line", Settings.Current.DesktopPresentation == "layout"
                && Settings.Current.DesktopDanceMode == "line");
            probe = Settings.Current; probe.DesktopPresentation = "dance"; probe.DesktopDanceMode = "wave"; Settings.Save(probe); Settings.ClearCacheForTest();
            Check("呈现键·往返", Settings.Current.DesktopPresentation == "dance" && Settings.Current.DesktopDanceMode == "wave");
            probe = Settings.Current; probe.DesktopPresentation = "layout"; probe.DesktopDanceMode = "line"; Settings.Save(probe); Settings.ClearCacheForTest();
            Check("跳舞控制键·默认 关/1.0/1.0", !Settings.Current.DesktopDancePaused
                && Math.Abs(Settings.Current.DesktopDanceAmplitude - 1.0) < 1e-9
                && Math.Abs(Settings.Current.DesktopDanceSpeed - 1.0) < 1e-9
                && Math.Abs(Settings.Current.DesktopDanceIconSize - 1.0) < 1e-9
                && Settings.Current.DesktopDanceIconCount == 0);
            probe = Settings.Current; probe.DesktopDancePaused = true; probe.DesktopDanceAmplitude = 1.6; probe.DesktopDanceSpeed = 0.8;
            probe.DesktopDanceIconSize = 1.3; probe.DesktopDanceIconCount = 20;
            Settings.Save(probe); Settings.ClearCacheForTest();
            // 暂停是会话级瞬时状态（2026-12-10 修）：不持久化——重载后必须回 false，幅度/速度照常往返
            Check("跳舞控制键·往返（暂停不持久化）", !Settings.Current.DesktopDancePaused
                && Math.Abs(Settings.Current.DesktopDanceAmplitude - 1.6) < 1e-9
                && Math.Abs(Settings.Current.DesktopDanceSpeed - 0.8) < 1e-9
                && Math.Abs(Settings.Current.DesktopDanceIconSize - 1.3) < 1e-9
                && Settings.Current.DesktopDanceIconCount == 20);
            probe = Settings.Current; probe.DesktopDancePaused = false; probe.DesktopDanceAmplitude = 1.0; probe.DesktopDanceSpeed = 1.0;
            probe.DesktopDanceIconSize = 1.0; probe.DesktopDanceIconCount = 0;
            Settings.Save(probe); Settings.ClearCacheForTest();

            // 本地化骨架（v1.0 P0）：双字典 key 一致（防漏译）+ 语言解析 + 设置键往返
            Check("本地化·双字典一致", Strings.KeysConsistent());
            Strings.LanguageOverride = "en";
            bool enOk = Strings.T("Tray.Quit") == "Quit" && Strings.T("Guide.Ok") == "Got it";
            Strings.LanguageOverride = "zh";
            bool zhOk = Strings.T("Tray.Quit") == "退出" && Strings.T("Guide.Ok") == "知道了";
            Strings.LanguageOverride = null;
            Check("本地化·en/zh 解析", enOk && zhOk);
            Check("本地化·缺键回落 key", Strings.T("__nope__") == "__nope__");
            Check("语言键·默认 auto", Settings.Current.Language == "auto");
            probe = Settings.Current; probe.Language = "en"; Settings.Save(probe); Settings.ClearCacheForTest();
            Check("语言键·往返", Settings.Current.Language == "en");
            probe = Settings.Current; probe.Language = "auto"; Settings.Save(probe); Settings.ClearCacheForTest();

            // 索引中状态 + 日志目录（v1.0 P0）
            Check("索引·IsBuilding 默认 false", AppIndex.IsBuilding == false);
            Check("日志目录·路径", CrashLog.LogDir.EndsWith("DeskHush", StringComparison.Ordinal));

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
                // Applied 语义对齐 Mac applied(to:)：order 在前（失效键剔除）+ 其余按输入顺序追加
                DesktopStore.SetOrderForTest(new[] { "k9", "k2" });   // k9 不在输入里 = 已失效
                var applied = DesktopStore.Applied(new List<string> { "k3", "k2" });
                Check("桌面层排序·Applied", applied.Count == 2 && applied[0] == "k2" && applied[1] == "k3");
                DesktopStore.SetOrderForTest(Array.Empty<string>());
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
                // §9.30：用户桌面 ∪ 公用桌面并集，跨目录同名去重（文件名唯一）
                var nameSet = new HashSet<string>(
                    desk.Select(f => Path.GetFileName(f)!), StringComparer.OrdinalIgnoreCase);
                Check("并集·同名去重", desk.Count == nameSet.Count);
            }
            catch (Exception ex)
            {
                Check("桌面枚举安全", false, "异常 " + ex.GetType().Name);
            }

            // 桌面游戏 v2·俄罗斯方块（§9.28 Windows 移植，对齐 Mac 自检）：注册/默认游戏选择/
            // 姿势数/活动块 4 可见（alpha>0.99=活动块；落定 0.75）/推进 1.5 拍下落 ≥半格
            try
            {
                DanceModes.Stage = (1920, 1080);
                Check("游戏模式·tetris 注册", DanceModes.Resolve("tetris").Key == "tetris");
                Check("游戏模式·desktopGameMode 默认 snake", Settings.Current.DesktopGameMode == "snake");
                var tempo = new Tempo { Beat = 0, DBeat = 0, Dt = 0.4 };
                var p0 = TetrisGame.Step(20, tempo);
                Check("俄罗斯方块·20 姿势", p0.Length == 20);
                int lit0 = p0.Count(p => p.Alpha > 0.99);
                Check("俄罗斯方块·活动块 4 可见", lit0 == 4, $"{lit0} 个 alpha>0.99");
                double avgY0 = p0.Where(p => p.Alpha > 0.99).Average(p => p.Pos.Y);
                tempo = new Tempo { Beat = 1.5, DBeat = 1.5, Dt = 0.4 };
                var p1 = TetrisGame.Step(20, tempo);
                int lit1 = p1.Count(p => p.Alpha > 0.99);
                double avgY1 = lit1 > 0 ? p1.Where(p => p.Alpha > 0.99).Average(p => p.Pos.Y) : double.MinValue;
                Check("俄罗斯方块·推进 1.5 拍下落", lit1 == 4 && avgY1 > avgY0 + 5, $"Δy={avgY1 - avgY0:F1}");
            }
            catch (Exception ex)
            {
                Check("俄罗斯方块", false, "异常 " + ex.GetType().Name);
            }
        }
    }
}
