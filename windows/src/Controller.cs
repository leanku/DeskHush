using System;
using System.Windows;
using System.Windows.Threading;

namespace DeskHush
{
    /// <summary>
    /// 应用状态机（对齐 Mac main/Tidy 的收拢语义，M6.1 只有两态）：
    /// Normal（什么都不显示）→ Tidy（收拢：每屏铺模糊壁纸遮罩）→ Normal。
    /// 启动台态（网格视图）随 M6.3 加入。状态切换是全局唯一入口，托盘/热键/遮罩回调都走这里。
    /// </summary>
    public sealed class Controller
    {
        public enum AppState { Normal, Tidy }

        public AppState State { get; private set; } = AppState.Normal;

        readonly OverlayController overlay = new();
        readonly Dispatcher dispatcher;

        /// <summary>UI 调度器（托盘/热键线程回调都 marshal 到这里）。</summary>
        public Dispatcher Dispatcher => dispatcher;

        public Controller(Dispatcher dispatcher)
        {
            this.dispatcher = dispatcher;
            // 遮罩上的退出请求（Esc / 点击遮罩）→ 回 Normal
            overlay.TidyExitRequested += () => dispatcher.BeginInvoke(new Action(() => ExitTidy()));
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

        /// <summary>热键分发：启动台键 M6.3 前留空（占位日志），收拢键切换。</summary>
        public void OnHotKey(int id)
        {
            if (id == HotKeys.IdLauncher)
            {
                // M6.3：呼出启动台（网格视图）。当前版本：Normal 态下先收拢作占位反馈。
                if (State == AppState.Normal) EnterTidy();
            }
            else if (id == HotKeys.IdTidy)
            {
                if (State == AppState.Normal) EnterTidy();
                else ExitTidy();
            }
        }

        /// <summary>托盘菜单/程序退出前清理。</summary>
        public void Shutdown()
        {
            ExitTidy();
        }

        /// <summary>自检访问器。</summary>
        public bool OverlayVisible => overlay.Visible;
        public bool OverlayAllToolWindows => overlay.AllToolWindows();
    }
}
