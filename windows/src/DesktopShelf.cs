using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Windows.Controls;

namespace DeskHush
{
    /// <summary>
    /// 桌面钉选层（Mac DesktopShelfView 平移，tech-design §8.6）：嵌在收拢遮罩窗壁纸之上的条目层。
    /// 数据源 = AppIndex（app + desktopFile；ShowAll 开 = 全部，关 = DesktopStore 勾选清单）；
    /// 排列复用五布局（follow = 启动台当前模式），度量与启动台同款（M4.3 交互与视觉对齐）。
    /// 语境 = 桌面：单击选中、双击打开（双路启动，对齐 LauncherView.Launch）。
    /// </summary>
    public sealed class DesktopShelfHost : Canvas
    {
        ILauncherLayout? layout;
        (string mode, bool labels)? lastConfig;

        /// <summary>数据装配 + 布局重建（设置/索引/钉选清单变更时调用；UI 线程）。</summary>
        public void Refresh()
        {
            var s = Settings.Current;
            if (!s.DesktopShelfEnabled) { Clear(); return; }

            var baseEntries = AppIndex.Entries
                .Where(e => e.Kind == "app" || e.Kind == "desktopFile")
                .ToList();
            var pinned = s.DesktopShelfShowAll
                ? baseEntries
                : baseEntries.Where(e => DesktopStore.ContainsVisible(e.Key)).ToList();

            // 排列解析：follow = 启动台当前模式（对齐 Mac desktopShelfLayout == .follow）
            string mode = s.DesktopShelfLayout == "follow"
                ? LauncherModel.NormalizeLayoutMode(s.LayoutMode)
                : LauncherModel.NormalizeLayoutMode(s.DesktopShelfLayout);
            bool labels = s.DesktopShelfLabels;

            // 排列模式或标签开关变化 → 重建布局实例（无关变更只 Update 数据）
            if (layout == null || lastConfig!.Value.mode != mode || lastConfig!.Value.labels != labels)
            {
                if (layout != null)
                {
                    layout.ActivateRequested -= OnActivate;
                    layout.Dispose();
                    Children.Clear();
                }
                layout = LauncherView.MakeLayout(mode);
                layout.DesktopContext = true;
                layout.DesktopShowLabels = labels;
                layout.ActivateRequested += OnActivate;
                Children.Add(layout.Root);
                lastConfig = (mode, labels);
            }

            // Grid 顺序键重排（desktopShelfOrder：order 内的在前，其余按默认追加——
            // 首版 order 恒空即默认序，启动台拖拽排序落地后接线）；几何排列布局保持索引序
            var orderedKeys = DesktopStore.Applied(pinned.Select(e => e.Key).ToList());
            var ordered = orderedKeys
                .Select(k => pinned.FirstOrDefault(e => e.Key == k))
                .Where(e => e != null)
                .Select(e => e!)
                .ToList();
            layout!.Update(ordered);
        }

        void Clear()
        {
            if (layout != null)
            {
                layout.ActivateRequested -= OnActivate;
                layout.Dispose();
                layout = null;
            }
            Children.Clear();
            lastConfig = null;
        }

        /// <summary>双击打开：双路启动（对齐 LauncherView.Launch；无启动台撤场语义——遮罩保持）。</summary>
        void OnActivate(IndexEntry e)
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
