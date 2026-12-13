import AppKit
import QuickLookThumbnailing

// MARK: - 启动台条目与索引（M1）
// 应用枚举 + 桌面文件枚举；独立实现，不依赖任何第三方库。

/// 启动台中的一个条目（应用、桌面文件或文件夹，PRD §4.1）
struct Entry {
    enum Kind { case app, desktopFile, folder }

    let name: String        // 本地化显示名（如「访达」「系统设置」）
    let nameEn: String      // 英文原名（如 Finder、System Settings）
    let path: URL
    let kind: Kind
    let bundleID: String?   // 应用有，桌面文件为 nil
    let icon: NSImage
    var folderID: String? = nil   // 文件夹条目有（FolderStore 的 id）

    /// 隐藏列表的稳定标识：应用用 bundle id，桌面文件用路径，文件夹用 folder 前缀 id
    var hiddenKey: String {
        if kind == .folder { return "folder:\(folderID ?? "")" }
        return bundleID ?? path.path
    }
}

/// 应用与桌面文件的枚举/去重/缓存（tech-design §2 AppIndex）
enum AppIndex {

    static private(set) var entries: [Entry] = []
    /// 组合前的原始扫描结果（文件夹成员需要从这里取，PRD §4.1 展开面板）
    static private(set) var rawEntries: [Entry] = []
    static private(set) var isLoaded = false
    /// §9.20 M3：上次成功扫描时间（节流窗口基点，呼出路径 30s 内复用）
    private static var lastScanAt = TimeInterval(0)

    /// 索引更新广播（load 完成 / recompose 后主线程发出）——桌面钉选层等常驻视图据此刷新
    /// （tech-design §8.6：修复"启动即收拢时索引未就绪、桌面层空白且永不刷新"的竞态）
    static let didUpdateNotification = Notification.Name("AppIndex.didUpdate")

    /// 异步加载。§9.20 M3：呼出路径每次重扫会产生 0.5~1s 后台 CPU 脉冲，短间隔呼出
    /// 纯属重复——距上次成功扫描 <30s 时跳过（completion 仍回调，网格直接复用现 entries）；
    /// force = true 不受节流（设置页重建索引等显式入口用）。首次扫描永远执行。
    /// 主线程回调；输出 = 扫描结果 + 文件夹组合 + 自定义顺序（tech-design §8.3）
    static func load(force: Bool = false, completion: (() -> Void)? = nil) {
        if isLoaded, !force {
            let now = CACurrentMediaTime()
            if now - lastScanAt < 30 {
                DispatchQueue.main.async { completion?() }
                return
            }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let scanned = scan()
            DispatchQueue.main.async {
                rawEntries = scanned
                entries = composed(from: scanned)
                isLoaded = true
                lastScanAt = CACurrentMediaTime()
                NotificationCenter.default.post(name: didUpdateNotification, object: nil)
                completion?()
            }
        }
    }

    // MARK: 文件夹与自定义顺序的组合

    /// 用最近一次扫描结果重组展示顺序（拖拽排序/建组/解散后即时生效，不必等下次重扫）
    static func recompose() {
        guard isLoaded, rawEntries.isEmpty == false || entries.isEmpty == false else { return }
        entries = composed(from: rawEntries)
        NotificationCenter.default.post(name: didUpdateNotification, object: nil)
    }

    /// 把扫描结果与 FolderStore / EntryOrder 组合成启动台展示顺序：
    /// 1. 已入文件夹的成员从顶层移出；2. 生成文件夹条目（合成图标）；
    /// 3. 按 entryOrder 重排，order 外的条目按默认顺序追加，卸载条目自动剔除。
    /// 注意：隐藏过滤在 Panel.reloadGrid 做（成员是否隐藏不影响文件夹存在性）。
    private static func composed(from scanned: [Entry]) -> [Entry] {
        let folders = FolderStore.folders
        let byKey = Dictionary(scanned.map { ($0.hiddenKey, $0) }, uniquingKeysWith: { a, _ in a })

        // 文件夹成员集合（成员已卸载的自动从文件夹剔除内存态引用，不写盘）
        var memberKeysShown = Set<String>()
        var folderEntries: [Entry] = []
        for (id, folder) in folders {
            let members = folder.memberKeys.compactMap { byKey[$0] }
            guard !members.isEmpty else { continue }
            memberKeysShown.formUnion(members.map { $0.hiddenKey })
            folderEntries.append(Entry(
                name: folder.name,
                nameEn: folder.name,
                path: URL(fileURLWithPath: "/dev/null/DeskHushFolder/\(id)"),
                kind: .folder,
                bundleID: nil,
                icon: FolderIcon.compose(members: members),
                folderID: id
            ))
        }

        let topLevel = scanned.filter { !memberKeysShown.contains($0.hiddenKey) }
        let all = topLevel + folderEntries
        // applied(to:) 输出 = order 内按序 + 其余按默认顺序追加，完整覆盖 all
        let orderedKeys = EntryOrder.applied(to: all.map { $0.hiddenKey })
        let byHiddenKey = Dictionary(all.map { ($0.hiddenKey, $0) }, uniquingKeysWith: { a, _ in a })
        return orderedKeys.compactMap { byHiddenKey[$0] }
    }

    // MARK: 扫描

    private static func scan() -> [Entry] {
        var seenBundleIDs = Set<String>()
        var seenPaths = Set<String>()
        var apps: [Entry] = []
        var files: [Entry] = []

        for root in appRoots {
            for url in appBundles(in: root) {
                guard let entry = makeAppEntry(at: url) else { continue }
                if let bid = entry.bundleID {
                    guard seenBundleIDs.insert(bid).inserted else { continue }   // bundle id 去重
                } else {
                    guard seenPaths.insert(entry.path.path).inserted else { continue }
                }
                apps.append(entry)
            }
        }
        for url in desktopFiles() {
            guard seenPaths.insert(url.path).inserted else { continue }
            files.append(makeFileEntry(at: url))
        }
        apps.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        files.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return apps + files
    }

    /// 扫描目录：用户应用、系统应用、系统实用工具（Cryptex 软链可正常遍历）、Finder 特例
    private static let appRoots: [URL] = [
        URL(fileURLWithPath: "/Applications"),
        URL(fileURLWithPath: NSString(string: "~/Applications").expandingTildeInPath),
        URL(fileURLWithPath: "/System/Applications"),
        URL(fileURLWithPath: "/System/Applications/Utilities"),
        URL(fileURLWithPath: "/System/Library/CoreServices"),   // Finder 在这里
    ]

    private static func appBundles(in root: URL) -> [URL] {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        return items.filter { $0.pathExtension.lowercased() == "app" }
    }

    private static func makeAppEntry(at url: URL) -> Entry? {
        let bundle = Bundle(url: url)
        // 后台常驻（无界面）应用不进启动台，对齐 Launchpad 行为
        if bundle?.infoDictionary?["LSUIElement"] as? Bool == true { return nil }
        let bundleID = bundle?.bundleIdentifier
        let fallback = url.deletingPathExtension().lastPathComponent
        // 名称以 Finder 显示名为准（本地化正确）：localizedInfoDictionary 很多应用为空，
        // 回落链会拿到英文 bundle 文件名（M1 实测「应用名不对」的根因）
        var displayName = FileManager.default.displayName(atPath: url.path)
        if displayName.hasSuffix(".app") { displayName = String(displayName.dropLast(4)) }
        let name = displayName.isEmpty ? fallback : displayName
        let nameEn = bundle?.infoDictionary?["CFBundleName"] as? String ?? fallback
        return Entry(
            name: name,
            nameEn: nameEn,
            path: url,
            kind: .app,
            bundleID: bundleID,
            icon: Self.normalizedIcon(for: url.path)
        )
    }

    /// 图标规格化：NSWorkspace.icon(forFile:) 只返回 32×32，而下采样 imageScaling 只缩不放，
    /// 应用图标在 128pt 格子里会显得极小。统一放大到 128pt 再交给网格。
    /// 注意 NSWorkspace 返回的是共享缓存实例，必须 copy 后再改 size。
    /// 内存缓存（path → 图标）：每次呼出的重扫不再重复生成图标（171 项生成要数百毫秒~秒级）
    private static var iconCache: [String: NSImage] = [:]
    /// 图标缓存锁：load 可能并发（tidyOn 兜底加载 + 启动台呼出重扫），scan 在后台线程跑，
    /// 无锁并发写 static 字典会随机 Fatal error（Index out of range / 容器内部损坏）
    private static let iconCacheLock = NSLock()

    private static func normalizedIcon(for path: String) -> NSImage {
        iconCacheLock.lock()
        defer { iconCacheLock.unlock() }
        if let cached = iconCache[path] { return cached }
        let icon = NSWorkspace.shared.icon(forFile: path).copy() as! NSImage
        icon.size = NSSize(width: 128, height: 128)
        iconCache[path] = icon
        return icon
    }

    private static func desktopFiles() -> [URL] {
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: desktop!, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        // .app 放桌面上也当桌面文件看（Launchpad 只显示应用，我们文件/应用都收）
        return items
    }

    private static func makeFileEntry(at url: URL) -> Entry {
        Entry(
            name: url.deletingPathExtension().lastPathComponent,
            nameEn: url.deletingPathExtension().lastPathComponent,
            path: url,
            kind: .desktopFile,
            bundleID: nil,
            icon: Self.normalizedIcon(for: url.path)
        )
    }
}
