using System;
using System.Linq;
using System.Windows;
using System.Windows.Threading;

namespace DeskHush
{
    /// <summary>
    /// 应用状态机（M6.3 三态，对齐 Mac main/Tidy/Launcher 语义）：
    /// Normal → Tidy（收拢：每屏铺模糊壁纸遮罩，无网格）
    /// Normal/Tidy → Launcher（遮罩 + 主屏启动台网格，可交互）
    /// Launcher/Tidy → Normal。状态切换是全局唯一入口，托盘/热键/遮罩回调都走这里。
    /// </summary>
    public sealed class Controller
    {
        public enum AppState { Normal, Tidy, Launcher }

        public AppState State { get; private set; } = AppState.Normal;

        readonly OverlayController overlay = new();
        readonly Dispatcher dispatcher;
        LauncherView? launcher;

        /// <summary>UI 调度器（托盘/热键线程回调都 marshal 到这里）。</summary>
        public Dispatcher Dispatcher => dispatcher;

        public Controller(Dispatcher dispatcher)
        {
            this.dispatcher = dispatcher;
            // 遮罩上的退出请求（Esc / 点击遮罩）→ 按当前状态撤场
            overlay.TidyExitRequested += () => dispatcher.BeginInvoke(new Action(() =>
            {
                if (State == AppState.Tidy) ExitTidy();
                else if (State == AppState.Launcher) ExitLauncher();
            }));
        }

        /// <summary>收拢：全屏铺遮罩。全屏独占/演示模式跳过（防误触红线）。</summary>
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
            var screens = OverlayController.ReadScreens();
            overlay.ShowTidy(screens);   // Tidy 态复用已显示的遮罩
            var s0 = screens[0];
            var win = new LauncherView(s0.pxW, s0.pxH, s0.dipX, s0.dipY, s0.dipW, s0.dipH);
            win.ExitRequested += () => dispatcher.BeginInvoke(new Action(() => ExitLauncher()));
            win.Closed += (_, _) => { if (State == AppState.Launcher) ExitLauncher(); };
            launcher = win;
            State = AppState.Launcher;
            win.Show();
            win.Activate();
            return true;
        }

        /// <summary>退出启动台：撤网格 + 撤遮罩，回 Normal。</summary>
        public void ExitLauncher()
        {
            if (State != AppState.Launcher) return;
            var win = launcher;
            launcher = null;
            State = AppState.Normal;   // 先置位再 Close，避免 Closed 回调递归
            if (win != null) win.Close();
            overlay.HideTidy();
        }

        /// <summary>热键分发：启动台键切换启动台，收拢键切换遮罩。</summary>
        public void OnHotKey(int id)
        {
            if (id == HotKeys.IdLauncher)
            {
                if (State == AppState.Normal || State == AppState.Tidy) EnterLauncher();
                else ExitLauncher();
            }
            else if (id == HotKeys.IdTidy)
            {
                if (State == AppState.Normal) EnterTidy();
                else ExitLauncherIfThenTidy();
            }
        }

        /// <summary>收拢键在 Launcher 态：先撤启动台直接回 Normal（对齐 Mac：热键互切即全撤）。</summary>
        void ExitLauncherIfThenTidy()
        {
            if (State == AppState.Launcher) { ExitLauncher(); return; }
            ExitTidy();
        }

        /// <summary>托盘菜单/程序退出前清理。</summary>
        public void Shutdown()
        {
            if (State == AppState.Launcher) ExitLauncher();
            else ExitTidy();
        }

        /// <summary>自检访问器。</summary>
        public bool OverlayVisible => overlay.Visible;
        public bool OverlayAllToolWindows => overlay.AllToolWindows();
        public bool LauncherVisible => launcher != null;
    }
}
