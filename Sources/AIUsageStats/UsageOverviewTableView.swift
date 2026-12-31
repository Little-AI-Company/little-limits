import AppKit
import UsageCore

@MainActor
final class UsageOverviewTableView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    var onOpenAccount: ((UUID) -> Void)?
    var onRefreshAccount: ((UUID) -> Void)?
    var onAllowKeychain: ((UUID) -> Void)?
    var onReconnectAccount: ((UUID) -> Void)?
    var onRenameAccount: ((UUID) -> Void)?
    var onToggleMenuBar: ((UUID) -> Void)?
    var showsInMenuBar: ((UUID) -> Bool)?
    var canActOnAccounts: (() -> Bool)?
    var canEditAccountMetadata: (() -> Bool)?

    private let scroll = HomeNestedScrollView()
    private let table = OverviewTableView()
    private var rows: [HomeAccountRow] = []
    private var headings = HomeColumnHeadings(session: "5-hour", weekly: "Weekly", other: "Other limits")
    private var showsOtherColumn = true
    private var showsEarnedColumn = true

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        table.style = .fullWidth
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.allowsColumnReordering = false
        table.allowsColumnSelection = false
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = true
        table.selectionHighlightStyle = .regular
        table.gridStyleMask = .solidHorizontalGridLineMask
        table.gridColor = BrandPalette.separator
        table.intercellSpacing = NSSize(width: 8, height: 2)
        table.rowSizeStyle = .custom
        table.usesAlternatingRowBackgroundColors = false
        table.backgroundColor = .clear
        table.headerView = PaperHeaderView()
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openDoubleClickedRow(_:))
        table.onOpenRow = { [weak self] row in self?.openRow(row) }
        table.contextMenuForRow = { [weak self] row in self?.makeContextMenu(for: row) }
        table.setAccessibilityLabel("Account usage")
        for column in Column.all {
            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
            tableColumn.headerCell = PaperHeaderCell(textCell: column.defaultTitle)
            tableColumn.title = column.defaultTitle
            tableColumn.minWidth = column.minimumWidth
            tableColumn.maxWidth = 640
            tableColumn.width = column.initialWidth
            tableColumn.resizingMask = [.autoresizingMask, .userResizingMask]
            tableColumn.headerToolTip = column.help
            table.addTableColumn(tableColumn)
        }
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.verticalScrollElasticity = .none
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.documentView = table
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
        setContentCompressionResistancePriority(NSLayoutConstraint.Priority(250), for: .horizontal)
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize {
        let header = table.headerView?.frame.height ?? 0
        let spacing = table.intercellSpacing.height
        let body = rows.indices.reduce(CGFloat(0)) { $0 + tableView(table, heightOfRow: $1) + spacing }
        return NSSize(width: NSView.noIntrinsicMetric, height: ceil(header + max(body, 40)))
    }

    override func layout() {
        super.layout()
        fitColumnsToClipView()
    }

    private func fitColumnsToClipView() {
        let width = scroll.contentView.bounds.width
        guard width > 1 else { return }
        let visibleIndices = table.tableColumns.indices.filter { !table.tableColumns[$0].isHidden }
        guard let lastVisible = visibleIndices.last else { return }
        let extent = table.rect(ofColumn: lastVisible).maxX
        if abs(extent - width) > 1 { table.sizeToFit() }
    }

    func apply(rows: [HomeAccountRow], headings: HomeColumnHeadings) {
        let nextShowsOther = rows.contains { row in
            if case .meters = row.other { return true }
            return false
        }
        let nextShowsEarned = rows.contains { row in
            if row.provider == .codex { return true }
            if case .meters = row.earned { return true }
            return false
        }
        let visibilityChanged = nextShowsOther != showsOtherColumn || nextShowsEarned != showsEarnedColumn
        let rowsChanged = rows != self.rows
        let headingsChanged = headings != self.headings
        guard rowsChanged || headingsChanged || visibilityChanged else { return }
        let selectedAccountID = self.rows.indices.contains(table.selectedRow) ? self.rows[table.selectedRow].id : nil
        let tableHadFocus = window?.firstResponder === table
        let scrollOrigin = scroll.contentView.bounds.origin
        self.rows = rows
        self.headings = headings
        showsOtherColumn = nextShowsOther
        showsEarnedColumn = nextShowsEarned
        if visibilityChanged {
            setColumn(.other, hidden: !showsOtherColumn)
            setColumn(.earned, hidden: !showsEarnedColumn)
        }
        if headingsChanged { applyHeadings() }
        if rowsChanged || visibilityChanged {
            invalidateIntrinsicContentSize()
            table.reloadData()
            if let selectedAccountID, let row = rows.firstIndex(where: { $0.id == selectedAccountID }) {
                table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            } else {
                table.deselectAll(nil)
            }
            table.sizeToFit()
            table.layoutSubtreeIfNeeded()
            scroll.contentView.scroll(to: scrollOrigin)
            scroll.reflectScrolledClipView(scroll.contentView)
            if tableHadFocus {
                window?.makeFirstResponder(table)
            }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let identifier = NSUserInterfaceItemIdentifier("OverviewRowView")
        if let existing = tableView.makeView(withIdentifier: identifier, owner: self) as? OverviewRowView {
            return existing
        }
        let view = OverviewRowView()
        view.identifier = identifier
        return view
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, rows.indices.contains(row) else { return nil }
        let record = rows[row]
        switch tableColumn.identifier.rawValue {
        case Column.account.rawValue:
            let cell = reuse(tableColumn.identifier, in: tableView) { AccountCell(frame: .zero) }
            cell.onOpen = { [weak self] id in self?.onOpenAccount?(id) }
            cell.render(record)
            return cell
        case Column.session.rawValue:
            let cell = reuse(tableColumn.identifier, in: tableView) { MeterCell(frame: .zero) }
            cell.render(record.session)
            return cell
        case Column.weekly.rawValue:
            let cell = reuse(tableColumn.identifier, in: tableView) { MeterCell(frame: .zero) }
            cell.render(record.weekly)
            return cell
        case Column.other.rawValue:
            let cell = reuse(tableColumn.identifier, in: tableView) { MeterCell(frame: .zero) }
            cell.render(record.other)
            return cell
        case Column.earned.rawValue:
            let cell = reuse(tableColumn.identifier, in: tableView) { MeterCell(frame: .zero) }
            cell.render(record.earned)
            return cell
        case Column.updated.rawValue:
            let cell = reuse(tableColumn.identifier, in: tableView) { UpdatedCell(frame: .zero) }
            cell.render(primary: record.updatedPrimary, secondary: record.updatedSecondary)
            return cell
        default:
            return nil
        }
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard rows.indices.contains(row) else { return 40 }
        let record = rows[row]
        let account = AccountCell.height(for: record)
        var meters = [MeterCell.height(for: record.session), MeterCell.height(for: record.weekly)]
        if showsOtherColumn { meters.append(MeterCell.height(for: record.other)) }
        if showsEarnedColumn { meters.append(MeterCell.height(for: record.earned)) }
        let updated = UpdatedCell.height(primary: record.updatedPrimary, secondary: record.updatedSecondary)
        return max(40, account, updated, meters.max() ?? 0)
    }

    @objc private func openDoubleClickedRow(_ sender: Any?) {
        openRow(table.clickedRow)
    }

    private func openRow(_ row: Int) {
        guard rows.indices.contains(row) else { return }
        onOpenAccount?(rows[row].id)
    }

    private func makeContextMenu(for row: Int) -> NSMenu? {
        guard rows.indices.contains(row) else { return nil }
        let record = rows[row]
        let canAct = canActOnAccounts?() ?? false
        let canEdit = canEditAccountMetadata?() ?? false
        let menu = NSMenu()
        menu.autoenablesItems = false

        let openItem = NSMenuItem(title: "Open Account", action: #selector(contextOpenAccount(_:)), keyEquivalent: "")
        openItem.target = self
        openItem.representedObject = record.id
        openItem.isEnabled = true
        menu.addItem(openItem)

        let refreshItem = NSMenuItem(title: "Refresh Account", action: #selector(contextRefreshAccount(_:)), keyEquivalent: "")
        refreshItem.target = self
        refreshItem.representedObject = record.id
        refreshItem.isEnabled = canAct && onRefreshAccount != nil
        menu.addItem(refreshItem)

        if record.needsKeychainPermission {
            let keychainItem = NSMenuItem(title: "Allow Access…", action: #selector(contextAllowKeychain(_:)), keyEquivalent: "")
            keychainItem.target = self
            keychainItem.representedObject = record.id
            keychainItem.isEnabled = canAct && onAllowKeychain != nil
            menu.addItem(keychainItem)
        }

        if record.canReconnect {
            let reconnectItem = NSMenuItem(title: "Reconnect…", action: #selector(contextReconnectAccount(_:)), keyEquivalent: "")
            reconnectItem.target = self
            reconnectItem.representedObject = record.id
            reconnectItem.isEnabled = canAct && onReconnectAccount != nil
            menu.addItem(reconnectItem)
        }

        menu.addItem(.separator())

        let renameItem = NSMenuItem(title: "Rename…", action: #selector(contextRenameAccount(_:)), keyEquivalent: "")
        renameItem.target = self
        renameItem.representedObject = record.id
        renameItem.isEnabled = canEdit && onRenameAccount != nil
        menu.addItem(renameItem)

        let menuBarItem = NSMenuItem(title: "Show in Menu Bar", action: #selector(contextToggleMenuBar(_:)), keyEquivalent: "")
        menuBarItem.target = self
        menuBarItem.representedObject = record.id
        menuBarItem.state = showsInMenuBar?(record.id) == true ? .on : .off
        menuBarItem.isEnabled = canEdit && onToggleMenuBar != nil
        menu.addItem(menuBarItem)

        return menu
    }

    @objc private func contextOpenAccount(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        onOpenAccount?(id)
    }

    @objc private func contextRefreshAccount(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        onRefreshAccount?(id)
    }

    @objc private func contextAllowKeychain(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        onAllowKeychain?(id)
    }

    @objc private func contextReconnectAccount(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        onReconnectAccount?(id)
    }

    @objc private func contextRenameAccount(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        onRenameAccount?(id)
    }

    @objc private func contextToggleMenuBar(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        onToggleMenuBar?(id)
    }

    private func setColumn(_ column: Column, hidden: Bool) {
        guard let tableColumn = table.tableColumns.first(where: { $0.identifier.rawValue == column.rawValue }) else { return }
        if tableColumn.isHidden != hidden {
            tableColumn.isHidden = hidden
        }
    }

    private func applyHeadings() {
        title(headings.session, for: .session, help: HomeInterfaceFormatting.sessionColumnHelp)
        title(headings.weekly, for: .weekly, help: HomeInterfaceFormatting.weeklyColumnHelp)
        title(headings.other, for: .other, help: HomeInterfaceFormatting.otherColumnHelp)
        title(Column.earned.defaultTitle, for: .earned, help: HomeInterfaceFormatting.earnedColumnHelp)
        title("Updated", for: .updated, help: HomeInterfaceFormatting.updatedColumnHelp)
        title("Account", for: .account, help: "Your account and its plan. Choose one to see more.")
    }

    private func title(_ title: String, for column: Column, help: String) {
        guard let tableColumn = table.tableColumns.first(where: { $0.identifier.rawValue == column.rawValue }) else { return }
        tableColumn.title = title
        tableColumn.headerToolTip = help
    }

    private func reuse<View: NSView>(_ identifier: NSUserInterfaceItemIdentifier, in table: NSTableView, make: () -> View) -> View {
        if let existing = table.makeView(withIdentifier: identifier, owner: self) as? View {
            return existing
        }
        let view = make()
        view.identifier = identifier
        return view
    }
}

private enum Column: String, CaseIterable {
    case account
    case session
    case weekly
    case other
    case earned
    case updated

    static var all: [Column] { allCases }

    var defaultTitle: String {
        switch self {
        case .account: "Account"
        case .session: "5-hour"
        case .weekly: "Weekly"
        case .other: "Other limits"
        case .earned: "Earned resets"
        case .updated: "Updated"
        }
    }

    var minimumWidth: CGFloat {
        switch self {
        case .account: 186
        case .session, .weekly: 120
        case .other: 120
        case .earned: 112
        case .updated: 84
        }
    }

    var initialWidth: CGFloat {
        switch self {
        case .account: 196
        case .session, .weekly: 150
        case .other: 146
        case .earned: 120
        case .updated: 86
        }
    }

    var help: String {
        switch self {
        case .account: "Your account and its plan. Choose one to see more."
        case .session: HomeInterfaceFormatting.sessionColumnHelp
        case .weekly: HomeInterfaceFormatting.weeklyColumnHelp
        case .other: HomeInterfaceFormatting.otherColumnHelp
        case .earned: HomeInterfaceFormatting.earnedColumnHelp
        case .updated: HomeInterfaceFormatting.updatedColumnHelp
        }
    }
}

@MainActor
private final class OverviewTableView: NSTableView {
    var onOpenRow: ((Int) -> Void)?
    var contextMenuForRow: ((Int) -> NSMenu?)?

    private var hoveredRow = -1

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds,
                                      options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                      owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        setHoveredRow(row(at: point))
        super.mouseMoved(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        setHoveredRow(-1)
        super.mouseExited(with: event)
    }

    override func keyDown(with event: NSEvent) {
        switch event.charactersIgnoringModifiers {
        case "\r", "\u{3}":
            if selectedRow >= 0 {
                onOpenRow?(selectedRow)
                return
            }
        default:
            break
        }
        super.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let targetRow = row(at: point)
        guard targetRow >= 0 else { return nil }
        selectRowIndexes(IndexSet(integer: targetRow), byExtendingSelection: false)
        return contextMenuForRow?(targetRow)
    }

    override func reloadData() {
        hoveredRow = -1
        super.reloadData()
    }

    private func setHoveredRow(_ next: Int) {
        guard next != hoveredRow else { return }
        let previous = hoveredRow
        hoveredRow = next
        if previous >= 0, previous < numberOfRows,
           let view = rowView(atRow: previous, makeIfNecessary: false) as? OverviewRowView {
            view.isHovered = false
        }
        if next >= 0, next < numberOfRows,
           let view = rowView(atRow: next, makeIfNecessary: false) as? OverviewRowView {
            view.isHovered = true
        }
    }
}

@MainActor
private final class OverviewRowView: NSTableRowView {
    var isHovered = false {
        didSet {
            if oldValue != isHovered { needsDisplay = true }
        }
    }

    override var isEmphasized: Bool {
        get { false }
        set {}
    }

    override func drawBackground(in dirtyRect: NSRect) {
        if isHovered && !isSelected {
            BrandPalette.contentBackground.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 2), xRadius: 10, yRadius: 10).fill()
        }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        BrandPalette.selectedContentBackground.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 2), xRadius: 10, yRadius: 10).fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

@MainActor
private final class PaperHeaderView: NSTableHeaderView {
    override func draw(_ dirtyRect: NSRect) {
        BrandPalette.raisedBackground.setFill()
        dirtyRect.fill()
        super.draw(dirtyRect)
        let pixel = 1.0 / (window?.backingScaleFactor ?? 2.0)
        BrandPalette.separator.setFill()
        NSRect(x: 0, y: bounds.maxY - pixel, width: bounds.width, height: pixel).fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

private final class PaperHeaderCell: NSTableHeaderCell {
    override init(textCell string: String) {
        super.init(textCell: string)
        font = BrandTypography.rounded(size: 12)
        textColor = BrandPalette.secondaryLabel
    }

    required init(coder: NSCoder) {
        super.init(coder: coder)
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        BrandPalette.raisedBackground.setFill()
        cellFrame.fill()
        let pixel = 1.0 / (controlView.window?.backingScaleFactor ?? 2.0)
        BrandPalette.separator.setFill()
        let hairline = controlView.isFlipped ? cellFrame.maxY - pixel : cellFrame.minY
        NSRect(x: cellFrame.minX, y: hairline, width: cellFrame.width, height: pixel).fill()
        drawInterior(withFrame: cellFrame, in: controlView)
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: BrandTypography.rounded(size: 12),
            .foregroundColor: BrandPalette.secondaryLabel,
            .paragraphStyle: paragraph
        ]
        let text = stringValue as NSString
        let size = text.size(withAttributes: attributes)
        let rect = NSRect(x: cellFrame.minX + 4,
                          y: cellFrame.minY + (cellFrame.height - size.height) / 2,
                          width: max(0, cellFrame.width - 8),
                          height: size.height)
        text.draw(in: rect, withAttributes: attributes)
    }
}

@MainActor
private final class AccountCell: NSTableCellView {
    var onOpen: ((UUID) -> Void)?

    private let icon = NSImageView()
    private let titleLine = NSStackView()
    private let planField = HomeText.label("", size: 12, color: BrandPalette.secondaryLabel)
    private let useFirstStack = NSStackView()
    private let identityField = HomeText.label("", size: 12, color: BrandPalette.secondaryLabel)
    private let statusField = HomeText.label("", size: 12)
    private let statusLine = NSStackView()
    private var titleButton: HomeAccountLinkButton?
    private var statusSymbol: NSImageView?
    private let lines = NSStackView()
    private var currentRowID: UUID?
    private var currentTitle = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.imageScaling = .scaleProportionallyDown
        planField.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        planField.setContentHuggingPriority(.required, for: .horizontal)

        useFirstStack.orientation = .horizontal
        useFirstStack.alignment = .centerY
        useFirstStack.spacing = 3
        if let image = NSImage(systemSymbolName: "arrow.right.circle.fill", accessibilityDescription: "Use first")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)) {
            let symbol = HomePassImageView(image: image)
            symbol.contentTintColor = BrandPalette.markBlue
            symbol.setAccessibilityElement(false)
            useFirstStack.addArrangedSubview(symbol)
        }
        let useFirstLabel = HomeText.label("Use first", size: 11, weight: .medium, color: BrandPalette.markBlue)
        useFirstLabel.setContentHuggingPriority(.required, for: .horizontal)
        useFirstLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        useFirstLabel.setAccessibilityElement(false)
        useFirstStack.addArrangedSubview(useFirstLabel)
        useFirstStack.isHidden = true

        titleLine.orientation = .horizontal
        titleLine.alignment = .centerY
        titleLine.spacing = 6
        titleLine.detachesHiddenViews = true
        titleLine.addArrangedSubview(planField)

        statusLine.orientation = .horizontal
        statusLine.alignment = .centerY
        statusLine.spacing = 4
        statusLine.addArrangedSubview(statusField)

        lines.orientation = .vertical
        lines.alignment = .leading
        lines.spacing = 2
        lines.detachesHiddenViews = true
        lines.translatesAutoresizingMaskIntoConstraints = false
        for line in [titleLine, identityField, useFirstStack, statusLine] {
            lines.addArrangedSubview(line)
        }
        addSubview(icon)
        addSubview(lines)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            icon.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.heightAnchor.constraint(equalToConstant: 18),
            lines.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            lines.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            lines.topAnchor.constraint(equalTo: topAnchor, constant: 14)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func render(_ row: HomeAccountRow) {
        let image = ProviderIcons.images[row.provider]
        if icon.image !== image { icon.image = image }
        icon.contentTintColor = BrandPalette.label
        icon.isHidden = image == nil
        if currentTitle != row.title || currentRowID != row.id || titleButton == nil {
            titleButton?.removeFromSuperview()
            let button = HomeAccountLinkButton(title: row.title, size: 13, weight: .semibold, color: BrandPalette.label)
            button.onClick = { [weak self] in
                guard let id = self?.currentRowID else { return }
                self?.onOpen?(id)
            }
            button.setAccessibilityLabel("Open \(row.title)")
            titleLine.insertArrangedSubview(button, at: 0)
            titleButton = button
            currentTitle = row.title
            currentRowID = row.id
        }
        planField.stringValue = row.plan ?? ""
        planField.isHidden = row.plan == nil
        useFirstStack.isHidden = !row.isUseFirst
        useFirstStack.toolTip = row.useFirstReason
        identityField.stringValue = row.identity
        identityField.setAccessibilityLabel(row.identityIsEmail ? "Verified email \(row.identity)" : "Email unavailable")
        statusField.stringValue = row.status ?? ""
        statusLine.isHidden = row.status == nil
        statusSymbol?.removeFromSuperview()
        statusSymbol = nil
        if let state = row.state, let status = row.status, let symbol = HomeText.stateSymbol(state, description: status) {
            statusLine.insertArrangedSubview(symbol, at: 0)
            statusSymbol = symbol
        }
        toolTip = row.toolTip
        setAccessibilityLabel(row.accessibilityLabel)
    }

    static func height(for row: HomeAccountRow) -> CGFloat {
        var height: CGFloat = 28 + 18 + 17
        if row.isUseFirst { height += 18 }
        if row.status != nil { height += 18 }
        return height
    }
}

@MainActor
private final class MeterCell: NSTableCellView {
    private let lines = NSStackView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        lines.orientation = .vertical
        lines.alignment = .leading
        lines.spacing = 12
        lines.translatesAutoresizingMaskIntoConstraints = false
        addSubview(lines)
        NSLayoutConstraint.activate([
            lines.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            lines.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            lines.topAnchor.constraint(equalTo: topAnchor, constant: 14)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func render(_ cell: HomeMeterCell) {
        for view in lines.arrangedSubviews {
            lines.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let records = Self.records(in: cell)
        for record in records {
            let group = NSStackView()
            group.orientation = .vertical
            group.alignment = .leading
            group.spacing = 3
            group.translatesAutoresizingMaskIntoConstraints = false
            for line in record.preface {
                group.addArrangedSubview(HomeText.label(line, size: 12, color: BrandPalette.secondaryLabel))
            }
            if !record.primary.isEmpty {
                let primary = record.isQuiet
                    ? HomeText.label(record.primary, size: 13, color: BrandPalette.secondaryLabel)
                    : HomeText.label(record.primary, size: 15, weight: .semibold, digits: true)
                var value: [NSView] = [primary]
                if let symbol = HomeText.stateSymbol(record.tone, size: 12) { value.insert(symbol, at: 0) }
                if value.count == 1 {
                    group.addArrangedSubview(primary)
                } else {
                    let line = NSStackView(views: value)
                    line.orientation = .horizontal
                    line.alignment = .centerY
                    line.spacing = 4
                    group.addArrangedSubview(line)
                }
                if let fraction = record.remainingFraction {
                    let bar = QuotaBarView()
                    bar.translatesAutoresizingMaskIntoConstraints = false
                    bar.update(
                        fraction: fraction,
                        fillColor: BrandPalette.quotaFillColor(for: record.tone, isStale: record.isStale),
                        barHeight: 8)
                    group.addArrangedSubview(bar)
                    bar.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true
                }
                if let word = record.tone.word {
                    group.addArrangedSubview(HomeText.label(word, size: 12, weight: .medium, color: record.tone.symbolColor))
                }
            }
            if let secondary = record.secondary {
                group.addArrangedSubview(HomeText.label(secondary, size: 12, color: BrandPalette.secondaryLabel))
            }
            if let tertiary = record.tertiary {
                group.addArrangedSubview(HomeText.label(tertiary, size: 12, color: BrandPalette.secondaryLabel))
            }
            lines.addArrangedSubview(group)
            group.widthAnchor.constraint(equalTo: lines.widthAnchor).isActive = true
        }
        let spoken = records.map(\.accessibilityLabel).joined(separator: ". ")
        toolTip = spoken
        setAccessibilityLabel(spoken)
    }

    static func height(for cell: HomeMeterCell) -> CGFloat {
        let records = records(in: cell)
        guard !records.isEmpty else { return 46 }
        let body = records.reduce(CGFloat(0)) { total, record in
            var line: CGFloat = 0
            line += CGFloat(record.preface.count) * 18
            if !record.primary.isEmpty {
                line += 21
                if record.remainingFraction != nil { line += 15 }
                if record.tone.word != nil { line += 18 }
            }
            if record.secondary != nil { line += 18 }
            if record.tertiary != nil { line += 18 }
            return total + line
        }
        let interRecord = CGFloat(max(0, records.count - 1)) * 12
        return 28 + body + interRecord
    }

    private static func records(in cell: HomeMeterCell) -> [HomeReadingLine] {
        switch cell {
        case .message(let line): [line]
        case .meters(let lines): lines
        }
    }
}

@MainActor
private final class UpdatedCell: NSTableCellView {
    private let primaryField = HomeText.label("", size: 12, digits: true, color: BrandPalette.secondaryLabel)
    private let secondaryField = HomeText.label("", size: 12, color: BrandPalette.secondaryLabel)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let lines = NSStackView(views: [primaryField, secondaryField])
        lines.orientation = .vertical
        lines.alignment = .leading
        lines.spacing = 2
        lines.translatesAutoresizingMaskIntoConstraints = false
        addSubview(lines)
        NSLayoutConstraint.activate([
            lines.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            lines.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            lines.topAnchor.constraint(equalTo: topAnchor, constant: 14)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func render(primary: String, secondary: String?) {
        primaryField.stringValue = primary
        secondaryField.stringValue = secondary ?? ""
        secondaryField.isHidden = secondary == nil
        let spoken = secondary.map { "\(primary), \($0)" } ?? primary
        toolTip = spoken
        setAccessibilityLabel(spoken)
    }

    static func height(primary: String, secondary: String?) -> CGFloat {
        secondary == nil ? 46 : 64
    }
}
