using System;
using System.Collections.Generic;
using System.Linq;

namespace DeskHush
{
    /// <summary>
    /// 桌面游戏 v2·俄罗斯方块（tech-design §9.25 Mac 立项 / §9.28 Windows 移植，2026-12-12）。
    /// 有状态 DanceModes 模式（与贪吃蛇同构）：tick 按 DBeat 推进（每 1 拍下落一格），
    /// 渲染全走 Pose 管线——DanceStage 入场/暂停/遮挡/清场全复用。
    /// 语义：标准 10×20 居中（格距 min(W/14, H/23)，底边离屏底 1 格）；7-bag 随机；
    /// 活动块 = 4 个真实图标（亮 alpha1 / scale 0.88），落定堆叠 = 暗化（alpha 0.75 / scale 0.82）；
    /// 图标池（iconCount 上限，0=全部）=「令牌」：每个桌面图标一枚，落锁占 4 枚、消行归还——
    /// 占用格数达 池容量-8 判「仓满重开」（桌面图标不能复制，对齐蛇满盘重开语义）；
    /// AI = 经典四权启发式一次 lookahead（-0.51·高和 +0.76·消行 −0.36·洞 −0.18·凹凸）；
    /// 键盘随时接管（ai 模式输入后临时 human，静默 5s 恢复；接管态不参与重置判定）；
    /// 消行 1 拍淡出+上方行插值下移；堆到顶 game over 全盘淡出自动重开。
    /// </summary>
    public static class TetrisGame
    {
        public struct Cell
        {
            public int X, Y;
            public Cell(int x, int y) { X = x; Y = y; }
        }

        public enum PieceType { I, O, T, S, Z, J, L }

        public struct Piece
        {
            public PieceType Type;
            public int Rot, X, Y;
        }

        /// <summary>形状表（y 向下；I box4 / O box2 / 其余 box3）。旋转：cw (x,y)→(b-1-y, x)。</summary>
        static readonly Dictionary<PieceType, (int Box, Cell[] Cells)> Shapes = new()
        {
            [PieceType.I] = (4, new[] { new Cell(0, 1), new Cell(1, 1), new Cell(2, 1), new Cell(3, 1) }),
            [PieceType.O] = (2, new[] { new Cell(0, 0), new Cell(1, 0), new Cell(0, 1), new Cell(1, 1) }),
            [PieceType.T] = (3, new[] { new Cell(1, 0), new Cell(0, 1), new Cell(1, 1), new Cell(2, 1) }),
            [PieceType.S] = (3, new[] { new Cell(1, 0), new Cell(2, 0), new Cell(0, 1), new Cell(1, 1) }),
            [PieceType.Z] = (3, new[] { new Cell(0, 0), new Cell(1, 0), new Cell(1, 1), new Cell(2, 1) }),
            [PieceType.J] = (3, new[] { new Cell(0, 0), new Cell(0, 1), new Cell(1, 1), new Cell(2, 1) }),
            [PieceType.L] = (3, new[] { new Cell(2, 0), new Cell(0, 1), new Cell(1, 1), new Cell(2, 1) }),
        };

        public const int Cols = 10;
        public const int Rows = 20;
        public const double BeatsPerDrop = 1.0;    // 每 1 拍下落一格（速度滑杆经 BeatClock 缩放）
        public const double BeatsPerClear = 1.0;   // 消行动画时长（拍）
        public const double BeatsPerOver = 2.0;    // game over 全盘淡出时长（拍）
        public const double TakeoverSilence = 5.0; // AI 接管恢复静默（秒）

        /// <summary>单局状态（按舞台尺寸分局，对齐 SnakeGame）。</summary>
        class TetrisState
        {
            public int[] Board = Enumerable.Repeat(-1, Cols * Rows).ToArray();   // token（视图序）或 -1
            public Piece Piece;
            public int[] PieceTokens = { -1, -1, -1, -1 };   // 活动块 4 格令牌
            public List<int> FreeTokens = new();
            public List<PieceType> Bag = new();
            public double TickAcc;
            public int LastN = -1;
            public int LastPool = -1;
            public string LastPlay = "";
            public long LastInputAt = -99999999;   // 接管：最近键盘输入时刻（ms，EnvironmentTickCount）
            public List<int> Clearing = new();     // 消行中的行号
            public double ClearAcc;
            public double OverAcc;
            public bool GameOver;
            public (int Rot, int X)? Plan;         // AI 落点规划
            public int LineClears;                 // 消行总数（探针/自检）
            public int PoolCount;
        }

        static readonly Dictionary<(double, double), TetrisState> games = new();
        static readonly Random rng = new();

        static long NowMs => DateTime.UtcNow.Ticks / TimeSpan.TicksPerMillisecond;

        // MARK: 人工输入入口（键盘接管 / 自己玩）

        public enum InputAction { Left, Right, SoftDrop, HardDrop, RotCW, RotCCW }

        /// <summary>键盘动作：立即执行（不等重力拍）；ai 模式下记录接管时刻。</summary>
        public static void Input(InputAction action)
        {
            foreach (var g in games.Values)
            {
                g.LastInputAt = NowMs;
                if (g.GameOver || g.Clearing.Count > 0) continue;
                switch (action)
                {
                    case InputAction.Left: TryMove(g, -1, 0); break;
                    case InputAction.Right: TryMove(g, 1, 0); break;
                    case InputAction.SoftDrop:
                        if (TryMove(g, 0, 1)) g.TickAcc = 0;   // 软降重置重力拍
                        break;
                    case InputAction.HardDrop:
                        while (TryMove(g, 0, 1)) { }
                        LockPiece(g);
                        g.TickAcc = 0;
                        break;
                    case InputAction.RotCW: TryRotate(g, 1); break;
                    case InputAction.RotCCW: TryRotate(g, -1); break;
                }
            }
        }

        // MARK: 每帧入口（DanceModes 注册）

        public static Pose[] Step(int n, Tempo t)
        {
            var st = DanceModes.Stage;
            if (n < 8 || st.W < 200 || st.H < 400) return Array.Empty<Pose>();

            double cell = Math.Min(st.W / 14, st.H / 23);
            double ox = (st.W - Cols * cell) / 2;
            double oy = st.H - (Rows + 1) * cell;   // 底边离屏底 1 格

            var key = (Math.Round(st.W), Math.Round(st.H));
            if (!games.TryGetValue(key, out var g))
            {
                if (games.Count > 4) games.Clear();   // 分辨率变更残局清理
                g = new TetrisState();
                games[key] = g;
            }

            // 图标池（iconCount 上限，0=全部）：令牌总量
            int cap = Settings.Current.DesktopDanceIconCount;
            int pool = Math.Max(8, Math.Min(n, cap == 0 ? n : cap));
            g.PoolCount = pool;

            // 操作方式：human 或 ai 被接管（静默 5s 内）→ 手动。重置判定用**设置值**
            // （接管态翻转不重置整局——否则每按一次键静默 5s 就重开），接管只影响 tick 行为。
            string playSetting = Settings.Current.DesktopSnakePlay == "human" ? "human" : "ai";
            bool takeover = NowMs - g.LastInputAt < TakeoverSilence * 1000;
            string play = playSetting == "human" || takeover ? "human" : "ai";

            if (n != g.LastN || pool != g.LastPool || playSetting != g.LastPlay)
            {
                g.LastN = n; g.LastPool = pool; g.LastPlay = playSetting;
                Reset(g, pool);
            }

            // 消行动画 / game over 淡出推进（不占重力 tick）
            if (g.GameOver)
            {
                g.OverAcc += t.DBeat;
                if (g.OverAcc >= BeatsPerOver)
                {
                    g.GameOver = false;
                    g.OverAcc = 0;
                    Reset(g, pool);
                }
            }
            else if (g.Clearing.Count > 0)
            {
                g.ClearAcc += t.DBeat;
                if (g.ClearAcc >= BeatsPerClear) CompactRows(g);
            }
            else
            {
                g.TickAcc += t.DBeat;
                int guard = 0;
                while (g.TickAcc >= BeatsPerDrop && guard++ < 8)
                {
                    g.TickAcc -= BeatsPerDrop;
                    Tick(g, play);
                    if (g.GameOver || g.Clearing.Count > 0) break;
                }
            }

            return Render(g, n, ox, oy, cell);
        }

        // MARK: 局内逻辑

        static void Reset(TetrisState g, int pool)
        {
            g.Board = Enumerable.Repeat(-1, Cols * Rows).ToArray();
            g.FreeTokens = Enumerable.Range(0, pool).ToList();
            g.Bag.Clear();
            g.TickAcc = 0;
            g.Clearing.Clear();
            g.ClearAcc = 0;
            g.OverAcc = 0;
            g.GameOver = false;
            g.Plan = null;
            g.LineClears = 0;
            Spawn(g);
        }

        static PieceType NextType(TetrisState g)
        {
            if (g.Bag.Count == 0)
            {
                var all = new List<PieceType> { PieceType.I, PieceType.O, PieceType.T, PieceType.S, PieceType.Z, PieceType.J, PieceType.L };
                for (int i = all.Count - 1; i > 0; i--)
                {
                    int j = rng.Next(i + 1);
                    (all[i], all[j]) = (all[j], all[i]);
                }
                g.Bag = all;
            }
            var t = g.Bag[0];
            g.Bag.RemoveAt(0);
            return t;
        }

        static void Spawn(TetrisState g)
        {
            // 令牌余量不足（仓满）：对齐蛇满盘重开语义——全盘淡出后重开
            if (g.FreeTokens.Count < 8)
            {
                g.GameOver = true;
                g.OverAcc = 0;
                return;
            }
            var type = NextType(g);
            g.Piece = new Piece { Type = type, Rot = 0, X = 3, Y = 0 };
            for (int i = 0; i < 4; i++)
            {
                g.PieceTokens[i] = g.FreeTokens[g.FreeTokens.Count - 1];
                g.FreeTokens.RemoveAt(g.FreeTokens.Count - 1);
            }
            g.Plan = null;
            // 出生即重叠（顶部被堆满）：判负
            if (Collide(g, g.Piece)) { g.GameOver = true; g.OverAcc = 0; }
        }

        static Cell[] Shape(PieceType type, int rot)
        {
            var (box, baseCells) = Shapes[type];
            var cells = (Cell[])baseCells.Clone();
            int r = type == PieceType.O ? 0 : ((rot % 4) + 4) % 4;
            for (int k = 0; k < r; k++)
            {
                for (int i = 0; i < cells.Length; i++)
                    cells[i] = new Cell(box - 1 - cells[i].Y, cells[i].X);   // 顺时针 90°（y 向下）
            }
            return cells;
        }

        static bool Collide(TetrisState g, Piece p)
        {
            foreach (var c in Shape(p.Type, p.Rot))
            {
                int x = p.X + c.X, y = p.Y + c.Y;
                if (x < 0 || x >= Cols || y >= Rows) return true;
                if (y >= 0 && g.Board[y * Cols + x] >= 0) return true;   // y<0 允许（顶上缓冲区）
            }
            return false;
        }

        static bool TryMove(TetrisState g, int dx, int dy)
        {
            var p = g.Piece;
            p.X += dx; p.Y += dy;
            if (Collide(g, p)) return false;
            g.Piece = p;
            return true;
        }

        static void TryRotate(TetrisState g, int dir)
        {
            var p = g.Piece;
            p.Rot = ((p.Rot + dir) % 4 + 4) % 4;
            foreach (var kick in new[] { 0, -1, 1, -2, 2 })   // 简化踢墙
            {
                var q = p;
                q.X += kick;
                if (!Collide(g, q)) { g.Piece = q; return; }
            }
        }

        static void Tick(TetrisState g, string play)
        {
            // AI：按规划每拍一步（先旋后移再落）
            if (play == "ai")
            {
                if (g.Plan == null) g.Plan = AiPlan(g);
                if (g.Plan is var plan && plan.HasValue)
                {
                    var (rot, x) = plan.Value;
                    // 每拍一步：先转（每拍一步，I 型转 3 步内到位）→ 后移 → 就位靠重力下落
                    if (g.Piece.Rot != rot) TryRotate(g, 1);
                    else if (g.Piece.X < x) { if (!TryMove(g, 1, 0)) g.Plan = AiPlan(g); }
                    else if (g.Piece.X > x) { if (!TryMove(g, -1, 0)) g.Plan = AiPlan(g); }
                    if (g.Piece.Rot == rot && g.Piece.X == x)
                        g.Plan = null;   // 已就位（本拍重力下落；下拍按新局面重规划）
                }
            }
            if (!TryMove(g, 0, 1))
            {
                LockPiece(g);
                g.TickAcc = 0;
            }
        }

        static void LockPiece(TetrisState g)
        {
            bool above = false;
            var cells = Shape(g.Piece.Type, g.Piece.Rot);
            for (int i = 0; i < cells.Length; i++)
            {
                int x = g.Piece.X + cells[i].X, y = g.Piece.Y + cells[i].Y;
                if (y < 0) { above = true; continue; }
                g.Board[y * Cols + x] = g.PieceTokens[i];
            }
            if (above) { g.GameOver = true; g.OverAcc = 0; return; }

            // 消行检测
            var full = new List<int>();
            for (int y = 0; y < Rows; y++)
            {
                bool isFull = true;
                for (int x = 0; x < Cols && isFull; x++)
                    if (g.Board[y * Cols + x] < 0) isFull = false;
                if (isFull) full.Add(y);
            }
            g.LineClears += full.Count;
            if (full.Count > 0)
            {
                g.Clearing = full;
                g.ClearAcc = 0;
            }
            else
            {
                Spawn(g);
            }
            // 仓满判定（对齐蛇满盘重开）：占用格数达 池-8
            if (!g.GameOver && LockedTokenCount(g) >= g.PoolCount - 8 && g.Clearing.Count == 0)
            {
                g.GameOver = true;
                g.OverAcc = 0;
            }
        }

        /// <summary>消行动画结束后压实棋盘（归还令牌）。</summary>
        static void CompactRows(TetrisState g)
        {
            var full = new HashSet<int>(g.Clearing);
            var newBoard = new List<int>(Cols * Rows);
            for (int y = 0; y < Rows; y++)
            {
                if (full.Contains(y)) continue;
                for (int x = 0; x < Cols; x++) newBoard.Add(g.Board[y * Cols + x]);
            }
            for (int k = 0; k < full.Count; k++)
                for (int x = 0; x < Cols; x++) newBoard.Add(-1);
            g.Board = newBoard.ToArray();
            g.Clearing.Clear();
            g.ClearAcc = 0;
            Spawn(g);
        }

        /// <summary>渲染：n 个视图，令牌 → 视图序直接映射（Board/PieceTokens 存的就是视图序）。</summary>
        static Pose[] Render(TetrisState g, int n, double ox, double oy, double cell)
        {
            double iconSize = Math.Max(LayoutCell.IconSize, 1);
            double activeScale = cell * 0.88 / iconSize;
            double settledScale = cell * 0.82 / iconSize;
            double shift = g.Clearing.Count == 0 ? 0.0 : Math.Min(g.ClearAcc / BeatsPerClear, 1);
            var clearRows = new HashSet<int>(g.Clearing);

            var poses = new Pose?[n];
            void Put(int token, Cell c, double alpha, double scale, int dropRows)
            {
                if (token < 0 || token >= n) return;
                double y = c.Y + shift * dropRows;
                poses[token] = new Pose
                {
                    Pos = new PointD(ox + (c.X + 0.5) * cell, oy + (y + 0.5) * cell),
                    RotDeg = 0, Scale = scale, Alpha = alpha, Z = 0,
                };
            }
            // 落定格（暗化）；消行行淡出+缩；上方行插值下移
            for (int y = 0; y < Rows; y++)
            {
                int drop = 0;
                if (shift > 0)
                    foreach (var cy in g.Clearing)
                        if (cy > y) drop++;
                for (int x = 0; x < Cols; x++)
                {
                    int token = g.Board[y * Cols + x];
                    if (token < 0) continue;
                    if (clearRows.Contains(y))
                        Put(token, new Cell(x, y), 0.75 * (1 - shift), settledScale * (1 - 0.3 * shift), 0);
                    else
                        Put(token, new Cell(x, y), 0.75, settledScale, drop);
                }
            }
            // 活动块（亮）
            if (!g.GameOver && g.Clearing.Count == 0)
            {
                var cells = Shape(g.Piece.Type, g.Piece.Rot);
                for (int i = 0; i < cells.Length; i++)
                    Put(g.PieceTokens[i], new Cell(g.Piece.X + cells[i].X, g.Piece.Y + cells[i].Y), 1, activeScale, 0);
            }
            // 未使用视图隐藏（棋盘中心）
            var hiddenPos = new PointD(ox + Cols * cell / 2, oy + Rows * cell / 2);
            var outPoses = new Pose[n];
            for (int i = 0; i < n; i++)
                outPoses[i] = poses[i] ?? new Pose { Pos = hiddenPos, RotDeg = 0, Scale = 0.5, Alpha = 0, Z = 0 };
            // game over：全盘淡出（统一乘衰减）
            if (g.GameOver)
            {
                double fade = Math.Max(0, 1 - g.OverAcc / BeatsPerOver);
                for (int i = 0; i < outPoses.Length; i++)
                {
                    var p = outPoses[i];
                    p.Alpha *= fade;
                    outPoses[i] = p;
                }
            }
            return outPoses;
        }

        // MARK: AI（经典四权启发式一次 lookahead）

        /// <summary>枚举（旋向×列）试落，评估取最优 → 规划 (rot, x)。</summary>
        static (int Rot, int X)? AiPlan(TetrisState g)
        {
            (int Rot, int X, double Score)? best = null;
            for (int rot = 0; rot < 4; rot++)
            {
                for (int x = -2; x < Cols; x++)
                {
                    var p = g.Piece;
                    p.Rot = rot; p.X = x; p.Y = g.Piece.Y;
                    if (Collide(g, p)) continue;
                    while (!Collide(g, p)) p.Y += 1;
                    p.Y -= 1;
                    if (p.Y < 0) continue;
                    var board = (int[])g.Board.Clone();
                    bool valid = true;
                    foreach (var c in Shape(p.Type, p.Rot))
                    {
                        int idx = (p.Y + c.Y) * Cols + p.X + c.X;
                        if (p.Y + c.Y < 0 || board[idx] >= 0) { valid = false; break; }
                        board[idx] = 0;
                    }
                    if (!valid) continue;
                    double score = Evaluate(board);
                    if (best == null || score > best.Value.Score) best = (rot, x, score);
                }
            }
            return best == null ? null : (best.Value.Rot, best.Value.X);
        }

        static double Evaluate(int[] board)
        {
            var colHeights = new int[Cols];
            int holes = 0;
            for (int x = 0; x < Cols; x++)
            {
                bool seen = false;
                for (int y = 0; y < Rows; y++)
                {
                    if (board[y * Cols + x] >= 0)
                    {
                        if (!seen) { colHeights[x] = Rows - y; seen = true; }
                    }
                    else if (seen) holes++;
                }
            }
            int agg = colHeights.Sum();
            double bump = 0;
            for (int x = 0; x < Cols - 1; x++) bump += Math.Abs(colHeights[x] - colHeights[x + 1]);
            // 消行数（试落局面里直接数满行）
            int lines = 0;
            for (int y = 0; y < Rows; y++)
            {
                bool isFull = true;
                for (int x = 0; x < Cols && isFull; x++)
                    if (board[y * Cols + x] < 0) isFull = false;
                if (isFull) lines++;
            }
            return -0.51 * agg + 0.76 * lines - 0.36 * holes - 0.18 * bump;
        }

        static int LockedTokenCount(TetrisState g)
        {
            int c = 0;
            foreach (var v in g.Board) if (v >= 0) c++;
            return c;
        }

        // MARK: 探针/自检

        public static string DebugSummary
        {
            get
            {
                if (games.Count == 0) return "no-game";
                var g = games.Values.First();
                return $"settled={LockedTokenCount(g)} piece={g.Piece.Type}/rot{g.Piece.Rot}/x{g.Piece.X} clears={g.LineClears} over={g.GameOver} pool={g.PoolCount}";
            }
        }
    }

    /// <summary>
    /// 俄罗斯方块键盘输入（§9.25 Mac / §9.28 Windows 移植）：语义对齐 SnakeKeys——
    /// WH_KEYBOARD_LL 低级钩子旁路读取不吞键。tetris 模式挂载（ai 模式也挂：键盘输入=随时接管）。
    /// </summary>
    public static class TetrisKeys
    {
        static IntPtr hook;
        static Native.HookProc? proc;
        static bool active;

        /// <summary>游戏态开关（DanceStage 随可见性/模式调用；幂等）。</summary>
        public static void SetActive(bool on)
        {
            if (on == active) return;
            active = on;
            if (on)
            {
                proc = KeyProc;
                hook = Native.SetWindowsHookEx(Native.WH_KEYBOARD_LL, proc, IntPtr.Zero, 0);
                if (hook == IntPtr.Zero) active = false;   // 挂钩失败降级（静默，对齐 Mac）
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
                    case 0x25: case 0x41: TetrisGame.Input(TetrisGame.InputAction.Left); break;    // ← / A
                    case 0x27: case 0x44: TetrisGame.Input(TetrisGame.InputAction.Right); break;   // → / D
                    case 0x28: case 0x53: TetrisGame.Input(TetrisGame.InputAction.SoftDrop); break; // ↓ / S
                    case 0x26: case 0x57: TetrisGame.Input(TetrisGame.InputAction.RotCW); break;   // ↑ / W
                    case 0x58: TetrisGame.Input(TetrisGame.InputAction.RotCW); break;              // X
                    case 0x5A: TetrisGame.Input(TetrisGame.InputAction.RotCCW); break;             // Z
                    case 0x20: TetrisGame.Input(TetrisGame.InputAction.HardDrop); break;           // Space
                }
            }
            return Native.CallNextHookEx(hook, code, wParam, lParam);   // 不吞键
        }
    }
}
