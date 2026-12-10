using System;
using System.Runtime.InteropServices;
using System.Threading;

namespace DeskHush
{
    /// <summary>
    /// 全局热键（tech-design §10.1，模式同 DesktopDance HotKeys.cs）：
    /// 独立线程跑消息循环——界面卡死时热键仍有反应。M6.1 注册两枚：
    /// 启动台（默认 Ctrl+Alt+Space）与收拢开关（默认 Ctrl+Alt+H），常驻不释放。
    /// </summary>
    public sealed class HotKeys
    {
        public const int IdLauncher = 1;
        public const int IdTidy = 2;
        const uint MsgRegister = Native.WM_APP + 1, MsgQuit = Native.WM_APP + 2;

        readonly ManualResetEventSlim ready = new ManualResetEventSlim(false);
        readonly ManualResetEventSlim registered = new ManualResetEventSlim(false);   // 两枚热键注册均已处理
        Thread? thread;
        uint threadId;
        (int code, int mods) launcher = (0x20, 0x3);
        (int code, int mods) tidy = (0x48, 0x3);
        bool launcherOk, tidyOk;
        int launcherErr, tidyErr;

        /// <summary>热键按下（热键线程上回调）。id = IdLauncher / IdTidy。</summary>
        public Action<int>? Pressed;

        public bool LauncherRegistered => launcherOk;
        public bool TidyRegistered => tidyOk;
        /// <summary>注册失败时的 Win32 错误码（1409 = 已被其他进程占用）。</summary>
        public int LauncherError => launcherErr;
        public int TidyError => tidyErr;

        public void Start((int code, int mods) launcherSpec, (int code, int mods) tidySpec)
        {
            launcher = launcherSpec;
            tidy = tidySpec;
            if (thread != null) return;
            thread = new Thread(Loop) { IsBackground = true, Name = "deskhush-hotkeys" };
            thread.Start();
            ready.Wait(3000);
            registered.Wait(3000);   // 等注册结果落定（异步线程消息），调用方读 LauncherRegistered 才有意义
        }

        int regProcessed;

        void Loop()
        {
            try
            {
                threadId = Native.GetCurrentThreadId();
                Native.PeekMessage(out Native.MSG _, IntPtr.Zero, 0, 0, 0);   // 触发系统建消息队列
            }
            finally { ready.Set(); }

            // 注册热键（线程消息，wParam 高低位塞 code/mods）
            Native.PostThreadMessage(threadId, MsgRegister, new IntPtr(IdLauncher), new IntPtr(launcher.code | (launcher.mods << 16)));
            Native.PostThreadMessage(threadId, MsgRegister, new IntPtr(IdTidy), new IntPtr(tidy.code | (tidy.mods << 16)));

            while (Native.GetMessage(out Native.MSG msg, IntPtr.Zero, 0, 0) > 0)
            {
                if (msg.message == Native.WM_HOTKEY)
                {
                    int id = (int)msg.wParam.ToInt64();
                    try { Pressed?.Invoke(id); } catch { }
                }
                else if (msg.message == MsgRegister)
                {
                    int id = (int)msg.wParam.ToInt64();
                    int l = (int)msg.lParam.ToInt64();
                    int code = l & 0xFFFF, mods = (l >> 16) & 0xFFFF;
                    bool ok = Native.RegisterHotKey(IntPtr.Zero, id, (uint)(Native.MOD_NOREPEAT | mods), (uint)code);
                    int err = Marshal.GetLastWin32Error();
                    if (id == IdLauncher) { launcherOk = ok; launcherErr = err; }
                    if (id == IdTidy) { tidyOk = ok; tidyErr = err; }
                    // 两枚注册消息都处理完后再放行 Start() 的等待
                    if (Interlocked.Increment(ref regProcessed) >= 2) registered.Set();
                }
                else if (msg.message == MsgQuit) break;
            }
            if (launcherOk) Native.UnregisterHotKey(IntPtr.Zero, IdLauncher);
            if (tidyOk) Native.UnregisterHotKey(IntPtr.Zero, IdTidy);
        }

        public void Stop()
        {
            if (threadId != 0) Native.PostThreadMessage(threadId, MsgQuit, IntPtr.Zero, IntPtr.Zero);
            // §8.28：等线程退出并清字段——否则 Start() 因 thread != null 直接 return，
            // 改键/复原默认配置后的重注册静默失效（全局热键死亡）
            try { thread?.Join(2000); } catch { }
            thread = null;
            threadId = 0;
            regProcessed = 0;
            registered.Reset();
        }

        /// <summary>全屏独占/演示模式下不呼出（防误触，PRD §8 红线）。</summary>
        public static bool FullscreenBlocked()
        {
            try
            {
                var s = Native.SHQueryUserNotificationState(out var state);
                if (s != 0) return false;
                return state is Native.QUERY_USER_NOTIFICATION_STATE.QUNS_RUNNING_D3D_FULL_SCREEN
                    or Native.QUERY_USER_NOTIFICATION_STATE.QUNS_PRESENTATION_MODE
                    or Native.QUERY_USER_NOTIFICATION_STATE.QUNS_BUSY;
            }
            catch { return false; }
        }
    }
}
