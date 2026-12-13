import AppKit
import QuickLookThumbnailing

// MARK: - 启动台布局（M1 Grid + M3 排列扩展，tech-design §8.1）
// LauncherLayout 协议统一 Panel 对布局的访问；Grid 是基准实现（对齐原生启动台，
// 含分页/翻页/拖拽排序/文件夹成组），Honeycomb/Ring/Shelf 共享 GridCell，
// 排列由常用度/几何决定，不开放手动排序（PRD §4.1）。

protocol LauncherLayout: NSView {
    /// 布局语境（tech-design §8.7）：启动台面板 / 桌面钉选层（M4）
    var context: LayoutContext { get set }
    /// 布局度量（tech-design §8.7）：桌面层注入小图标 + 单屏；默认跟随启动台设置
    var metrics: LayoutMetrics { get set }
    func update(entries: [Entry])
    var onActivate: ((Entry) -> Void)? { get set }
    var itemCount: Int { get }
    var pageCount: Int { get }
    var pageIndex: Int { get }
    /// 当前可见 cell（过渡效果动画用，tech-design §8.2）
    var visibleCells: [NSView] { get }
    func activateSelected()
    func moveSelection(dx: Int, dy: Int)
    func flipPage(_ delta: Int)
}

extension LauncherLayout {
    // 非分页布局的默认语义
    var pageCount: Int { 1 }
    var pageIndex: Int { 0 }
    func flipPage(_ delta: Int) {}
}

// MARK: - 布局语境与度量（M4，tech-design §8.7：排列两端共用，桌面层注入桌面度量）

/// 布局语境：启动台面板 / 桌面钉选层
enum LayoutContext { case launcher, desktop }

/// 布局度量：iconSize 为 nil = 跟随启动台图标档位（GridView.Const 动态读取）；
/// 桌面层注入固定小图标 + 单屏不翻页（tech-design §8.6/§8.7）
struct LayoutMetrics {
    var iconSize: CGFloat?
    var pagingEnabled: Bool = true
    /// 桌面层名称标签开关（desktopShelfLabels）；nil = 启动台默认显示
    var showLabels: Bool?

    static let launcher = LayoutMetrics(iconSize: nil)
    /// 桌面层度量（M4.3 起与启动台完全同款：翻页开启、图标全尺寸、名称默认显示——用户决策"交互与视觉对齐"）。
    /// 跳舞呈现传 paging: false（tech-design §9.4）：单页容纳全部条目、圆点自动消失，
    /// 对齐 Windows 独立 DanceStage 宿主语义（跳舞不经过网格分页）。
    static func desktop(labels: Bool, paging: Bool = true) -> LayoutMetrics {
        LayoutMetrics(iconSize: nil, pagingEnabled: paging, showLabels: labels)
    }
}

extension LauncherLayout {
    /// 生效尺寸：iconSize 有注入值时按启动台同款 padding 公式推导，否则动态读启动台设置
    var effIconSize: CGFloat { metrics.iconSize ?? GridView.Const.iconSize }
    var effCellWidth: CGFloat { metrics.iconSize.map { $0 + 78 } ?? GridView.Const.cellWidth }
    var effCellHeight: CGFloat { metrics.iconSize.map { $0 + 88 } ?? GridView.Const.cellHeight }
}

// MARK: - Grid 经典网格（默认，对齐原生启动台）

/// 分页网格视图：flipped 坐标，铺满父容器（搜索框以下的全部区域）。
final class GridView: NSView, LauncherLayout {

    private(set) var entries: [Entry] = []
    private var cells: [GridCell] = []
    private(set) var pageIndex = 0
    private var selectedIndex: Int?
    private var scrollAccum: CGFloat = 0
    private var lastPageFlipAt: TimeInterval = 0   // §9.17 翻页冷却（防连击叠翻）
    private var dotsContainer: NSView?
    private var dotViews: [DotView] = []

    /// 点击/回车激活一个条目
    var onActivate: ((Entry) -> Void)?
    /// 拖拽排序落位（启动台写 entryOrder、桌面层写 desktopShelfOrder，注入决定；nil 回落 EntryOrder）
    var moveOrder: (([Entry], Int, Int) -> Void)?
    /// 排序写盘后由 Panel / DesktopShelf 重新组合刷新
    var onOrderChanged: (() -> Void)?
    /// 拖 A 落到 B 上建组/入夹（Panel 决定 FolderStore 操作；桌面层不接 = 合并手势禁用）
    var onMerge: ((_ dragged: Entry, _ target: Entry) -> Void)?
    /// 文件夹面板内把成员拖出面板（Panel 移出成员并关闭面板；桌面层不接）
    var onDraggedOutside: ((Entry) -> Void)?

    var context: LayoutContext = .launcher
    var metrics: LayoutMetrics = .launcher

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
        // §9.22 跟手翻页（方案 B，用户选定）：页面跟手平移，松手按位移/速度吸附
        static let pagingDeadzone: CGFloat = 3        // 死区（防点击抖动触发跟手）
        static let pagingFlipRatio: CGFloat = 0.22    // 松手翻页位移阈值（屏宽 22%）
        static let pagingRubber: CGFloat = 0.35       // 首/末页越界橡皮筋阻尼
        static let pagingFlickDelta: CGFloat = 18     // 末次事件 |deltaX| 超此值 = 快扫翻页
        static let flipDuration: TimeInterval = 0.3
        static let flipOffset: CGFloat = 60      // 新页滑入位移
        // 拖拽排序（PRD §4.1）
        static let reorderDelay: TimeInterval = 0.35    // 按住 350ms 进入重排
        static let reorderDuration: TimeInterval = 0.15 // 让位动画
        static let mergeHoverZone: CGFloat = 0.3        // 落点距目标中心 < 0.3 格宽 = 合并意图
        static let mergeHoverDelay: TimeInterval = 0.2  // 悬停 200ms 才算建组意图
        static let draggedScale: CGFloat = 1.12
    }

    var itemCount: Int { entries.count }
    /// 当前可见 cell：只滤分页隐藏，不过滤 §9.11 引擎持有隐藏——
    /// 引擎必须持续对持有格写帧才能解除隐藏，若在此滤掉会死锁（格子永不见）。
    var visibleCells: [NSView] { cells.filter { !$0.pagingHidden } }

    // MARK: 分页几何（tech-design §8.7：尺寸从注入度量推导；桌面语境单屏收缩排满）

    /// 给定图标基准的列/行容量（启动台上限 7×5 对齐密度；桌面语境不设上限，超量由 fitIcon 收缩消化）
    private func dims(icon: CGFloat) -> (cols: Int, rows: Int) {
        let cellW = icon + 78, cellH = icon + 88
        var cols = max(1, Int((bounds.width - 2 * Const.padding + Const.minGapX) / (cellW + Const.minGapX)))
        var rows = max(1, Int((bounds.height - 2 * Const.padding + Const.minGapY) / (cellH + Const.minGapY)))
        if metrics.pagingEnabled {
            cols = min(Const.columns, cols)
            rows = min(Const.rows, rows)
        }
        return (cols, rows)
    }

    /// 桌面语境：钉选条目超出单屏容量时按比例收缩图标排满单屏（PRD §5）
    /// 容量与 icon² 成反比：icon *= sqrt(capacity/count) 恰使容量追平条目数（×0.98 留余量）。
    /// 迭代至容量 ≥ 条目数为止——单调收敛；floor 取整使临界区每轮容量增长慢，不能固定轮数
    private func fitIcon() -> CGFloat {
        var icon = effIconSize
        guard !metrics.pagingEnabled else { return icon }
        for _ in 0..<30 {
            let d = dims(icon: icon)
            guard entries.count > d.cols * d.rows, icon > 24 else { break }
            icon = max(24, icon * sqrt(CGFloat(d.cols * d.rows) / CGFloat(entries.count)) * 0.98)
        }
        return icon
    }

    /// 当前布局几何（layoutCells 与拖拽让位预览共用同一套数）
    private struct GridGeometry {
        let cols: Int, rows: Int, capacity: Int
        let gapX: CGFloat, gapY: CGFloat
        let startX: CGFloat, startY: CGFloat
        let cellW: CGFloat, cellH: CGFloat, icon: CGFloat
    }

    private func currentGeometry() -> GridGeometry {
        let icon = metrics.pagingEnabled ? effIconSize : fitIcon()
        let cellW = icon + 78, cellH = icon + 88
        let d = dims(icon: icon)
        let cols = d.cols, rows = d.rows
        let colsSpan = CGFloat(cols) * cellW + CGFloat(cols - 1) * Const.minGapX
        let gapX = min(Const.maxGapX, max(Const.minGapX, (bounds.width - 2 * Const.padding - colsSpan) / CGFloat(max(1, cols - 1))))
        let rowsSpan = CGFloat(rows) * cellH + CGFloat(rows - 1) * Const.minGapY
        let gapY = min(Const.maxGapY, max(Const.minGapY, (bounds.height - 2 * Const.padding - rowsSpan) / CGFloat(max(1, rows - 1))))
        let gridWidth = CGFloat(cols) * cellW + CGFloat(cols - 1) * gapX
        let gridHeight = CGFloat(rows) * cellH + CGFloat(rows - 1) * gapY
        return GridGeometry(
            cols: cols, rows: rows, capacity: cols * rows,
            gapX: gapX, gapY: gapY,
            startX: (bounds.width - gridWidth) / 2,
            startY: max(Const.padding, (bounds.height - gridHeight) / 2),
            cellW: cellW, cellH: cellH, icon: icon
        )
    }

    var columnCount: Int { currentGeometry().cols }
    var rowCount: Int { currentGeometry().rows }

    /// 桌面语境单页容量 = max(网格容量, 条目数)——所有条目强制同页，超出由 fitIcon 收缩消化
    var pageCapacity: Int {
        metrics.pagingEnabled ? currentGeometry().capacity : max(currentGeometry().capacity, entries.count)
    }

    var pageCount: Int { max(1, (entries.count + pageCapacity - 1) / pageCapacity) }

    // MARK: 数据与布局

    /// §9.11：桌面跳舞分支置 true——新增格子先隐藏（isHidden），等引擎首拍写姿势显形；
    /// 否则重建窗口期（拖滑杆/切呈现时主线程忙、引擎拍被挤压）新格子以网格 home 肉眼可见。
    /// 静态呈现/启动台默认 false，格子直接可见。
    var deferCellShow = false

    func update(entries newEntries: [Entry]) {
        entries = newEntries
        // §9.5：按 hiddenKey 差量复用格子——原全量重建会让跳舞态所有格子的
        // layer transform 随视图销毁而丢失，重建瞬间图标全部闪回网格 home
        // （用户反馈：拖「图标个数」滑杆时人形散成网格排列）。复用格子的
        // transform 得以保留，只有新增格子等引擎下一拍落位。
        var pool: [String: GridCell] = [:]
        pool.reserveCapacity(cells.count)
        for c in cells { pool[c.entry.hiddenKey] = c }
        var newCells: [GridCell] = []
        newCells.reserveCapacity(entries.count)
        for e in entries {
            if let c = pool.removeValue(forKey: e.hiddenKey) {
                c.entry = e
                c.refreshContent()
                newCells.append(c)
            } else {
                let c = GridCell(entry: e)
                if deferCellShow { c.isHidden = true; c.engineHoldShow = true }   // §9.11 首拍显形
                newCells.append(c)
            }
        }
        for (_, c) in pool { c.removeFromSuperview() }
        cells = newCells
        cells.forEach { $0.cellContext = context; addSubview($0) }
        pageIndex = min(pageIndex, pageCount - 1)
        // 桌面语境不自动选中首格（桌面常驻，白晕常亮很突兀）；单击时再选中（M4.3 对齐启动台交互）
        selectedIndex = (entries.isEmpty || context == .desktop) ? nil : pageIndex * pageCapacity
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
        let g = currentGeometry()
        let capacity = pageCapacity

        for (i, cell) in cells.enumerated() {
            let page = i / capacity
            let inPage = i % capacity
            let x = g.startX + CGFloat(inPage % g.cols) * (g.cellW + g.gapX)
            let y = g.startY + CGFloat(inPage / g.cols) * (g.cellH + g.gapY)
            cell.frame = NSRect(x: x, y: y, width: g.cellW, height: g.cellH)
            cell.applyMetrics(cellWidth: g.cellW, cellHeight: g.cellH, iconSize: g.icon)
            cell.pagingHidden = metrics.pagingEnabled && (page != pageIndex)
            cell.isHidden = cell.pagingHidden || cell.engineHoldShow
            // 桌面层名称标签开关（desktopShelfLabels，默认关）
            cell.setLabel(hidden: context == .desktop && metrics.showLabels != true)
        }
    }

    /// 第 i 个可见 cell 的落位 frame（拖拽让位预览复用同一套几何）
    private func targetFrame(forVisibleIndex i: Int, in g: GridGeometry) -> NSRect {
        let capacity = pageCapacity
        let inPage = i % capacity
        let x = g.startX + CGFloat(inPage % g.cols) * (g.cellW + g.gapX)
        let y = g.startY + CGFloat(inPage / g.cols) * (g.cellH + g.gapY)
        return NSRect(x: x, y: y, width: g.cellW, height: g.cellH)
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

    /// 新页格子从拖动方向一侧弹簧滑入 + 淡入（CASpringAnimation，轻微错峰 + 纵深缩放）
    private func animateIncomingPage(direction: Int) {
        let incoming = cells.filter { !$0.isHidden }
        guard !incoming.isEmpty else { return }
        let offset: CGFloat = direction > 0 ? Const.flipOffset : -Const.flipOffset
        for (i, cell) in incoming.enumerated() {
            // 模型 frame 已是落定位置，layer 从偏移处弹簧滑入（丝滑不生硬）
            cell.layerSpring(fromOffset: offset, dy: 0, delay: TimeInterval(i) * 0.003)
            cell.layerScale(1.06, then: 1.0, duration: 0.3, delay: TimeInterval(i) * 0.003)
            cell.alphaValue = 0
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                cell.animator().alphaValue = 1
            }
        }
    }

    override func scrollWheel(with event: NSEvent) {
        // 稳定性（M3 反馈）：①触控板松手后的惯性阶段（momentum）不翻页，否则一次轻扫连翻多页；
        // ②停顿 >0.25s 视为新手势，累积清零，避免上个手势的残留累积造成误翻
        // §9.17（方案 C）：翻页后 0.15s 冷却 + 累积清零——普通鼠标快滚不再连击叠翻
        guard event.momentumPhase.isEmpty else { return }
        let now = CACurrentMediaTime()
        if now - lastPageFlipAt < 0.15 { scrollAccum = 0; return }
        if now - lastScrollAt > 0.25 { scrollAccum = 0 }
        lastScrollAt = now
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        let delta = abs(dx) > abs(dy) ? dx : dy
        let threshold = event.hasPreciseScrollingDeltas ? Const.trackpadThreshold : Const.wheelThreshold
        scrollAccum += delta
        if scrollAccum < -threshold {
            scrollAccum = 0
            lastPageFlipAt = now
            setPage(pageIndex + 1, direction: 1)
        } else if scrollAccum > threshold {
            scrollAccum = 0
            lastPageFlipAt = now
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
        // §9.23：桌面语境圆点原本贴屏幕底缘（24pt），正好压在 Dock 高度带里被挡住（用户实测看不到）。
        // 抬到 Dock 上沿之上；启动台窗口背景自带压暗，维持原 margin。
        var bottom = Const.dotsBottomMargin
        if context == .desktop, let screen = window?.screen ?? NSScreen.main {
            bottom += max(0, screen.visibleFrame.minY - screen.frame.minY)   // Dock 占用的底部高度
        }
        container.frame = NSRect(
            x: (bounds.width - width) / 2,
            y: bounds.height - bottom - Const.dotHitSize,
            width: width, height: Const.dotHitSize
        )
    }

    private func goToPage(_ page: Int) {
        let delta = page - pageIndex
        if delta != 0 { flipPage(delta) }
    }

    // MARK: 鼠标：按住拖动翻页、松手才算点击；按住 350ms 进入拖拽排序（PRD §4.1）
    // 教训（tech-design 交互条目）：mouseDown 立即启动/收起会让拖动手势永远无法开始。
    // 手势互斥：快速水平大幅位移 = 翻页；按住静止超时 = 重排。先触发者生效。

    private var pressEntry: Entry?
    private var pressPoint: NSPoint?
    private var dragAccum: CGFloat = 0
    private var didDrag = false
    private var reorderTimer: Timer?
    private var lastScrollAt: TimeInterval = 0

    // §9.22 跟手翻页状态
    private var pagingDragActive = false
    private var pagingBase: [NSRect] = []     // 拖动开始时各格落定 frame（每事件以此+偏移重写，不累乘）
    private var pagingOffset: CGFloat = 0     // 手指累计水平位移（右为正）
    private var pagingNeighbor = -1           // 拖动中露出的邻页（首/末页越界 = -1）
    private var pagingLastDelta: CGFloat = 0  // 末次事件 deltaX（快扫判定）
    private var pagingGeneration = 0          // 松手动画代次（中途 mouseDown 作废旧收尾）

    // 重排状态
    private var reordering = false
    private var draggedIndex: Int?
    private var mergeHover: (index: Int, since: TimeInterval)?
    private var outsideNotified = false

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        pressEntry = cellEntry(at: p)
        pressPoint = p
        dragAccum = 0
        didDrag = false
        pagingDragActive = false
        pagingOffset = 0
        pagingLastDelta = 0
        if pressEntry != nil {
            startReorderTimer()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if reordering {
            if let p = pressPoint { updateReorder(at: p) }
            return
        }
        let p = convert(event.locationInWindow, from: nil)
        guard metrics.pagingEnabled, pageCount > 1 else {
            pressPoint = p   // 桌面层无翻页：只跟随拖起位置（350ms 后以此处为拖起位置）
            return
        }
        // §9.22 方案 B（用户选定）：页面内容跟手平移，松手按位移/速度吸附——
        // 对齐原生启动台；替换原「40pt 翻一页、一次拖动连翻」的滑变逻辑
        dragAccum += event.deltaX
        pagingOffset = dragAccum
        pagingLastDelta = event.deltaX
        if abs(dragAccum) > Const.pagingDeadzone {
            beginPagingDragIfNeeded()
            applyPagingDrag()
        } else {
            pressPoint = p   // 缓慢移动时跟随，350ms 后以此处为拖起位置
        }
    }

    /// 跟手翻页首拍：捕获落定 frame 基准 + 取消重排计时
    private func beginPagingDragIfNeeded() {
        guard !pagingDragActive else { return }
        pagingDragActive = true
        didDrag = true
        cancelReorderTimer()
        pagingBase = cells.map { $0.frame }
    }

    /// 每次拖动事件：当前页 + 邻页格子重写为 基准frame+偏移（越界橡皮筋阻尼）
    private func applyPagingDrag() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let w = bounds.width
        let dir: Int = pagingOffset < 0 ? 1 : -1
        let nb = pageIndex + dir
        let outOfRange = nb < 0 || nb >= pageCount
        let off = outOfRange ? pagingOffset * Const.pagingRubber : pagingOffset
        pagingNeighbor = outOfRange ? -1 : nb
        for (i, cell) in cells.enumerated() {
            let page = i / pageCapacity
            if page == pageIndex || page == pagingNeighbor {
                if cell.isHidden { cell.isHidden = false }
                cell.alphaValue = 1
                cell.frame = pagingBase[i].offsetBy(dx: off, dy: 0)
            }
        }
        CATransaction.commit()
    }

    /// 松手吸附：位移超阈值或快扫 → 翻页（格子滑回落定位，旧页滑出淡出）；
    /// 否则弹回（邻页滑出淡出）。收尾恢复分页隐藏态。
    private func finishPagingDrag() {
        let w = bounds.width
        let off = pagingOffset
        let dir: Int = off < 0 ? 1 : -1
        let nb = pageIndex + dir
        let flick = abs(pagingLastDelta) > Const.pagingFlickDelta && abs(off) > 10
        let shouldFlip = nb >= 0 && nb < pageCount
            && (abs(off) > w * Const.pagingFlipRatio || flick)
        pagingDragActive = false
        dragAccum = 0
        pagingOffset = 0
        pagingGeneration += 1
        let gen = pagingGeneration

        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0.26
        NSAnimationContext.current.timingFunction = CAMediaTimingFunction(name: .easeOut)
        if shouldFlip {
            let old = pageIndex
            pageIndex = nb
            // 选中项迁移 + 圆点（复刻 setPage 模型侧，动画由本函数接管）
            if let idx = selectedIndex {
                let pageStart = nb * pageCapacity
                let pageEnd = min(entries.count, pageStart + pageCapacity)
                if !(pageStart..<pageEnd).contains(idx) {
                    selectedIndex = min(pageStart, entries.count - 1)
                }
            }
            for (i, cell) in cells.enumerated() {
                let page = i / pageCapacity
                let base = pagingBase[i]
                if page == nb {
                    cell.animator().setFrameOrigin(base.origin)   // 从当前位移滑回落定位
                } else if page == old {
                    cell.animator().setFrameOrigin(
                        NSPoint(x: base.origin.x + CGFloat(dir) * w * 0.4, y: base.origin.y))
                    cell.animator().alphaValue = 0
                }
            }
            for (i, dot) in dotViews.enumerated() { dot.setActive(i == pageIndex) }
        } else {
            let exitX = (pagingNeighbor > pageIndex ? w : -w) * 0.4
            for (i, cell) in cells.enumerated() {
                let page = i / pageCapacity
                let base = pagingBase[i]
                if page == pagingNeighbor {
                    cell.animator().setFrameOrigin(
                        NSPoint(x: base.origin.x + exitX, y: base.origin.y))
                    cell.animator().alphaValue = 0
                } else {
                    cell.animator().setFrameOrigin(base.origin)
                }
            }
        }
        NSAnimationContext.endGrouping()
        // 收尾：恢复分页隐藏态与透明度（代次校验防旧动画收尾覆盖新一轮拖动）
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { [weak self] in
            guard let self, self.pagingGeneration == gen else { return }
            self.applyPageStates()
            self.cells.forEach { $0.alphaValue = 1 }
        }
    }

    override func mouseUp(with event: NSEvent) {
        cancelReorderTimer()
        if pagingDragActive {
            finishPagingDrag()
            pressEntry = nil
            pressPoint = nil
            return
        }
        if reordering {
            finishReorder()
            pressEntry = nil
            return
        }
        guard !didDrag else { return }
        if context == .desktop {
            // 桌面语义（M4.3 对齐启动台交互）：单击选中（放大+白晕），双击打开（450ms 内同条目近距二次点击）
            if let entry = pressEntry, let p = pressPoint {
                if let idx = cells.firstIndex(where: { !$0.isHidden && $0.entry.hiddenKey == entry.hiddenKey }),
                   selectedIndex != idx {
                    selectedIndex = idx
                    cells.forEach { $0.setSelected($0.entry.hiddenKey == entry.hiddenKey) }
                }
                let now = CACurrentMediaTime()
                if let last = lastDesktopClick, last.key == entry.hiddenKey,
                   now - last.time < 0.45, hypot(p.x - last.point.x, p.y - last.point.y) < 6 {
                    lastDesktopClick = nil
                    onActivate?(entry)
                } else {
                    lastDesktopClick = (entry.hiddenKey, now, p)
                }
            }
            pressEntry = nil
            pressPoint = nil
            return
        }
        if let entry = pressEntry {
            onActivate?(entry)
        } else {
            PanelController.shared.dismiss()   // 空白处点击 = 收起
        }
        pressEntry = nil
        pressPoint = nil
    }

    /// 桌面语境双击判定（启动台不用）
    private var lastDesktopClick: (key: String, time: TimeInterval, point: NSPoint)?

    /// 命中测试：点落在哪个未隐藏格子上（格子间无重叠，直接按 frame 判断）
    private func cellEntry(at p: NSPoint) -> Entry? {
        cells.first { !$0.isHidden && NSPointInRect(p, $0.frame) }?.entry
    }

    // MARK: 拖拽排序与文件夹成组

    private func startReorderTimer() {
        cancelReorderTimer()
        reorderTimer = Timer.scheduledTimer(withTimeInterval: Const.reorderDelay, repeats: false) { [weak self] _ in
            self?.beginReorder()
        }
    }

    private func cancelReorderTimer() {
        reorderTimer?.invalidate()
        reorderTimer = nil
    }

    private func beginReorder() {
        guard let p = pressPoint, let idx = cells.firstIndex(where: { !$0.isHidden && NSPointInRect(p, $0.frame) }) else { return }
        reordering = true
        draggedIndex = idx
        mergeHover = nil
        outsideNotified = false
        cells[idx].setDragged(true)
        // 置顶被拖格子（让位动画中不被相邻格子遮挡）
        cells[idx].removeFromSuperview()
        addSubview(cells[idx])
    }

    private func updateReorder(at p: NSPoint) {
        guard let idx = draggedIndex, idx < cells.count else { return }
        let dragged = cells[idx]

        // 被拖格子跟手（中心 = 鼠标）
        var frame = dragged.frame
        frame.origin = NSPoint(x: p.x - frame.width / 2, y: p.y - frame.height / 2)
        dragged.frame = frame

        // 拖出面板（文件夹成员移出，PRD §4.1；桌面层不接 = 无此手势）：只通知一次
        if let entry = pressEntry, !outsideNotified, onDraggedOutside != nil, let w = window {
            let screenPoint = NSEvent.mouseLocation
            let inWindow = w.convertFromScreen(NSRect(origin: screenPoint, size: .zero)).origin
            let local = convert(inWindow, from: nil)
            if !NSPointInRect(local, bounds) {
                outsideNotified = true
                reordering = false
                dragged.setDragged(false)
                pressEntry = nil
                onDraggedOutside?(entry)
                return
            }
        }

        // 找落点目标：本页内最近的其它格子
        let capacity = pageCapacity
        let pageStart = pageIndex * capacity
        let pageEnd = min(cells.count, pageStart + capacity)
        var target = -1
        var bestDist = CGFloat.greatestFiniteMagnitude
        for i in pageStart..<pageEnd where i != idx {
            let c = cells[i].frame
            let center = NSPoint(x: c.midX, y: c.midY)
            let d = hypot(center.x - p.x, center.y - p.y)
            if d < bestDist { bestDist = d; target = i }
        }
        guard target >= 0 else { return }

        // 合并意图：落点贴近目标中心并悬停 200ms（PRD §4.1；桌面层不接 onMerge = 禁用）
        let nearCenter = bestDist < currentGeometry().cellW * Const.mergeHoverZone
        if onMerge == nil {
            if let hoverIndex = mergeHover?.index { cells[hoverIndex].setMergeHint(false) }
            mergeHover = nil
        } else if nearCenter {
            if mergeHover?.index != target {
                mergeHover = (target, CACurrentMediaTime())
                cells[target].setMergeHint(false)
            } else if let since = mergeHover?.since, CACurrentMediaTime() - since >= Const.mergeHoverDelay {
                cells[target].setMergeHint(true)   // 白框高亮 = 松手建组
            }
        } else {
            if let hoverIndex = mergeHover?.index { cells[hoverIndex].setMergeHint(false) }
            mergeHover = nil
        }

        // 排序让位预览：目标格平滑挪到被拖格原位（两两交换链的第一步）
        if !nearCenter, target != idx {
            cells[target].setMergeHint(false)
            let g = currentGeometry()
            let origin = targetFrame(forVisibleIndex: idx, in: g).origin
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = Const.reorderDuration
                ctx.allowsImplicitAnimation = true
                cells[target].setFrameOrigin(cells[target].frame.origin)
                cells[target].animator().setFrameOrigin(origin)
            }
        }
    }

    private func finishReorder() {
        guard let idx = draggedIndex, idx < cells.count else {
            reordering = false; draggedIndex = nil; return
        }
        let dragged = cells[idx]
        dragged.setDragged(false)
        reordering = false

        // 1) 合并建组（悬停满 200ms 才算）
        if let hover = mergeHover, hover.index < cells.count,
           CACurrentMediaTime() - hover.since >= Const.mergeHoverDelay {
            cells[hover.index].setMergeHint(false)
            mergeHover = nil
            draggedIndex = nil
            if let entry = pressEntry {
                onMerge?(entry, cells[hover.index].entry)
            }
            pressEntry = nil
            return
        }
        mergeHover = nil

        // 2) 排序落位：找最近格子交换（order 写回后 Panel 重新组合刷新）
        let p = convert(window.map { $0.convertFromScreen(NSRect(origin: NSEvent.mouseLocation, size: .zero)).origin } ?? .zero, from: nil)
        let capacity = pageCapacity
        let pageStart = pageIndex * capacity
        let pageEnd = min(cells.count, pageStart + capacity)
        var target = -1
        var bestDist = CGFloat.greatestFiniteMagnitude
        for i in pageStart..<pageEnd where i != idx {
            let c = cells[i].frame
            let d = hypot(c.midX - p.x, c.midY - p.y)
            if d < bestDist { bestDist = d; target = i }
        }
        draggedIndex = nil
        pressEntry = nil
        guard target >= 0, bestDist < currentGeometry().cellW * 1.2 else {
            needsLayout = true   // 没有有效落点：弹回原位
            return
        }
        // 排序写回：启动台写 entryOrder，桌面层写 desktopShelfOrder（注入；nil 回落启动台）
        if let moveOrder {
            moveOrder(entries, idx, target)
        } else {
            EntryOrder.move(entries: entries, from: idx, to: target)
        }
        onOrderChanged?()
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
        // §9.23：白点直接铺在壁纸上，浅色壁纸（本机 12-12 实拍）几乎不可见——
        // 加暗色细描边光晕，深浅壁纸都保持对比（启动台压暗背景上亦不突兀）
        dot.borderColor = NSColor.black.withAlphaComponent(0.45).cgColor
        dot.borderWidth = 1
        dot.shadowColor = NSColor.black.cgColor
        dot.shadowOpacity = 0.55
        dot.shadowRadius = 2
        dot.shadowOffset = .zero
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

/// 单个条目格子：图标在上、名称在图标正下方（flipped 坐标）。
/// 三种布局共享；视觉尺寸由 applyMetrics 按布局需要调整（tech-design §8.1）。
/// 左键按下/拖动/松手由所属布局统一处理；右键菜单在这里。
/// §9.7：跳舞/游戏姿势旋转轴心 = 图标视觉中心。格子内图标垂直偏上（上留 10px、
/// 下留标签区），绕格子中心旋转会让图标视觉甩出（蛇头 rot=90° 偏 ~34px）。
protocol DanceCellProtocol: NSView {
    /// 图标视觉中心（格子局部坐标）
    var danceIconCenter: CGPoint { get }
}

final class GridCell: NSView, DanceCellProtocol {
    var entry: Entry
    let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    // 视觉状态：选中/拖拽都用图标放大表达（M3 反馈：白底背景太丑，改放大图标）
    private var selected = false
    private var dragging = false
    private var metrics = (cellWidth: GridView.Const.cellWidth, iconSize: GridView.Const.iconSize)
    /// 所属语境（M4）：桌面层格子右键走钉选菜单，不走启动台隐藏
    var cellContext: LayoutContext = .launcher

    // MARK: §9.12 舞姿承载层（纯 CALayer）
    // 根因：引擎把舞姿仿射写进 view 自带 layer，AppKit 每个 display 周期
    // （_updateLayerGeometryFromView）都会把 view 自带 layer 的 transform 重置为
    // identity——拖滑杆/增删格子触发密集 display 周期时舞姿被系统性抹掉（网格闪现）。
    // 纯 CALayer 子层（无宿主 view）AppKit 不管（阴影层同款先例），舞姿写这里。
    // §9.16：惰性创建——启动台每次呼出全量重建 ~190 格，isGeometryFlipped 等
    // 子层配置实测吃掉呼出路径大头（sample 86/124）；而启动台格子永不跳舞，
    // 只有桌面跳舞/游戏态首次 enterDancePose 时才创建，呼出零舞姿层成本。
    private lazy var poseLayer: CALayer = {
        let l = CALayer()
        l.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        l.isGeometryFlipped = true   // flipped 格子内子层内容方向对齐
        l.zPosition = 100            // 垫在 iconView/label 之上
        l.isHidden = true
        layer?.addSublayer(l)
        return l
    }()
    /// §9.15 舞姿态名称标签层（poseLayer 子层）：随 R·S 变换整体移动/旋转/缩放——
    /// 语义等价 Windows 整格栅格化（图标+名称一块动，对齐 DanceStage CacheMode 行为）。
    /// 可见性由 labelPreferredHidden（「显示名称标签」布局意愿）驱动；位图按需栅格化。
    private lazy var poseLabelLayer: CALayer = {
        let l = CALayer()
        l.isHidden = true
        l.shadowColor = NSColor.black.cgColor
        l.shadowOpacity = 0.55   // 与 NSView label 同款轻投影（亮壁纸可读性）
        l.shadowRadius = 2
        l.shadowOffset = NSSize(width: 0, height: -1)
        poseLayer.addSublayer(l)
        return l
    }()
    private var poseLabelDirty = true
    /// 舞姿层当前 contents 对应的图标（避免逐帧重栅格化）
    private var poseContentIcon: NSImage?
    /// 舞姿态：poseLayer 显示 / iconView 隐藏（静态排列相反）
    private var dancePoseActive = false

    init(entry: Entry) {
        self.entry = entry
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.image = entry.icon
        addSubview(iconView)
        layer?.masksToBounds = false   // §9.12：图标飞离格子框，禁止裁剪（cornerRadius 隐含裁剪会剪掉舞姿）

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

    /// 按布局给出的视觉尺寸重排内部子视图（不同排列模式的格子大小不同）
    private var lastMetrics: (w: CGFloat, h: CGFloat, icon: CGFloat)?

    /// 复用刷新（§9.5 差量更新）：hiddenKey 相同但 Entry 可能已重载（图标/名称），同步内容
    func refreshContent() {
        iconView.image = entry.icon
        if label.stringValue != entry.name { poseLabelDirty = true }   // §9.15：文本变了重栅格化
        label.stringValue = entry.name
        if dancePoseActive { syncPoseContent() }
    }

    /// §9.11：引擎持有显形权——重建窗口期格子保持隐藏，writePoses/applyHome 首帧解除。
    /// 没有它 layoutCells 会在跳舞分支（paging=false）把 isHidden 强写回 false，冲掉隐藏。
    var engineHoldShow = false
    /// 分页隐藏态（layoutCells 维护）：visibleCells 只滤这一项
    var pagingHidden = false

    /// §9.7：图标视觉中心（格子局部坐标）——旋转轴心
    var danceIconCenter: CGPoint {
        CGPoint(x: iconView.frame.midX, y: iconView.frame.midY)
    }

    func applyMetrics(cellWidth: CGFloat, cellHeight: CGFloat, iconSize: CGFloat) {
        // 尺寸几乎没变时只落地 frame.size，跳过子视图重排（星球/蜂窝逐帧动画的热点路径）
        if let m = lastMetrics,
           abs(m.w - cellWidth) < 0.5, abs(m.h - cellHeight) < 0.5, abs(m.icon - iconSize) < 0.5 {
            frame.size = NSSize(width: cellWidth, height: cellHeight)
            return
        }
        lastMetrics = (cellWidth, cellHeight, iconSize)
        frame.size = NSSize(width: cellWidth, height: cellHeight)
        metrics = (cellWidth: cellWidth, iconSize: iconSize)
        updateSelectionVisual()
        label.frame = NSRect(
            x: 0, y: 10 + iconSize + 6,
            width: cellWidth, height: 44
        )
        poseLabelDirty = true   // §9.15：格子尺寸变了 → 标签 frame/宽度（截断）都变，重栅格化
        if dancePoseActive { syncPoseContent() }   // 图标尺寸变了 → 舞姿层几何/位图同步
    }

    // MARK: §9.12 舞姿层 API（DanceEngine 驱动）

    /// 舞姿承载层（引擎写 position/affineTransform；AppKit 不重置纯子层仿射）
    var dancePoseLayer: CALayer { poseLayer }

    /// §9.15 诊断/自检：舞姿标签层（跟随图标）
    var dancePoseLabelLayer: CALayer { poseLabelLayer }

    /// §9.22 诊断：舞姿/标签单格状态快照（--present-probe 用）
    var danceCellDebugInfo: String {
        "poseActive=\(dancePoseActive) prefHidden=\(labelPreferredHidden) poseLabelHidden=\(poseLabelLayer.isHidden) viewLabelHidden=\(label.isHidden) viewHidden=\(isHidden) inWindow=\(window != nil)"
    }

    /// 进入舞姿态：poseLayer 接管图标视觉，iconView 隐藏（幂等）
    func enterDancePose() {
        // §9.13：NSView label 每帧强制隐藏（home 位不裸露）——layoutCells 复用刷新会重调
        // setLabel(hidden: false) 把标签重新点亮（拖滑杆触发 refresh 的泄漏路），不能幂等早退豁免；
        // §9.15：舞姿态名称由 poseLabelLayer 承载（跟随图标移动），开关关时同步隐藏
        label.isHidden = true
        if dancePoseActive { return }
        dancePoseActive = true
        // §9.29：position 基准只在进入舞姿态时定一次（cell 中心）；此后 position 由引擎
        // 独占逐帧写（= P − O）。此前 syncPoseContent 每次重入都把 position 拉回中心——
        // 跑动中被下一帧 tick 掩盖，暂停态下任何 refresh（update→refreshContent）都会把
        // 全部图标重置回网格 home，而引擎 writePoses 因防抖（姿势未变）跳过不写，
        // 网格排列就此驻留（用户实测「跳舞/游戏暂停时变成网格状排列」根因）。
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        poseLayer.bounds = NSRect(origin: .zero, size: iconView.frame.size)
        poseLayer.position = danceIconCenter
        CATransaction.commit()
        syncPoseContent()
        poseLayer.isHidden = false
        iconView.isHidden = true
    }

    /// 退出舞姿态：恢复 iconView 常规显示，舞姿层复位隐藏（幂等）。
    /// §9.16：非舞姿态直接返回（未入过舞姿的格子舞姿层尚未创建，不触发惰性建层）
    func exitDancePose() {
        guard dancePoseActive else { return }
        dancePoseActive = false
        poseLayer.isHidden = true
        poseLabelLayer.isHidden = true
        poseLabelLayer.setAffineTransform(.identity)   // §9.17：逆变换复位
        poseLayer.setAffineTransform(.identity)
        iconView.isHidden = false
        label.isHidden = labelPreferredHidden   // §9.13：按布局意愿恢复（布局关标签时不误显）
    }

    /// 位图与几何同步：contents = 图标位图，bounds 对齐 iconView。
    /// §9.29：不写 position——进入基准在 enterDancePose 定一次，此后引擎独占
    /// （暂停态下 refreshContent/applyMetrics 重入若重置 position，图标会被拉回
    /// 网格 home 且无 tick 纠正——「暂停变网格」根因，见 enterDancePose 注释）。
    private func syncPoseContent() {
        let icon = iconView.image
        if iconView.frame.size.width > 0 {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            poseLayer.bounds = NSRect(origin: .zero, size: iconView.frame.size)
            CATransaction.commit()
        }
        if icon !== poseContentIcon || poseLayer.contents == nil {
            poseContentIcon = icon
            poseLayer.contents = icon.flatMap {
                $0.cgImage(forProposedRect: nil, context: nil, hints: nil)
            }
            poseLayer.contentsGravity = .resize
            poseLayer.contentsScale = window?.backingScaleFactor ?? 2
        }
        syncPoseLabel()
    }

    /// §9.15：舞姿态标签同步——§9.17 重构（方案 A，用户定案）：
    /// ①位置：图标下方（poseLayer 翻转空间实测 +y=上，负 y 才在下方），水平居中；
    /// ②胶囊底板：黑 55% 圆角底 + 白字（macOS 桌面标签同款），尺寸按文本实量；
    /// ③恒水平：锚点 (0.5,0.5)，writePoses 每帧写 pose 仿射的逆矩阵——
    ///   线性部分 R·S·S⁻¹R⁻¹=I，文字不随图标旋转/缩放，标签中心仍刚体跟随图标。
    private func syncPoseLabel() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard !labelPreferredHidden else {
            poseLabelLayer.isHidden = true
            return
        }
        let iconW = iconView.frame.width
        guard iconW > 0 else {
            poseLabelLayer.isHidden = true
            return
        }
        if poseLabelDirty || poseLabelLayer.contents == nil {
            let scale = window?.backingScaleFactor ?? 2
            var attr = label.attributedStringValue
            if attr.length > 0, let m = attr.mutableCopy() as? NSMutableAttributedString {
                let para = NSMutableParagraphStyle()
                para.alignment = .center
                m.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: m.length))
                attr = m
            }
            // §9.19 L1（用户定案）：长名截断加「…」——文本实量宽 >120pt 时逐字缩短，
            // 胶囊统一收窄 ≤140pt（Finder 桌面标签同款语义），超长名不再横向拉爆
            let maxTextW: CGFloat = 120
            let fullW = attr.size().width
            if fullW > maxTextW, attr.length > 1 {
                var keep = attr.length - 1
                while keep > 0 {
                    let sub = attr.attributedSubstring(from: NSRange(location: 0, length: keep)).string + "…"
                    let trial = NSMutableAttributedString(string: sub, attributes: [
                        .font: label.font ?? NSFont.systemFont(ofSize: 13),
                        .foregroundColor: label.textColor ?? NSColor.white,
                    ])
                    if trial.size().width <= maxTextW || keep == 1 {
                        let para2 = NSMutableParagraphStyle()
                        para2.alignment = .center
                        trial.addAttribute(.paragraphStyle, value: para2, range: NSRange(location: 0, length: trial.length))
                        attr = trial
                        break
                    }
                    keep -= 1
                }
            }
            let ts = attr.size()
            let capW = min(max(ts.width + 20, 44), iconW + 90)
            let capH = min(max(ts.height + 10, 22), 44)
            let pw = max(1, Int(capW * scale)), ph = max(1, Int(capH * scale))
            if let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: pw, pixelsHigh: ph,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ) {
                rep.size = NSSize(width: capW, height: capH)
                NSGraphicsContext.saveGraphicsState()
                if let gctx = NSGraphicsContext(bitmapImageRep: rep) {
                    NSGraphicsContext.current = gctx
                    // 胶囊底板（浅壁纸上白字可读性的关键）
                    NSColor(white: 0, alpha: 0.55).setFill()
                    NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: capW, height: capH),
                                 xRadius: 10, yRadius: 10).fill()
                    let tr = NSRect(x: (capW - ts.width) / 2, y: (capH - ts.height) / 2,
                                    width: ts.width, height: ts.height)
                    attr.draw(with: tr, options: [.usesLineFragmentOrigin])
                }
                NSGraphicsContext.restoreGraphicsState()
                poseLabelLayer.contents = rep.cgImage
                poseLabelLayer.contentsGravity = .resize
                poseLabelLayer.contentsScale = scale
                poseLabelDirty = false
            }
            // 位置：图标下方 4pt，水平居中（锚点居中便于逆变换绕标签中心）
            poseLabelLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            poseLabelLayer.frame = NSRect(
                x: (iconW - capW) / 2,
                y: -(4 + capH),
                width: capW, height: capH)
        }
        poseLabelLayer.isHidden = false
    }

    /// 选中/拖拽视觉：图标放大 + 白色柔光晕，无底色（M3 反馈后改为放大效果）
    private func updateSelectionVisual() {
        let scale: CGFloat = dragging ? GridView.Const.draggedScale : (selected ? 1.28 : 1.0)
        let size = metrics.iconSize * scale
        iconView.frame = NSRect(
            x: (metrics.cellWidth - size) / 2,
            y: 10 + (metrics.iconSize - size) / 2, width: size, height: size
        )
        if dancePoseActive { syncPoseContent() }
        layer?.backgroundColor = NSColor.clear.cgColor
        // 选中态光晕：图标轮廓外一圈白色柔光（阴影画在图标图层上，不遮挡内容）
        iconView.wantsLayer = true
        iconView.layer?.shadowColor = NSColor.white.cgColor
        iconView.layer?.shadowOpacity = selected ? 0.7 : 0
        iconView.layer?.shadowRadius = selected ? 14 : 0
        iconView.layer?.shadowOffset = .zero
        // 选中态标签加粗，远看也能分辨焦点在哪
        if label.font != (selected ? NSFont.boldSystemFont(ofSize: 13) : NSFont.systemFont(ofSize: 13)) {
            poseLabelDirty = true   // §9.15：粗体切换 → 标签位图重栅格化
        }
        label.font = selected ? .boldSystemFont(ofSize: 13) : .systemFont(ofSize: 13)
    }

    /// Honeycomb 外环太小放不下标签（tech-design §8.1）
    private var labelPreferredHidden = false

    func setLabel(hidden: Bool) {
        labelPreferredHidden = hidden   // §9.13：记录布局意愿，舞姿态退出时按此恢复
        label.isHidden = hidden || dancePoseActive   // §9.13：舞姿态 NSView label 维持隐藏（home 位不裸露）
        // §9.15：舞姿态标签由 poseLabelLayer 承载（跟随图标）——布局意愿即时生效
        if dancePoseActive {
            if hidden { poseLabelLayer.isHidden = true } else { syncPoseLabel() }
        }
    }

    func setSelected(_ selected: Bool) {
        self.selected = selected
        updateSelectionVisual()
    }

    /// 拖拽建组悬停提示（复用白框语义，与"选中放大"分离）
    func setMergeHint(_ on: Bool) {
        layer?.backgroundColor = on
            ? NSColor.white.withAlphaComponent(0.22).cgColor
            : NSColor.clear.cgColor
    }

    /// 拖拽中：抬升 + 投影（PRD §4.1「抬升放大 1.1x + 投影」）
    func setDragged(_ on: Bool) {
        dragging = on
        updateSelectionVisual()
        layer?.shadowOpacity = on ? 0.45 : 0
        layer?.shadowRadius = on ? 10 : 0
        layer?.shadowOffset = .zero
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        if cellContext == .desktop {
            // 桌面钉选层菜单（M4）：Finder 显示 / 移除钉选（恢复收起）
            menu.addItem(withTitle: "在 Finder 中显示", action: #selector(revealInFinder), keyEquivalent: "")
            menu.addItem(withTitle: "从桌面移除（恢复收起）", action: #selector(toggleDesktopVisible), keyEquivalent: "")
        } else if entry.kind == .folder {
            menu.addItem(withTitle: "解散文件夹", action: #selector(dissolveFolder), keyEquivalent: "")
        } else if entry.folderID == nil {
            menu.addItem(withTitle: "在 Finder 中显示", action: #selector(revealInFinder), keyEquivalent: "")
            menu.addItem(withTitle: "从启动台隐藏", action: #selector(hideFromLauncher), keyEquivalent: "")
            if entry.kind == .app || entry.kind == .desktopFile {
                // 桌面钉选（M4：应用与桌面文件均可，PRD §4 桌面显示（钉选层））
                let visible = DesktopVisibleStore.contains(entry.hiddenKey)
                let title = visible ? "恢复收起（不在桌面显示）" : "收拢时保持桌面显示"
                menu.addItem(withTitle: title, action: #selector(toggleDesktopVisible), keyEquivalent: "")
            }
        }
        guard !menu.items.isEmpty else { return }
        menu.items.forEach { $0.target = self }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func revealInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([entry.path])
    }

    @objc private func hideFromLauncher() {
        PanelController.shared.hide(entry: entry)
    }

    /// 桌面显示例外开关（tech-design §8.6：广播驱动桌面层即时增删）
    @objc private func toggleDesktopVisible() {
        if DesktopVisibleStore.contains(entry.hiddenKey) {
            DesktopVisibleStore.remove(key: entry.hiddenKey)
        } else {
            DesktopVisibleStore.add(key: entry.hiddenKey)
        }
    }

    @objc private func dissolveFolder() {
        guard let id = entry.folderID else { return }
        FolderStore.dissolve(id: id)
        PanelController.shared.reloadGridPublic()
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

// MARK: - 布局几何共享工具

enum LayoutGeometry {
    /// 重建格子（五布局通用；context 决定格子右键菜单语义）
    static func makeCells(entries: [Entry], in view: NSView, context: LayoutContext = .launcher) -> [GridCell] {
        let cells = entries.map { GridCell(entry: $0) }
        if context == .desktop { cells.forEach { $0.cellContext = .desktop } }
        cells.forEach { view.addSubview($0) }
        return cells
    }
}

// MARK: - Honeycomb 蜂窝（tech-design §8.1：六边形环、中心最常用、外环缩小渐隐）

final class HoneycombView: NSView, LauncherLayout {

    private var entries: [Entry] = []
    private var cells: [GridCell] = []
    private var selectedIndex: Int?
    // Apple Watch 式滚动（M3 反馈）：滚轮/拖动写入 panTarget，显示位置缓动跟随，松手带惯性
    private var panOffset = NSPoint.zero
    private var panTarget = NSPoint.zero
    private var panVelocity = NSPoint.zero
    private var isDraggingPan = false
    private var panAccum: CGFloat = 0
    private var ticker: Timer?

    var onActivate: ((Entry) -> Void)?

    var context: LayoutContext = .launcher
    var metrics: LayoutMetrics = .launcher

    var itemCount: Int { entries.count }
    var visibleCells: [NSView] { cells }

    private var auditCount = 0
    override func setFrameOrigin(_ newOrigin: NSPoint) {
        let t0 = layer?.affineTransform() ?? .identity
        let nonID = !t0.isIdentity
        super.setFrameOrigin(newOrigin)
        if nonID, CommandLine.arguments.contains("--home-audit"), auditCount < 3 {
            auditCount += 1
            let t1 = layer?.affineTransform() ?? .identity
            print("[home-audit] setFrameOrigin: before-nonidentity=\(nonID) after-identity=\(t1.isIdentity)")
        }
    }
    override func setFrameSize(_ newSize: NSSize) {
        let t0 = layer?.affineTransform() ?? .identity
        let nonID = !t0.isIdentity
        super.setFrameSize(newSize)
        if nonID, CommandLine.arguments.contains("--home-audit"), auditCount < 3 {
            auditCount += 1
            let t1 = layer?.affineTransform() ?? .identity
            print("[home-audit] setFrameSize: before-nonidentity=\(nonID) after-identity=\(t1.isIdentity)")
        }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            // 120Hz 驱动（vsync 对齐感更好）；常数按帧率归一：60Hz 的 0.2 缓动/0.90 衰减
            // 换算为 120Hz 的 0.1054/0.949，速度按半步施加保持惯性手感不变
            ticker = Timer.scheduledTimer(withTimeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
                guard let self else { return }
                // 松手惯性：速度逐帧衰减归零（位置钳制在蜂窝覆盖区内）
                if !isDraggingPan {
                    panTarget = clampedPan(NSPoint(x: panTarget.x + panVelocity.x * 0.5, y: panTarget.y + panVelocity.y * 0.5))
                    panVelocity.x *= 0.949
                    panVelocity.y *= 0.949
                    if abs(panVelocity.x) < 0.05 { panVelocity.x = 0 }
                    if abs(panVelocity.y) < 0.05 { panVelocity.y = 0 }
                }
                // 显示位置缓动追赶目标（丝滑跟手/丝滑减速）
                let dx = panTarget.x - panOffset.x
                let dy = panTarget.y - panOffset.y
                if hypot(dx, dy) > 0.5 {
                    panOffset.x += dx * 0.1054
                    panOffset.y += dy * 0.1054
                    needsLayout = true
                }
            }
        } else {
            ticker?.invalidate()
            ticker = nil
        }
    }

    func update(entries newEntries: [Entry]) {
        // 常用度降序填充：中心 = 最常用（PRD §5）
        entries = newEntries.sorted {
            UsageStore.count(for: $0.hiddenKey) > UsageStore.count(for: $1.hiddenKey)
        }
        cells.forEach { $0.removeFromSuperview() }
        cells = LayoutGeometry.makeCells(entries: entries, in: self, context: context)
        selectedIndex = entries.isEmpty ? nil : 0
        needsLayout = true
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        layoutCells()
    }

    /// 环距（布局与平移边界共用）
    private var ringPitch: CGFloat { effCellHeight * 0.78 }

    /// 蜂窝内容半径：中心到最外环（平移边界依据）
    private var contentRadius: CGFloat {
        guard !cells.isEmpty else { return 0 }
        let maxRing = Self.ring(of: cells.count - 1)
        return CGFloat(maxRing) * ringPitch + effCellHeight / 2
    }

    /// 平移边界（M3 反馈"上下左右随意拖动不合理"）：蜂窝中心最大偏离屏心距离，
    /// 保证拖到头时屏幕中心仍落在蜂窝覆盖区内——内容铺满一屏时基本拖不动
    private var panLimit: CGFloat {
        max(0, contentRadius - min(bounds.width, bounds.height) * 0.25)
    }

    private func clampedPan(_ p: NSPoint) -> NSPoint {
        let limit = panLimit
        let d = hypot(p.x, p.y)
        guard d > limit, d > 0 else { return p }
        return NSPoint(x: p.x / d * limit, y: p.y / d * limit)
    }

    private func layoutCells() {
        guard bounds.width > 0, bounds.height > 0, !cells.isEmpty else { return }
        let center = NSPoint(x: bounds.midX + panOffset.x, y: bounds.midY + panOffset.y)
        let viewCenter = NSPoint(x: bounds.midX, y: bounds.midY)
        let pitch = ringPitch
        let falloff = pitch * 3.4   // 距屏心 3.4 环距衰减到最小尺寸

        for (i, cell) in cells.enumerated() {
            let ring = Self.ring(of: i)
            let posInRing = i - Self.firstIndexOfRing(ring)
            let angle: CGFloat = ring == 0 ? 0
                : CGFloat(posInRing) * (360 / CGFloat(6 * ring)) + CGFloat(ring) * 30
            let rad = angle * .pi / 180
            let radius = CGFloat(ring) * pitch
            let bx = center.x + sin(rad) * radius
            let by = center.y - cos(rad) * radius
            // 蜂窝效果核心（M3 反馈"永远中间最大没有变化"）：大小/透明度由到屏幕中心的
            // 实时距离决定——平移蜂窝时图标随位置连续变大变小，而不是固定环号的静态排布
            let dist = hypot(bx - viewCenter.x, by - viewCenter.y)
            let scale = max(0.45, 1 - dist / falloff)
            let w = effCellWidth * scale
            let h = effCellHeight * scale
            cell.applyMetrics(cellWidth: w, cellHeight: h, iconSize: effIconSize * scale)
            cell.frame.origin = NSPoint(x: bx - w / 2, y: by - h / 2)
            cell.alphaValue = max(0.45, scale)
            cell.setLabel(hidden: scale < 0.7 && i != selectedIndex)
            cell.setSelected(i == selectedIndex)
        }
    }

    /// 第 i 格落在第几环：环 k 容量 6k，容量前缀和 1+6+12+…
    private static func ring(of i: Int) -> Int {
        if i == 0 { return 0 }
        var remaining = i, k = 0
        while remaining > 0 {
            k += 1
            remaining -= 6 * k
        }
        return k
    }

    private static func firstIndexOfRing(_ ring: Int) -> Int {
        guard ring > 0 else { return 0 }   // 第 0 环是中心格本身；1..<0 是非法区间（SIGILL）
        // 环 k 容量 6k：前缀和 Σ6j + 1（环1: 6项 → 环2从7起，环3从19起）
        return (1..<ring).reduce(0) { $0 + 6 * $1 } + 1
    }

    override func scrollWheel(with event: NSEvent) {
        // Apple Watch 式滚动：滚轮平移整个蜂窝（触控板细腻跟随，普通鼠标滚轮一格走远些），边界内滑动
        let k: CGFloat = event.hasPreciseScrollingDeltas ? 2.5 : 10
        panTarget = clampedPan(NSPoint(
            x: panTarget.x - event.scrollingDeltaX * k,
            y: panTarget.y - event.scrollingDeltaY * k
        ))
        panVelocity = .zero
    }

    func moveSelection(dx: Int, dy: Int) {
        // 方向键按"六边形邻居"移动：左右 = 环内相邻，上下 = 内外环
        guard !entries.isEmpty, let cur = selectedIndex else { return }
        let ring = Self.ring(of: cur)
        var next = cur
        if dx != 0 {
            let count = 6 * max(1, ring)
            let pos = cur - Self.firstIndexOfRing(ring)
            next = Self.firstIndexOfRing(ring) + (pos + dx + count) % count
        } else if dy != 0 {
            let targetRing = max(0, ring + dy)
            next = min(entries.count - 1, Self.firstIndexOfRing(targetRing))
        }
        selectedIndex = min(max(0, next), entries.count - 1)
        needsLayout = true
    }

    func activateSelected() {
        guard let idx = selectedIndex, idx < entries.count else { return }
        onActivate?(entries[idx])
    }

    // 鼠标：点击未选中项 = 选中（对齐圆盘/搁架），再点 = 启动；拖动 = Apple Watch 式平移（带惯性）；轻点空白复位
    private var pressEntry: Entry?
    private var pressIndex: Int?
    private var panStart: NSPoint?
    private var lastPanDelta = NSPoint.zero

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        pressIndex = cells.firstIndex { NSPointInRect(p, $0.frame) }
        pressEntry = pressIndex.map { entries[$0] }
        panStart = p
        panVelocity = .zero
        isDraggingPan = false
        panAccum = 0
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = panStart else { return }
        let p = convert(event.locationInWindow, from: nil)
        let dx = p.x - start.x, dy = p.y - start.y
        panTarget = clampedPan(NSPoint(x: panTarget.x + dx, y: panTarget.y + dy))
        lastPanDelta = NSPoint(x: dx, y: dy)
        panStart = p
        // 位移超过 4pt 才算拖动（避免点击时的微小抖动误判）
        panAccum += hypot(dx, dy)
        if panAccum > 4 { isDraggingPan = true }
    }

    override func mouseUp(with event: NSEvent) {
        if isDraggingPan {
            // 松手惯性：最后一帧位移延续并衰减（Apple Watch 手感）
            panVelocity = NSPoint(
                x: max(-40, min(40, lastPanDelta.x)),
                y: max(-40, min(40, lastPanDelta.y))
            )
        } else if let idx = pressIndex {
            if idx == selectedIndex {
                onActivate?(entries[idx])   // 已选中的再点 = 启动
            } else {
                selectedIndex = idx          // 未选中 = 选中
                needsLayout = true
            }
        } else if pressEntry == nil {
            panTarget = .zero   // 轻点空白复位
            panVelocity = .zero
        }
        pressEntry = nil
        pressIndex = nil
        panStart = nil
        isDraggingPan = false
    }
}

// MARK: - Ring 圆盘（tech-design §8.1：同心圆环旋转、选中项放大、回车启动）

final class RingView: NSView, LauncherLayout {

    private var entries: [Entry] = []
    private var cells: [GridCell] = []
    private var focusIndex = 0
    private var currentAngle: CGFloat = 0
    private var targetAngle: CGFloat = 0
    private var ticker: Timer?

    var onActivate: ((Entry) -> Void)?

    var context: LayoutContext = .launcher
    var metrics: LayoutMetrics = .launcher

    var itemCount: Int { entries.count }
    var visibleCells: [NSView] { cells }

    func update(entries newEntries: [Entry]) {
        // 由内环到外环常用度递减（PRD §5）
        entries = newEntries.sorted {
            UsageStore.count(for: $0.hiddenKey) > UsageStore.count(for: $1.hiddenKey)
        }
        cells.forEach { $0.removeFromSuperview() }
        cells = LayoutGeometry.makeCells(entries: entries, in: self, context: context)
        focusIndex = entries.isEmpty ? 0 : 0
        alignAngle()
        needsLayout = true
    }

    override var isFlipped: Bool { true }

    private var auditCount = 0
    override func setFrameOrigin(_ newOrigin: NSPoint) {
        let t0 = layer?.affineTransform() ?? .identity
        let nonID = !t0.isIdentity
        super.setFrameOrigin(newOrigin)
        if nonID, CommandLine.arguments.contains("--home-audit"), auditCount < 3 {
            auditCount += 1
            let t1 = layer?.affineTransform() ?? .identity
            print("[home-audit] setFrameOrigin: before-nonidentity=\(nonID) after-identity=\(t1.isIdentity)")
        }
    }
    override func setFrameSize(_ newSize: NSSize) {
        let t0 = layer?.affineTransform() ?? .identity
        let nonID = !t0.isIdentity
        super.setFrameSize(newSize)
        if nonID, CommandLine.arguments.contains("--home-audit"), auditCount < 3 {
            auditCount += 1
            let t1 = layer?.affineTransform() ?? .identity
            print("[home-audit] setFrameSize: before-nonidentity=\(nonID) after-identity=\(t1.isIdentity)")
        }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            ticker = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                self?.tick()
            }
        } else {
            ticker?.invalidate()
            ticker = nil
        }
    }

    /// 角度以 0.2 系数追赶目标：自带减速吸附感（tech-design §8.1）
    private func tick() {
        guard abs(currentAngle - targetAngle) > 0.05 else { return }
        currentAngle += (targetAngle - currentAngle) * 0.2
        needsLayout = true
    }

    private func alignAngle() {
        let angles = ringAngles()
        guard focusIndex < angles.count else { return }
        targetAngle = -angles[focusIndex]
    }

    /// 各条目相对基准角度（度）；焦点项旋转后到达正上方（-90°方向即基准 0°）
    private func ringAngles() -> [CGFloat] {
        let n = max(1, entries.count)
        return (0..<n).map { CGFloat($0) * 360 / CGFloat(n) }
    }

    override func layout() {
        super.layout()
        layoutCells()
    }

    private func layoutCells() {
        guard bounds.width > 0, bounds.height > 0, !cells.isEmpty else { return }
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        let radius = min(bounds.width, bounds.height) * 0.30
        let angles = ringAngles()

        for (i, cell) in cells.enumerated() {
            let angle = angles[i] + currentAngle
            let rad = (angle - 90) * .pi / 180   // 焦点项转到正上方
            let cx = center.x + cos(rad) * radius
            let cy = center.y + sin(rad) * radius
            let focused = i == focusIndex
            let scale: CGFloat = focused ? 1.45 : 1.0
            let w = effCellWidth * scale
            let h = effCellHeight * scale
            cell.applyMetrics(cellWidth: w, cellHeight: h, iconSize: effIconSize * scale)
            cell.frame.origin = NSPoint(x: cx - w / 2, y: cy - h / 2)
            cell.alphaValue = focused ? 1 : 0.6
            cell.setLabel(hidden: !focused)   // 只有选中项显示名称（放大居中，PRD §5）
            cell.setSelected(focused)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        // 滚轮 = 旋转选中（每格 = 360/n）
        let delta = event.scrollingDeltaY
        if abs(delta) > 1 {
            rotateSelection(delta > 0 ? -1 : 1)
        }
    }

    private func rotateSelection(_ delta: Int) {
        guard !entries.isEmpty else { return }
        focusIndex = (focusIndex + delta + entries.count) % entries.count
        alignAngle()
    }

    func moveSelection(dx: Int, dy: Int) {
        if dx != 0 { rotateSelection(dx) }
        if dy != 0 { rotateSelection(dy) }
    }

    func activateSelected() {
        guard focusIndex < entries.count else { return }
        onActivate?(entries[focusIndex])
    }

    // 鼠标：点击格子启动，点空白收起（桌面层空白点击不收起）
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let idx = cells.firstIndex(where: { NSPointInRect(p, $0.frame) }) {
            if idx == focusIndex {
                onActivate?(entries[idx])
            } else {
                focusIndex = idx
                alignAngle()
            }
        } else if context == .launcher {
            PanelController.shared.dismiss()
        }
    }
}

// MARK: - Shelf 搁架（tech-design §8.1：单行大图标横滚、聚焦项放大、搜索时强制切换）

final class ShelfView: NSView, LauncherLayout {

    private var entries: [Entry] = []
    private var cells: [GridCell] = []
    private(set) var focusIndex = 0
    private var displayIndex: CGFloat = 0   // 连续插值位置，缓动追赶 focusIndex（丝滑滚动）
    private var scrollAccum: CGFloat = 0
    private var ticker: Timer?

    var onActivate: ((Entry) -> Void)?

    var context: LayoutContext = .launcher
    var metrics: LayoutMetrics = .launcher

    var itemCount: Int { entries.count }
    var visibleCells: [NSView] { cells }

    private var auditCount = 0
    override func setFrameOrigin(_ newOrigin: NSPoint) {
        let t0 = layer?.affineTransform() ?? .identity
        let nonID = !t0.isIdentity
        super.setFrameOrigin(newOrigin)
        if nonID, CommandLine.arguments.contains("--home-audit"), auditCount < 3 {
            auditCount += 1
            let t1 = layer?.affineTransform() ?? .identity
            print("[home-audit] setFrameOrigin: before-nonidentity=\(nonID) after-identity=\(t1.isIdentity)")
        }
    }
    override func setFrameSize(_ newSize: NSSize) {
        let t0 = layer?.affineTransform() ?? .identity
        let nonID = !t0.isIdentity
        super.setFrameSize(newSize)
        if nonID, CommandLine.arguments.contains("--home-audit"), auditCount < 3 {
            auditCount += 1
            let t1 = layer?.affineTransform() ?? .identity
            print("[home-audit] setFrameSize: before-nonidentity=\(nonID) after-identity=\(t1.isIdentity)")
        }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            ticker = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                guard let self, abs(displayIndex - CGFloat(focusIndex)) > 0.002 else { return }
                displayIndex += (CGFloat(focusIndex) - displayIndex) * 0.22
                needsLayout = true
            }
        } else {
            ticker?.invalidate()
            ticker = nil
        }
    }

    func update(entries newEntries: [Entry]) {
        entries = newEntries
        cells.forEach { $0.removeFromSuperview() }
        cells = LayoutGeometry.makeCells(entries: entries, in: self, context: context)
        focusIndex = 0
        displayIndex = 0
        needsLayout = true
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        layoutCells()
    }

    private func layoutCells() {
        guard bounds.width > 0, bounds.height > 0, !cells.isEmpty else { return }
        let centerY = bounds.midY
        let focusSize = effIconSize * 1.4
        let pitch = focusSize + 44
        let baseSize = effIconSize

        for (i, cell) in cells.enumerated() {
            // 连续距离插值：图标大小 / 透明度 / 标签随与焦点的距离平滑渐变
            let d = CGFloat(i) - displayIndex
            let proximity = max(0, 1 - min(abs(d), 1))
            let iconSize = baseSize + (focusSize - baseSize) * proximity
            let w = effCellWidth * (iconSize / baseSize)
            let h = effCellHeight * (iconSize / baseSize)
            cell.applyMetrics(cellWidth: w, cellHeight: h, iconSize: iconSize)
            let x = bounds.midX + d * pitch - w / 2
            cell.frame.origin = NSPoint(x: x, y: centerY - h / 2)
            cell.alphaValue = 0.65 + 0.35 * proximity
            cell.setLabel(hidden: proximity < 0.85)
            cell.setSelected(i == focusIndex)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        // 左右滚 = 移动焦点
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        let delta = abs(dx) > abs(dy) ? dx : dy
        scrollAccum += delta
        let threshold = event.hasPreciseScrollingDeltas ? GridView.Const.trackpadThreshold : GridView.Const.wheelThreshold
        if scrollAccum < -threshold {
            scrollAccum = 0
            moveFocus(1)
        } else if scrollAccum > threshold {
            scrollAccum = 0
            moveFocus(-1)
        }
    }

    private func moveFocus(_ delta: Int) {
        guard !entries.isEmpty else { return }
        focusIndex = max(0, min(entries.count - 1, focusIndex + delta))
        needsLayout = true
    }

    func moveSelection(dx: Int, dy: Int) {
        if dx != 0 { moveFocus(dx) }
        if dy != 0 { moveFocus(dy) }
    }

    func activateSelected() {
        guard focusIndex < entries.count else { return }
        onActivate?(entries[focusIndex])
    }

    // 鼠标：点击格子启动（含切换焦点），点空白收起（桌面层空白点击不收起）
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let idx = cells.firstIndex(where: { NSPointInRect(p, $0.frame) }) {
            if idx == focusIndex {
                onActivate?(entries[idx])
            } else {
                focusIndex = idx
                needsLayout = true
            }
        } else if context == .launcher {
            PanelController.shared.dismiss()
        }
    }
}

// MARK: - Sphere 星球（tech-design §8.1：斐波那契球面 + 纯 2D 透视投影，参考 Moon Launcher）
// 图标布满可旋转球面：拖动/滚轮转动（yaw+pitch、缓动+惯性），正面大而亮、背面剔除。
// 不引入 SceneKit——球面点旋转后投影 scale = f/(f+z)，复用 GridCell frame/alpha。

final class SphereView: NSView, LauncherLayout {

    private enum Const {
        static let pitchLimit: CGFloat = 72        // 两极透视畸变，pitch 上限（度）
        static let focusScale: CGFloat = 2.2       // f = 球半径倍数（tech-design §8.1）
        static let minAlpha: CGFloat = 0.22        // 背面最暗
        static let cullZ: CGFloat = -0.45          // z 低于此值（背面深处）剔除（收紧使画面更干净）
        static let dragRadPerPt: CGFloat = 0.005   // 拖动角速度（弧度/点）
        static let wheelRadPerDelta: CGFloat = 0.004
        // 球面图标基准（M3 反馈：直接用网格 112pt + 正面 1.9x 放大过于巨大）
        static let baseScale: CGFloat = 0.52       // 基准 = 网格格子的 52%（≈58pt 图标）
        static let maxScale: CGFloat = 1.3         // 正面透视放上限（原 1.9x）
        static let labelFrontZ: CGFloat = 0.88     // 只有足够靠前的图标显示名称
    }

    private var entries: [Entry] = []
    private var cells: [GridCell] = []
    private var selectedIndex: Int?
    // 旋转状态：yaw 无界，pitch 夹在 ±pitchLimit；滚轮/拖动写目标角度，ticker 缓动 + 惯性
    private var yaw: CGFloat = 0
    private var pitch: CGFloat = 0
    private var targetYaw: CGFloat = 0
    private var targetPitch: CGFloat = 0
    private var velYaw: CGFloat = 0
    private var velPitch: CGFloat = 0
    private var isDragging = false
    private var panStart: NSPoint?
    private var lastPanDelta = NSPoint.zero
    private var dragAccum: CGFloat = 0
    private var pressIndex: Int?
    private var ticker: Timer?
    /// 当前子视图层级顺序（深度排序，变了才重排）
    private var zOrder: [Int] = []

    var onActivate: ((Entry) -> Void)?

    var context: LayoutContext = .launcher
    var metrics: LayoutMetrics = .launcher

    var itemCount: Int { entries.count }
    var visibleCells: [NSView] { cells }

    private var auditCount = 0
    override func setFrameOrigin(_ newOrigin: NSPoint) {
        let t0 = layer?.affineTransform() ?? .identity
        let nonID = !t0.isIdentity
        super.setFrameOrigin(newOrigin)
        if nonID, CommandLine.arguments.contains("--home-audit"), auditCount < 3 {
            auditCount += 1
            let t1 = layer?.affineTransform() ?? .identity
            print("[home-audit] setFrameOrigin: before-nonidentity=\(nonID) after-identity=\(t1.isIdentity)")
        }
    }
    override func setFrameSize(_ newSize: NSSize) {
        let t0 = layer?.affineTransform() ?? .identity
        let nonID = !t0.isIdentity
        super.setFrameSize(newSize)
        if nonID, CommandLine.arguments.contains("--home-audit"), auditCount < 3 {
            auditCount += 1
            let t1 = layer?.affineTransform() ?? .identity
            print("[home-audit] setFrameSize: before-nonidentity=\(nonID) after-identity=\(t1.isIdentity)")
        }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            // 120Hz 驱动；常数按帧率归一（60Hz 的 0.2 缓动/0.92 衰减 → 0.1054/0.959），
            // 角速度按半步施加保持惯性手感不变
            ticker = Timer.scheduledTimer(withTimeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
                guard let self else { return }
                // 松手惯性：角速度逐帧衰减
                if !isDragging {
                    targetYaw += velYaw * 0.5
                    targetPitch = Self.clampedPitch(targetPitch + velPitch * 0.5)
                    velYaw *= 0.959
                    velPitch *= 0.959
                    if abs(velYaw) < 0.00025 { velYaw = 0 }
                    if abs(velPitch) < 0.00025 { velPitch = 0 }
                }
                // 角度缓动追赶（丝滑感）
                let dy = targetYaw - yaw, dp = targetPitch - pitch
                if abs(dy) > 0.0004 || abs(dp) > 0.0004 {
                    yaw += dy * 0.1054
                    pitch += dp * 0.1054
                    needsLayout = true
                }
            }
        } else {
            ticker?.invalidate()
            ticker = nil
        }
    }

    func update(entries newEntries: [Entry]) {
        // 常用度降序分配点位：最常用落在初始正面（PRD §5）
        entries = newEntries.sorted {
            UsageStore.count(for: $0.hiddenKey) > UsageStore.count(for: $1.hiddenKey)
        }
        cells.forEach { $0.removeFromSuperview() }
        cells = LayoutGeometry.makeCells(entries: entries, in: self, context: context)
        selectedIndex = entries.isEmpty ? nil : 0
        zOrder = []
        needsLayout = true
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        layoutCells()
    }

    private static func clampedPitch(_ degrees: CGFloat) -> CGFloat {
        max(-Const.pitchLimit, min(Const.pitchLimit, degrees))
    }

    /// 斐波那契球面均匀布点（黄金角 137.5°）：两极不堆叠、整体均匀（tech-design §8.1）
    private func spherePoint(for index: Int) -> (x: CGFloat, y: CGFloat, z: CGFloat) {
        let n = max(1, entries.count)
        let k = (CGFloat(index) + 0.5) / CGFloat(n)
        let phi = acos(1 - 2 * k)                    // 极角 [0, π]
        let theta = CGFloat(index) * 2.399963229728653   // 黄金角（弧度）
        let sinPhi = sin(phi)
        return (sinPhi * cos(theta), sinPhi * sin(theta), cos(phi))
    }

    private func layoutCells() {
        guard bounds.width > 0, bounds.height > 0, !cells.isEmpty else { return }
        let radius = min(bounds.width, bounds.height) * 0.33
        let f = radius * Const.focusScale
        let cx = bounds.midX, cy = bounds.midY
        let yawRad = yaw * .pi / 180
        let pitchRad = pitch * .pi / 180
        let cyaw = cos(yawRad), syaw = sin(yawRad)
        let cpitch = cos(pitchRad), spitch = sin(pitchRad)
        let baseW = effCellWidth * Const.baseScale
        let baseH = effCellHeight * Const.baseScale
        let baseIcon = effIconSize * Const.baseScale

        var depths: [(index: Int, z: CGFloat)] = []
        depths.reserveCapacity(cells.count)

        for (i, cell) in cells.enumerated() {
            let p = spherePoint(for: i)
            // 先绕竖直轴 yaw，再绕水平轴 pitch（tech-design §8.1 旋转模型）
            let x1 = p.x * cyaw + p.z * syaw
            let z1 = -p.x * syaw + p.z * cyaw
            let y2 = p.y * cpitch - z1 * spitch
            let z2 = p.y * spitch + z1 * cpitch   // 正面 = +1

            // 背面深处剔除
            guard z2 > Const.cullZ else {
                cell.isHidden = true
                continue
            }
            cell.isHidden = false

            // 透视投影：scale = f / (f + z·radius)，正面 z2>0 时 scale > 1
            let zDepth = -z2 * radius
            let scale = max(0.35, min(Const.maxScale, f / max(f * 0.4, f + zDepth)))
            let w = baseW * scale
            let h = baseH * scale
            cell.applyMetrics(cellWidth: w, cellHeight: h, iconSize: baseIcon * scale)
            cell.frame.origin = NSPoint(x: cx + x1 * radius * scale - w / 2, y: cy - y2 * radius * scale - h / 2)

            // 深度视觉：alpha 随 z 平滑渐变（平滑步 s 曲线，中带过渡更自然）
            let t = max(0, min(1, (z2 - Const.cullZ) / (1 - Const.cullZ)))
            let s = t * t * (3 - 2 * t)   // smoothstep
            cell.alphaValue = Const.minAlpha + (1 - Const.minAlpha) * s
            cell.setLabel(hidden: z2 < Const.labelFrontZ && i != selectedIndex)
            cell.setSelected(i == selectedIndex)
            depths.append((i, z2))
        }

        // 深度排序决定遮挡层级（z 小 = 远 = 先加，被近处盖住）。
        // 滞回防抖：只在前 6 名顺序变化时才重排子视图（旋转中逐帧重排会闪跳）
        let order = depths.sorted { $0.z < $1.z }.map { $0.index }
        if order.suffix(6) != Array(zOrder.suffix(6)) {
            zOrder = order
            for i in order { addSubview(cells[i]) }   // addSubview 重追加 = 调整层级
        }

        // 正面最前 = 选中项（键盘旋转时焦点自然落在转过来的图标上）
        if let front = depths.max(by: { $0.z < $1.z }) {
            selectedIndex = front.index
        }
    }

    /// 搜索命中：把第 index 个条目转到正面（tech-design §8.1 招牌交互，Panel 搜索时调用）
    func focus(index: Int) {
        guard index >= 0, index < entries.count else { return }
        let p = spherePoint(for: index)
        // 逆解旋转角：yaw 归零水平分量、pitch 归零垂直分量，使该点转到 (0, 0, +1)
        let z1 = hypot(p.x, p.z)
        var target = atan2(-p.x, p.z) * 180 / .pi
        // 取离当前 yaw 最近的等价角，避免绕远路转一整圈
        target += 360 * round((yaw - target) / 360)
        targetYaw = target
        targetPitch = Self.clampedPitch(atan2(p.y, max(0.0001, z1)) * 180 / .pi)
        velYaw = 0
        velPitch = 0
    }

    override func scrollWheel(with event: NSEvent) {
        // 滚轮转动球体（水平=yaw、垂直=pitch；pitch 有两极限制）
        let k = Const.wheelRadPerDelta
        targetYaw -= event.scrollingDeltaX * k * 180 / .pi
        targetPitch = Self.clampedPitch(targetPitch - event.scrollingDeltaY * k * 180 / .pi)
        velYaw = 0
        velPitch = 0
    }

    func moveSelection(dx: Int, dy: Int) {
        // 方向键 = 转动球体（转过来的图标自动成为选中项，见 layoutCells 的正面归属）
        targetYaw += CGFloat(dx) * 22
        targetPitch = Self.clampedPitch(targetPitch - CGFloat(dy) * 16)
    }

    func activateSelected() {
        guard let idx = selectedIndex, idx < entries.count else { return }
        onActivate?(entries[idx])
    }

    // 鼠标：拖动转动球体（带惯性）；点击未选中 = 选中、再点 = 启动；空白收起由 Panel 处理
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        pressIndex = cells.firstIndex { !$0.isHidden && NSPointInRect(p, $0.frame) }
        panStart = p
        isDragging = false
        dragAccum = 0
        velYaw = 0
        velPitch = 0
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = panStart else { return }
        let p = convert(event.locationInWindow, from: nil)
        let dx = p.x - start.x, dy = p.y - start.y
        // 拖动 = 抓住球面转动：手指向右 → 正面图标向右移动
        targetYaw += dx * Const.dragRadPerPt * 180 / .pi
        targetPitch = Self.clampedPitch(targetPitch - dy * Const.dragRadPerPt * 180 / .pi)
        lastPanDelta = NSPoint(x: dx, y: dy)
        panStart = p
        dragAccum += hypot(dx, dy)
        if dragAccum > 4 { isDragging = true }
    }

    override func mouseUp(with event: NSEvent) {
        if isDragging {
            // 松手惯性：末帧角速度延续并衰减（对齐蜂窝的 Apple Watch 手感）
            velYaw = max(-0.06, min(0.06, lastPanDelta.x * Const.dragRadPerPt))
            velPitch = max(-0.06, min(0.06, -lastPanDelta.y * Const.dragRadPerPt))
        } else if let idx = pressIndex {
            if idx == selectedIndex {
                onActivate?(entries[idx])   // 已选中的再点 = 启动
            } else {
                selectedIndex = idx          // 未选中 = 选中并把球面转到正面
                focus(index: idx)
            }
        }
        pressIndex = nil
        panStart = nil
        isDragging = false
    }
}
