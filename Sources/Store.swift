import AppKit

// MARK: - 启动台本地数据（M3）
// 对应 tech-design §8.3/§8.4：延续 hiddenKeys 的独立键模式，不进 settings 整包。
// entryOrder / folders / usage 三键，全部只存条目 key（bundle id 或文件路径），不动应用本体。

/// 文件夹持久化数据（一层嵌套，PRD §4.1）
struct FolderData: Codable {
    var name: String
    var memberKeys: [String]
}

// MARK: 条目顺序（拖拽排序）

enum EntryOrder {

    private static let storageKey = "entryOrder"
    private static let defaults = UserDefaults.standard

    /// 手动排序过的条目 key 列表（文件夹占位 `folder:<id>` 也在其中）
    static var keys: [String] {
        get { defaults.stringArray(forKey: storageKey) ?? [] }
        set { defaults.set(newValue, forKey: storageKey) }
    }

    /// 以「当前全局顺序」为基础交换两项后写回（无需关心哪些已入 order）
    static func move(entries: [Entry], from: Int, to: Int) {
        guard entries.indices.contains(from), entries.indices.contains(to), from != to else { return }
        var order = entries.map { $0.hiddenKey }
        order.swapAt(from, to)
        keys = order
    }

    /// 按 order 重排：order 内的条目按序在前，其余按默认顺序追加，卸载条目自动剔除
    static func applied(to allKeys: [String]) -> [String] {
        let ordered = keys.filter { allKeys.contains($0) }
        let rest = allKeys.filter { !keys.contains($0) }
        return ordered + rest
    }
}

// MARK: 文件夹

enum FolderStore {

    private static let storageKey = "folders"
    private static let defaults = UserDefaults.standard

    static var folders: [String: FolderData] {
        get {
            guard let data = defaults.data(forKey: storageKey),
                  let decoded = try? JSONDecoder().decode([String: FolderData].self, from: data) else { return [:] }
            return decoded
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: storageKey)
            }
        }
    }

    /// 建组：把若干条目合并为一个新文件夹，返回文件夹 id
    @discardableResult
    static func create(name: String, members: [Entry]) -> String {
        let id = UUID().uuidString
        folders[id] = FolderData(name: name, memberKeys: members.map { $0.hiddenKey })
        return id
    }

    static func add(entry: Entry, to id: String) {
        guard var folder = folders[id], !folder.memberKeys.contains(entry.hiddenKey) else { return }
        folder.memberKeys.append(entry.hiddenKey)
        folders[id] = folder
    }

    static func rename(id: String, name: String) {
        guard var folder = folders[id], !name.isEmpty else { return }
        folder.name = name
        folders[id] = folder
    }

    /// 移出成员；文件夹因此变空时自动解散（PRD §4.1）
    static func remove(memberKey: String, from id: String) {
        guard var folder = folders[id] else { return }
        folder.memberKeys.removeAll { $0 == memberKey }
        if folder.memberKeys.isEmpty {
            folders[id] = nil
        } else {
            folders[id] = folder
        }
    }

    static func dissolve(id: String) {
        folders[id] = nil
    }
}

// MARK: 常用度统计（本机启动次数，数据不出设备）

enum UsageStore {

    private static let storageKey = "usage"
    private static let defaults = UserDefaults.standard
    private static var pending: [String: Int] = [:]

    static func count(for key: String) -> Int {
        if let p = pending[key] { return p }
        let stored = defaults.dictionary(forKey: storageKey) as? [String: Int] ?? [:]
        return stored[key] ?? 0
    }

    static func increment(key: String) {
        pending[key] = count(for: key) + 1
    }

    /// 收拢启动台时落盘（tech-design §8.4：pending 合并进存储后清空；
    /// UserDefaults 写入是内存级操作 + 系统批量落盘，无需再开异步队列）
    static func flush() {
        guard !pending.isEmpty else { return }
        var stored = defaults.dictionary(forKey: storageKey) as? [String: Int] ?? [:]
        for (key, delta) in pending { stored[key] = (stored[key] ?? 0) + delta }
        pending.removeAll()
        defaults.set(stored, forKey: storageKey)
    }

    /// 读取落盘结果（自检用）
    static var flushed: [String: Int] {
        defaults.dictionary(forKey: storageKey) as? [String: Int] ?? [:]
    }

    /// 清空统计（自检结束清理测试数据）
    static func clear() {
        pending.removeAll()
        defaults.removeObject(forKey: storageKey)
    }
}

// MARK: 桌面显示例外（tech-design §8.6：收拢时保持桌面显示的桌面条目）

enum DesktopVisibleStore {

    /// 变更广播（即改即存后发出，Tidy 桌面层即时增删格子）
    static let changedNotification = Notification.Name("deskHushDesktopVisibleChanged")

    private static let storageKey = "desktopVisibleKeys"
    private static let defaults = UserDefaults.standard

    static var keys: [String] {
        get { defaults.stringArray(forKey: storageKey) ?? [] }
        set { defaults.set(newValue, forKey: storageKey) }
    }

    static func contains(_ key: String) -> Bool {
        keys.contains(key)
    }

    static func add(key: String) {
        var list = keys
        guard !list.contains(key) else { return }
        list.append(key)
        keys = list
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }

    static func remove(key: String) {
        var list = keys
        guard list.contains(key) else { return }
        list.removeAll { $0 == key }
        keys = list
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }

    /// 剔除已不存在的条目（卸载/删除后调用，AppIndex 扫描后接线）
    static func cleanup(validKeys: Set<String>) {
        let list = keys.filter { validKeys.contains($0) }
        if list.count != keys.count { keys = list }
    }
}

// MARK: 桌面层排序（M4，tech-design §8.6：桌面层 Grid 拖拽的独立顺序键，与启动台 entryOrder 互不影响）

enum DesktopShelfOrder {

    private static let storageKey = "desktopShelfOrder"
    private static let defaults = UserDefaults.standard

    static var keys: [String] {
        get { defaults.stringArray(forKey: storageKey) ?? [] }
        set { defaults.set(newValue, forKey: storageKey) }
    }

    /// 桌面层拖拽落位：交换 entries 中两项后整体写回（GridView 注入 moveOrder 调用）
    static func move(entries: [Entry], from: Int, to: Int) {
        guard entries.indices.contains(from), entries.indices.contains(to), from != to else { return }
        var order = entries.map { $0.hiddenKey }
        order.swapAt(from, to)
        keys = order
    }

    /// 以桌面层顺序重排：order 内的在前，其余按默认顺序追加，取消钉选/卸载条目自动剔除
    static func applied(to allKeys: [String]) -> [String] {
        let ordered = keys.filter { allKeys.contains($0) }
        let rest = allKeys.filter { !keys.contains($0) }
        return ordered + rest
    }
}

// MARK: 文件夹图标合成（2×2 成员小图标 + 圆角白底，对齐 Launchpad 观感）

enum FolderIcon {

    /// 主线程调用；成员不足 4 个时按实际数量排布，空文件夹用通用文件夹图标
    static func compose(members: [Entry]) -> NSImage {
        let size: CGFloat = 128
        let image = NSImage(size: NSSize(width: size, height: size))
        image.lockFocus()

        // 圆角白底托盘
        let tray = NSBezierPath(roundedRect: NSRect(x: 6, y: 6, width: size - 12, height: size - 12),
                                xRadius: 26, yRadius: 26)
        NSColor(white: 1, alpha: 0.92).setFill()
        tray.fill()

        let cell = (size - 12 - 3 * 10) / 2   // 托盘内边距 10、图标间隙 10
        let icons = members.prefix(4).map { $0.icon }
        for (i, icon) in icons.enumerated() {
            let col = CGFloat(i % 2), row = CGFloat(i / 2)
            // NSImage 坐标系底部为 y=0：上行在前
            let y = size - 16 - cell - row * (cell + 10)
            let rect = NSRect(x: 16 + col * (cell + 10), y: y, width: cell, height: cell)
            icon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        }
        image.unlockFocus()
        return image
    }
}
