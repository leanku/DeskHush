using System;
using System.IO;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace DeskHush
{
    /// <summary>
    /// 配置 schema（tech-design §10.3）：键名与 Mac 版 SettingsSchema 完全一致（camelCase），
    /// 枚举值同名。注意：launcher/tidy 修饰键的**数值**是平台本地的——Mac 存 Carbon 位，
    /// Windows 存 MOD_* 位，两端不互换数值、只互换键名。
    /// 向后兼容：缺键回落默认值（对齐 Mac 的 decodeIfPresent 语义，新增键不重置老设置）。
    /// </summary>
    public sealed class SettingsSchema
    {
        public const int CurrentVersion = 1;

        public int SchemaVersion { get; set; } = CurrentVersion;

        // 通用
        public bool LaunchAtLogin { get; set; } = false;
        public bool TidyOnLaunch { get; set; } = true;
        public bool MenuBarResident { get; set; } = true;
        public string Language { get; set; } = "auto";            // auto（按系统 zh* → zh）/ zh / en

        // 桌面显示（钉选层 + 呈现，键位对齐 Mac desktopShelf*；呈现二选一 §8.10）
        public bool DesktopShelfEnabled { get; set; } = true;
        public string DesktopPresentation { get; set; } = "layout"; // layout = 静态排列 / dance = 跳舞（互斥）
        public string DesktopShelfLayout { get; set; } = "follow"; // follow = 跟随启动台当前排列（仅 layout 呈现）
        public string DesktopDanceMode { get; set; } = "line";     // 舞动作（仅 dance 呈现；注册表解析回落 line）
        public string DesktopSnakePlay { get; set; } = "ai";       // 贪吃蛇操作方式（仅 game 呈现）：ai = AI 演示 / human = 自己玩
        public string DesktopGameMode { get; set; } = "snake";     // 游戏选择（仅 game 呈现，§9.28）：snake / tetris
        /// <summary>跳舞暂停（冻结当前姿势）。会话级瞬时状态：不持久化（2026-12-10 修——
        /// 持久化会让换包/重启后一启动就冻结，用户误以为舞动作坏了）。</summary>
        [JsonIgnore]
        public bool DesktopDancePaused { get; set; } = false;
        public double DesktopDanceAmplitude { get; set; } = 1.0;   // 舞幅度倍率 0.5~2.0
        public double DesktopDanceSpeed { get; set; } = 1.0;       // 舞速度倍率 0.5~2.0（作用于节拍推进）
        public double DesktopDanceIconSize { get; set; } = 1.0;    // 跳舞图标大小倍率 0.5~1.5（§8.11）
        public int DesktopDanceIconCount { get; set; } = 0;        // 跳舞图标个数上限 0=全部（§8.11）
        public bool DesktopShelfLabels { get; set; } = true;
        public bool DesktopDanceLabels { get; set; } = false;      // 跳舞/游戏名称标签（§9.28 对齐 Mac §9.19：默认关，动起来的标签是噪音）
        public bool DesktopShelfShowAll { get; set; } = false;

        // 启动台 · 内容
        public string DisplayMode { get; set; } = "all";
        public bool HideNoShortcutApps { get; set; } = false;   // 隐藏无 .lnk 快捷方式指向的应用条目
        public bool ShowAppNames { get; set; } = true;          // 启动台图标下方显示应用名称
        public int IndexSchema { get; set; } = 0;               // 索引 schema 版本（AppIndex.SchemaVersion；0=旧索引未标记）

        // 启动台 · 外观
        public string LayoutMode { get; set; } = "grid";          // Windows 首版只实现 grid（tech-design §10.3）
        public string TransitionEffect { get; set; } = "veil";
        public string IconSize { get; set; } = "medium";
        public double BackgroundDim { get; set; } = 0.15;         // 0 ~ 0.40
        public string BackgroundBlur { get; set; } = "medium";    // light=10 / medium=16 / heavy=24

        // 实验性
        public bool ExperimentalIconFlyIn { get; set; } = false;

        // 界面语言（M6.4 设置窗口时启用）
        public string InterfaceLanguage { get; set; } = "system";

        // 热键（键码 + 平台本地修饰键位；Windows 默认 Ctrl+Alt+Space / Ctrl+Alt+H，PRD §7.4）
        public int LauncherKeyCode { get; set; } = 0x20;          // Space
        public int LauncherModifiers { get; set; } = unchecked((int)(Native.MOD_CONTROL | Native.MOD_ALT));
        public int TidyKeyCode { get; set; } = 0x48;              // H
        public int TidyModifiers { get; set; } = unchecked((int)(Native.MOD_CONTROL | Native.MOD_ALT));

        // 多屏
        public string MultiScreenMode { get; set; } = "veil";     // Windows 首版只做 veil

        /// <summary>高斯模糊半径（与 Mac BackgroundBlurOption 一致，tech-design §10.2 预模糊红线）。</summary>
        public double BlurRadius => BackgroundBlur switch
        {
            "light" => 10,
            "heavy" => 24,
            _ => 16,
        };

        /// <summary>图标档位 → DIP 尺寸（对齐 Mac IconSizeOption：小 96 / 中 112 / 大 128）。</summary>
        public double LauncherIconSize => IconSize switch
        {
            "small" => 96,
            "large" => 128,
            _ => 112,
        };
    }

    public static class Settings
    {
        static string Dir => testDir
            ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "DeskHush");
        static string Path_ => Path.Combine(Dir, "settings.json");

        static SettingsSchema? current;
        public static SettingsSchema Current => current ??= Load();

        /// <summary>设置已保存（任何改动触发）。UI 层订阅做即时生效（M6.6：排列/内容/图标大小/底图）。</summary>
        public static event Action? Changed;

        /// <summary>缺键回落默认值：反序列化到带默认值的新实例再逐属性拷贝（对齐 Mac decodeIfPresent）。</summary>
        public static SettingsSchema Load()
        {
            var defaults = new SettingsSchema();
            try
            {
                if (!File.Exists(Path_)) return defaults;
                var raw = JsonSerializer.Deserialize<JsonElement>(File.ReadAllText(Path_));
                var map = new System.Collections.Generic.Dictionary<string, JsonElement>();
                foreach (var p in raw.EnumerateObject()) map[p.Name] = p.Value;

                bool Bool(string k, bool d) => map.TryGetValue(k, out var v) && v.ValueKind == JsonValueKind.True;
                int Int(string k, int d) => map.TryGetValue(k, out var v) && v.TryGetInt32(out var i) ? i : d;
                double Dbl(string k, double d) => map.TryGetValue(k, out var v) && v.TryGetDouble(out var dd) ? dd : d;
                string Str(string k, string d) => map.TryGetValue(k, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() ?? d : d;

                return new SettingsSchema
                {
                    SchemaVersion = Int("schemaVersion", defaults.SchemaVersion),
                    LaunchAtLogin = Bool("launchAtLogin", defaults.LaunchAtLogin),
                    TidyOnLaunch = Bool("tidyOnLaunch", defaults.TidyOnLaunch),
                    MenuBarResident = Bool("menuBarResident", defaults.MenuBarResident),
                    Language = Str("language", defaults.Language),
                    DesktopShelfEnabled = Bool("desktopShelfEnabled", defaults.DesktopShelfEnabled),
                    DesktopPresentation = Str("desktopPresentation", defaults.DesktopPresentation),
                    DesktopShelfLayout = Str("desktopShelfLayout", defaults.DesktopShelfLayout),
                    DesktopDanceMode = Str("desktopDanceMode", defaults.DesktopDanceMode),
                    DesktopSnakePlay = Str("desktopSnakePlay", defaults.DesktopSnakePlay),
                    DesktopGameMode = Str("desktopGameMode", defaults.DesktopGameMode),
                    // DesktopDancePaused 故意不读盘：会话级瞬时状态，重启永远从「继续」开始
                    DesktopDanceAmplitude = Dbl("desktopDanceAmplitude", defaults.DesktopDanceAmplitude),
                    DesktopDanceSpeed = Dbl("desktopDanceSpeed", defaults.DesktopDanceSpeed),
                    DesktopDanceIconSize = Dbl("desktopDanceIconSize", defaults.DesktopDanceIconSize),
                    DesktopDanceIconCount = Int("desktopDanceIconCount", defaults.DesktopDanceIconCount),
                    DesktopShelfLabels = Bool("desktopShelfLabels", defaults.DesktopShelfLabels),
                    DesktopDanceLabels = Bool("desktopDanceLabels", defaults.DesktopDanceLabels),
                    DesktopShelfShowAll = Bool("desktopShelfShowAll", defaults.DesktopShelfShowAll),
                    DisplayMode = Str("displayMode", defaults.DisplayMode),
                    HideNoShortcutApps = Bool("hideNoShortcutApps", defaults.HideNoShortcutApps),
                    ShowAppNames = Bool("showAppNames", defaults.ShowAppNames),
                    IndexSchema = Int("indexSchema", defaults.IndexSchema),
                    LayoutMode = Str("layoutMode", defaults.LayoutMode),
                    TransitionEffect = Str("transitionEffect", defaults.TransitionEffect),
                    IconSize = Str("iconSize", defaults.IconSize),
                    BackgroundDim = Dbl("backgroundDim", defaults.BackgroundDim),
                    BackgroundBlur = Str("backgroundBlur", defaults.BackgroundBlur),
                    ExperimentalIconFlyIn = Bool("experimentalIconFlyIn", defaults.ExperimentalIconFlyIn),
                    InterfaceLanguage = Str("interfaceLanguage", defaults.InterfaceLanguage),
                    LauncherKeyCode = Int("launcherKeyCode", defaults.LauncherKeyCode),
                    LauncherModifiers = Int("launcherModifiers", defaults.LauncherModifiers),
                    TidyKeyCode = Int("tidyKeyCode", defaults.TidyKeyCode),
                    TidyModifiers = Int("tidyModifiers", defaults.TidyModifiers),
                    MultiScreenMode = Str("multiScreenMode", defaults.MultiScreenMode),
                };
            }
            catch (Exception)
            {
                return defaults;   // 坏文件不崩，回落默认（与 Mac try? decode 一致）
            }
        }

        public static void Save(SettingsSchema s)
        {
            current = s;
            s.SchemaVersion = SettingsSchema.CurrentVersion;
            Directory.CreateDirectory(Dir);
            var options = new JsonSerializerOptions
            {
                WriteIndented = true,
                // 键名 camelCase——与 Load() 的键名约定一致，也和 Mac 版 schema 对齐
                PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
            };
            File.WriteAllText(Path_, JsonSerializer.Serialize(s, options));
            Changed?.Invoke();
        }

        /// <summary>自检/测试：指向全新临时目录（不污染真实配置）并清空缓存实例。</summary>
        static string? testDir;
        public static void ResetForTest()
        {
            testDir = Path.Combine(Path.GetTempPath(), "deskhush-selftest-" + Guid.NewGuid().ToString("N")[..8]);
            current = null;
        }

        /// <summary>自检/测试：只清空缓存实例、保留当前目录——强制下一次 Current 从磁盘重读（往返保真用）。</summary>
        public static void ClearCacheForTest() => current = null;
    }
}
