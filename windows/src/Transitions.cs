using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Animation;

namespace DeskHush
{
    /// <summary>
    /// 启动台过渡效果（对齐 Mac Effects.swift / PRD §6 四效果，tech-design §10.2）。
    /// WPF 无 CATransform 层动画：整层用容器 RenderTransform + Opacity，格子用
    /// LayoutCell 的过渡专用变换/透明度（与布局 Apply 的驱动互不覆盖）。
    /// 错峰用动画 BeginTime（不用 DispatcherTimer，时序稳）；动画结束 BeginAnimation(null)
    /// 复位显式值——与 Mac「动画结束立即复位、不污染布局状态」约定一致。
    /// 系统开启「减少动效」（ClientAreaAnimation==false，对齐 Mac reduceMotion）→
    /// 全部退化为 0.1s 淡入，退场无动画直接完成。
    /// </summary>
    public static class Transitions
    {
        /// <summary>效果名归一：未知值回落 veil（settings.json 手改坏值兜底）。</summary>
        public static string Normalize(string? effect) =>
            effect is "zoom" or "blinds" or "hush" ? effect : "veil";

        static bool ReduceMotion => !SystemParameters.ClientAreaAnimation;

        /// <summary>入场。容器 = 启动台整层；cells = 当前布局可见格子。</summary>
        public static void Show(string effect, FrameworkElement? container, IReadOnlyList<FrameworkElement>? cells)
        {
            if (container == null) return;
            if (ReduceMotion) { FadeCellsIn(cells, 0.1); return; }
            effect = Normalize(effect);
            EnsureContainerTransform(container);
            switch (effect)
            {
                case "zoom":
                    // 整层 1.35x→1.0「镜头后拉」+ 格子错峰浮现
                    AnimateScale(container, 1.35, 1.0, 0.35);
                    FadeCellsIn(cells, 0.25, 0.015);
                    break;
                case "blinds":
                    // 整层自顶部滑入 + 格子自底推入（位移最大、辨识度最高）
                    AnimateMoveY(container, -container.ActualHeight, 0, 0.3);
                    NudgeCells(cells, 60, 0.25, 0.015);
                    break;
                case "hush":
                    // 从屏幕中心涟漪向外铺开落位（按距中心排序错峰，涟漪落差 1.3x）
                    StaggerByCenter(cells, container, 0.018, scaleFrom: 1.3, duration: 0.22);
                    break;
                default: // veil：格子波浪式缩落（相邻错峰 20ms），背景淡入由窗口自身承担
                    FadeCellsIn(cells, 0.22, 0.02, scaleFrom: 1.18);
                    break;
            }
        }

        /// <summary>退场。completed 后由调用方真正关窗；Hide 期间重入由调用方防重入兜底。</summary>
        public static void Hide(string effect, FrameworkElement? container, IReadOnlyList<FrameworkElement>? cells, Action completed)
        {
            if (container == null) { completed(); return; }
            if (ReduceMotion) { completed(); return; }
            effect = Normalize(effect);
            EnsureContainerTransform(container);
            switch (effect)
            {
                case "blinds":
                    // 反向：整层上滑出
                    AnimateMoveY(container, 0, -container.ActualHeight, 0.2, completed);
                    break;
                case "hush":
                    // 收缩回中心（涟漪反向）+ 整层淡出兜底
                    StaggerByCenter(cells, container, 0.018, reverse: true, duration: 0.15);
                    AnimateFade(container, 0.18, completed);
                    break;
                default: // veil/zoom：整层淡出（Mac 由 Panel alpha 统一承担）
                    AnimateFade(container, 0.15, completed);
                    break;
            }
        }

        // ---------------- 整层基元 ----------------

        static void EnsureContainerTransform(FrameworkElement container)
        {
            container.RenderTransformOrigin = new Point(0.5, 0.5);
            if (container.RenderTransform is not TransformGroup g || g.Children.Count < 2
                || g.Children[0] is not ScaleTransform || g.Children[1] is not TranslateTransform)
            {
                container.RenderTransform = new TransformGroup
                {
                    Children = { new ScaleTransform(1, 1), new TranslateTransform() },
                };
            }
        }

        static void AnimateScale(FrameworkElement container, double from, double to, double seconds)
        {
            if (container.RenderTransform is not TransformGroup g || g.Children[0] is not ScaleTransform st) return;
            st.BeginAnimation(ScaleTransform.ScaleXProperty, null);
            st.BeginAnimation(ScaleTransform.ScaleYProperty, null);
            st.ScaleX = from; st.ScaleY = from;
            var a = new DoubleAnimation(to, new Duration(TimeSpan.FromSeconds(seconds))) { EasingFunction = EaseOut() };
            st.BeginAnimation(ScaleTransform.ScaleXProperty, a);
            st.BeginAnimation(ScaleTransform.ScaleYProperty, a);
        }

        static void AnimateMoveY(FrameworkElement container, double from, double to, double seconds, Action? completed = null)
        {
            if (container.RenderTransform is not TransformGroup g || g.Children[1] is not TranslateTransform tt) { completed?.Invoke(); return; }
            tt.BeginAnimation(TranslateTransform.XProperty, null);
            tt.BeginAnimation(TranslateTransform.YProperty, null);
            tt.Y = from;
            var a = new DoubleAnimation(to, new Duration(TimeSpan.FromSeconds(seconds))) { EasingFunction = EaseOut() };
            if (completed != null) a.Completed += (_, _) => completed();
            tt.BeginAnimation(TranslateTransform.YProperty, a);
        }

        static void AnimateFade(FrameworkElement container, double seconds, Action completed)
        {
            container.BeginAnimation(UIElement.OpacityProperty, null);
            var a = new DoubleAnimation(0, new Duration(TimeSpan.FromSeconds(seconds)));
            a.Completed += (_, _) => completed();
            container.BeginAnimation(UIElement.OpacityProperty, a);
        }

        // ---------------- 格子基元 ----------------

        /// <summary>格子淡入（可选缩落起点），错峰 = 索引 × delay；完成即复位（显式值清掉）。</summary>
        static void FadeCellsIn(IReadOnlyList<FrameworkElement>? cells, double duration, double stagger = 0, double? scaleFrom = null)
        {
            if (cells == null) return;
            for (int i = 0; i < cells.Count; i++)
            {
                if (cells[i] is not LayoutCell cell) continue;
                var begin = TimeSpan.FromSeconds(i * stagger);
                cell.BeginAnimation(LayoutCell.TransitionOpacityProperty, null);
                cell.TransitionOpacity = 0;
                var a = new DoubleAnimation(1, new Duration(TimeSpan.FromSeconds(duration))) { BeginTime = begin };
                a.Completed += (_, _) => ResetCell(cell);
                cell.BeginAnimation(LayoutCell.TransitionOpacityProperty, a);
                if (scaleFrom != null) ScaleCell(cell, scaleFrom.Value, 1, duration, begin, cleanup: true);
            }
        }

        /// <summary>格子自底推入：Y 先置 offset 再归零；完成复位。</summary>
        static void NudgeCells(IReadOnlyList<FrameworkElement>? cells, double offsetY, double duration, double stagger)
        {
            if (cells == null) return;
            for (int i = 0; i < cells.Count; i++)
            {
                if (cells[i] is not LayoutCell cell) continue;
                var begin = TimeSpan.FromSeconds(i * stagger);
                cell.TransitionMove.BeginAnimation(TranslateTransform.YProperty, null);
                cell.TransitionMove.Y = offsetY;
                var a = new DoubleAnimation(0, new Duration(TimeSpan.FromSeconds(duration))) { BeginTime = begin, EasingFunction = EaseOut() };
                a.Completed += (_, _) => ResetCell(cell);
                cell.TransitionMove.BeginAnimation(TranslateTransform.YProperty, a);
            }
        }

        static void ScaleCell(LayoutCell cell, double from, double to, double duration, TimeSpan begin, bool cleanup)
        {
            cell.TransitionScale.BeginAnimation(ScaleTransform.ScaleXProperty, null);
            cell.TransitionScale.BeginAnimation(ScaleTransform.ScaleYProperty, null);
            cell.TransitionScale.ScaleX = from;
            cell.TransitionScale.ScaleY = from;
            var a = new DoubleAnimation(to, new Duration(TimeSpan.FromSeconds(duration))) { BeginTime = begin, EasingFunction = EaseOut() };
            if (cleanup) a.Completed += (_, _) => ResetCell(cell);
            cell.TransitionScale.BeginAnimation(ScaleTransform.ScaleXProperty, a);
            cell.TransitionScale.BeginAnimation(ScaleTransform.ScaleYProperty, a);
        }

        /// <summary>动画后复位过渡显式值——BeginAnimation(null) 会回落到本地显式值（0/offset），
        /// 必须再显式写回默认，否则格子停在透明/偏移态。</summary>
        static void ResetCell(LayoutCell cell)
        {
            cell.BeginAnimation(LayoutCell.TransitionOpacityProperty, null);
            cell.TransitionOpacity = 1;
            cell.TransitionScale.BeginAnimation(ScaleTransform.ScaleXProperty, null);
            cell.TransitionScale.BeginAnimation(ScaleTransform.ScaleYProperty, null);
            cell.TransitionScale.ScaleX = 1;
            cell.TransitionScale.ScaleY = 1;
            cell.TransitionMove.BeginAnimation(TranslateTransform.XProperty, null);
            cell.TransitionMove.BeginAnimation(TranslateTransform.YProperty, null);
            cell.TransitionMove.X = 0;
            cell.TransitionMove.Y = 0;
        }

        /// <summary>Hush 涟漪：格子按与容器中心距离排序错峰；reverse = 收缩回中心（scale→0 + 淡出）。
        /// 未完成布局（无坐标）回落索引顺序。</summary>
        static void StaggerByCenter(IReadOnlyList<FrameworkElement>? cells, FrameworkElement container,
            double stagger, bool reverse = false, double duration = 0.22, double? scaleFrom = null)
        {
            if (cells == null) return;
            var ordered = new List<(LayoutCell cell, double dist)>();
            foreach (var el in cells)
            {
                if (el is not LayoutCell cell) continue;
                double dist;
                try
                {
                    var p = cell.TransformToAncestor(container).Transform(new Point(cell.Width / 2, cell.Height / 2));
                    var c = new Point(container.ActualWidth / 2, container.ActualHeight / 2);
                    dist = Math.Sqrt(Math.Pow(p.X - c.X, 2) + Math.Pow(p.Y - c.Y, 2));
                }
                catch { dist = 0; }   // 未渲染完成：TransformToAncestor 抛错，退化为索引顺序
                ordered.Add((cell, dist));
            }
            if (ordered.Count == 0 || ordered.TrueForAll(x => x.dist == 0)) ordered = ordered.Select((x, i) => (x.cell, (double)i)).ToList();

            for (int i = 0; i < ordered.Count; i++)
            {
                var cell = ordered[i].cell;
                var begin = TimeSpan.FromSeconds(i * stagger);
                if (reverse)
                {
                    cell.BeginAnimation(LayoutCell.TransitionOpacityProperty, null);
                    var fade = new DoubleAnimation(0, new Duration(TimeSpan.FromSeconds(duration))) { BeginTime = begin };
                    cell.BeginAnimation(LayoutCell.TransitionOpacityProperty, fade);
                    ScaleCell(cell, 1, 0.001, duration, begin, cleanup: false);   // 0 会除零告警，取 0.001
                }
                else
                {
                    if (scaleFrom != null) ScaleCell(cell, scaleFrom.Value, 1, duration, begin, cleanup: true);
                }
            }
        }

        static IEasingFunction EaseOut() => new CubicEase { EasingMode = EasingMode.EaseOut };
    }
}
