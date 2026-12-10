using System;
using System.Collections.Generic;

namespace DeskHush
{
    /// <summary>
    /// 桌面游戏·贪吃蛇（tech-design §8.20 v1 / §8.21 打磨）：图标当蛇身的贪吃蛇。
    /// 有状态模式（区别于编舞的确定性函数）：tick 按 Tempo.DBeat 累计推进（每 0.5 拍走一格），
    /// 渲染仍走 Pose 管线——DanceStage 的入场/暂停/还原/遮挡/防抖全部复用。
    /// §8.21：①格子 min(W,H)/18、图标视觉≈格子 0.85（缩放基准 = 图标图像尺寸 IconSize，
    /// m68p 误用 CellWidth 导致图标只有 ~25px——食物小到看不见，被当成「吃食不出现新图标」）
    /// ②插值滑动——渲染位置在上一格→当前格间按 tick 进度线性插值，跳格变滑行 ③操作方式
    /// （ai/human）：AI 贪心寻食+安全避障；自己玩经方向键/WASD（SnakeKeys 钩子）或鼠标拖动转向。
    /// 状态按舞台尺寸分局（多屏每屏一局，互不踩踏）；尾巴同拍让位（经典蛇规则，不吃时尾格可进）；
    /// 吃食时尾节脉冲放大（生长观感）。吃食蛇身+1（上限 n-1，留 1 个当食物）；撞墙撞身/满盘重开。
    /// </summary>
    public static class SnakeGame
    {
        struct Cell
        {
            public int X, Y;
            public Cell(int x, int y) { X = x; Y = y; }
        }

        /// <summary>单局状态（按舞台尺寸分键——多屏各玩各的，互不踩踏）。</summary>
        class GameState
        {
            public List<Cell> Body = new();
            public List<Cell> OldBody = new();   // 上一 tick 快照（插值渲染起点）
            public Cell Dir = new(1, 0), PrevDir = new(1, 0);
            // 转向输入队列（§8.21R 键盘延迟修）：只存最后一个会丢连按拐弯（先上后左只留左，
            // 玩家感觉「按了没反应」）；缓冲 3 个依次消费，无效项（掉头/同向）丢弃取下一个
            public readonly Queue<Cell> Pending = new();
            public Cell Food;
            public int LastN = -1;
            public string LastPlay = "";
            public double TickAcc;
            public double Glow;                  // 吃食脉冲（尾节放大），随节拍衰减
            public int Cols, Rows;
        }

        static readonly Dictionary<(double, double), GameState> games = new();
        static readonly Random rng = new();

        const double BeatsPerCell = 0.4;   // 每 0.4 拍走一格（120 BPM = 2.5 格/秒，速度滑块等比缩放）。
                                           // m68q 0.5→0.4：格子制转向只能在 tick 边界生效，走格越快
                                           // 按键到生效的等待越短（平均 125ms→100ms），主观延迟下降

        /// <summary>人工转向入口（SnakeKeys 键盘钩子 / DanceStage 鼠标拖动调用；任意线程）。
        /// 入队（去连续重按；队列满 3 丢最旧）。掉头判定在消费时做（相对当前实际方向）。</summary>
        public static void SetDir(int dx, int dy)
        {
            foreach (var g in games.Values)
            {
                var c = new Cell(dx, dy);
                if (g.Pending.Count > 0)
                {
                    var last = g.Pending.ToArray()[^1];
                    if (last.X == c.X && last.Y == c.Y) continue;   // 连续同向去重
                }
                if (g.Pending.Count >= 3) g.Pending.Dequeue();
                g.Pending.Enqueue(c);
            }
        }

        /// <summary>每帧入口（DanceModes 注册）：先按 DBeat 推进游戏，再产出 Pose。</summary>
        public static Pose[] Step(int n, Tempo t)
        {
            var st = DanceModes.Stage;
            if (n < 4 || st.W < 120 || st.H < 120) return Array.Empty<Pose>();

            double cellPx = Math.Max(44, Math.Min(st.W, st.H) / 18);
            int cols = Math.Max(6, (int)((st.W - 32) / cellPx));
            int rows = Math.Max(6, (int)((st.H - 32) / cellPx));
            double ox = (st.W - cols * cellPx) / 2;
            double oy = (st.H - rows * cellPx) / 2;

            var key = (Math.Round(st.W), Math.Round(st.H));
            if (!games.TryGetValue(key, out var g))
            {
                if (games.Count > 4) games.Clear();   // 分辨率变更残局清理
                g = new GameState { Cols = cols, Rows = rows };
                games[key] = g;
            }
            g.Cols = cols; g.Rows = rows;

            string play = Settings.Current.DesktopSnakePlay == "human" ? "human" : "ai";
            if (n != g.LastN || play != g.LastPlay) { g.LastN = n; g.LastPlay = play; Reset(g, n); }

            g.TickAcc += t.DBeat;
            g.Glow = Math.Max(0, g.Glow - t.DBeat / BeatsPerCell * 0.4);   // 吃食脉冲 ~2.5 格衰减
            int guard = 0;
            while (g.TickAcc >= BeatsPerCell && guard++ < 8) { g.TickAcc -= BeatsPerCell; Tick(g, n, play); }

            // 插值进度：本 tick 剩余节拍 / 每格节拍 → 0~1 连续滑动
            double prog = Math.Clamp(g.TickAcc / BeatsPerCell, 0, 1);
            // 图标视觉 ≈ 格子 0.85：基准 = 图标图像尺寸（IconSize）——m68p 误用 CellWidth（190）
            // 而图标图像本身只有 IconSize（112），视觉仅 ~25px，食物 ~17px 近乎不可见
            double iconScale = cellPx * 0.85 / Math.Max(LayoutCell.IconSize, 1);
            double tailBoost = 1 + 0.18 * g.Glow;

            // 渲染：蛇身（上一格→当前格插值）+ 食物，多余图标隐藏（吃食增长有图标加入感）
            var poses = new Pose[n];
            int idx = 0;
            double headRot = LerpAngle(DirDeg(g.PrevDir), DirDeg(g.Dir), prog);
            for (int i = 0; i < g.Body.Count && idx < n; i++, idx++)
            {
                bool head = i == 0;
                bool tailGlow = !head && i == g.Body.Count - 1;
                var from = i < g.OldBody.Count ? g.OldBody[i] : g.Body[i];   // 新尾节从原位弹出
                poses[idx] = new Pose
                {
                    Pos = Lerp(Center(from, ox, oy, cellPx), Center(g.Body[i], ox, oy, cellPx), prog),
                    RotDeg = head ? headRot : 0,
                    Scale = (head ? iconScale * 1.05 : iconScale * 0.88) * (tailGlow ? tailBoost : 1),
                    Alpha = 1,
                };
            }
            if (idx < n)
                // 食物呼吸（§8.21R 观感）：连续正弦（周期 2 拍 ≈1s，无突变点）——m68q 用的
                // 鼓点 Pulse 是「过拍点燃+167ms 指数衰减」的急促爆闪，快而生硬
                poses[idx++] = new Pose { Pos = Center(g.Food, ox, oy, cellPx), RotDeg = 0, Scale = iconScale * 0.75 * (0.93 + 0.07 * (0.5 - 0.5 * Math.Cos(t.Beat * Math.PI))), Alpha = 1 };
            for (; idx < n; idx++)
                poses[idx] = new Pose { Pos = Center(g.Food, ox, oy, cellPx), RotDeg = 0, Scale = 0.5, Alpha = 0 };
            return poses;
        }

        static void Reset(GameState g, int n)
        {
            g.Body.Clear();
            int midY = g.Rows / 2, startX = Math.Max(1, g.Cols / 6);
            int len = Math.Max(3, Math.Min(6, n / 4));
            for (int i = 0; i < len; i++) g.Body.Add(new Cell(Math.Max(0, startX - i), midY));
            g.Dir = g.PrevDir = new Cell(1, 0);
            g.Pending.Clear();
            g.TickAcc = 0;
            g.Glow = 0;
            g.OldBody = new List<Cell>(g.Body);   // 插值基线与初始蛇身一致（不跨图滑动）
            PlaceFood(g);
        }

        static void PlaceFood(GameState g)
        {
            for (int tries = 0; tries < g.Cols * g.Rows; tries++)
            {
                var c = new Cell(rng.Next(g.Cols), rng.Next(g.Rows));
                if (!g.Body.Contains(c)) { g.Food = c; return; }
            }
            g.Food = new Cell(g.Cols / 2, g.Rows / 2);   // 满盘兜底（实际到不了：满长度即重开）
        }

        static void Tick(GameState g, int n, string play)
        {
            int maxLen = Math.Max(3, n - 1);   // 留 1 个图标当食物
            var head = g.Body[0];

            // 快照：本 tick 前的蛇身/方向（插值渲染基线）
            g.OldBody = new List<Cell>(g.Body);
            g.PrevDir = g.Dir;

            // 方向：human 依次消费输入队列（掉头/同向项丢弃取下一个）；否则 AI 决策
            if (play == "human")
            {
                while (g.Pending.Count > 0)
                {
                    var p = g.Pending.Dequeue();
                    if (!(p.X == -g.Dir.X && p.Y == -g.Dir.Y) && (p.X != g.Dir.X || p.Y != g.Dir.Y))
                    {
                        g.Dir = p;
                        break;
                    }
                }
            }
            else
                g.Dir = AiDir(g, head);

            var nxt = new Cell(head.X + g.Dir.X, head.Y + g.Dir.Y);
            bool ate = nxt.X == g.Food.X && nxt.Y == g.Food.Y;

            // 撞墙/撞身：尾巴同拍让位——不吃时尾格可进（经典蛇规则，m68p 误判死已修）
            int checkLen = ate ? g.Body.Count : g.Body.Count - 1;
            bool hit = nxt.X < 0 || nxt.X >= g.Cols || nxt.Y < 0 || nxt.Y >= g.Rows;
            for (int i = 0; i < checkLen && !hit; i++)
                if (g.Body[i].X == nxt.X && g.Body[i].Y == nxt.Y) hit = true;
            if (hit)
            {
                Reset(g, n);
                return;
            }

            g.Body.Insert(0, nxt);
            if (!ate) g.Body.RemoveAt(g.Body.Count - 1);
            else
            {
                PlaceFood(g);
                g.Glow = 1;   // 尾节脉冲：生长观感（尾格本拍不空出 + 放大）
            }
            if (g.Body.Count >= maxLen) Reset(g, n);   // 满盘通关：重开一局
        }

        /// <summary>AI 方向决策：贪心朝食物（主轴优先）+ 安全避障（不出界/不撞身含尾巴让位/
        /// 不掉头）；贪心方向不安全时在其余方向里随机找一条活路，全堵返回当前方向（判死重开）。</summary>
        static Cell AiDir(GameState g, Cell head)
        {
            int dx = Math.Sign(g.Food.X - head.X), dy = Math.Sign(g.Food.Y - head.Y);
            var prefs = new List<Cell>();
            if (Math.Abs(g.Food.X - head.X) >= Math.Abs(g.Food.Y - head.Y))
            {
                if (dx != 0) prefs.Add(new Cell(dx, 0));
                if (dy != 0) prefs.Add(new Cell(0, dy));
            }
            else
            {
                if (dy != 0) prefs.Add(new Cell(0, dy));
                if (dx != 0) prefs.Add(new Cell(dx, 0));
            }
            var others = new List<Cell> { new(1, 0), new(-1, 0), new(0, 1), new(0, -1) };
            for (int i = others.Count - 1; i > 0; i--)
            {
                int j = rng.Next(i + 1);
                (others[i], others[j]) = (others[j], others[i]);
            }
            foreach (var d in others)
                if (!prefs.Contains(d)) prefs.Add(d);

            foreach (var d in prefs)
            {
                if (d.X == -g.Dir.X && d.Y == -g.Dir.Y) continue;   // 不掉头
                var nxt = new Cell(head.X + d.X, head.Y + d.Y);
                bool ate = nxt.X == g.Food.X && nxt.Y == g.Food.Y;
                int checkLen = ate ? g.Body.Count : g.Body.Count - 1;   // 尾巴同拍让位
                bool hit = nxt.X < 0 || nxt.X >= g.Cols || nxt.Y < 0 || nxt.Y >= g.Rows;
                for (int i = 0; i < checkLen && !hit; i++)
                    if (g.Body[i].X == nxt.X && g.Body[i].Y == nxt.Y) hit = true;
                if (!hit) return d;
            }
            return g.Dir;   // 全堵：沿原方向撞死 → Tick 重开
        }

        static PointD Center(Cell c, double ox, double oy, double cellPx)
            => new(ox + (c.X + 0.5) * cellPx, oy + (c.Y + 0.5) * cellPx);

        static PointD Lerp(PointD a, PointD b, double k) => new(a.X + (b.X - a.X) * k, a.Y + (b.Y - a.Y) * k);

        /// <summary>角度插值（最短角路径）：蛇头转向不跳变。</summary>
        static double LerpAngle(double a, double b, double k)
        {
            double d = (b - a) % 360;
            if (d > 180) d -= 360;
            if (d < -180) d += 360;
            return a + d * k;
        }

        static double DirDeg(Cell d) => d.X == 1 ? 90 : d.X == -1 ? -90 : d.Y == 1 ? 180 : 0;
    }
}
