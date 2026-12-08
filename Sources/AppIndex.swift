import AppKit
import QuickLookThumbnailing

// MARK: - 启动台条目与索引（M1）
// 应用枚举 + 桌面文件枚举；独立实现，不依赖任何第三方库。

/// 启动台中的一个条目（应用或桌面文件）
struct Entry {
    enum Kind { case app, desktopFile }

    let name: String        // 本地化显示名（如「访达」「系统设置」）
    let nameEn: String      // 英文原名（如 Finder、System Settings）
    let path: URL
    let kind: Kind
    let bundleID: String?   // 应用有，桌面文件为 nil
    let icon: NSImage

    /// 隐藏列表的稳定标识：应用用 bundle id，桌面文件用路径
    var hiddenKey: String { bundleID ?? path.path }
}

/// 应用与桌面文件的枚举/去重/缓存（tech-design §2 AppIndex）
enum AppIndex {

    static private(set) var entries: [Entry] = []
    static private(set) var isLoaded = false

    /// 异步加载（每次呼出可重扫，M1 数据量小可接受；M2 改增量）
    static func load(completion: (() -> Void)? = nil) {
        DispatchQueue.global(qos: .userInitiated).async {
            let scanned = scan()
            DispatchQueue.main.async {
                entries = scanned
                isLoaded = true
                completion?()
            }
        }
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
    private static func normalizedIcon(for path: String) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: path).copy() as! NSImage
        icon.size = NSSize(width: 128, height: 128)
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
