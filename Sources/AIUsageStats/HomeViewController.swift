import AppKit
import UsageCore
import UsageHistory

extension NSToolbarItem.Identifier {
    static let homeAccountFilter = NSToolbarItem.Identifier("home.accountFilter")
    static let homeRefreshAll = NSToolbarItem.Identifier("home.refreshAll")
}

@MainActor
final class HomeViewController: NSViewController, NSPopoverDelegate, NSMenuItemValidation,
                                WindowToolbarContributor, WindowCommandHandling {
    var onViewAccount: ((UUID) -> Void)?
    var onReconnectAccount: ((UUID) -> Void)?
    var onAllowKeychain: ((UUID) -> Void)?
    var onQuickConnectCodexCurrentLogin: (() -> Void)?
    var onToggleMenuBar: ((UUID) -> Void)?
    var onRenameAccount: ((UUID) -> Void)?
    var onRetryAccountLoad: (() -> Void)?
    var onAddAccount: ((Provider) -> Void)?
    var isAccountLoadComplete: () -> Bool = { false }
    var onToolbarStateChange: (() -> Void)?

    private(set) var toolbarItemIdentifiers: [NSToolbarItem.Identifier] = []
    private(set) var windowSubtitle = ""

    private let model: ApplicationModel
    private var mode: UsageCalendarMode = .twoWeeks
    private var anchor = Date()
    private var filter: AccountFilter = .all
    private var sortOrder: AccountSortOrder = .saved
    private var filterOptions: [FilterOption] = []
    private var showsReadings = false
    private var overview = UsageOverview(profiles: [], snapshots: [:])
    private var visibleEvents: [UsageResetEvent] = []
    private var attentionItems: [HomeAttentionItem] = []
    private var displayedNow = Date()
    private var displayedCalendar = Calendar.current
    private var pinnedEventID: String?
    private var presentedEventID: String?
    private var suppressedReturn: NSEvent?
    private var handledClickStamp: TimeInterval?
    private var toolbarItems: [NSToolbarItem.Identifier: NSToolbarItem] = [:]
    private let popover = NSPopover()
    private let details = UsageEventDetailsViewController()
    private let calendarView = UsageCalendarView()
    private let tableView = UsageOverviewTableView()
    private let totalsView = HomeTotalsView()
    private let forecastView = HomeForecastView()
    private let forecastHistory: HomeForecastHistory
    private var forecastRange: HomeForecastRange = .nextWeek
    private var forecastMode: HomeForecastMode = .pooled
    private var latestForecastSummaries: [Provider: (summary: String, isAlert: Bool, toolTip: String)] = [:]
    private var totalsTitle: NSTextField?
    private var totalsDivider: NSBox?
    private var calendarTitle: NSTextField?
    private let calendarPeriodLabel = HomeText.label("", size: 13, color: BrandPalette.secondaryLabel)
    private let calendarNavControl = NSSegmentedControl(images: [], trackingMode: .momentary, target: nil, action: nil)
    private let calendarTodayButton = NSButton(title: "Today", target: nil, action: nil)
    private let calendarModeControl = NSSegmentedControl(labels: ["Month", "2 Weeks"], trackingMode: .selectOne,
                                                         target: nil, action: nil)
    private let sortPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let attentionStack = NSStackView()
    private let emptyPeriodLabel = NSTextField(labelWithString: HomeInterfaceFormatting.emptyPeriodText)
    private let emptyGlyphView = NSImageView()
    private let stateTitle = NSTextField(labelWithString: "")
    private let stateMessage = NSTextField(wrappingLabelWithString: "")
    private let stateDetail = NSTextField(wrappingLabelWithString: "")
    private let connectingLabel = NSTextField(labelWithString: "Connecting account…")
    private let addClaudeButton = PrimaryActionButton(title: "Add Claude Account…", target: nil, action: nil)
    private let addCodexButton = NSButton(title: "Add Codex Account…", target: nil, action: nil)
    private let addGoogleButton = NSButton(title: "Add Google Account…", target: nil, action: nil)
    private let addButtons = NSStackView()
    private let discoveryRow = NSStackView()
    private let discoveryIcon = HomePassImageView()
    private let discoveryLabel = HomeText.label("", size: 12, color: BrandPalette.secondaryLabel)
    private let discoveryConnectButton = NSButton(title: "Connect", target: nil, action: nil)
    private let retryButton = PrimaryActionButton(title: "Retry Loading Accounts", target: nil, action: nil)
    private let demoLabel = NSTextField(labelWithString: "Example accounts")
    private let readings = NSStackView()
    private let stateStack = NSStackView()
    private let scroll = NSScrollView()
    private var minimumDocumentHeight: NSLayoutConstraint?

    init(model: ApplicationModel) {
        self.model = model
        if let database = model.historyDatabase {
            forecastHistory = HomeForecastHistory(source: .database(database))
        } else if model.isDemo {
            let demoHasForecast = !CommandLine.arguments.contains("--demo-empty")
                && !CommandLine.arguments.contains("--demo-load-error")
            forecastHistory = HomeForecastHistory(source: demoHasForecast ? .demonstration
                : .unavailable("The demonstration has no quota history."))
        } else {
            forecastHistory = HomeForecastHistory(source: .unavailable(model.historyDatabaseError ?? "Quota history is unavailable."))
        }
        super.init(nibName: nil, bundle: nil)
        forecastHistory.onChange = { [weak self] in
            self?.renderForecastAndTotals()
            self?.view.window?.recalculateKeyViewLoop()
        }
        forecastView.onRangeChange = { [weak self] range in
            self?.forecastRange = range
            self?.renderForecastAndTotals()
        }
        forecastView.onModeChange = { [weak self] mode in
            self?.forecastMode = mode
            self?.renderForecastAndTotals()
        }
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        configureControls()
        configurePopover()
        let document = HomeDocumentView()
        scroll.documentView = document
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = BrandPalette.contentBackground
        scroll.borderType = .noBorder
        BrandPalette.applySoftTopScrollEdgeEffect(to: scroll)
        document.translatesAutoresizingMaskIntoConstraints = false

        let column = NSStackView()
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 8
        column.detachesHiddenViews = true
        column.translatesAutoresizingMaskIntoConstraints = false

        readings.orientation = .vertical
        readings.alignment = .leading
        readings.spacing = 10
        readings.detachesHiddenViews = true
        readings.translatesAutoresizingMaskIntoConstraints = false

        attentionStack.orientation = .vertical
        attentionStack.alignment = .leading
        attentionStack.spacing = 6
        attentionStack.detachesHiddenViews = true
        attentionStack.setAccessibilityElement(true)
        attentionStack.setAccessibilityRole(.group)
        attentionStack.setAccessibilityLabel("Accounts needing attention")

        let totalsTitle = sectionTitle("Weekly Totals")
        self.totalsTitle = totalsTitle
        let totalsDivider = InterfaceControls.separator()
        self.totalsDivider = totalsDivider

        let accountUsageHeader = makeAccountUsageHeader()
        let tableDivider = InterfaceControls.separator()
        let forecastDivider = InterfaceControls.separator()
        let calendarHeader = makeCalendarHeader()

        for item in [totalsTitle, totalsView, totalsDivider,
                     accountUsageHeader, attentionStack, tableView, tableDivider,
                     forecastView, forecastDivider,
                     calendarHeader, emptyPeriodLabel, calendarView, demoLabel] {
            readings.addArrangedSubview(item)
        }
        readings.setCustomSpacing(18, after: totalsView)
        readings.setCustomSpacing(18, after: totalsDivider)
        readings.setCustomSpacing(10, after: attentionStack)
        readings.setCustomSpacing(18, after: tableView)
        readings.setCustomSpacing(18, after: tableDivider)
        readings.setCustomSpacing(18, after: forecastView)
        readings.setCustomSpacing(18, after: forecastDivider)
        readings.setCustomSpacing(16, after: calendarView)

        stateStack.orientation = .vertical
        stateStack.alignment = .centerX
        stateStack.spacing = 8
        stateStack.detachesHiddenViews = true
        stateStack.translatesAutoresizingMaskIntoConstraints = false

        emptyGlyphView.image = StatusItemImage.appGlyph
        emptyGlyphView.imageScaling = .scaleProportionallyUpOrDown
        emptyGlyphView.contentTintColor = BrandPalette.label
        emptyGlyphView.translatesAutoresizingMaskIntoConstraints = false
        emptyGlyphView.setAccessibilityElement(false)
        NSLayoutConstraint.activate([
            emptyGlyphView.widthAnchor.constraint(equalToConstant: 52),
            emptyGlyphView.heightAnchor.constraint(equalToConstant: 46)
        ])

        stateTitle.font = .systemFont(ofSize: 26, weight: .semibold)
        stateTitle.textColor = BrandPalette.label
        stateTitle.alignment = .center
        stateMessage.font = .systemFont(ofSize: 13)
        stateMessage.textColor = BrandPalette.secondaryLabel
        stateMessage.alignment = .center
        stateMessage.preferredMaxLayoutWidth = 480
        stateDetail.font = .systemFont(ofSize: 11)
        stateDetail.textColor = BrandPalette.secondaryLabel
        stateDetail.alignment = .center
        stateDetail.isSelectable = true
        stateDetail.preferredMaxLayoutWidth = 480

        connectingLabel.font = .systemFont(ofSize: 12)
        connectingLabel.textColor = BrandPalette.secondaryLabel
        connectingLabel.alignment = .center
        connectingLabel.isHidden = true

        addButtons.orientation = .horizontal
        addButtons.spacing = 12
        addButtons.detachesHiddenViews = true
        addButtons.addArrangedSubview(addClaudeButton)
        addButtons.addArrangedSubview(addCodexButton)
        addButtons.addArrangedSubview(addGoogleButton)

        discoveryIcon.translatesAutoresizingMaskIntoConstraints = false
        discoveryIcon.widthAnchor.constraint(equalToConstant: 16).isActive = true
        discoveryIcon.heightAnchor.constraint(equalToConstant: 16).isActive = true
        discoveryIcon.setAccessibilityElement(false)
        discoveryRow.orientation = .horizontal
        discoveryRow.alignment = .centerY
        discoveryRow.spacing = 8
        discoveryRow.addArrangedSubview(discoveryIcon)
        discoveryRow.addArrangedSubview(discoveryLabel)
        discoveryRow.addArrangedSubview(discoveryConnectButton)
        discoveryRow.isHidden = true

        for item in [emptyGlyphView, stateTitle, stateMessage, stateDetail, addButtons, connectingLabel, discoveryRow, retryButton] {
            stateStack.addArrangedSubview(item)
        }
        stateStack.setCustomSpacing(12, after: emptyGlyphView)
        stateStack.setCustomSpacing(20, after: stateDetail)
        stateStack.setCustomSpacing(14, after: addButtons)

        column.addArrangedSubview(readings)
        document.addSubview(column)
        document.addSubview(stateStack)

        let margin = BrandPalette.pageHorizontalMargin
        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            column.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: margin),
            column.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -margin),
            column.topAnchor.constraint(equalTo: document.topAnchor, constant: 20),
            column.bottomAnchor.constraint(lessThanOrEqualTo: document.bottomAnchor, constant: -20),
            readings.widthAnchor.constraint(equalTo: column.widthAnchor),
            stateStack.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            stateStack.centerYAnchor.constraint(equalTo: document.centerYAnchor),
            stateStack.widthAnchor.constraint(lessThanOrEqualTo: document.widthAnchor, constant: -(margin * 2)),
            totalsView.widthAnchor.constraint(equalTo: readings.widthAnchor),
            totalsDivider.widthAnchor.constraint(equalTo: readings.widthAnchor),
            accountUsageHeader.widthAnchor.constraint(equalTo: readings.widthAnchor),
            attentionStack.widthAnchor.constraint(equalTo: readings.widthAnchor),
            tableView.widthAnchor.constraint(equalTo: readings.widthAnchor),
            tableDivider.widthAnchor.constraint(equalTo: readings.widthAnchor),
            forecastView.widthAnchor.constraint(equalTo: readings.widthAnchor),
            forecastDivider.widthAnchor.constraint(equalTo: readings.widthAnchor),
            calendarHeader.widthAnchor.constraint(equalTo: readings.widthAnchor),
            calendarView.widthAnchor.constraint(equalTo: readings.widthAnchor),
            stateMessage.widthAnchor.constraint(lessThanOrEqualTo: stateStack.widthAnchor),
            stateDetail.widthAnchor.constraint(lessThanOrEqualTo: stateStack.widthAnchor)
        ])
        let minimumHeight = document.heightAnchor.constraint(greaterThanOrEqualTo: scroll.contentView.heightAnchor)
        minimumHeight.isActive = true
        minimumDocumentHeight = minimumHeight
        let fit = column.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -20)
        fit.priority = .defaultHigh
        fit.isActive = true
        view = scroll
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let insets = scroll.contentInsets
        let constant = -(insets.top + insets.bottom)
        if let minimumDocumentHeight, minimumDocumentHeight.constant != constant {
            minimumDocumentHeight.constant = constant
        }
    }

    func render() {
        renderPage()
        rebuildKeyViewLoopAfterRender()
    }

    private func rebuildKeyViewLoopAfterRender() {
        view.window?.recalculateKeyViewLoop()
    }

    private func renderPage() {
        if !isViewLoaded { _ = view }
        let now = Date()
        let calendar = Calendar.current
        displayedNow = now
        displayedCalendar = calendar
        overview = UsageOverview(profiles: model.profiles, snapshots: model.snapshots, now: now)
        reconcileFilter()
        filterOptions = buildFilterOptions()
        let period = UsageCalendarPeriod(mode: mode, containing: anchor, calendar: calendar)
        visibleEvents = filteredEvents(overview.resetEvents)
        let hasAccounts = !overview.accounts.isEmpty
        let failed = model.hasAccountLoadFailure
        let loaded = isAccountLoadComplete()
        showsReadings = hasAccounts && !failed
        readings.isHidden = !showsReadings
        stateStack.isHidden = showsReadings
        applyPlaceholder(loaded: loaded, failed: failed, hasAccounts: hasAccounts)
        publishToolbarState(subtitle: showsReadings ? currentWindowSubtitle() : "")
        guard showsReadings else {
            if popover.isShown { dismissDetails() }
            return
        }

        let accounts = filteredAccounts(overview.accounts)
        syncSortControl()
        syncCalendarControls(periodTitle: HomeInterfaceFormatting.periodTitle(mode: mode, period: period,
                                                                              anchor: anchor, calendar: calendar))
        forecastHistory.observe(now: now, profiles: model.profiles, snapshots: model.snapshots)
        renderForecastAndTotals()
        applyAttention(HomeInterfaceFormatting.attentionItems(accounts, now: now))
        syncAttentionActions()
        demoLabel.isHidden = !model.isDemo
        let placed = HomeInterfaceFormatting.calendarEvents(visibleEvents, days: period.days, now: now, calendar: calendar)
        emptyPeriodLabel.isHidden = !placed.isEmpty
        tableView.apply(
            rows: HomeInterfaceFormatting.rows(for: sortOrder.sorted(accounts, now: now),
                                               allAccounts: overview.accounts, now: now, calendar: calendar),
            headings: HomeInterfaceFormatting.headings(for: accounts))
        calendarView.apply(period: period, events: visibleEvents, mode: mode, anchor: anchor, now: now, calendar: calendar)
        refreshPresentedDetails()
    }

    private func renderForecastAndTotals() {
        guard isViewLoaded, showsReadings else { return }
        let now = Date()
        let calendar = Calendar.current
        let providerFilter: Provider? = switch filter {
        case .provider(let provider): provider
        case .all, .account: nil
        }
        let accountIDFilter: UUID? = switch filter {
        case .account(let id): id
        case .all, .provider: nil
        }
        let forecasts = HomeForecastModel.providers(
            overview: overview,
            readings: forecastHistory.readings,
            latestReadings: forecastHistory.latestReadings,
            range: forecastRange,
            mode: forecastMode,
            providerFilter: providerFilter,
            accountIDFilter: accountIDFilter,
            now: now,
            calendar: calendar)
        let noHistory = forecasts.allSatisfy { $0.lines.isEmpty && $0.chart == nil }
        forecastView.apply(
            forecasts,
            notice: forecastHistory.unavailableReason ?? (noHistory ? HomeForecastModel.noHistoryText : nil),
            range: forecastRange,
            mode: forecastMode,
            lockToByAccount: accountIDFilter != nil)

        var summariesByProvider: [Provider: (summary: String, isAlert: Bool, toolTip: String)] = [:]
        for item in forecasts {
            if let oneLiner = item.summaryOneLiner {
                summariesByProvider[item.provider] = (oneLiner, item.zeroIsAlert, item.zeroToolTip)
            }
        }
        latestForecastSummaries = summariesByProvider

        if accountIDFilter != nil {
            totalsView.apply([])
            totalsView.isHidden = true
            totalsTitle?.isHidden = true
            totalsDivider?.isHidden = true
        } else {
            let summaries = HomeInterfaceFormatting.providerSummaries(
                overview,
                forecasts: latestForecastSummaries,
                providerFilter: providerFilter,
                now: now,
                calendar: calendar)
            totalsView.apply(summaries)
            let hideTotals = summaries.isEmpty
            totalsView.isHidden = hideTotals
            totalsTitle?.isHidden = hideTotals
            totalsDivider?.isHidden = hideTotals
        }
    }

    @discardableResult
    func focusInitialControl() -> Bool {
        if !isViewLoaded { _ = view }
        guard let window = view.window, !showsReadings else { return false }
        for button in [addClaudeButton, retryButton] where !stateStack.isHidden && !button.isHiddenOrHasHiddenAncestor && button.isEnabled {
            window.makeFirstResponder(button)
            return true
        }
        return false
    }

    func accountFilterMenuItems() -> [NSMenuItem] {
        let menu = filterMenu(options: filterOptions, action: #selector(chooseFilter(_:)))
        let items = menu.items
        menu.removeAllItems()
        return items
    }

    func dismissDetails() {
        guard isViewLoaded else { return }
        pinnedEventID = nil
        presentedEventID = nil
        if popover.isShown {
            popover.close()
        } else {
            restoreSelectedFocus()
        }
    }

    override func cancelOperation(_ sender: Any?) {
        dismissDetails()
    }

    func popoverShouldClose(_ popover: NSPopover) -> Bool {
        guard let event = NSApp.currentEvent,
              event.type == .leftMouseDown || event.type == .leftMouseUp,
              let id = calendarView.eventID(for: event) else { return true }
        if let stamp = handledClickStamp, abs(event.timestamp - stamp) < 0.4 {
            return false
        }
        handledClickStamp = event.timestamp
        performEventAction(id)
        return false
    }

    func popoverDidClose(_ notification: Notification) {
        pinnedEventID = nil
        presentedEventID = nil
        restoreSelectedFocus()
    }

    // MARK: Toolbar

    func makeToolbarItem(_ identifier: NSToolbarItem.Identifier) -> NSToolbarItem? {
        let item: NSToolbarItem
        switch identifier {
        case .homeAccountFilter:
            let popUp = NSPopUpButton(frame: .zero, pullsDown: false)
            popUp.target = self
            popUp.action = #selector(chooseFilter(_:))
            popUp.setAccessibilityLabel("Filter accounts")
            item = NSToolbarItem(itemIdentifier: identifier)
            item.view = popUp
            item.label = "Accounts"
            item.toolTip = "Filter Home by all accounts, one provider, or a single account."
        case .homeRefreshAll:
            item = NSToolbarItem(itemIdentifier: identifier)
            item.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Refresh All")
            item.label = "Refresh All"
            item.isBordered = true
            item.target = nil
            item.action = #selector(WindowCommandHandling.refreshAllAccounts(_:))
        default:
            return nil
        }
        item.autovalidates = false
        toolbarItems[identifier] = item
        syncToolbarItems()
        return item
    }

    private func publishToolbarState(subtitle: String) {
        let identifiers: [NSToolbarItem.Identifier] = showsReadings
            ? [.flexibleSpace, .homeAccountFilter, .homeRefreshAll]
            : []
        let changed = identifiers != toolbarItemIdentifiers || subtitle != windowSubtitle
        toolbarItemIdentifiers = identifiers
        windowSubtitle = subtitle
        syncToolbarItems()
        if changed { onToolbarStateChange?() }
    }

    private func syncToolbarItems() {
        if let refresh = toolbarItems[.homeRefreshAll] {
            let enabled = !model.isDemo && !model.profiles.isEmpty && !model.isRefreshing && !model.isChangingAccounts
            if refresh.isEnabled != enabled { refresh.isEnabled = enabled }
            let help = model.isRefreshing ? "Refreshing every account…" : "Read every account again."
            if refresh.toolTip != help { refresh.toolTip = help }
        }
        if let item = toolbarItems[.homeAccountFilter], let popUp = item.view as? NSPopUpButton {
            let expectedSignature = filterOptions.map(\.menuSignature)
            let currentSignature = popUp.menu?.items.map { $0.isSeparatorItem ? "---" : $0.title } ?? []
            if currentSignature != expectedSignature {
                popUp.menu = filterMenu(options: filterOptions, action: #selector(chooseFilter(_:)))
                let overflow = NSMenuItem(title: "Accounts", action: nil, keyEquivalent: "")
                overflow.submenu = filterMenu(options: filterOptions, action: #selector(chooseFilter(_:)))
                item.menuFormRepresentation = overflow
            }
            if let tag = selectedFilterTag, popUp.selectedTag() != tag {
                popUp.selectItem(withTag: tag)
            }
        }
    }

    private func buildFilterOptions() -> [FilterOption] {
        var options: [FilterOption] = [.filter(.all, title: "All Accounts")]
        let multiProviders = overview.providers.filter { $0.accountCount > 1 }.map(\.provider)
        if !multiProviders.isEmpty {
            options.append(.separator)
            for provider in multiProviders {
                options.append(.filter(.provider(provider), title: "All \(provider.title)"))
            }
        }
        if !overview.accounts.isEmpty {
            options.append(.separator)
            for account in overview.accounts {
                options.append(.filter(.account(account.id), title: "\(account.profile.provider.title) \(account.shortIdentity)"))
            }
        }
        return options
    }

    private func filterMenu(options: [FilterOption], action: Selector) -> NSMenu {
        let menu = NSMenu()
        for (index, option) in options.enumerated() {
            switch option {
            case .separator:
                menu.addItem(.separator())
            case .filter(_, let title):
                let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
                entry.target = self
                entry.tag = index
                menu.addItem(entry)
            }
        }
        return menu
    }

    private var selectedFilterTag: Int? {
        filterOptions.firstIndex { option in
            if case .filter(let candidate, _) = option { return candidate == filter }
            return false
        }
    }

    private func reconcileFilter() {
        switch filter {
        case .all:
            break
        case .provider(let provider):
            let count = overview.accounts.filter { $0.profile.provider == provider }.count
            if count < 2 { filter = .all }
        case .account(let id):
            if !overview.accounts.contains(where: { $0.id == id }) { filter = .all }
        }
    }

    private func currentWindowSubtitle() -> String {
        switch filter {
        case .all:
            let count = overview.accounts.count
            return "\(count) account\(count == 1 ? "" : "s")"
        case .provider(let provider):
            return "All \(provider.title)"
        case .account(let id):
            if let account = overview.accounts.first(where: { $0.id == id }) {
                return "\(account.profile.provider.title) \(account.shortIdentity)"
            }
            return ""
        }
    }

    // MARK: Commands

    @objc func showPreviousPeriod(_ sender: Any?) {
        guard showsReadings else { return }
        shift(by: -1)
        revealCalendar()
    }

    @objc func showNextPeriod(_ sender: Any?) {
        guard showsReadings else { return }
        shift(by: 1)
        revealCalendar()
    }

    @objc func showCurrentPeriod(_ sender: Any?) {
        guard showsReadings else { return }
        anchor = Date()
        render()
        revealCalendar()
    }

    @objc func showMonthPeriod(_ sender: Any?) {
        guard showsReadings else { return }
        if mode != .month {
            mode = .month
            render()
        }
        revealCalendar()
    }

    @objc func showTwoWeekPeriod(_ sender: Any?) {
        guard showsReadings else { return }
        if mode != .twoWeeks {
            mode = .twoWeeks
            render()
        }
        revealCalendar()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(showMonthPeriod(_:)):
            menuItem.state = mode == .month ? .on : .off
            return showsReadings
        case #selector(showTwoWeekPeriod(_:)):
            menuItem.state = mode == .twoWeeks ? .on : .off
            return showsReadings
        case #selector(showPreviousPeriod(_:)), #selector(showNextPeriod(_:)), #selector(showCurrentPeriod(_:)):
            return showsReadings
        case #selector(chooseFilter(_:)):
            menuItem.state = menuItem.tag == selectedFilterTag ? .on : .off
            return showsReadings
        case #selector(chooseAccountSortOrder(_:)):
            menuItem.state = AccountSortOrder.allCases.firstIndex(of: sortOrder) == menuItem.tag ? .on : .off
            return showsReadings
        default:
            return true
        }
    }

    @objc private func navigateCalendarPeriod(_ sender: NSSegmentedControl) {
        if sender.selectedSegment == 0 {
            showPreviousPeriod(sender)
        } else if sender.selectedSegment == 1 {
            showNextPeriod(sender)
        }
    }

    @objc private func chooseCalendarMode(_ sender: NSSegmentedControl) {
        if sender.selectedSegment == 0 {
            showMonthPeriod(sender)
        } else if sender.selectedSegment == 1 {
            showTwoWeekPeriod(sender)
        }
    }

    @objc private func chooseFilter(_ sender: Any?) {
        let tag = (sender as? NSPopUpButton)?.selectedTag() ?? (sender as? NSMenuItem)?.tag ?? 0
        if filterOptions.indices.contains(tag), case .filter(let selected, _) = filterOptions[tag] {
            filter = selected
        } else {
            filter = .all
        }
        render()
    }

    @objc func chooseAccountSortOrder(_ sender: Any?) {
        guard showsReadings else { return }
        let tag = (sender as? NSPopUpButton)?.selectedTag() ?? (sender as? NSMenuItem)?.tag
        guard let tag, AccountSortOrder.allCases.indices.contains(tag) else { return }
        let order = AccountSortOrder.allCases[tag]
        guard order != sortOrder else { return }
        sortOrder = order
        render()
    }

    @objc private func addClaudeAccount(_ sender: Any?) { requestAccount(.claude, sender: sender) }
    @objc private func addCodexAccount(_ sender: Any?) { requestAccount(.codex, sender: sender) }
    @objc private func addGoogleAccount(_ sender: Any?) { requestAccount(.google, sender: sender) }

    @objc private func quickConnectCodexCurrentLogin(_ sender: Any?) {
        onQuickConnectCodexCurrentLogin?()
    }

    private func requestAccount(_ provider: Provider, sender: Any?) {
        if let onAddAccount {
            onAddAccount(provider)
        } else {
            _ = NSApp.sendAction(#selector(WindowCommandHandling.addAccount(_:)), to: nil, from: sender)
        }
    }

    @objc private func retryLoad(_ sender: Any?) {
        guard isAccountLoadComplete(), onRetryAccountLoad != nil else { return }
        onRetryAccountLoad?()
    }

    @objc private func performAttentionAction(_ sender: NSButton) {
        guard let item = attentionItems.first(where: { $0.id.uuidString == sender.identifier?.rawValue }) else { return }
        switch item.action {
        case .allowKeychain: onAllowKeychain?(item.id)
        case .reconnect: onReconnectAccount?(item.id)
        case .refresh: model.refreshAccount(item.id)
        }
    }

    // MARK: Content

    private func makeAccountUsageHeader() -> NSView {
        let title = sectionTitle("Account Usage")
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let sortLabel = HomeText.label("Sort:", size: 12, color: BrandPalette.secondaryLabel)
        sortLabel.setContentHuggingPriority(.required, for: .horizontal)
        sortLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let sortStack = NSStackView(views: [sortLabel, sortPopUp])
        sortStack.orientation = .horizontal
        sortStack.alignment = .centerY
        sortStack.spacing = 6

        let header = NSStackView(views: [title, spacer, sortStack])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 12
        return header
    }

    private func makeCalendarHeader() -> NSView {
        let title = sectionTitle("Reset Calendar")
        self.calendarTitle = title

        let leading = NSStackView(views: [title, calendarPeriodLabel])
        leading.orientation = .horizontal
        leading.alignment = .firstBaseline
        leading.spacing = 10

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let controls = NSStackView(views: [calendarNavControl, calendarTodayButton, calendarModeControl])
        controls.orientation = .horizontal
        controls.alignment = .centerY
        controls.spacing = 6

        let header = NSStackView(views: [leading, spacer, controls])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 12
        return header
    }

    private func configureControls() {
        bind(retryButton, action: #selector(retryLoad(_:)), help: "Try loading accounts again.")
        bind(addClaudeButton, action: #selector(addClaudeAccount(_:)), help: "Sign in to a Claude account.")
        bind(addCodexButton, action: #selector(addCodexAccount(_:)), help: "Add a Codex account signed in with the Codex CLI.")
        bind(addGoogleButton, action: #selector(addGoogleAccount(_:)), help: "Add a Google account from Antigravity CLI.")
        addClaudeButton.keyEquivalent = "\r"
        retryButton.keyEquivalent = "\r"

        discoveryConnectButton.target = self
        discoveryConnectButton.action = #selector(quickConnectCodexCurrentLogin(_:))
        discoveryConnectButton.bezelStyle = .rounded
        discoveryConnectButton.controlSize = .small
        discoveryConnectButton.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
        discoveryConnectButton.setAccessibilityHelp("Connect your current Codex CLI login without signing in again.")

        sortPopUp.controlSize = .small
        sortPopUp.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
        sortPopUp.target = self
        sortPopUp.action = #selector(chooseAccountSortOrder(_:))
        sortPopUp.setAccessibilityLabel("Sort accounts")
        sortPopUp.toolTip = "Choose the order of accounts in the table."
        let sortMenu = NSMenu()
        for (index, order) in AccountSortOrder.allCases.enumerated() {
            let item = NSMenuItem(title: order.title, action: #selector(chooseAccountSortOrder(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            sortMenu.addItem(item)
        }
        sortPopUp.menu = sortMenu

        calendarNavControl.segmentCount = 2
        calendarNavControl.controlSize = .small
        calendarNavControl.segmentStyle = .automatic
        calendarNavControl.setImage(NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Previous"), forSegment: 0)
        calendarNavControl.setImage(NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Next"), forSegment: 1)
        calendarNavControl.setToolTip("Show the previous period.", forSegment: 0)
        calendarNavControl.setToolTip("Show the next period.", forSegment: 1)
        calendarNavControl.target = self
        calendarNavControl.action = #selector(navigateCalendarPeriod(_:))
        calendarNavControl.setAccessibilityLabel("Calendar navigation")

        calendarTodayButton.bezelStyle = .rounded
        calendarTodayButton.controlSize = .small
        calendarTodayButton.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
        calendarTodayButton.target = self
        calendarTodayButton.action = #selector(showCurrentPeriod(_:))
        calendarTodayButton.toolTip = "Show the period containing today."

        calendarModeControl.controlSize = .small
        calendarModeControl.segmentStyle = .automatic
        calendarModeControl.target = self
        calendarModeControl.action = #selector(chooseCalendarMode(_:))
        calendarModeControl.selectedSegment = mode == .month ? 0 : 1
        calendarModeControl.setAccessibilityLabel("Calendar length")

        emptyPeriodLabel.font = .systemFont(ofSize: 13)
        emptyPeriodLabel.textColor = BrandPalette.secondaryLabel
        demoLabel.font = .systemFont(ofSize: 12)
        demoLabel.textColor = BrandPalette.secondaryLabel

        totalsView.onSelectAccount = { [weak self] id in self?.onViewAccount?(id) }

        tableView.onOpenAccount = { [weak self] id in self?.onViewAccount?(id) }
        tableView.onRefreshAccount = { [weak self] id in self?.model.refreshAccount(id) }
        tableView.onAllowKeychain = { [weak self] id in self?.onAllowKeychain?(id) }
        tableView.onReconnectAccount = { [weak self] id in self?.onReconnectAccount?(id) }
        tableView.onRenameAccount = { [weak self] id in self?.onRenameAccount?(id) }
        tableView.onToggleMenuBar = { [weak self] id in self?.onToggleMenuBar?(id) }
        tableView.showsInMenuBar = { [weak self] id in self?.model.showsInMenuBar(id) ?? false }
        tableView.canActOnAccounts = { [weak self] in
            guard let self else { return false }
            return !self.model.isDemo && !self.model.isRefreshing && !self.model.isChangingAccounts
        }
        tableView.canEditAccountMetadata = { [weak self] in self?.model.canEditAccountMetadata ?? false }

        calendarView.onActivate = { [weak self] id in self?.activate(id) }
    }

    private func syncSortControl() {
        if let index = AccountSortOrder.allCases.firstIndex(of: sortOrder), sortPopUp.selectedTag() != index {
            sortPopUp.selectItem(withTag: index)
        }
    }

    private func syncCalendarControls(periodTitle: String) {
        if calendarPeriodLabel.stringValue != periodTitle {
            calendarPeriodLabel.stringValue = periodTitle
        }
        let selectedMode = mode == .month ? 0 : 1
        if calendarModeControl.selectedSegment != selectedMode {
            calendarModeControl.selectedSegment = selectedMode
        }
    }

    private func configurePopover() {
        popover.behavior = .transient
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.contentViewController = details
        popover.delegate = self
        details.onViewAccount = { [weak self] id in
            self?.dismissDetails()
            self?.onViewAccount?(id)
        }
        details.onReturn = { [weak self] in self?.returnInDetails() }
    }

    private func applyPlaceholder(loaded: Bool, failed: Bool, hasAccounts: Bool) {
        let canChange = loaded && !model.isDemo && !model.isChangingAccounts
        if failed {
            emptyGlyphView.isHidden = true
            stateTitle.isHidden = false
            stateTitle.stringValue = HomeInterfaceFormatting.loadErrorTitle
            stateMessage.stringValue = HomeInterfaceFormatting.loadErrorMessage
            stateDetail.stringValue = model.message ?? ""
            stateDetail.isHidden = stateDetail.stringValue.isEmpty
            addButtons.isHidden = true
            connectingLabel.isHidden = true
            discoveryRow.isHidden = true
            retryButton.isHidden = false
            retryButton.isEnabled = loaded && onRetryAccountLoad != nil
        } else if !hasAccounts && !loaded {
            emptyGlyphView.isHidden = true
            stateTitle.isHidden = true
            stateMessage.stringValue = HomeInterfaceFormatting.loadingMessage
            stateDetail.isHidden = true
            addButtons.isHidden = true
            connectingLabel.isHidden = true
            discoveryRow.isHidden = true
            retryButton.isHidden = true
        } else if !hasAccounts {
            emptyGlyphView.isHidden = false
            stateTitle.isHidden = false
            stateTitle.stringValue = HomeInterfaceFormatting.addAccountTitle
            stateMessage.stringValue = HomeInterfaceFormatting.addAccountMessage(includesGoogle: model.allowsGoogleAccounts)
            stateDetail.isHidden = true
            addButtons.isHidden = false
            addGoogleButton.isHidden = !model.allowsGoogleAccounts
            addClaudeButton.isEnabled = canChange
            addCodexButton.isEnabled = canChange
            addGoogleButton.isEnabled = canChange
            connectingLabel.isHidden = !model.isChangingAccounts
            retryButton.isHidden = true

            if !model.isDemo, let discovery = model.localDiscovery,
               let login = discovery.codexCurrentLogin, !discovery.codexDefaultAlreadyImported {
                let icon = ProviderIcons.images[.codex]
                if discoveryIcon.image !== icon { discoveryIcon.image = icon }
                discoveryIcon.contentTintColor = BrandPalette.label
                discoveryIcon.isHidden = icon == nil
                let who = login.email?.trimmingCharacters(in: .whitespacesAndNewlines)
                let labelName = (who?.isEmpty == false ? who! : "signed-in account")
                discoveryLabel.stringValue = "Found Codex CLI login (\(labelName))"
                discoveryConnectButton.isEnabled = canChange && onQuickConnectCodexCurrentLogin != nil
                discoveryRow.isHidden = false
            } else {
                discoveryRow.isHidden = true
            }
        }
        stateStack.setCustomSpacing(stateDetail.isHidden ? 20 : 4, after: stateMessage)
    }

    private func applyAttention(_ items: [HomeAttentionItem]) {
        attentionStack.isHidden = items.isEmpty
        guard items != attentionItems else { return }
        attentionItems = items
        for view in attentionStack.arrangedSubviews {
            attentionStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for item in items {
            var views: [NSView] = []
            if let symbol = HomeText.stateSymbol(item.state, description: item.word, size: 13) { views.append(symbol) }
            let word = HomeText.label(item.word, size: 13, weight: .semibold)
            let account = HomeText.label(item.account, size: 13)
            views.append(contentsOf: [word, account])
            if let detail = item.detail {
                views.append(HomeText.label(detail, size: 13, color: BrandPalette.secondaryLabel))
            }
            for case let field as NSTextField in views { field.setAccessibilityElement(false) }
            let title: String
            let accessibility: String
            switch item.action {
            case .allowKeychain:
                title = "Allow Keychain…"
                accessibility = "Allow Keychain access for \(item.account)"
            case .reconnect:
                title = "Reconnect…"
                accessibility = "Reconnect \(item.account)"
            case .refresh:
                title = "Refresh"
                accessibility = "Refresh \(item.account)"
            }
            let button = NSButton(title: title, target: self, action: #selector(performAttentionAction(_:)))
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
            button.identifier = NSUserInterfaceItemIdentifier(item.id.uuidString)
            button.toolTip = item.help
            button.setAccessibilityLabel(accessibility)
            views.append(button)
            let line = NSStackView(views: views)
            line.orientation = .horizontal
            line.alignment = .centerY
            line.spacing = 6
            line.setCustomSpacing(4, after: views[0])
            line.setCustomSpacing(10, after: views[views.count - 2])
            line.setAccessibilityElement(true)
            line.setAccessibilityRole(.group)
            line.setAccessibilityLabel([item.word, item.account, item.detail].compactMap { $0 }.joined(separator: ", "))
            attentionStack.addArrangedSubview(line)
        }
    }

    private func syncAttentionActions() {
        let canAct = !model.isDemo && !model.isRefreshing && !model.isChangingAccounts
        for case let line as NSStackView in attentionStack.arrangedSubviews {
            for case let button as NSButton in line.arrangedSubviews {
                let item = attentionItems.first { $0.id.uuidString == button.identifier?.rawValue }
                let handlerReady: Bool
                switch item?.action {
                case .allowKeychain: handlerReady = onAllowKeychain != nil
                case .reconnect: handlerReady = onReconnectAccount != nil
                case .refresh, nil: handlerReady = true
                }
                button.isEnabled = canAct && handlerReady
            }
        }
    }

    private func filteredAccounts(_ accounts: [UsageOverviewAccount]) -> [UsageOverviewAccount] {
        switch filter {
        case .all:
            return accounts
        case .provider(let provider):
            return accounts.filter { $0.profile.provider == provider }
        case .account(let id):
            return accounts.filter { $0.id == id }
        }
    }

    private func filteredEvents(_ events: [UsageResetEvent]) -> [UsageResetEvent] {
        switch filter {
        case .all:
            return events
        case .provider(let provider):
            return events.filter { $0.provider == provider }
        case .account(let id):
            return events.filter { $0.accountID == id }
        }
    }

    private func activate(_ id: String) {
        if let event = NSApp.currentEvent, let stamp = handledClickStamp,
           event.type == .leftMouseDown || event.type == .leftMouseUp,
           abs(event.timestamp - stamp) < 0.4 {
            return
        }
        performEventAction(id)
    }

    private func performEventAction(_ id: String) {
        if pinnedEventID == id, popover.isShown {
            dismissDetails()
            return
        }
        if NSApp.currentEvent?.type == .keyDown {
            suppressedReturn = NSApp.currentEvent
        }
        showDetails(for: id, pin: true)
    }

    private func showDetails(for eventID: String, pin: Bool) {
        guard let event = visibleEvents.first(where: { $0.id == eventID }),
              let account = overview.accounts.first(where: { $0.id == event.accountID }),
              let anchorView = calendarView.eventView(for: eventID), anchorView.window != nil else { return }
        let needsPresentation = !popover.isShown || presentedEventID != eventID
        let content = HomeInterfaceFormatting.detailContent(account: account, now: displayedNow, calendar: displayedCalendar)
        details.apply(content)
        if popover.contentSize != details.preferredContentSize {
            popover.contentSize = details.preferredContentSize
        }
        presentedEventID = eventID
        if pin {
            pinnedEventID = eventID
            calendarView.selectEvent(id: eventID)
        }
        if needsPresentation {
            popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            popover.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .maxX)
        }
    }

    private func refreshPresentedDetails() {
        guard popover.isShown, let presentedEventID else { return }
        guard visibleEvents.contains(where: { $0.id == presentedEventID }),
              calendarView.eventView(for: presentedEventID) != nil else {
            dismissDetails()
            return
        }
        showDetails(for: presentedEventID, pin: pinnedEventID == presentedEventID)
    }

    private func returnInDetails() {
        if let event = NSApp.currentEvent, event === suppressedReturn {
            suppressedReturn = nil
            return
        }
        suppressedReturn = nil
        dismissDetails()
    }

    private func restoreSelectedFocus() {
        guard let id = calendarView.selectedEventID, let control = calendarView.eventView(for: id) else { return }
        view.window?.makeFirstResponder(control)
    }

    private func revealCalendar() {
        guard let calendarTitle, let document = scroll.documentView else { return }
        view.layoutSubtreeIfNeeded()
        let clip = scroll.contentView
        let insets = scroll.contentInsets
        var visible = clip.bounds
        visible.origin.y += insets.top
        visible.size.height -= insets.top + insets.bottom
        let heading = calendarTitle.convert(calendarTitle.bounds, to: document)
        let calendarFrame = calendarView.convert(calendarView.bounds, to: document)
        let shown = visible.intersection(calendarFrame).height
        if heading.minY >= visible.minY, shown >= min(calendarFrame.height, CalendarMetrics.revealMinimum) { return }
        var target = clip.bounds
        target.origin.y = heading.minY - CalendarMetrics.revealTopMargin - insets.top
        target = clip.constrainBoundsRect(target)
        clip.scroll(to: target.origin)
        scroll.reflectScrolledClipView(clip)
    }

    private func shift(by step: Int) {
        let calendar = Calendar.current
        let next = mode == .month
            ? calendar.date(byAdding: .month, value: step, to: anchor)
            : calendar.date(byAdding: .day, value: 14 * step, to: anchor)
        if let next { anchor = next }
        render()
    }

    private func sectionTitle(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        label.textColor = BrandPalette.label
        label.setAccessibilityRole(.staticText)
        return label
    }

    private func bind(_ button: NSButton, action: Selector, help: String) {
        button.target = self
        button.action = action
        button.bezelStyle = .rounded
        button.controlSize = .regular
        button.setAccessibilityHelp(help)
    }
}

private enum AccountFilter: Equatable {
    case all
    case provider(Provider)
    case account(UUID)
}

private enum FilterOption: Equatable {
    case separator
    case filter(AccountFilter, title: String)

    var menuSignature: String {
        switch self {
        case .separator: "---"
        case .filter(_, let title): title
        }
    }
}

@MainActor
private final class HomeDocumentView: NSView {
    override var isFlipped: Bool { true }
}
