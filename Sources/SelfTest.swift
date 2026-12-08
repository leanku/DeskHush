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

            // 桌面显示例外（tech-design §8.6）
            let desktopBackup = DesktopVisibleStore.keys
            DesktopVisibleStore.keys = ["d1", "d2", "d3"]
            assert(DesktopVisibleStore.contains("d2"), "桌面显示列表读写保真")
            DesktopVisibleStore.cleanup(validKeys: ["d2", "d3"])
            assert(DesktopVisibleStore.keys == ["d2", "d3"], "桌面显示列表剔除已卸载条目")
            DesktopVisibleStore.keys = desktopBackup

            assert(tidy.state == .normal, "启动时处于 normal 态")

            tidy.tidyOn()
            DispatchQueue.main.asyncAfter(deadline: .now() + Const.animSettle) {
                assert(tidy.isTidy, "收拢开关生效")
                assert(tidy.wallpaperWindowCount == NSScreen.screens.count, "每块屏一个壁纸覆盖窗")
                assert(tidy.state == .tidy, "收拢后处于 tidy 态")
                // 壁纸就绪轮询等待：首跑（新二进制签名校验/亮度缓存为空/SCShareableContent 冷启动）叠加可拖慢主队列投递
                let wallpaperDeadline = Date().addingTimeInterval(10.0)
                while tidy.readyWallpaperCount < NSScreen.screens.count && Date() < wallpaperDeadline {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
                }
                assert(tidy.readyWallpaperCount >= NSScreen.screens.count, "壁纸画面全部就绪（含兜底）")

                panel.toggleHush()
                pollIndex(retries: 20) {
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
                    assert(panel.isVisible && panel.panelCount == NSScreen.screens.count, "启动台呼出且每屏一层")
                    assert(tidy.state == .launcher, "全局状态进入 launcher")

                    panel.toggleHush()
                    DispatchQueue.main.asyncAfter(deadline: .now() + Const.animSettle) {
                        assert(!panel.isVisible && panel.panelCount == 0, "启动台收起且窗口移除")
                        assert(tidy.state == .tidy, "收起启动台后回到 tidy 态（桌面保持收拢）")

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
