import AppKit
import QuickLookThumbnailing

// MARK: - 启动台网格（M1）
// 经典 Grid 排列 + Launchpad 式分页：整页放不下的条目进下一页，底部圆点可点击切换，
// 触控板横扫 / 滚轮翻页，方向键跨页移动选中。LayoutEngine 协议在 M2 抽象出多布局时引入。

/// 分页网格视图：flipped 坐标，铺满父容器（搜索框以下的全部区域）。
final class GridView: NSView {

    private(set) var entries: [Entry] = []
    private var cells: [GridCell] = []
    private(set) var pageIndex = 0
    private(set) var selectedIndex: Int?
    private var scrollAccum: CGFloat = 0
    private var dotsContainer: NSView?
    private var dotViews: [DotView] = []

    /// 点击/回车激活一个条目
    var onActivate: ((Entry) -> Void)?

    enum Const {
        // 每页固定 5 行 × 7 列，对齐原生启动台默认密度（tech-design「启动台视觉规格」）
        static let columns = 7
        static let rows = 5
        // 图标大小来自设置（小 96 / 中 112 / 大 128，PRD §7.3）；格子尺寸随档位推导
        static var iconSize: CGFloat { SettingsCenter.shared.schema.iconSize.pt }
        static var cellWidth: CGFloat { iconSize + 78 }
        static var cellHeight: CGFloat { iconSize + 88 }
        static let minGapX: CGFloat = 20
        static let minGapY: CGFloat = 16
        static let maxGapX: CGFloat = 66    // 原生列 pitch ≈253pt（190+66），留白向中心收拢
        static let maxGapY: CGFloat = 44    // 原生行间距 ≈44pt
        static let padding: CGFloat = 30
        static let dotSize: CGFloat = 8          // 页点可视直径
        static let dotHitSize: CGFloat = 16      // 页点命中区（太小点不中，M1 实测）
        static let dotPitch: CGFloat = 22        // 页点间距
        static let dotsBottomMargin: CGFloat = 24
        static let trackpadThreshold: CGFloat = 40   // 触控板精确 delta 的翻页阈值
        static let wheelThreshold: CGFloat = 5       // 普通鼠标滚轮一格 delta 很小，一格 = 翻一页
        static let dragThreshold: CGFloat = 40
        static let flipDuration: TimeInterval = 0.3
        static let flipOffset: CGFloat = 60      // 新页滑入位移
    }

    var itemCount: Int { entries.count }

    // MARK: 分页几何

    var columnCount: Int {
        // 屏幕放不下最小间距时按容量收缩（正常屏幕恒为 7）
        max(1, min(Const.columns, Int((bounds.width - 2 * Const.padding + Const.minGapX) / (Const.cellWidth + Const.minGapX))))
    }

    var rowCount: Int {
        max(1, min(Const.rows, Int((bounds.height - 2 * Const.padding + Const.minGapY) / (Const.cellHeight + Const.minGapY))))
    }

    var pageCapacity: Int { columnCount * rowCount }

    var pageCount: Int { max(1, (entries.count + pageCapacity - 1) / pageCapacity) }

    // MARK: 数据与布局

    func update(entries newEntries: [Entry]) {
        entries = newEntries
        cells.forEach { $0.removeFromSuperview() }
        cells = entries.map { GridCell(entry: $0, target: self) }
        cells.forEach { addSubview($0) }
        pageIndex = min(pageIndex, pageCount - 1)
        selectedIndex = entries.isEmpty ? nil : pageIndex * pageCapacity
        rebuildDots()
        refreshAll()
        needsLayout = true
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        layoutCells()
        layoutDots()
    }

    private func layoutCells() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let cols = columnCount
        let capacity = pageCapacity

        // 间距在允许范围内均匀取值，整块网格水平/垂直居中（对齐原生启动台的分布）
        let colsSpan = CGFloat(cols) * Const.cellWidth + CGFloat(cols - 1) * Const.minGapX
        let gapX = min(Const.maxGapX, max(Const.minGapX, (bounds.width - 2 * Const.padding - colsSpan) / CGFloat(max(1, cols - 1))))
        let rowsSpan = CGFloat(rowCount) * Const.cellHeight + CGFloat(rowCount - 1) * Const.minGapY
        let gapY = min(Const.maxGapY, max(Const.minGapY, (bounds.height - 2 * Const.padding - rowsSpan) / CGFloat(max(1, rowCount - 1))))
        let gridWidth = CGFloat(cols) * Const.cellWidth + CGFloat(cols - 1) * gapX
        let gridHeight = CGFloat(rowCount) * Const.cellHeight + CGFloat(rowCount - 1) * gapY
        let startX = (bounds.width - gridWidth) / 2
        let startY = max(Const.padding, (bounds.height - gridHeight) / 2)

        for (i, cell) in cells.enumerated() {
            let page = i / capacity
            let inPage = i % capacity
            let x = startX + CGFloat(inPage % cols) * (Const.cellWidth + gapX)
            let y = startY + CGFloat(inPage / cols) * (Const.cellHeight + gapY)
            cell.frame = NSRect(x: x, y: y, width: Const.cellWidth, height: Const.cellHeight)
            cell.isHidden = page != pageIndex
        }
    }

    // MARK: 翻页

    func flipPage(_ delta: Int) {
        setPage(pageIndex + delta, direction: delta)
    }

    /// 换页统一入口：落定状态 + 新页滑入淡入动画（连续翻页不叠加，先复位再重放）
    func setPage(_ page: Int, direction: Int? = nil, animated: Bool = true) {
        let target = max(0, min(pageCount - 1, page))
        guard target != pageIndex else { return }
        let old = pageIndex
        pageIndex = target
        // 选中项若不在新页，跳到新页第一格
        if let idx = selectedIndex {
            let pageStart = pageIndex * pageCapacity
            let pageEnd = min(entries.count, pageStart + pageCapacity)
            if !(pageStart..<pageEnd).contains(idx) {
                selectedIndex = min(pageStart, entries.count - 1)
            }
        }
        applyPageStates()
        for (i, dot) in dotViews.enumerated() { dot.setActive(i == pageIndex) }
        guard animated, !cells.isEmpty else { return }
        let dir = direction ?? (target > old ? 1 : -1)
        animateIncomingPage(direction: dir)
    }

    private func applyPageStates() {
        let capacity = pageCapacity
        for (i, cell) in cells.enumerated() {
            cell.isHidden = i / capacity != pageIndex
            cell.setSelected(i == selectedIndex)
        }
    }

    /// 新页格子从拖动方向一侧滑入 + 淡入（对齐原生启动台的方向感）
    private func animateIncomingPage(direction: Int) {
        let incoming = cells.filter { !$0.isHidden }
        guard !incoming.isEmpty else { return }
        let offset: CGFloat = direction > 0 ? Const.flipOffset : -Const.flipOffset
        var finals: [(cell: GridCell, origin: NSPoint)] = []
        for cell in incoming {
            finals.append((cell, cell.frame.origin))
            cell.frame = NSRect(
                x: cell.frame.origin.x + offset,
                y: cell.frame.origin.y,
                width: cell.frame.width, height: cell.frame.height
            )
            cell.alphaValue = 0
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Const.flipDuration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for (cell, origin) in finals {
                cell.animator().alphaValue = 1
                cell.animator().setFrameOrigin(origin)
            }
        }
    }

    override func scrollWheel(with event: NSEvent) {
        // 触控板横扫优先；普通滚轮（非精确 delta）一格就翻一页
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        let delta = abs(dx) > abs(dy) ? dx : dy
        let threshold = event.hasPreciseScrollingDeltas ? Const.trackpadThreshold : Const.wheelThreshold
        scrollAccum += delta
        if scrollAccum < -threshold {
            scrollAccum = 0
            setPage(pageIndex + 1, direction: 1)
        } else if scrollAccum > threshold {
            scrollAccum = 0
            setPage(pageIndex - 1, direction: -1)
        }
    }

    // MARK: 选中与键盘导航（跨页）

    func moveSelection(dx: Int, dy: Int) {
        guard !entries.isEmpty else { return }
        let cols = columnCount
        let cur = selectedIndex ?? pageIndex * pageCapacity
        let col = max(0, min(cols - 1, cur % cols + dx))
        let row = max(0, cur / cols + dy)
        var newIdx = row * cols + col
        if newIdx >= entries.count { newIdx = entries.count - 1 }
        selectedIndex = newIdx
        let targetPage = newIdx / pageCapacity
        if targetPage != pageIndex {
            // setSelected 已指向新页条目，setPage 的选中修正不会覆盖它
            setPage(targetPage, direction: targetPage > pageIndex ? 1 : -1)
        } else {
            refreshAll()
        }
    }

    private func refreshAll() {
        applyPageStates()
        for (i, dot) in dotViews.enumerated() {
            dot.setActive(i == pageIndex)
        }
    }

    func activateSelected() {
        guard let idx = selectedIndex, idx < entries.count else { return }
        onActivate?(entries[idx])
    }

    // MARK: 页点

    private func rebuildDots() {
        dotsContainer?.removeFromSuperview()
        dotViews = []
        guard pageCount > 1 else { dotsContainer = nil; return }
        let container = NSView(frame: .zero)
        container.autoresizingMask = []
        for p in 0..<pageCount {
            let dot = DotView(centerX: CGFloat(p) * Const.dotPitch + Const.dotHitSize / 2)
            dot.onTap = { [weak self] in self?.goToPage(p) }
            container.addSubview(dot)
            dotViews.append(dot)
        }
        addSubview(container)
        dotsContainer = container
        layoutDots()
    }

    private func layoutDots() {
        guard let container = dotsContainer else { return }
        let width = CGFloat(pageCount - 1) * Const.dotPitch + Const.dotHitSize
        container.frame = NSRect(
            x: (bounds.width - width) / 2,
            y: bounds.height - Const.dotsBottomMargin - Const.dotHitSize,
            width: width, height: Const.dotHitSize
        )
    }

    private func goToPage(_ page: Int) {
        let delta = page - pageIndex
        if delta != 0 { flipPage(delta) }
    }

    // MARK: 鼠标：按住拖动翻页、松手才算点击（对齐原生启动台）
    // 教训（tech-design 交互条目）：mouseDown 立即启动/收起会让拖动手势永远无法开始。

    private var pressEntry: Entry?
    private var dragAccum: CGFloat = 0
    private var didDrag = false

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        pressEntry = cellEntry(at: p)
        dragAccum = 0
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        dragAccum += event.deltaX
        if abs(dragAccum) > Const.dragThreshold {
            didDrag = true
            flipPage(dragAccum < 0 ? 1 : -1)
            dragAccum = 0
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard !didDrag else { return }
        if let entry = pressEntry {
            onActivate?(entry)
        } else {
            PanelController.shared.dismiss()   // 空白处点击 = 收起
        }
        pressEntry = nil
    }

    /// 命中测试：点落在哪个未隐藏格子上（格子间无重叠，直接按 frame 判断）
    private func cellEntry(at p: NSPoint) -> Entry? {
        cells.first { !$0.isHidden && NSPointInRect(p, $0.frame) }?.entry
    }
}

/// 页面指示圆点：16pt 命中区 + 8pt 可视圆点（8pt 命中区实测点不中）
final class DotView: NSView {

    var onTap: (() -> Void)?
    private let dot = CALayer()

    init(centerX: CGFloat) {
        let hit = GridView.Const.dotHitSize
        super.init(frame: NSRect(x: centerX - hit / 2, y: 0, width: hit, height: hit))
        wantsLayer = true
        let visual = GridView.Const.dotSize
        dot.frame = NSRect(x: (hit - visual) / 2, y: (hit - visual) / 2, width: visual, height: visual)
        dot.cornerRadius = visual / 2
        layer?.addSublayer(dot)
        setActive(false)
    }

    required init?(coder: NSCoder) { fatalError("不支持从 nib 创建") }

    func setActive(_ active: Bool) {
        dot.backgroundColor = NSColor.white.withAlphaComponent(active ? 0.9 : 0.35).cgColor
    }

    override func mouseDown(with event: NSEvent) {
        onTap?()
    }
}

/// 单个格子：图标在上、名称在图标正下方（flipped 坐标）。
/// 左键按下/拖动/松手由 GridView 统一处理（支持拖动翻页）；右键菜单在这里。
final class GridCell: NSView {

    let entry: Entry
    private weak var grid: GridView?
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")

    init(entry: Entry, target: GridView) {
        self.entry = entry
        self.grid = target
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12

        iconView.frame = NSRect(
            x: (GridView.Const.cellWidth - GridView.Const.iconSize) / 2,
            y: 10, width: GridView.Const.iconSize, height: GridView.Const.iconSize
        )
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.image = entry.icon
        addSubview(iconView)

        label.frame = NSRect(
            x: 0, y: 10 + GridView.Const.iconSize + 6,
            width: GridView.Const.cellWidth, height: 44
        )
        label.stringValue = entry.name
        label.font = .systemFont(ofSize: 13)
        label.textColor = .white
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 2
        label.alignment = .center
        label.cell?.truncatesLastVisibleLine = true
        // 亮色模糊壁纸上的可读性：轻投影（对齐原生启动台的文字描边感）
        label.wantsLayer = true
        label.layer?.shadowColor = NSColor.black.cgColor
        label.layer?.shadowOpacity = 0.55
        label.layer?.shadowRadius = 2
        label.layer?.shadowOffset = NSSize(width: 0, height: -1)
        addSubview(label)

        upgradeThumbnailIfNeeded()
    }

    required init?(coder: NSCoder) { fatalError("不支持从 nib 创建") }

    override var isFlipped: Bool { true }

    func setSelected(_ selected: Bool) {
        layer?.backgroundColor = selected
            ? NSColor.white.withAlphaComponent(0.22).cgColor
            : NSColor.clear.cgColor
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        menu.addItem(withTitle: "在 Finder 中显示", action: #selector(revealInFinder), keyEquivalent: "")
        menu.addItem(withTitle: "从启动台隐藏", action: #selector(hideFromLauncher), keyEquivalent: "")
        menu.items.forEach { $0.target = self }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func revealInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([entry.path])
    }

    @objc private func hideFromLauncher() {
        PanelController.shared.hide(entry: entry)
    }

    /// 桌面文件用 QuickLook 缩略图升级占位图标（图片/视频等有缩略图的文件类型）
    private func upgradeThumbnailIfNeeded() {
        guard entry.kind == .desktopFile else { return }
        let request = QLThumbnailGenerator.Request(
            fileAt: entry.path,
            size: CGSize(width: 128, height: 128),
            scale: 2,
            representationTypes: .thumbnail
        )
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] rep, _ in
            guard let rep else { return }
            DispatchQueue.main.async {
                self?.iconView.image = rep.nsImage
            }
        }
    }
}
