using System;
using System.Collections.Generic;

namespace DeskHush
{
    /// <summary>
    /// 桌面游戏·贪吃蛇（tech-design §8.20 v1 / §8.21 打磨 / §9.26~§9.27 动画对齐 Mac）：
    /// 图标当蛇身的贪吃蛇。有状态模式（区别于编舞的确定性函数）：tick 按 Tempo.DBeat 累计推进
    /// （每 0.4 拍走一格），渲染仍走 Pose 管线——DanceStage 的入场/暂停/还原/遮挡/防抖全部复用。
    /// §8.21：①格子 min(W,H)/18 ②插值滑动 ③操作方式（ai/human）。
    /// §9.26/§9.27（对齐 Mac 最终版）：①蛇身临界阻尼弹簧二阶平滑（位置+速度双连续，真弧线）
    /// ②AI 持向评分制（长直行+一次转弯，消斜向逼近之字步）③渲染间距收紧 ×0.85（节节相接）
    /// ④新食物淡入 0.35s ⑤重开串行过渡（旧局弹簧位快照淡出→新局淡入，期间冻结）。
    /// 蛇头角度最短角路径插值（原版保留）；吃食尾节 Glow 脉冲（原版唯一吃食过渡，对齐 Mac 终案）；
    /// 状态按舞台尺寸分局（多屏各玩各的）；尾巴同拍让位；吃食蛇身+1（上限 n-1）；撞死/满盘重开。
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
            // 转向输入队列（§8.21R）：缓冲 3 个依次消费，无效项（掉头/同向）丢弃取下一个
            public readonly Queue<Cell> Pending = new();
            public Cell Food;
            public int LastN = -1;
            public string LastPlay = "";
            public double TickAcc;
            public double Glow;                  // 吃食脉冲（尾节放大），随节拍衰减
            public int Cols, Rows;
            // §9.27 ①弹簧平滑渲染态（只作用于渲染层，几何/棋盘逻辑零改动）
            public List<PointD> SmP = new();     // 逐节平滑位置（index 对齐 Body）
            public List<PointD> SmV = new();     // 逐节平滑速度（临界阻尼弹簧状态量）
            // §9.27 ③④动画计时（初值>时长=不播；暂停 Advance(0) dt=0 自然冻结）
            public double FoodAge = 10;          // 食物淡入计时（s），PlaceFood 归零
            public bool ExitActive;              // 重开过渡·退场中（旧局蛇快照淡出）
            public double ExitAge;
            public List<PointD> ExitPoses = new();   // 旧局蛇弹簧位快照（退场渲染源）
            public double EnterAge = 10;         // 进场计时（s）；Reset 归 0
        }

        static readonly Dictionary<(double, double), GameState> games = new();
        static readonly Random rng = new();

        const double BeatsPerCell = 0.4;   // 每 0.4 拍走一格（120 BPM = 2.5 格/秒，速度滑块等比缩放）。
                                           // m68q 0.5→0.4：格子制转向只能在 tick 边界生效，走格越快
                                           // 按键到生效的等待越短（平均 125ms→100ms），主观延迟下降

        // §9.27 观感参数（对齐 Mac 最终版；真机复测后可调）
        const double SpringOmega = 22.0;   // ①临界阻尼弹簧角频率 rad/s：位置+速度双连续（丝滑本质），
                                           //  稳态跟踪滞后 ≈ 2·格速/ω ≈ 0.45 格（头略滞后于格位属预期）
        const double AiPersistence = 0.45; // ②AI 持向减免（格）：直行不增距就延续——消斜向逼近之字步
        const double FoodFadeDur = 0.35;   // ③新食物淡入时长（s）
        const double ExitDur = 0.35;       // ④重开退场时长（s）：旧局蛇淡出+轻微收缩
        const double EnterDur = 0.35;      // ④重开进场时长（s）：新局蛇淡入放大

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

            double boardCell = Math.Max(44, Math.Min(st.W, st.H) / 18);   // 棋盘格距（游戏几何基准）
            int cols = Math.Max(6, (int)((st.W - 32) / boardCell));
            int rows = Math.Max(6, (int)((st.H - 32) / boardCell));
            // §9.17 S1（对齐 Mac「蛇身太分散」定案）：渲染间距收紧 ×0.85——蛇/食物共用同一
            // center() 映射，棋盘逻辑仍用 boardCell；图标视觉 = 收紧后格距 1.0（节节相接）
            double cellPx = boardCell * 0.85;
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

            // ④退场期冻结游戏推进（TickAcc/DBeat 不累计；键盘 Pending 保留，进场后生效）
            if (!g.ExitActive)
            {
                g.TickAcc += t.DBeat;
                g.Glow = Math.Max(0, g.Glow - t.DBeat / BeatsPerCell * 0.4);   // 吃食脉冲 ~2.5 格衰减
                int guard = 0;
                while (g.TickAcc >= BeatsPerCell && guard++ < 8) { g.TickAcc -= BeatsPerCell; Tick(g, n, play); }
            }

            // ③④动画计时（Dt=0 暂停定格自然冻结）
            g.FoodAge += t.Dt;
            g.EnterAge += t.Dt;
            if (g.ExitActive) g.ExitAge += t.Dt;

            // 插值进度：本 tick 剩余节拍 / 每格节拍 → 0~1 连续滑动
            double prog = Math.Clamp(g.TickAcc / BeatsPerCell, 0, 1);
            double iconScale = cellPx * 1.0 / Math.Max(LayoutCell.IconSize, 1);
            double tailBoost = 1 + 0.18 * g.Glow;

            // ④退场渲染：旧局蛇快照整体淡出 + 轻微收缩（位置=重开瞬间的弹簧位定格）。
            // 串行独占图标池（快照节数 ≤ n-1），退完转新局进场。alpha 线性、scale ×0.9 收缩。
            if (g.ExitActive)
            {
                double k = Math.Clamp(g.ExitAge / ExitDur, 0, 1);
                if (k >= 1)
                {
                    g.ExitActive = false;
                }
                else
                {
                    var poses = new Pose[n];
                    int idx = 0;
                    for (int i = 0; i < g.ExitPoses.Count && idx < n; i++, idx++)
                        poses[idx] = new Pose { Pos = g.ExitPoses[i], RotDeg = 0, Scale = iconScale * 0.96 * (1 - 0.1 * k), Alpha = 1 - k };
                    for (; idx < n; idx++)
                        poses[idx] = new Pose { Pos = new PointD(ox, oy), RotDeg = 0, Scale = 0.5, Alpha = 0 };
                    return poses;
                }
            }

            // ④进场系数：新局蛇淡入放大（alpha easeOut 0→1 + scale 0.8→1）
            double enterK = Math.Clamp(g.EnterAge / EnterDur, 0, 1);
            double enterEase = 1 - Math.Pow(1 - enterK, 3);

            // 目标位置：现有直线插值几何（§9.26 不动——平滑只作用于渲染层）
            int count = Math.Min(g.Body.Count, n);
            var targets = new PointD[count];
            for (int i = 0; i < count; i++)
            {
                var from = i < g.OldBody.Count ? g.OldBody[i] : g.Body[i];   // 新尾节从原位弹出
                targets[i] = Lerp(Center(from, ox, oy, cellPx), Center(g.Body[i], ox, oy, cellPx), prog);
            }

            // §9.27 ①蛇身临界阻尼弹簧平滑：位置+速度双连续——一阶低通的位置连续但速度仍在
            // tick 边界跳变，弹簧（二阶）连加速度也连续，转弯是真弧线。解析解任意 dt 无条件稳定；
            // Dt=0（暂停定格 Advance(0)）自然冻结。重开/首次 snap（pos=target、vel=0）；
            // 吃食增长保留已有节弹簧态、新尾节 snap 原位（对齐「从原位弹出」）。
            if (g.SmP.Count != count)
            {
                var rebuiltP = new List<PointD>(count);
                var rebuiltV = new List<PointD>(count);
                for (int i = 0; i < count; i++)
                {
                    rebuiltP.Add(i < g.SmP.Count ? g.SmP[i] : targets[i]);
                    rebuiltV.Add(i < g.SmV.Count ? g.SmV[i] : new PointD(0, 0));
                }
                g.SmP = rebuiltP; g.SmV = rebuiltV;
            }
            if (t.Dt > 0)
            {
                double e = Math.Exp(-SpringOmega * t.Dt);
                double d = t.Dt;
                for (int i = 0; i < count; i++)
                {
                    var p = g.SmP[i]; var v = g.SmV[i];
                    // x 轴：c1=位移差 c2=速度+ω·c1 → p'=target+(c1+c2·dt)·e，v'=(c2−ω·(c1+c2·dt))·e
                    double c1x = p.X - targets[i].X;
                    double c2x = v.X + SpringOmega * c1x;
                    double s1x = c1x + c2x * d;
                    p.X = targets[i].X + s1x * e;
                    v.X = (c2x - SpringOmega * s1x) * e;
                    // y 轴同式
                    double c1y = p.Y - targets[i].Y;
                    double c2y = v.Y + SpringOmega * c1y;
                    double s1y = c1y + c2y * d;
                    p.Y = targets[i].Y + s1y * e;
                    v.Y = (c2y - SpringOmega * s1y) * e;
                    g.SmP[i] = p; g.SmV[i] = v;
                }
            }

            // 蛇头最短角路径连续插值（原版保留 = Mac 终态）：转弯时头平滑扫过中间角度。
            double headRot = LerpAngle(DirDeg(g.PrevDir), DirDeg(g.Dir), prog);

            // 渲染：蛇身（弹簧平滑位置）+ 食物，多余图标隐藏（吃食增长有图标加入感）。
            // ④进场期 alpha/scale 乘 enterEase；进场完成后恒 1/1 无开销差异。
            var outPoses = new Pose[n];
            int oidx = 0;
            for (int i = 0; i < count && oidx < n; i++, oidx++)
            {
                bool head = i == 0;
                bool tailGlow = !head && i == g.Body.Count - 1;
                double s = (head ? iconScale * 1.05 : iconScale * 0.96) * (tailGlow ? tailBoost : 1);
                outPoses[oidx] = new Pose
                {
                    Pos = g.SmP[i],
                    RotDeg = head ? headRot : 0,
                    Scale = s * (0.8 + 0.2 * enterEase),
                    Alpha = enterEase,
                };
            }
            if (oidx < n)
            {
                // 食物呼吸（§8.21R 观感）：连续正弦（周期 2 拍，无突变点）+ §9.27 ③淡入（×④进场系数）
                double breathe = 0.93 + 0.07 * (0.5 - 0.5 * Math.Cos(t.Beat * Math.PI));
                double fadeRaw = Math.Clamp(g.FoodAge / FoodFadeDur, 0, 1);
                double fade = (1 - Math.Pow(1 - fadeRaw, 3)) * enterEase;
                outPoses[oidx++] = new Pose
                {
                    Pos = Center(g.Food, ox, oy, cellPx), RotDeg = 0,
                    Scale = iconScale * 0.75 * breathe * (0.5 + 0.5 * fade),
                    Alpha = fade,
                };
            }
            for (; oidx < n; oidx++)
                outPoses[oidx] = new Pose { Pos = Center(g.Food, ox, oy, cellPx), RotDeg = 0, Scale = 0.5, Alpha = 0 };
            return outPoses;
        }

        static void Reset(GameState g, int n)
        {
            // §9.27 ④：串行过渡——有旧蛇时先淡出（快照当前弹簧位定格），新局随后进场淡入。
            // 旧蛇为空（首帧建局）则跳过退场只进场；键盘 Pending 保留（进场后生效）。
            if (g.SmP.Count > 0)
            {
                g.ExitActive = true;
                g.ExitAge = 0;
                g.ExitPoses = new List<PointD>(g.SmP);
            }
            g.EnterAge = 0;
            g.Body.Clear();
            int midY = g.Rows / 2, startX = Math.Max(1, g.Cols / 6);
            int len = Math.Max(3, Math.Min(6, n / 4));
            for (int i = 0; i < len; i++) g.Body.Add(new Cell(Math.Max(0, startX - i), midY));
            g.Dir = g.PrevDir = new Cell(1, 0);
            g.TickAcc = 0;
            g.Glow = 0;
            g.OldBody = new List<Cell>(g.Body);   // 插值基线与初始蛇身一致（不跨图滑动）
            g.SmP.Clear(); g.SmV.Clear();          // §9.27：新局 snap 起始位，不跨局滑行
            PlaceFood(g);
        }

        static void PlaceFood(GameState g)
        {
            g.FoodAge = 0;   // §9.27 ③：新食物淡入计时归零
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
                g.Glow = 1;   // 尾节脉冲（原版唯一吃食过渡，对齐 Mac 终案）：尾格本拍不空出 + 放大
            }
            if (g.Body.Count >= maxLen) Reset(g, n);   // 满盘通关：重开一局
        }

        /// <summary>AI 方向决策（§9.27 持向版，对齐 Mac）：安全方向（不掉头/不出界/不撞身含尾巴
        /// 让位）里选「到食物曼哈顿距离 − AiPersistence·同向减免 + 微扰」最小者。旧版「主轴优先」
        /// 在 |dx|==|dy| 时每 tick 换主轴 → 交替轴步之字形；持向减免让直行只要不增距就延续，
        /// 路径变「长直行 + 一次转弯」的 L 形（总路程不变）。直行增距（食物在垂直轴）时转弯仍
        /// 胜出，不会冲过头。全堵返回当前方向（判死重开，对齐旧版）。</summary>
        static Cell AiDir(GameState g, Cell head)
        {
            Cell? best = null;
            double bestScore = double.PositiveInfinity;
            var candidates = new[] { new Cell(1, 0), new Cell(-1, 0), new Cell(0, 1), new Cell(0, -1) };
            foreach (var d in candidates)
            {
                if (d.X == -g.Dir.X && d.Y == -g.Dir.Y) continue;   // 不掉头
                var nxt = new Cell(head.X + d.X, head.Y + d.Y);
                bool ate = nxt.X == g.Food.X && nxt.Y == g.Food.Y;
                int checkLen = ate ? g.Body.Count : g.Body.Count - 1;   // 尾巴同拍让位
                bool hit = nxt.X < 0 || nxt.X >= g.Cols || nxt.Y < 0 || nxt.Y >= g.Rows;
                for (int i = 0; i < checkLen && !hit; i++)
                    if (g.Body[i].X == nxt.X && g.Body[i].Y == nxt.Y) hit = true;
                if (hit) continue;
                double score = Math.Abs(g.Food.X - nxt.X) + Math.Abs(g.Food.Y - nxt.Y);
                if (d.X == g.Dir.X && d.Y == g.Dir.Y) score -= AiPersistence;   // 持向减免
                score += (rng.NextDouble() - 0.5) * 0.1;                        // 微扰破平局（路径多样性）
                if (score < bestScore) { bestScore = score; best = d; }
            }
            return best ?? g.Dir;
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
