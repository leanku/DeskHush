import AppKit
import CoreImage

/// 启动台全屏视图（launcher 态）：毛玻璃 + 搜索框 + 排列布局，叠在收拢态壁纸层之上。
/// 呼出时若桌面未收拢则先自动收拢；收起后回到收拢态（不是还原桌面）。
/// 点击空白处 / Esc 收起；方向键移动选中，回车启动。
/// M3：布局按设置切换（Grid/Honeycomb/Ring/Shelf）、过渡效果、文件夹展开面板（tech-design §8）。
final class PanelController: NSObject, NSTextFieldDelegate {

    static let shared = PanelController()

    /// 可见性变更广播（§9.8）：DanceEngine 订阅后立即重算遮挡——
    /// 否则引擎要等 1s 遮挡轮询才发现开合，期间桌面图标驻留网格/动画空窗。
    static let visibilityDidChangeNotification = Notification.Name("DeskHushPanelVisibilityChanged")

    private(set) var isVisible = false

    private var panels: [NSPanel] = []
    private var keyMonitor: Any?
    private var blurObserver: NSObjectProtocol?
    private var settingsObserver: NSObjectProtocol?
    private var searchField: NSTextField?
    private var layoutView: LauncherLayout?
    private var primaryContainer: NSView?
    private var layoutFrame = NSRect.zero
    private var folderOverlay: FolderOverlayView?
    private var backdrop: LauncherBackdropView?
    private var query = ""
    /// 当前生效的过渡效果（设置切换时对比，变了就即时重放——否则切换后看不出变化，M3 反馈）
    private var lastEffect: TransitionOption?

    override init() {
        super.init()
        // 设置变更 → 外观即时生效（排列模式切换重建布局 + 背景重渲染）
        settingsObserver = NotificationCenter.default.addObserver(
            forName: SettingsCenter.changedNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.isVisible else { return }
            self.replaceLayoutIfNeeded()
            self.reloadGrid()
            // 过渡效果切换：立即重放入场动画，切换即所见（M3 反馈"看不出效果变化"）
            let effect = SettingsCenter.shared.schema.transitionEffect
            if effect != self.lastEffect, let container = self.primaryContainer, let layout = self.layoutView {
                self.lastEffect = effect
                TransitionEffects.show(effect, container: container, cells: layout.visibleCells)
            }
        }
    }

    enum Const {
        static let fadeIn: TimeInterval = 0.18
        static let fadeOut: TimeInterval = 0.15
        static let escKeyCode: UInt16 = 53
        static let leftKeyCode: UInt16 = 123
        static let rightKeyCode: UInt16 = 124
        static let downKeyCode: UInt16 = 125
        static let upKeyCode: UInt16 = 126
        static let searchWidth: CGFloat = 240
        static let gridTopOffset: CGFloat = 86
        static let folderPanelSize = NSSize(width: 620, height: 420)
    }

    /// 覆盖窗数量（自检用；§9.16 复用语义 = 常驻面板数，dismiss 后仍为 1）
    var panelCount: Int { panels.count }
    /// §9.16 自检用：面板是否全部已收起（orderOut，复用语义下窗口不销毁）
    var panelsAllOrderedOut: Bool { panels.allSatisfy { !$0.isVisible } }
    /// 布局条目数（自检用）
    var itemCount: Int { layoutView?.itemCount ?? 0 }
    /// 布局视图宽度（自检用：>0 才说明真的铺开了）
    var gridWidth: CGFloat { layoutView?.bounds.width ?? 0 }
    /// 分页数（自检用）
    var gridPageCount: Int { layoutView?.pageCount ?? 0 }
    /// 当前布局类型（自检用）
    var currentLayoutName: String { String(describing: type(of: layoutView)) }
    /// 文件夹面板是否打开（自检用）
    var isFolderOverlayShown: Bool { folderOverlay != nil }

    func toggleHush() {
        isVisible ? dismiss() : hushDown()
    }

    /// 呼出启动台（launcher 态）
    func hushDown() {
        guard !isVisible else { return }
        let t0 = CommandLine.arguments.contains("--open-probe") ? CACurrentMediaTime() : 0
        func lap(_ tag: String) {
            if t0 > 0 { print("[open] +\(String(format: "%.1f", (CACurrentMediaTime() - t0) * 1000))ms \(tag)") }
        }
        if !TidyController.shared.isTidy {
            // 桌面没收拢时先自动收拢，保证「桌面上只剩一个入口」的体验
            TidyController.shared.tidyOn()
        }
        isVisible = true
        lap("visibility notified")
        NotificationCenter.default.post(name: Self.visibilityDidChangeNotification, object: nil)   // §9.8 即时遮挡重算
        lap("occlusion recalc")

        // 多屏收敛（tech-design §9.3，2026-12-11 用户定案）：启动台只上主屏，副屏完全不动
        // （原逐屏建 panel：副屏纯遮罩或同步启动台，随 multiScreenMode 退役——schema 键保留 decode 兼容）
        guard let primary = NSScreen.screens.first else { return }
        // §9.16：面板跨呼出常驻复用——已建面板则差量刷新即可（190 格全量重建 ~770ms
        // 是呼出卡顿主因；差量 reloadGrid ~23ms）。首次呼出才建 panel + 装载。
        if panels.first == nil || layoutView == nil {
            let panel = Self.makePanel(for: primary)
            panel.contentView?.addSubview(makeLauncherLayer(for: primary))
            panels.append(panel)
            reloadGrid()
            layoutView?.layoutSubtreeIfNeeded()   // §9.16：首帧布局也藏进不可见期（淡入首帧不再现排）
            lap("panel + grid built (first)")
        } else {
            reloadGrid()
            layoutView?.layoutSubtreeIfNeeded()   // §9.16：复用路同样先布局再上屏
            lap("reloadGrid diff (reuse)")
        }
        lap("reloadGrid done")

        // 索引：异步重扫刷新（差量复用 ~20ms，中途微 hitch 可接受）
        AppIndex.load { [weak self] in
            self?.reloadGrid()
            if CommandLine.arguments.contains("--open-probe") {
                print("[open] rescan done → reloadGrid at +\(String(format: "%.0f", (CACurrentMediaTime() - t0) * 1000))ms")
            }
        }
        lap("rescan scheduled")

        // 过渡效果（tech-design §8.2）：整层 alpha 淡入之外的效果层
        if let container = primaryContainer, let layout = layoutView {
            let effect = SettingsCenter.shared.schema.transitionEffect
            lastEffect = effect
            TransitionEffects.show(effect, container: container, cells: layout.visibleCells)
        }
        lap("transition effect applied")

        panels.forEach { $0.alphaValue = 0 }
        panels.forEach { $0.orderFrontRegardless() }
        NSApp.activate(ignoringOtherApps: true)
        panels.last?.makeKey()
        lap("panel ordered front")
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Const.fadeIn
            panels.forEach { $0.animator().alphaValue = 1 }
        }
        installMonitors()
        lap("fade started")

        // 搜索框聚焦（等面板成为 key window）
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.searchField?.window?.makeFirstResponder(self?.searchField)
        }
    }

    /// 收起启动台，回到收拢态（桌面保持收拢，入口仍是 Dock 图标）。
    /// §9.16：面板/网格常驻复用——只淡出 + orderOut，不销毁 panel/layoutView/
    /// backdrop/searchField（190 格重建 ~770ms 是呼出卡顿主因）；查询态清空，
    /// 下次呼出差量 reloadGrid（~23ms）即出。
    func dismiss() {
        guard isVisible else { return }
        isVisible = false
        NotificationCenter.default.post(name: Self.visibilityDidChangeNotification, object: nil)   // §9.8 即时遮挡重算
        removeMonitors()
        UsageStore.flush()   // 常用度统计落盘（tech-design §8.4：不阻塞退出路径）

        let closing = panels
        let container = primaryContainer
        let cells = layoutView?.visibleCells ?? []
        let effect = SettingsCenter.shared.schema.transitionEffect
        query = ""
        searchField?.stringValue = ""
        closeFolderOverlay()
        // 过渡退场（Blinds 上滑 / Hush 收缩；Veil/Zoom 由整层 alpha 淡出承担）
        if let container {
            TransitionEffects.hide(effect, container: container, cells: cells)
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Const.fadeOut
            closing.forEach { $0.animator().alphaValue = 0 }
        }, completionHandler: {
            closing.forEach { $0.orderOut(nil) }
        })
    }

    func dismissIfVisible() {
        guard isVisible else { return }
        dismiss()
    }

    /// 右键菜单「从启动台隐藏」（列表在设置 → 内容里恢复）
    func hide(entry: Entry) {
        SettingsCenter.shared.addHidden(key: entry.hiddenKey)
        reloadGrid()
    }

    /// 设置面板「重新扫描」/「恢复隐藏条目」调用的公开刷新入口
    func reloadGridPublic() {
        reloadGrid()
    }

    // MARK: - 私有实现

    private func installMonitors() {
        // Esc：先关文件夹面板 → 清搜索词 → 收起；方向键移动选中项
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible else { return event }
            switch event.keyCode {
            case Const.escKeyCode:
                if self.folderOverlay != nil {
                    self.closeFolderOverlay()
                } else if let field = self.searchField, !field.stringValue.isEmpty {
                    field.stringValue = ""
                    self.query = ""
                    self.reloadGrid()
                } else {
                    self.dismiss()
                }
                return nil
            case Const.leftKeyCode:
                self.layoutView?.moveSelection(dx: -1, dy: 0); return nil
            case Const.rightKeyCode:
                self.layoutView?.moveSelection(dx: 1, dy: 0); return nil
            case Const.upKeyCode:
                self.layoutView?.moveSelection(dx: 0, dy: -1); return nil
            case Const.downKeyCode:
                self.layoutView?.moveSelection(dx: 0, dy: 1); return nil
            default:
                return event
            }
        }
        // 失焦即收：启动台失去焦点回到收拢态
        blurObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.dismissIfVisible()
        }
    }

    private func removeMonitors() {
        if let monitor = keyMonitor { NSEvent.removeMonitor(monitor) }
        keyMonitor = nil
        if let observer = blurObserver { NotificationCenter.default.removeObserver(observer) }
        blurObserver = nil
    }

    /// 「显示模式 + 隐藏列表 + 当前搜索词」过滤后的条目（reloadGrid 与布局切换共用）
    private func currentEntries() -> [Entry] {
        let hidden = Set(SettingsCenter.shared.hiddenKeys)
        let visible = AppIndex.entries
            .filter { !hidden.contains($0.hiddenKey) }
        let modeFiltered = SettingsCenter.shared.filter(entries: visible)
        return query.isEmpty ? modeFiltered : SearchEngine.filter(modeFiltered, query: query)
    }

    private func reloadGrid() {
        let probe = CommandLine.arguments.contains("--open-probe")
        let t0 = probe ? CACurrentMediaTime() : 0
        func lap(_ tag: String, _ n: Int = 0) {
            if probe { print("[open]   \(tag) +\(String(format: "%.1f", (CACurrentMediaTime() - t0) * 1000))ms\(n > 0 ? " n=\(n)" : "")") }
        }
        replaceLayoutIfNeeded()
        lap("replaceLayout")
        let entries = currentEntries()
        lap("currentEntries", entries.count)
        layoutView?.update(entries: entries)
        lap("update(entries)")
        layoutView?.needsLayout = true
        // 星球布局搜索时保持：球体把最佳匹配转到正面（tech-design §8.1 招牌交互）
        if !query.isEmpty, let sphere = layoutView as? SphereView, !entries.isEmpty {
            sphere.focus(index: 0)
        }
        backdrop?.refresh()
        lap("backdrop refresh")
    }

    // MARK: 布局工厂与切换（tech-design §8.1）

    /// 需要时重建布局（tech-design §8.1）：
    /// 搜索中 → 网格/蜂窝/圆盘切搁架（星球保持并聚焦最佳匹配）；非搜索 → 与设置一致
    private func replaceLayoutIfNeeded() {
        let schema = SettingsCenter.shared.schema
        if !query.isEmpty {
            if currentLayoutMode != .shelf && currentLayoutMode != .sphere {
                replaceLayout(.shelf)
            }
            return
        }
        if currentLayoutMode != schema.layoutMode {
            replaceLayout(schema.layoutMode)
        }
    }

    /// 当前布局对应的设置项（判断设置变更是否需要重建）
    private var currentLayoutMode: LayoutModeOption = .grid

    private func replaceLayout(_ mode: LayoutModeOption) {
        guard let container = primaryContainer else { return }
        currentLayoutMode = mode
        layoutView?.removeFromSuperview()
        let view = Self.makeLayout(mode, frame: layoutFrame)
        container.addSubview(view)
        layoutView = view
        view.update(entries: currentEntries())
    }

    private static func makeLayout(_ mode: LayoutModeOption, frame: NSRect) -> LauncherLayout {
        // 回调统一挂到 PanelController 单例（单例常驻，无需弱捕获）
        func wire(_ view: LauncherLayout) {
            view.onActivate = { entry in
                PanelController.shared.activate(entry: entry)
            }
            if let grid = view as? GridView {
                grid.onOrderChanged = {
                    AppIndex.recompose()   // 排序写盘后即时重组，不等下次呼出重扫
                    PanelController.shared.reloadGridPublic()
                }
                grid.onMerge = { dragged, target in
                    PanelController.shared.merge(dragged, into: target)
                }
                grid.onDraggedOutside = { entry in
                    PanelController.shared.removeFromFolder(entry)
                }
            }
        }
        let view: LauncherLayout
        switch mode {
        case .grid:
            let grid = GridView(frame: frame)
            wire(grid)
            view = grid
        case .honeycomb:
            let honey = HoneycombView(frame: frame)
            wire(honey)
            view = honey
        case .ring:
            let ring = RingView(frame: frame)
            wire(ring)
            view = ring
        case .shelf:
            let shelf = ShelfView(frame: frame)
            wire(shelf)
            view = shelf
        case .sphere:
            let sphere = SphereView(frame: frame)
            wire(sphere)
            view = sphere
        }
        view.autoresizingMask = [.width, .height]
        return view
    }

    private static func screenContainingMouse() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
    }

    private func makeLauncherLayer(for screen: NSScreen) -> NSView {
        let container = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        container.autoresizingMask = [.width, .height]
        container.wantsLayer = true
        primaryContainer = container

        // 背景：壁纸快照 + 大半径高斯模糊（对齐原生 Launchpad 观感，tech-design 视觉规格）
        let backdrop = LauncherBackdropView(frame: NSRect(origin: .zero, size: screen.frame.size))
        backdrop.autoresizingMask = [.width, .height]
        backdrop.load(for: screen)
        container.addSubview(backdrop)
        self.backdrop = backdrop

        // 搜索框（顶部居中，紧凑尺寸对齐原生）
        let field = NSTextField()
        field.placeholderString = "搜索"
        field.font = .systemFont(ofSize: 13)
        field.alignment = .center
        field.bezelStyle = .roundedBezel
        field.focusRingType = .none
        field.delegate = self
        field.target = self
        field.action = #selector(activateSelected)
        field.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(field)

        // 排列布局（占满搜索框以下区域；页点画在网格底部，程序坞在面板层之上保持清晰）
        layoutFrame = NSRect(x: 0, y: Const.gridTopOffset, width: screen.frame.width, height: screen.frame.height - Const.gridTopOffset)
        currentLayoutMode = SettingsCenter.shared.schema.layoutMode
        let view = Self.makeLayout(currentLayoutMode, frame: layoutFrame)
        container.addSubview(view)
        layoutView = view
        searchField = field

        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: container.topAnchor, constant: 24),
            field.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            field.widthAnchor.constraint(equalToConstant: Const.searchWidth),
            field.heightAnchor.constraint(equalToConstant: 28),
        ])
        return container
    }

    // MARK: 搜索与启动

    func controlTextDidChange(_ obj: Notification) {
        query = searchField?.stringValue ?? ""
        reloadGrid()
    }

    /// 文件夹重命名结束（PRD §4.1：展开面板点标题编辑）
    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, field !== searchField,
              let overlay = folderOverlay else { return }
        overlay.finishTitleEditing()
        reloadGrid()
    }

    @objc private func activateSelected() {
        layoutView?.activateSelected()
    }

    /// 点击图标 / 回车：文件夹展开面板，其余启动（启动后回 tidy 态）
    private func activate(entry: Entry) {
        if entry.kind == .folder {
            showFolderOverlay(entry)
            return
        }
        UsageStore.increment(key: entry.hiddenKey)
        NSWorkspace.shared.open(entry.path)
        dismiss()
    }

    // MARK: 文件夹展开面板（tech-design §8.3）

    private func showFolderOverlay(_ folder: Entry) {
        guard folderOverlay == nil, folder.folderID != nil,
              let contentView = primaryContainer?.superview else { return }
        let overlay = FolderOverlayView(folderEntry: folder, frame: contentView.bounds)
        overlay.autoresizingMask = [.width, .height]
        overlay.onOutsideClick = { [weak self] in self?.closeFolderOverlay() }
        contentView.addSubview(overlay)
        folderOverlay = overlay
    }

    private func closeFolderOverlay() {
        folderOverlay?.removeFromSuperview()
        folderOverlay = nil
    }

    /// 拖拽建组/入夹（Grid 回调；PRD §4.1）
    func merge(_ dragged: Entry, into target: Entry) {
        if target.kind == .folder, let id = target.folderID {
            FolderStore.add(entry: dragged, to: id)
        } else if dragged.kind == .folder, let id = dragged.folderID {
            // 拖文件夹到普通图标 = 把图标收进文件夹
            FolderStore.add(entry: target, to: id)
        } else {
            _ = FolderStore.create(name: target.name, members: [dragged, target])
        }
        AppIndex.recompose()
        reloadGrid()
    }

    /// 文件夹面板内把成员拖出（PRD §4.1：拖出即移出，文件夹变空自动解散）
    func removeFromFolder(_ entry: Entry) {
        guard let overlay = folderOverlay, let id = overlay.folderEntry.folderID else { return }
        FolderStore.remove(memberKey: entry.hiddenKey, from: id)
        closeFolderOverlay()
        reloadGrid()
    }

    private static func makePanel(for screen: NSScreen) -> NSPanel {
        let panel = LauncherPanel(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // 层级对齐系统 Launchpad：普通窗口(0)之上、程序坞(约20)之下
        // → 程序坞保持清晰可见，普通窗口被毛玻璃盖住；不进 Cmd+Tab；全屏应用之上也能显示
        panel.level = NSWindow.Level(rawValue: 10)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.titleVisibility = .hidden

        let veil = VeilView(frame: NSRect(origin: .zero, size: screen.frame.size))
        veil.material = .underWindowBackground
        veil.blendingMode = .behindWindow
        veil.state = .active
        veil.autoresizingMask = [.width, .height]
        panel.contentView = veil
        return panel
    }
}

/// 启动台的毛玻璃底视图。点击空白处（没落在网格/搜索框上）收起。
final class VeilView: NSVisualEffectView {
    override func mouseDown(with event: NSEvent) {
        PanelController.shared.dismiss()
    }
}

/// 文件夹展开面板（PRD §4.1）：全屏透明点击层 + 居中毛玻璃小面板。
/// 标题可点击重命名；成员用内嵌 GridView（复用分页/拖拽/右键全部行为）。
final class FolderOverlayView: NSView {

    let folderEntry: Entry
    var onOutsideClick: (() -> Void)?

    private let panel = NSVisualEffectView(frame: .zero)
    private var membersGrid: GridView?
    private let titleLabel = NSTextField(labelWithString: "")

    init(folderEntry: Entry, frame: NSRect) {
        self.folderEntry = folderEntry
        super.init(frame: frame)
        wantsLayer = true

        // 全屏点击层（点外部收起）
        let catcher = ClickCatcherView(frame: bounds)
        catcher.autoresizingMask = [.width, .height]
        catcher.onTap = { [weak self] in self?.onOutsideClick?() }
        addSubview(catcher)

        // 居中毛玻璃面板
        let size = PanelController.Const.folderPanelSize
        panel.frame = NSRect(
            x: (frame.width - size.width) / 2,
            y: (frame.height - size.height) / 2,
            width: size.width, height: size.height
        )
        panel.material = .popover
        panel.blendingMode = .withinWindow
        panel.state = .active
        panel.wantsLayer = true
        panel.layer?.cornerRadius = 20
        panel.autoresizingMask = []
        addSubview(panel)

        // 标题（点击进入编辑态重命名）
        titleLabel.stringValue = folderEntry.name
        titleLabel.font = .systemFont(ofSize: 17, weight: .medium)
        titleLabel.alignment = .center
        titleLabel.isEditable = false
        titleLabel.isBezeled = false
        titleLabel.isBordered = false
        titleLabel.drawsBackground = false
        titleLabel.focusRingType = .none
        titleLabel.delegate = PanelController.shared
        titleLabel.frame = NSRect(x: 0, y: size.height - 52, width: size.width, height: 28)
        titleLabel.autoresizingMask = [.width]
        panel.addSubview(titleLabel)

        // 成员网格：内嵌 GridView 复用分页/拖拽/右键
        let hidden = Set(SettingsCenter.shared.hiddenKeys)
        let members = (FolderStore.folders[folderEntry.folderID ?? ""]?.memberKeys ?? [])
            .compactMap { key in AppIndex.rawEntries.first { $0.hiddenKey == key } }
            .filter { !hidden.contains($0.hiddenKey) }
        let grid = GridView(frame: NSRect(x: 0, y: 0, width: size.width, height: size.height - 52))
        grid.autoresizingMask = [.width, .height]
        grid.onActivate = { entry in
            // 文件夹里不会再有文件夹（一层嵌套），直接启动
            UsageStore.increment(key: entry.hiddenKey)
            NSWorkspace.shared.open(entry.path)
            PanelController.shared.dismiss()
        }
        grid.onOrderChanged = { [weak self] in
            // 成员排序写回文件夹定义（entryOrder 里交换 folder 成员 key）
            self?.syncMemberOrder()
        }
        grid.onDraggedOutside = { entry in
            PanelController.shared.removeFromFolder(entry)
        }
        grid.update(entries: members)
        panel.addSubview(grid)
        membersGrid = grid
    }

    required init?(coder: NSCoder) { fatalError("不支持从 nib 创建") }

    /// 成员面板内排序 → 写回 FolderStore.memberKeys（保持文件夹数据自洽）
    private func syncMemberOrder() {
        guard let id = folderEntry.folderID, var folder = FolderStore.folders[id],
              let grid = membersGrid else { return }
        folder.memberKeys = grid.entries.map { $0.hiddenKey }
        FolderStore.folders[id] = folder
        PanelController.shared.reloadGridPublic()
    }

    /// 重命名保存并退出编辑态（Panel.controlTextDidEndEditing 调用）
    func finishTitleEditing() {
        titleLabel.isEditable = false
        titleLabel.isSelectable = false
        let name = titleLabel.stringValue
        if let id = folderEntry.folderID {
            FolderStore.rename(id: id, name: name)
            titleLabel.stringValue = FolderStore.folders[id]?.name ?? name
        }
        window?.makeFirstResponder(self)
    }

    /// 标题点击 → 进入编辑态（PRD §4.1：点标题重命名）
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if NSPointInRect(p, convert(titleLabel.frame, from: titleLabel.superview)) {
            beginTitleEditing()
        }
    }

    private func beginTitleEditing() {
        titleLabel.isEditable = true
        titleLabel.isSelectable = true
        window?.makeFirstResponder(titleLabel)
        titleLabel.selectText(nil)
    }
}

/// 全屏点击层：点面板外收起文件夹
private final class ClickCatcherView: NSView {
    var onTap: (() -> Void)?
    override func mouseDown(with event: NSEvent) { onTap?() }
}

/// 启动台背景：壁纸快照 → 降采样 → 大半径高斯模糊 → 轻压暗（对齐原生 Launchpad「模糊壁纸」观感）。
/// 模糊档位与压暗深度来自设置（PRD §7.3），设置变更即时重渲染。图片未就绪时底下有 VeilView 兜底。
final class LauncherBackdropView: NSView {

    private var pressPoint: NSPoint?
    private var didDrag = false
    private var lastSource: CGImage?
    private var blurredCache: CGImage?
    private var blurredCacheKey: (source: CGImage, radius: Double, dim: Double)?
    private var isRendering = false

    /// 主线程调用
    func load(for screen: NSScreen) {
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.05, alpha: 1).cgColor
        // 先显示最近一次壁纸缓存（毫秒级），消除呼出黑屏等待
        if let cached = WallpaperProvider.cachedImage(for: screen) {
            lastSource = cached
            renderBlurred(cached)
        } else {
            // §9.20 M2：缓存缺失（首次呼出/截屏权限后到）才后台补截——壁纸刷新已事件化
            // （换壁纸通知 + 动态壁纸轮询），缓存常新，呼出路径不再每次全屏重截
            WallpaperProvider.image(for: screen) { [weak self] img in
                guard let self, self.window != nil, let img else { return }
                self.lastSource = img
                self.renderBlurred(img)
            }
        }
    }

    /// 设置变更后重渲染（用最近一次壁纸快照）
    func refresh() {
        if let lastSource { renderBlurred(lastSource) }
    }

    /// 模糊在后台线程渲染（主线程只贴图）：呼出瞬间不再阻塞主线程（M3 反馈"打开不流畅"）
    private func renderBlurred(_ image: CGImage) {
        let s = SettingsCenter.shared.schema
        if let cached = blurredCache, let key = blurredCacheKey,
           key.source == image, key.radius == s.backgroundBlur.radius, key.dim == s.backgroundDim {
            applyBlurred(cached)
            return
        }
        guard !isRendering else { return }
        isRendering = true
        DispatchQueue.global(qos: .userInitiated).async {
            let out = Self.gaussianBlurred(image, radius: s.backgroundBlur.radius, dim: s.backgroundDim)
            DispatchQueue.main.async {
                self.isRendering = false
                guard let out else { return }
                self.blurredCache = out
                self.blurredCacheKey = (image, s.backgroundBlur.radius, s.backgroundDim)
                self.applyBlurred(out)
            }
        }
    }

    private func applyBlurred(_ image: CGImage) {
        layer?.contents = image
        layer?.contentsGravity = .resizeAspectFill
        if let scale = window?.screen?.backingScaleFactor {
            layer?.contentsScale = scale
        }
        layer?.backgroundColor = nil
    }

    /// 先缩小到 ~640px 宽再模糊：小图小半径 ≈ 原图大半径，毫秒级完成；
    /// clampedToExtent 防模糊后边缘发虚；最后按设置叠黑压暗保证文字可读。
    /// CIContext 复用单例（创建成本高，M3 反馈呼出卡顿的帮凶之一）。
    private static let ciContext = CIContext()

    private static func gaussianBlurred(_ image: CGImage, radius: Double, dim: Double) -> CGImage? {
        let targetW = 640
        let scaleX = Double(targetW) / Double(image.width)
        let scaleY = scaleX
        let ci = CIImage(cgImage: image).transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        let extent = ci.extent
        guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
        filter.setValue(ci.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(radius, forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage?.cropped(to: extent) else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let rendered = Self.ciContext.createCGImage(output, from: extent) else { return nil }
        let w = rendered.width, h = rendered.height
        guard let g = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                space: colorSpace,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        g.draw(rendered, in: CGRect(x: 0, y: 0, width: w, height: h))
        g.setFillColor(CGColor(gray: 0, alpha: dim))
        g.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return g.makeImage()
    }

    // 顶部空白条（搜索框两侧）的点击：与网格一致，松手才算点击
    override func mouseDown(with event: NSEvent) {
        pressPoint = convert(event.locationInWindow, from: nil)
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        if pressPoint != nil, abs(event.deltaX) > 10 { didDrag = true }
    }

    override func mouseUp(with event: NSEvent) {
        guard !didDrag else { return }
        PanelController.shared.dismiss()
        pressPoint = nil
    }
}

/// 无边框面板默认不能成为 key window → 搜索框永远拿不到键盘焦点、打字无效
/// （Esc/方向键能用的假象来自事件监听器，不走焦点链）。必须显式放开。
final class LauncherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}
