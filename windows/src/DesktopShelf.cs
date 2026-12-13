using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;

namespace DeskHush
{
    /// <summary>
    /// 桌面钉选层（Mac DesktopShelfView 平移，tech-design §8.6）：嵌在收拢遮罩窗壁纸之上的条目层。
    /// 数据源 = AppIndex（app + desktopFile；ShowAll 开 = 全部，关 = DesktopStore 勾选清单），
    /// 基础过滤与启动台对齐（显示模式 + 隐藏无桌面快捷方式，2026-12-10 定案）。
    /// 呈现二选一（tech-design §8.10，2026-12-10 定稿）：
    ///   layout = 五布局静态排布（follow = 启动台当前模式）；dance = DanceStage 编舞跳舞。
    /// 语境 = 桌面：单击选中、双击打开（双路启动，对齐 LauncherView.Launch）。
    /// 宿主必须是 Grid：布局根需要被拉伸到全视口（Canvas 不拉伸子元素 → ActualWidth 恒 0）。
    /// </summary>
    public sealed class DesktopShelfHost : Grid
    {
        ILauncherLayout? layout;
        DanceStage? dance;
        (string mode, bool labels)? lastConfig;
        // 空态提示已删（§8.27）：收拢 = 干净桌面，钉选空即正确状态；引导走托盘钉选引导窗
        Func<bool>? occlusionProbe;

        /// <summary>附加遮挡判定（遮罩窗注入：前台全屏他进程窗口覆盖本屏）。</summary>
        public Func<bool>? OcclusionProbe
        {
            set
            {
                occlusionProbe = value;
                if (dance != null) dance.ExtraOcclusion = value;
            }
        }

        /// <summary>上屏（遮罩窗可见时调用；重复调用无害）。</summary>
        public void OnShown() => dance?.SetVisible(true);

        /// <summary>下屏：停帧归位。</summary>
        public void OnHidden() => dance?.SetVisible(false);

        /// <summary>数据装配 + 呈现重建（设置/索引/钉选清单变更时调用；UI 线程）。</summary>
        public void Refresh()
        {
            var s = Settings.Current;
            if (!s.DesktopShelfEnabled) { Clear(); return; }

            // 内容与启动台对齐（2026-12-10 用户定案）：先套用与启动台相同的基础过滤
            // （显示模式 all/appsOnly/filesOnly + 隐藏无桌面快捷方式的应用），再叠加钉选语义
            var baseEntries = LauncherModel.FilterByDisplayMode(
                AppIndex.Entries.Where(e => e.Kind == "app" || e.Kind == "desktopFile").ToList(),
                s.DisplayMode);
            if (s.HideNoShortcutApps) baseEntries = LauncherModel.HideNoShortcut(baseEntries);
            var pinned = s.DesktopShelfShowAll
                ? baseEntries
                : baseEntries.Where(e => DesktopStore.ContainsVisible(e.Key)).ToList();

            // Grid 顺序键重排（desktopShelfOrder：order 内的在前，其余按默认追加——
            // 启动台拖拽排序落地后接线，届时手动序优先于桌面真实序）
            var orderedKeys = DesktopStore.Applied(pinned.Select(e => e.Key).ToList());
            var seenKeys = new HashSet<string>(StringComparer.Ordinal);   // §9.33：重复键会让 ordered 装进同一条目两次
            orderedKeys = orderedKeys.Where(seenKeys.Add).ToList();
            var ordered = orderedKeys
                .Select(k => pinned.FirstOrDefault(e => e.Key == k))
                .Where(e => e != null)
                .Select(e => e!)
                .ToList();

            // 桌面真实顺序（2026-12-10 定案）：跨进程读桌面 SysListView32 行优先顺序，
            // 名称匹配重排（命中不上/读取失败 → 保持默认序）。排列与跳舞两种呈现共用。
            ordered = ApplyDesktopOrder(ordered);

            // §9.30 排序优先级链：手动拖拽序 > 桌面真实顺序 > 索引默认序（不加配置项，对齐 Mac
            // applied(to:) 语义——order 内在前、其余按真实序追加；拖拽排序 P2 落地前 order 为空 = 恒等）
            // §9.33 兜底：重复 key 保首个（ToDictionary 遇重复键会 ArgumentException 崩 UI——
            // 索引侧已清洗，这里防御纵深，脏数据最多丢条目不崩进程）
            var byKey = new Dictionary<string, IndexEntry>(StringComparer.Ordinal);
            foreach (var e in ordered) byKey.TryAdd(e.Key, e);
            ordered = DesktopStore.Applied(ordered.Select(e => e.Key).ToList())
                .Select(k => byKey.TryGetValue(k, out var e) ? e : null)
                .Where(e => e != null)
                .Select(e => e!)
                .ToList();

            // §9.28：标签分流对齐 Mac §9.19——静态用 DesktopShelfLabels（默认开），
            // 跳舞/游戏用 DesktopDanceLabels（默认关：移动标签是噪音且破坏拼形轮廓）
            bool isDanceLike = s.DesktopPresentation == "dance" || s.DesktopPresentation == "game";
            bool labels = isDanceLike ? s.DesktopDanceLabels : s.DesktopShelfLabels;
            if (s.DesktopPresentation == "dance") BuildDance(ordered, labels);
            else if (s.DesktopPresentation == "game")
                // §8.20 游戏 v1 贪吃蛇 / §9.28 v2 俄罗斯方块：按 desktopGameMode 强制（对齐 Mac danceModeKey）
                BuildDance(ordered, labels, s.DesktopGameMode == "tetris" ? "tetris" : "snake");
            else BuildLayout(ordered, labels);
        }

        // ---- 桌面真实顺序（2026-12-10 定案）：按原桌面图标阅读顺序重排 ----

        /// <summary>名称匹配桌面图标顺序（Name 精确 → 去扩展名容错，桌面文件名默认不带扩展显示）；
        /// 命不上的条目按默认序追加在末尾；读取失败原样返回。</summary>
        static List<IndexEntry> ApplyDesktopOrder(List<IndexEntry> entries)
        {
            try
            {
                var labels = DesktopIconReader.ReadLabels();
                if (labels == null || labels.Count == 0) return entries;

                var rank = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
                for (int i = 0; i < labels.Count; i++)
                    if (!rank.ContainsKey(labels[i])) rank[labels[i]] = i;

                var keyed = new List<(IndexEntry Entry, int Ord)>();
                var rest = new List<IndexEntry>();
                foreach (var e in entries)
                {
                    if (rank.TryGetValue(e.Name, out int ord)) keyed.Add((e, ord));
                    else if (rank.TryGetValue(System.IO.Path.GetFileNameWithoutExtension(e.Name), out ord))
                        keyed.Add((e, ord));
                    else rest.Add(e);
                }
                keyed.Sort((a, b) => a.Ord.CompareTo(b.Ord));
                var result = keyed.Select(k => k.Entry).ToList();
                result.AddRange(rest);
                return result;
            }
            catch { return entries; }
        }

        // ---- 呈现一：静态排列（五布局复用） ----

        void BuildLayout(List<IndexEntry> ordered, bool labels)
        {
            DisposeDance();

            // 排列解析：follow = 启动台当前模式（对齐 Mac desktopShelfLayout == .follow）
            string mode = Settings.Current.DesktopShelfLayout == "follow"
                ? LauncherModel.NormalizeLayoutMode(Settings.Current.LayoutMode)
                : LauncherModel.NormalizeLayoutMode(Settings.Current.DesktopShelfLayout);

            // 排列模式或标签开关变化 → 重建布局实例（无关变更只 Update 数据）
            if (layout == null || lastConfig!.Value.mode != mode || lastConfig!.Value.labels != labels)
            {
                DisposeLayout();
                layout = LauncherView.MakeLayout(mode);
                layout.DesktopContext = true;
                layout.DesktopShowLabels = labels;
                layout.ActivateRequested += OnActivate;
                Children.Add(layout.Root);
                lastConfig = (mode, labels);
            }
            layout.Update(ordered);
        }

        // ---- 呈现二：跳舞（编舞舞台） ----

        /// <summary>跳舞/游戏呈现装配（§8.20）：forceMode 非 null 时强制模式（game=snake），
        /// 否则用设置的舞动作。</summary>
        void BuildDance(List<IndexEntry> ordered, bool labels, string? forceMode = null)
        {
            DisposeLayout();
            if (dance == null)
            {
                dance = new DanceStage();
                dance.ActivateRequested += OnActivate;
                dance.ExtraOcclusion = occlusionProbe;
                Children.Add(dance);
                if (IsVisible) dance.SetVisible(true);
            }
            dance.Rebuild(DanceCountLimit(ordered), forceMode ?? Settings.Current.DesktopDanceMode, labels);
        }

        /// <summary>跳舞图标个数上限（§8.11）：0=全部，&gt;0 截取前 N（顺序与原桌面一致的前 N 个）。</summary>
        static List<IndexEntry> DanceCountLimit(List<IndexEntry> ordered)
        {
            int cnt = Settings.Current.DesktopDanceIconCount;
            return cnt > 0 && ordered.Count > cnt ? ordered.Take(cnt).ToList() : ordered;
        }

        // ---- 空态提示已删（§8.27）：收拢 = 干净桌面，钉选空即正确状态；引导走托盘钉选引导窗 ----

        void DisposeLayout()
        {
            if (layout == null) return;
            layout.ActivateRequested -= OnActivate;
            layout.Dispose();
            Children.Remove(layout.Root);
            layout = null;
        }

        void DisposeDance()
        {
            if (dance == null) return;
            dance.ActivateRequested -= OnActivate;
            dance.Dispose();
            Children.Remove(dance);
            dance = null;
        }

        void Clear()
        {
            DisposeLayout();
            DisposeDance();
            Children.Clear();
            lastConfig = null;
        }

        /// <summary>双击打开：飞向屏幕中心淡出 → 双路启动（对齐 LauncherView.Launch；遮罩保持，无撤场语义）。</summary>
        void OnActivate(IndexEntry e)
        {
            var cell = dance?.FindCell(e.Key)
                ?? (layout?.VisibleCells ?? Array.Empty<FrameworkElement>())
                    .OfType<LayoutCell>()
                    .FirstOrDefault(c => c.Entry.Key == e.Key);
            LayoutCell.FlyOut(cell, this, () => Launch(e));
        }

        void Launch(IndexEntry e)
        {
            try
            {
                if (LauncherModel.IsUwpKey(e.Key))
                {
                    Shell.ActivateUwp(e.Key);
                }
                else if (File.Exists(e.Key) || e.Key.EndsWith(".lnk", StringComparison.OrdinalIgnoreCase))
                {
                    System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo
                    {
                        FileName = e.Key,
                        UseShellExecute = true,
                    });
                }
                else
                {
                    if (!Shell.ActivateUwp(e.Key))
                        System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo
                        {
                            FileName = "explorer.exe",
                            Arguments = $"shell:{e.Key}",
                            UseShellExecute = true,
                        });
                }
            }
            catch { /* 启动失败不致命 */ }
        }
    }
}
