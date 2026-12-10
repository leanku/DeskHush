using System;

namespace DeskHush
{
    /// <summary>
    /// 贪吃蛇·自己玩的键盘输入（tech-design §8.21）：遮罩窗 WS_EX_NOACTIVATE 永不获焦点，
    /// WPF KeyDown 收不到——用 WH_KEYBOARD_LL 低级钩子在系统输入流里取方向键/WASD。
    /// 生命周期严格跟游戏态：仅「游戏呈现 + 自己玩 + 舞台可见跑帧」时挂钩，其余一律摘除
    /// （钩子期间不吞键：按键照常传给前台应用，游戏只是旁路读取，避免全局抢键副作用）。
    /// 方向写入 SnakeGame.SetDir（仅记录意图，掉头判定在游戏 tick 内）。
    /// </summary>
    public static class SnakeKeys
    {
        static IntPtr hook;
        static Native.HookProc? proc;
        static bool active;

        /// <summary>游戏态开关（DanceStage 随可见性/模式/操作方式调用；幂等）。</summary>
        public static void SetActive(bool on)
        {
            if (on == active) return;
            active = on;
            if (on)
            {
                proc = KeyProc;
                hook = Native.SetWindowsHookEx(Native.WH_KEYBOARD_LL, proc, IntPtr.Zero, 0);
                if (hook == IntPtr.Zero) active = false;   // 挂钩失败降级：鼠标拖动仍可用
            }
            else
            {
                if (hook != IntPtr.Zero) Native.UnhookWindowsHookEx(hook);
                hook = IntPtr.Zero;
                proc = null;
            }
        }

        static IntPtr KeyProc(int code, IntPtr wParam, IntPtr lParam)
        {
            if (code >= 0 && (int)wParam == Native.WM_KEYDOWN)
            {
                var k = System.Runtime.InteropServices.Marshal.PtrToStructure<Native.KBDLLHOOKSTRUCT>(lParam);
                switch (k.vkCode)
                {
                    case 0x25: case 0x41: SnakeGame.SetDir(-1, 0); break;   // ← / A
                    case 0x26: case 0x57: SnakeGame.SetDir(0, -1); break;   // ↑ / W
                    case 0x27: case 0x44: SnakeGame.SetDir(1, 0); break;    // → / D
                    case 0x28: case 0x53: SnakeGame.SetDir(0, 1); break;    // ↓ / S
                }
            }
            return Native.CallNextHookEx(hook, code, wParam, lParam);   // 不吞键
        }
    }
}
