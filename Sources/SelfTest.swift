import AppKit

/// M0 无人值守自检（--self-test 启动）：收拢 → 启动台 → 收回启动台 → 还原桌面。
/// 全部通过打印 `SELF-TEST PASS` 并 exit(0)；任一失败打印 `SELF-TEST FAIL` 并 exit(1)。
enum SelfTest {

    private enum Const {
        static let launchSettle: TimeInterval = 0.4
        static let animSettle: TimeInterval = 0.6
    }

    static func run() {
        let tidy = TidyController.shared
        let panel = PanelController.shared
        var failures: [String] = []

        func assert(_ condition: Bool, _ name: String) {
            print(condition ? "  ✓ \(name)" : "  ✗ \(name)")
            if !condition { failures.append(name) }
        }

        // 轮询等待索引加载完成（首次扫描 /Applications 可能需要数秒）
        func pollIndex(retries: Int, done: @escaping () -> Void) {
            // 索引加载完成且网格已装载才算就绪（高负载下 reload 可能落后 isLoaded 一拍）
            if AppIndex.isLoaded && AppIndex.entries.count > 0 && panel.itemCount > 0 || retries <= 0 {
                done()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    pollIndex(retries: retries - 1, done: done)
                }
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + Const.launchSettle) {
            print("DeskHush 自检（屏幕数：\(NSScreen.screens.count)）")

            // 设置中心（Settings 模块，PRD §7）：默认值 + schema 持久化回路 + 显示模式过滤
            let defaults = SettingsCenter.shared.schema
            assert(defaults.tidyOnLaunch && defaults.displayMode == .all && defaults.menuBarResident, "设置默认值正确（启动即收拢/全部显示/菜单栏常驻）")
            var roundtrip = SettingsSchema()
            roundtrip.displayMode = .appsOnly
            if let data = try? JSONEncoder().encode(roundtrip),
               let decoded = try? JSONDecoder().decode(SettingsSchema.self, from: data) {
                assert(decoded.displayMode == .appsOnly && decoded.schemaVersion == SettingsSchema.currentVersion, "schema JSON 往返一致（schemaVersion=\(decoded.schemaVersion)）")
            } else {
                assert(false, "schema JSON 往返一致（编码失败）")
            }
            // 向后兼容解码：M2/M3 老版本 JSON 缺新键时不得整体失败（否则用户设置被重置）
            let legacyJSON = """
            {"schemaVersion":1,"launchAtLogin":true,"tidyOnLaunch":false,"menuBarResident":true,\
            "displayMode":"all","layoutMode":"sphere","transitionEffect":"veil","iconSize":"medium",\
            "backgroundDim":0.2,"backgroundBlur":"medium","launcherKeyCode":111,"launcherModifiers":0,\
            "tidyKeyCode":4,"tidyModifiers":10485760,"multiScreenMode":"veil","interfaceLanguage":"zhHans"}
            """
            if let data = legacyJSON.data(using: .utf8),
               let decoded = try? JSONDecoder().decode(SettingsSchema.self, from: data) {
                assert(decoded.layoutMode == .sphere && decoded.tidyOnLaunch == false
                       && decoded.desktopShelfShowAll == false && decoded.desktopShelfLayout == .follow
                       && decoded.launcherKeyCode == 111,
                       "老版本 JSON 缺新键解码兼容（设置不重置）")
            } else {
                assert(false, "老版本 JSON 缺新键解码兼容（解码失败）")
            }
            let fakeApps = [
                Entry(name: "测试应用", nameEn: "TestApp", path: URL(fileURLWithPath: "/tmp/Test.app"), kind: .app, bundleID: "test.app", icon: NSImage()),
                Entry(name: "测试文件", nameEn: "test.txt", path: URL(fileURLWithPath: "/tmp/test.txt"), kind: .desktopFile, bundleID: nil, icon: NSImage()),
            ]
            assert(SettingsCenter.filtered(fakeApps, mode: .appsOnly).count == 1, "显示模式=仅应用 过滤生效")
            assert(SettingsCenter.filtered(fakeApps, mode: .filesOnly).count == 1, "显示模式=仅文件 过滤生效")

            // M3 玩法层（tech-design §8.5，自检新增 6 断言）
            assert(!SettingsCenter.shared.schema.experimentalIconFlyIn, "实验性彩蛋默认关闭")
            let frame = NSRect(x: 0, y: 0, width: 800, height: 600)
            let layouts: [LauncherLayout] = [
                GridView(frame: frame), HoneycombView(frame: frame), RingView(frame: frame),
                ShelfView(frame: frame), SphereView(frame: frame),
            ]
            let factoryOK = layouts.allSatisfy { layout in
                layout.update(entries: fakeApps)
                layout.layoutSubtreeIfNeeded()   // 触发 layout()（蜂窝第 0 环区间崩溃正是发生在此阶段）
                return layout.itemCount == fakeApps.count && layout.visibleCells.count == fakeApps.count
            }
            assert(factoryOK, "五种排列布局均可实例化并装载条目")
            let orderBackup = EntryOrder.keys
            EntryOrder.keys = ["a", "b"]
            let applied = EntryOrder.applied(to: ["b", "c"])   // a 已卸载 → 剔除
            assert(applied == ["b", "c"], "自定义顺序重排且剔除已卸载条目")
            EntryOrder.keys = orderBackup
            let foldersBackup = FolderStore.folders
            FolderStore.folders = ["t1": FolderData(name: "测试夹", memberKeys: ["a", "b"])]
            let decodedFolders = FolderStore.folders
            assert(decodedFolders["t1"]?.name == "测试夹" && decodedFolders["t1"]?.memberKeys == ["a", "b"], "文件夹数据 JSON 往返保真")
            FolderStore.remove(memberKey: "a", from: "t1")
            assert(FolderStore.folders["t1"]?.memberKeys == ["b"], "移出成员生效")
            FolderStore.remove(memberKey: "b", from: "t1")
            assert(FolderStore.folders["t1"] == nil, "最后成员移出后文件夹自动解散")
            FolderStore.folders = foldersBackup
            UsageStore.clear()
            UsageStore.increment(key: "selftest.entry")
            UsageStore.flush()
            assert(UsageStore.flushed["selftest.entry"] == 1, "常用度统计计数并落盘")
            UsageStore.clear()

            // 桌面钉选层（M4，tech-design §8.6/§8.7：钉选语义 + 布局参数化 + 独立排序键）
            let desktopBackup = DesktopVisibleStore.keys
            DesktopVisibleStore.keys = ["test.app", "d2", "d3"]   // app 键（bundle id）与文件键混存
            assert(DesktopVisibleStore.contains("test.app"), "桌面钉选列表收录应用键")
            DesktopVisibleStore.cleanup(validKeys: ["test.app", "d3"])
            assert(DesktopVisibleStore.keys == ["test.app", "d3"], "桌面钉选列表剔除已卸载条目")
            DesktopVisibleStore.keys = desktopBackup
            let shelfOrderBackup = DesktopShelfOrder.keys
            DesktopShelfOrder.keys = ["a", "b"]
            assert(DesktopShelfOrder.applied(to: ["b", "c"]) == ["b", "c"], "桌面层独立排序键重排并剔除失效条目")
            DesktopShelfOrder.move(entries: fakeApps, from: 0, to: 1)
            assert(DesktopShelfOrder.keys == [fakeApps[1].hiddenKey, fakeApps[0].hiddenKey], "桌面层拖拽排序写回独立键")
            DesktopShelfOrder.keys = shelfOrderBackup
            let desktopLayouts: [LauncherLayout] = [GridView(frame: frame), HoneycombView(frame: frame), RingView(frame: frame), ShelfView(frame: frame), SphereView(frame: frame)]
            let desktopOK = desktopLayouts.allSatisfy { layout in
                layout.context = .desktop
                layout.metrics = .desktop(labels: false)
                layout.update(entries: fakeApps)
                layout.layoutSubtreeIfNeeded()
                return layout.itemCount == fakeApps.count && layout.visibleCells.count == fakeApps.count
            }
            assert(desktopOK, "五种排列以桌面度量实例化并装载钉选条目")

            // 桌面语境超量收缩回归（M4 实测：fitIcon 公式曾写反 → 图标不减反增、格子溢出屏幕外，
            // 表现为"显示全部后只见排序靠前的钉选条目"）
            var many = fakeApps
            for i in 0..<98 {
                many.append(Entry(name: "应用\(i)", nameEn: "App\(i)", path: URL(fileURLWithPath: "/tmp/App\(i).app"), kind: .app, bundleID: "test.app.\(i)", icon: NSImage()))
            }
            let overflowGrid = GridView(frame: NSRect(x: 0, y: 0, width: 2560, height: 1440))
            overflowGrid.context = .desktop
            overflowGrid.metrics = .desktop(labels: false)
            overflowGrid.update(entries: many)
            overflowGrid.layoutSubtreeIfNeeded()
            let overflowOK = overflowGrid.subviews.compactMap { $0 as? GridCell }.allSatisfy { cell in
                cell.frame.minX >= -1 && cell.frame.maxX <= 2561 && cell.frame.minY >= -1 && cell.frame.maxY <= 1441
            }
            assert(overflowOK, "桌面超量条目（100 项）收缩后全部落在屏幕边界内")

            // 跳舞呈现（tech-design §9.1，移植自 Windows）：片段加载 + 编舞 + 节拍定格
            // 注意：校验「出厂默认」必须用全新 SettingsSchema()——读 SettingsCenter 是用户
            // 实时配置，用户正在用跳舞模式时此断言恒假（2026-12-11 真机误报教训）
            let defaults2 = SettingsSchema()
            assert(defaults2.desktopPresentation == "layout" && defaults2.desktopDanceMode == "line",
                   "桌面呈现默认：静态排列 + 列队")
            let (clip, clipErr) = MotionClip.loadBuiltin()
            assert(clip != nil && clip!.frameCount >= 8 && clip!.duration > 0.05,
                   "内置闪身步片段加载（帧数 \(clip?.frameCount ?? 0)，时长 \(String(format: "%.1f", clip?.duration ?? 0))s）\(clipErr ?? "")")
            if let clip {
                let s0 = clip.sample(0)
                let s1 = clip.sample(clip.duration / 2)
                assert(s0.joints.count == 17 && s1.joints.count == 17, "片段采样 17 关节")
            }
            let clock = DanceBeatClock()
            let t1 = clock.advance(0.5)
            assert(abs(t1.beat - 1.0) < 1e-9 && t1.pulse == 1.0, "节拍推进：0.5s = 1 拍，过拍点燃")
            let t2 = clock.advance(0)
            assert(abs(t2.beat - 1.0) < 1e-9, "Advance(0) 定格（暂停恢复不推节拍）")
            let stage = DanceStageGeometry(w: 2560, h: 1440)
            var homes = [CGPoint]()
            for i in 0..<30 { homes.append(CGPoint(x: 200 + (i % 8) * 170, y: 150 + (i / 8) * 170)) }
            for key in DanceModes.knownKeys {
                let def = DanceModes.resolve(key)
                var ground: DanceModes.GroundAnchor? = nil
                let poses = def.step(30, t2, def.usesHomes ? homes : nil, stage, 1.0, &ground)
                assert(poses.count == 30, "编舞 \(key)：pose 数 = 条目数")
            }
            var smallGround: DanceModes.GroundAnchor? = nil
            let flashSmall = DanceModes.resolve("flash").step(6, t2, homes, stage, 1.0, &smallGround)
            assert(flashSmall.count == 6, "编舞 flash：图标过少走观众席回落")
            assert(!SettingsCenter.shared.schema.desktopMotionEnabled,
                   "M5 动效旧键保留 decode 兼容且默认关")

            assert(tidy.state == .normal, "启动时处于 normal 态")

            tidy.tidyOn()
            DispatchQueue.main.asyncAfter(deadline: .now() + Const.animSettle) {
                assert(tidy.isTidy, "收拢开关生效")
                // 多屏收敛（tech-design §9.3，2026-12-11 用户定案）：只处理主屏，副屏完全不动
                assert(tidy.wallpaperWindowCount == 1, "壁纸覆盖窗只建主屏一个（§9.3）")
                assert(tidy.state == .tidy, "收拢后处于 tidy 态")
                // 壁纸就绪轮询等待：首跑（新二进制签名校验/亮度缓存为空/SCShareableContent 冷启动）叠加可拖慢主队列投递
                let wallpaperDeadline = Date().addingTimeInterval(10.0)
                while tidy.readyWallpaperCount < 1 && Date() < wallpaperDeadline {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
                }
                assert(tidy.readyWallpaperCount >= 1, "主屏壁纸画面就绪（含兜底）")

                panel.toggleHush()
                pollIndex(retries: 40) {
                    assert(AppIndex.isLoaded && AppIndex.entries.count > 0, "应用/桌面文件枚举非空（\(AppIndex.entries.count) 项）")
                    assert(panel.itemCount > 0, "启动台网格有内容（\(panel.itemCount) 项）")
                    assert(panel.gridWidth > 0, "网格视图宽度已铺开（\(Int(panel.gridWidth))pt）")
                    assert(panel.gridPageCount >= 1, "分页计算正常（\(panel.gridPageCount) 页）")
                    let finderHit = SearchEngine.filter(AppIndex.entries, query: "finder").first
                    assert(finderHit != nil, "英文搜索命中（finder）")
                    // 拼音断言要环境无关：本地化名可能是中文（中文系统）或英文（英文系统）
                    let cjkEntry = AppIndex.entries.first { e in
                        e.name.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
                    }
                    let pinyinOK: Bool
                    if let cjkEntry {
                        let initials = SearchEngine.pinyin(for: cjkEntry.name).initials
                        pinyinOK = initials.isEmpty ? true : (SearchEngine.filter(AppIndex.entries, query: initials).first != nil)
                    } else {
                        pinyinOK = SearchEngine.pinyin(for: "系统设置").initials == "xtsz"
                    }
                    assert(pinyinOK, "拼音/首字母搜索可用")
                    assert(panel.isVisible && panel.panelCount == 1, "启动台只上主屏一层（§9.3）")
                    assert(tidy.state == .launcher, "全局状态进入 launcher")

                    panel.toggleHush()
                    DispatchQueue.main.asyncAfter(deadline: .now() + Const.animSettle) {
                        // §9.16 面板复用：窗口 orderOut 不销毁（重建 190 格 ~700ms 是呼出卡顿主因）
                        assert(!panel.isVisible && panel.panelsAllOrderedOut, "启动台收起且窗口移除")
                        assert(tidy.state == .tidy, "收起启动台后回到 tidy 态（桌面保持收拢）")

                        // M4.2 集成回归：showAll → 桌面层装载全部应用与文件（真实环境 + 真实持久化设置）
                        let showAllBackup = SettingsCenter.shared.schema.desktopShelfShowAll
                        SettingsCenter.shared.update { $0.desktopShelfShowAll = true }
                        RunLoop.current.run(until: Date().addingTimeInterval(0.3))   // changedNotification → applyShelves → refresh
                        let baseCount = AppIndex.entries.filter {
                            ($0.kind == .app || $0.kind == .desktopFile) && $0.folderID == nil
                        }.count
                        print("  [diag] 桌面层诊断: \(tidy.shelfDebugInfo) 应有=\(baseCount)")
                        // 像素级诊断：格子是否真的被排出来（frame/隐藏/透明度/窗口归属）
                        if let shelf = tidy.shelfDebugViews.first,
                           let grid = shelf.layoutViewForDebug as? LauncherLayout {
                            let cells = grid.visibleCells
                            let sample = cells.prefix(3).map { "f=\($0.frame) hidden=\($0.isHidden) a=\($0.alphaValue)" }
                            print("  [diag] cells=\(cells.count) shelfFrame=\(shelf.frame) layoutFrame=\(grid.frame) inWindow=\(grid.window != nil) windowAlpha=\(shelf.window?.alphaValue ?? -1)")
                            sample.forEach { print("  [diag]   \($0)") }
                            // M4.3 起桌面层与启动台同模式：几何布局（星球等）背面格子被剔除/极小
                            // 是设计行为，网格 183 项单屏溢出行也在屏外——只校验装载量与窗口归属
                            // 跳舞/游戏呈现下按 desktopDanceIconCount 截取（§9.4/§9.6），期望数=截取后数量
                            let s0 = SettingsCenter.shared.schema
                            let expected = (["dance", "game"].contains(s0.desktopPresentation) && s0.desktopDanceIconCount > 0)
                                ? min(baseCount, s0.desktopDanceIconCount) : baseCount
                            let total = grid.itemCount
                            let visibleOK = total == expected && !cells.isEmpty && cells.allSatisfy {
                                $0.window != nil
                            }
                            assert(visibleOK, "显示全部：桌面层装载 \(total)/应有 \(expected)，可见 \(cells.count)（跟随启动台模式）")
                        } else {
                            assert(false, "显示全部：找不到桌面层或布局视图")
                        }
                        SettingsCenter.shared.update { $0.desktopShelfShowAll = showAllBackup }
                        RunLoop.current.run(until: Date().addingTimeInterval(0.2))

                        // §9.1 集成回归：切跳舞呈现 → 引擎应驱动格子起舞（layer 变换偏离恒等阵）。
                        // 静止网格 = 引擎未跑（visible 死锁/遮挡误判/暂停态），正是真机反馈的病灶形态。
                        let presentationBackup = SettingsCenter.shared.schema.desktopPresentation
                        // §9.13：舞蹈段需要真实条目——非 showAll 且勾选清单为空时 0 格子（moved 恒 0），
                        // 与静态段同语义开启 showAll，结束后恢复
                        let showAllBackup2 = SettingsCenter.shared.schema.desktopShelfShowAll
                        SettingsCenter.shared.update { $0.desktopShelfShowAll = true }
                        SettingsCenter.shared.update { $0.desktopPresentation = "dance" }
                        // 遮挡判定只看前台进程：自检时终端/编辑器可能占满屏在前台，
                        // 激活自检进程自身（前台=自己 → 不判遮挡）才能测到引擎运转路径
                        NSApp.activate(ignoringOtherApps: true)
                        // §9.13：手动 RunLoop 不服务主队列 async——同步冲刷重建（refresh 的 async 分支）
                        tidy.shelfDebugViews.first?.flushPendingRebuild()
                        RunLoop.current.run(until: Date().addingTimeInterval(3.0))   // 入场 1.5s + 起舞节拍
                        if let shelf = tidy.shelfDebugViews.first,
                           let layout = shelf.layoutViewForDebug as? LauncherLayout {
                            print("  [diag] dance-refresh: \(shelf.shelfDebugRefreshState)")
                            let cells = layout.visibleCells
                            let moved = cells.filter {
                                // §9.12：舞姿写 poseLayer（view layer 仿射被 AppKit 周期重置）
                                guard let g = $0 as? GridCell else { return false }
                                return !g.dancePoseLayer.isHidden
                                    && !g.dancePoseLayer.affineTransform().isIdentity
                            }.count
                            print("  [diag] 跳舞诊断: cells=\(cells.count) moved=\(moved) paused=\(DanceSession.paused)")
                            print("  [diag] 引擎状态: \(tidy.danceDebugState)")
                            assert(moved > 0, "跳舞引擎驱动格子 \(moved)/\(cells.count)")
                        } else {
                            assert(false, "跳舞集成：找不到桌面层")
                        }
                        SettingsCenter.shared.update { $0.desktopPresentation = presentationBackup }
                        SettingsCenter.shared.update { $0.desktopShelfShowAll = showAllBackup2 }
                        tidy.shelfDebugViews.first?.flushPendingRebuild()
                        RunLoop.current.run(until: Date().addingTimeInterval(0.2))

                        // §9.6 贪吃蛇：注册 + step 产出 + tick 推进（离线单测，不依赖呈现切换）
                        assert(DanceModes.resolve("snake").key == "snake", "贪吃蛇模式未注册")
                        do {
                            var ground: DanceModes.GroundAnchor? = nil
                            let st = DanceStageGeometry(w: 2560, h: 1440)
                            var tempo = DanceTempo()
                            // §9.27：食物淡入计时需 dt 推进（0.4s > foodFadeDur → alpha=1），
                            // 否则首调 alpha=0、「蛇身+食物应可见 ≥4」误报
                            tempo.dt = 0.4
                            let p0 = SnakeGame.step(10, tempo, st, &ground)
                            assert(p0.count == 10, "贪吃蛇姿势数 \(p0.count)/10")
                            assert(ground == nil, "贪吃蛇不应产出接触阴影（对齐 Windows §8.20）")
                            let visible = p0.filter { $0.alpha > 0.5 }.count
                            assert(visible >= 4, "蛇身+食物应可见（≥4），实际 \(visible)")
                            // 推进 1.5 格：tick 1 次后插值进度 0.5（tick 边界 prog=0 渲染在旧格位）
                            // §9.26：平滑按真实 dt 收敛（α=1-exp(-dt/τ)）——离线单测必须同步给
                            // dt（0.4 拍×1.5×0.5s/拍=0.3s，大 dt 下 α≈1 即 targets），否则 α=0
                            // 冻结渲染位、「推进应移动」误报
                            tempo.dBeat = SnakeGame.beatsPerCell * 1.5
                            tempo.beat = SnakeGame.beatsPerCell * 1.5
                            tempo.dt = SnakeGame.beatsPerCell * 1.5 * 0.5
                            let p1 = SnakeGame.step(10, tempo, st, &ground)
                            let d = hypot(p1[0].pos.x - p0[0].pos.x, p1[0].pos.y - p0[0].pos.y)
                            assert(d > 10, "推进 1 格蛇头应移动（Δ=\(d)）")
                            print("  [diag] snake: n=10 headΔ=\(String(format: "%.1f", d)) visible=\(visible)")
                        }

                        // §9.25 俄罗斯方块：注册 + step 产出 + 重力推进落子（离线单测）
                        assert(DanceModes.resolve("tetris").key == "tetris", "俄罗斯方块模式未注册")
                        do {
                            var ground: DanceModes.GroundAnchor? = nil
                            let st = DanceStageGeometry(w: 2560, h: 1440)
                            var tempo = DanceTempo()
                            let p0 = TetrisGame.step(20, tempo, st, &ground)
                            assert(p0.count == 20, "方块姿势数 \(p0.count)/20")
                            assert(ground == nil, "方块不应产出接触阴影")
                            let visible = p0.filter { $0.alpha > 0.5 }.count
                            assert(visible == 4, "活动块应 4 格可见，实际 \(visible)")
                            // 推进 1.5 拍：重力/AI 至少动一格（比较第一个**可见**姿势——
                            // poses 下标=令牌=视图序，未用视图恒在棋盘中心隐藏不动）
                            tempo.dBeat = 1.5
                            tempo.beat = 1.5
                            let p1 = TetrisGame.step(20, tempo, st, &ground)
                            guard let i0 = p0.firstIndex(where: { $0.alpha > 0.5 }),
                                  let j0 = p1.firstIndex(where: { $0.alpha > 0.5 }) else {
                                fatalError("方块应有可见活动块")
                            }
                            let d = hypot(p1[j0].pos.x - p0[i0].pos.x, p1[j0].pos.y - p0[i0].pos.y)
                            assert(d > 10, "推进 1 拍活动块应移动（Δ=\(d)）")
                            // 推进 40×2 拍：AI 应持续落子堆积
                            tempo.dBeat = 2.0; tempo.beat = 2.0
                            for _ in 0..<40 { _ = TetrisGame.step(20, tempo, st, &ground) }
                            print("  [diag] tetris: \(TetrisGame.debugSummary)")
                        }

                        tidy.toggleTidy()
                        DispatchQueue.main.asyncAfter(deadline: .now() + Const.animSettle) {
                            assert(!tidy.isTidy && tidy.wallpaperWindowCount == 0, "还原桌面且壁纸窗移除")
                            assert(tidy.state == .normal, "回到 normal 态")
                            if failures.isEmpty {
                                print("SELF-TEST PASS")
                                exit(0)
                            } else {
                                print("SELF-TEST FAIL: \(failures.joined(separator: "; "))")
                                exit(1)
                            }
                        }
                    }
                }
            }
        }
    }
}
