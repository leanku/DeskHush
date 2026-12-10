using System;
using System.Linq;
using System.Windows;
using System.Windows.Threading;

namespace DeskHush
{
    /// <summary>
    /// 应用状态机（M6.3 三态 + M6.5 撤场语义对齐 Mac）：
    /// Normal → Tidy（收拢：每屏铺纯壁纸遮罩，无网格，点击不退出）
    /// Normal/Tidy → Launcher（遮罩 + 主屏启动台网格，可交互）
    /// Launcher 收起（Esc/启动成功/启动台热键）→ **回到 Tidy**（Mac：收起后回到收拢态，不是还原桌面）；
    /// 收拢热键在任意覆盖态 → 全还原到 Normal。托盘/热键/遮罩回调统一走这里。
    /// </summary>
    public sealed class Controller
    {
        public enum AppState { Normal, Tidy, Launcher }

        public AppState State { get; private set; } = AppState.Normal;

        readonly OverlayController overlay = new();
        readonly Dispatcher dispatcher;
        LauncherView? launcher;
        LauncherView? closingLauncher;   // 过渡退场中（真关未完成）的旧启动台窗

        /// <summary>UI 调度器（托盘/热键线程回调都 marshal 到这里）。</summary>
        public Dispatcher Dispatcher => dispatcher;

        public Controller(Dispatcher dispatcher)
        {
            this.dispatcher = dispatcher;
            // 桌面动效遮挡探针：启动台盖在桌面上时桌面层暂停动效（tech-design §8.8）
            DanceStage.LauncherVisible = () => State == AppState.Launcher;
            // 遮罩上的退出请求（Esc 兜底）→ 按当前状态撤场
            overlay.TidyExitRequested += () => dispatcher.BeginInvoke(new Action(() =>
            {
                if (State == AppState.Tidy) ExitTidy();
                else if (State == AppState.Launcher) ExitLauncher(backToTidy: false);
            }));
        }

        /// <summary>收拢：全屏铺纯壁纸遮罩。全屏独占/演示模式跳过（防误触红线）。</summary>
        public bool EnterTidy()
        {
            if (State != AppState.Normal) return true;
            if (HotKeys.FullscreenBlocked()) return false;
            overlay.ShowTidy(OverlayController.ReadScreens());
            State = AppState.Tidy;
            return true;
        }

        /// <summary>退出收拢：撤遮罩（不碰用户桌面，壁纸覆盖法零残留）。</summary>
        public void ExitTidy()
        {
            if (State != AppState.Tidy) return;
            overlay.HideTidy();
            State = AppState.Normal;
        }

        /// <summary>呼出启动台：纯壁纸遮罩打底 + 主屏网格窗（自带模糊底图，可激活接收键盘）。</summary>
        public bool EnterLauncher()
        {
            if (State == AppState.Launcher) return true;
            if (HotKeys.FullscreenBlocked()) return false;
            // 上一扇启动台还在过渡退场（动画播完才真关）：立即补关再开新窗——
            // 否则新窗 Show 与旧窗 Close 同帧竞争，WPF CreateSourceWindow 会 NRE（2026-12-10 crash.log 实证）
            if (closingLauncher != null)
            {
                var old = closingLauncher;
                closingLauncher = null;
                try { old.Close(); } catch { /* 已关 */ }
            }
            var screens = OverlayController.ReadScreens();
            overlay.ShowTidy(screens);   // Tidy 态复用已显示的遮罩
            var s0 = screens[0];
            var win = new LauncherView(s0.pxW, s0.pxH, s0.dipX, s0.dipY, s0.dipW, s0.dipH);
            win.ExitRequested += () => dispatcher.BeginInvoke(new Action(() => ExitLauncher(backToTidy: true)));
            win.Closed += (_, _) =>
            {
                if (closingLauncher == win) closingLauncher = null;
                if (State == AppState.Launcher) ExitLauncher(backToTidy: true);
            };
            launcher = win;
            State = AppState.Launcher;
            win.Show();
            win.Activate();
            return true;
        }

        /// <summary>
        /// 退出启动台。
        /// backToTidy=true（Esc / 启动成功 / 启动台热键）：保留收拢遮罩，回 Tidy——对齐 Mac「收起后回到收拢态」。
        /// backToTidy=false（收拢热键 / 遮罩退出路径）：全还原到 Normal。
        /// </summary>
        public void ExitLauncher(bool backToTidy)
        {
            if (State != AppState.Launcher) return;
            var win = launcher;
            launcher = null;
            State = backToTidy ? AppState.Tidy : AppState.Normal;   // 先置位再 Close，避免 Closed 回调递归
            if (win != null)
            {
                closingLauncher = win;   // 交棒：EnterLauncher 见到还在退场会先补关
                win.CloseWithTransition();   // 播退场动画后真关（过渡效果切片）
            }
            if (!backToTidy) overlay.HideTidy();
        }

        /// <summary>热键分发：启动台键切换启动台（收起回收拢态），收拢键 toggle 收拢（覆盖态全还原）。</summary>
        public void OnHotKey(int id)
        {
            if (id == HotKeys.IdLauncher)
            {
                if (State == AppState.Launcher) ExitLauncher(backToTidy: true);
                else EnterLauncher();
            }
            else if (id == HotKeys.IdTidy)
            {
                if (State == AppState.Launcher) ExitLauncher(backToTidy: false);   // 收拢键=全还原（Mac tidyOff 先收启动台）
                else if (State == AppState.Tidy) ExitTidy();
                else EnterTidy();
            }
        }

        /// <summary>托盘菜单/程序退出前清理。</summary>
        public void Shutdown()
        {
            if (State == AppState.Launcher) ExitLauncher(backToTidy: false);
            else ExitTidy();
        }

        /// <summary>自检访问器。</summary>
        public bool OverlayVisible => overlay.Visible;
        public bool OverlayAllToolWindows => overlay.AllToolWindows();
        public bool LauncherVisible => launcher != null;
        /// <summary>设置窗 owner 用：启动台开着时打开设置，保证设置窗恒在其上。</summary>
        public Window? LauncherWindow => launcher;
    }
}
