import AppKit
import UsageCore
import UsageHistory

extension NSToolbarItem.Identifier {
    static let homePeriodNavigation = NSToolbarItem.Identifier("home.periodNavigation")
    static let homeToday = NSToolbarItem.Identifier("home.today")
    static let homeAccountFilter = NSToolbarItem.Identifier("home.accountFilter")
    static let homePeriodLength = NSToolbarItem.Identifier("home.periodLength")
    static let homeRefreshAll = NSToolbarItem.Identifier("home.refreshAll")
}

@MainActor
final class HomeViewController: NSViewController, NSPopoverDelegate, NSMenuItemValidation,
                                WindowToolbarContributor, WindowCommandHandling {
    var onViewAccount: ((UUID) -> Void)?
    var onReconnectAccount: ((UUID) -> Void)?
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
    private var filterChoices: [FilterChoice] = []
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
    private var totalsTitle: NSTextField?
    private var calendarTitle: NSTextField?
    private let attentionStack = NSStackView()
    private let emptyPeriodLabel = NSTextField(labelWithString: HomeInterfaceFormatting.emptyPeriodText)
    private let stateTitle = NSTextField(labelWithString: "")
    private let stateMessage = NSTextField(wrappingLabelWithString: "")
    private let stateDetail = NSTextField(wrappingLabelWithString: "")
    private let addClaudeButton = NSButton(title: "Add Claude Account…", target: nil, action: nil)
    private let addCodexButton = NSButton(title: "Add Codex Account…", target: nil, action: nil)
    private let addGoogleButton = NSButton(title: "Add Google Account…", target: nil, action: nil)
    private let addButtons = NSStackView()
    private let retryButton = NSButton(title: "Retry Loading Accounts", target: nil, action: nil)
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
            forecastHistory = HomeForecastHistory(source: CommandLine.arguments.contains("--demo-home") ? .demonstration
                : .unavailable("The demonstration has no quota history."))
        } else {
            forecastHistory = HomeForecastHistory(source: .unavailable(model.historyDatabaseError ?? "Quota history is unavailable."))
        }
        super.init(nibName: nil, bundle: nil)
        forecastHistory.onChange = { [weak self] in
            self?.renderForecast()
            self?.view.window?.recalculateKeyViewLoop()
        }
        forecastView.onRangeChange = { [weak self] range in
            self?.forecastRange = range
            self?.renderForecast()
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
        document.translatesAutoresizingMaskIntoConstraints = false
        let column = NSStackView()
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 8
        column.detachesHiddenViews = true
        column.translatesAutoresizingMaskIntoConstraints = false
        readings.orientation = .vertical
        readings.alignment = .leading
        readings.spacing = 8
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
        let tableTitle = sectionTitle("Account Usage")
        let calendarTitle = sectionTitle("Reset Calendar")
        self.calendarTitle = calendarTitle
        for item in [totalsTitle, totalsView, tableTitle, attentionStack, tableView, calendarTitle, emptyPeriodLabel,
                     calendarView, forecastView, demoLabel] {
            readings.addArrangedSubview(item)
        }
        readings.setCustomSpacing(24, after: totalsView)
        readings.setCustomSpacing(12, after: attentionStack)
        readings.setCustomSpacing(24, after: tableView)
        readings.setCustomSpacing(24, after: calendarView)
        readings.setCustomSpacing(16, after: forecastView)
        stateStack.orientation = .vertical
        stateStack.alignment = .centerX
        stateStack.spacing = 8
        stateStack.detachesHiddenViews = true
        stateStack.translatesAutoresizingMaskIntoConstraints = false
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
        addButtons.orientation = .horizontal
        addButtons.spacing = 12
        addButtons.detachesHiddenViews = true
        addButtons.addArrangedSubview(addClaudeButton)
        addButtons.addArrangedSubview(addCodexButton)
        addButtons.addArrangedSubview(addGoogleButton)
        for item in [stateTitle, stateMessage, stateDetail, addButtons, retryButton] {
            stateStack.addArrangedSubview(item)
        }
        stateStack.setCustomSpacing(20, after: stateDetail)
        column.addArrangedSubview(readings)
        document.addSubview(column)
        document.addSubview(stateStack)
        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            column.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 20),
            column.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -20),
            column.topAnchor.constraint(equalTo: document.topAnchor, constant: 20),
            column.bottomAnchor.constraint(lessThanOrEqualTo: document.bottomAnchor, constant: -20),
            readings.widthAnchor.constraint(equalTo: column.widthAnchor),
            stateStack.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            stateStack.centerYAnchor.constraint(equalTo: document.centerYAnchor),
            stateStack.widthAnchor.constraint(lessThanOrEqualTo: document.widthAnchor, constant: -40),
            calendarView.widthAnchor.constraint(equalTo: readings.widthAnchor),
            tableView.widthAnchor.constraint(equalTo: readings.widthAnchor),
            attentionStack.widthAnchor.constraint(equalTo: readings.widthAnchor),
            totalsView.widthAnchor.constraint(equalTo: readings.widthAnchor),
            forecastView.widthAnchor.constraint(equalTo: readings.widthAnchor),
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
        if case .account(let id) = filter, !overview.accounts.contains(where: { $0.id == id }) {
            filter = .all
        }
        filterChoices = overview.accounts.map { FilterChoice(id: $0.id, title: "\($0.profile.provider.title) \($0.shortIdentity)") }
        let period = UsageCalendarPeriod(mode: mode, containing: anchor, calendar: calendar)
        visibleEvents = filteredEvents(overview.resetEvents)
        let hasAccounts = !overview.accounts.isEmpty
        let failed = model.hasAccountLoadFailure
        let loaded = isAccountLoadComplete()
        showsReadings = hasAccounts && !failed
        readings.isHidden = !showsReadings
        stateStack.isHidden = showsReadings
        applyPlaceholder(loaded: loaded, failed: failed, hasAccounts: hasAccounts)
        publishToolbarState(subtitle: showsReadings
            ? HomeInterfaceFormatting.periodTitle(mode: mode, period: period, anchor: anchor, calendar: calendar) : "")
        guard showsReadings else {
            if popover.isShown { dismissDetails() }
            return
        }
        let accounts = overview.accounts.filter { account in
            switch filter {
            case .all: true
            case .account(let id): account.id == id
            }
        }
        let totals = HomeInterfaceFormatting.totalLines(overview, now: now, calendar: calendar)
        totalsView.apply(totals)
        totalsView.isHidden = totals.isEmpty
        totalsTitle?.isHidden = totals.isEmpty
        forecastHistory.observe(now: now, profiles: model.profiles, snapshots: model.snapshots)
        renderForecast()
        applyAttention(HomeInterfaceFormatting.attentionItems(accounts, now: now))
        syncAttentionActions()
        demoLabel.isHidden = !model.isDemo
        let placed = HomeInterfaceFormatting.calendarEvents(visibleEvents, days: period.days, now: now, calendar: calendar)
        emptyPeriodLabel.isHidden = !placed.isEmpty
        tableView.apply(rows: HomeInterfaceFormatting.rows(for: sortOrder.sorted(accounts, now: now), now: now, calendar: calendar),
                        headings: HomeInterfaceFormatting.headings(for: accounts))
        calendarView.apply(period: period, events: visibleEvents, mode: mode, anchor: anchor, now: now, calendar: calendar)
        refreshPresentedDetails()
    }

    private func renderForecast() {
        guard isViewLoaded, showsReadings else { return }
        let now = Date()
        let forecasts = HomeForecastModel.providers(overview: overview, readings: forecastHistory.readings,
                                                    latestReadings: forecastHistory.latestReadings, range: forecastRange, now: now, calendar: .current)
        let noHistory = forecasts.allSatisfy { $0.lines.isEmpty && $0.chart == nil }
        forecastView.apply(forecasts, notice: forecastHistory.unavailableReason ?? (noHistory ? HomeForecastModel.noHistoryText : nil),
                           range: forecastRange)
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
        let menu = filterMenu(titles: ["All Accounts"] + filterChoices.map(\.title), action: #selector(chooseFilter(_:)))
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
        case .homePeriodNavigation:
            let images = ["chevron.left", "chevron.right"].compactMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
            let group = NSToolbarItemGroup(itemIdentifier: identifier, images: images, selectionMode: .momentary,
                                           labels: ["Previous", "Next"], target: self, action: #selector(navigatePeriod(_:)))
            group.label = "Previous and Next"
            group.paletteLabel = "Previous and Next"
            for (subitem, help) in zip(group.subitems, ["Show the previous period.", "Show the next period."]) {
                subitem.toolTip = help
                subitem.autovalidates = false
            }
            item = group
        case .homeToday:
            item = NSToolbarItem(itemIdentifier: identifier)
            item.title = "Today"
            item.label = "Today"
            item.isBordered = true
            item.target = self
            item.action = #selector(showCurrentPeriod(_:))
            item.toolTip = "Show the period containing today."
        case .homeAccountFilter:
            let popUp = NSPopUpButton(frame: .zero, pullsDown: false)
            popUp.target = self
            popUp.action = #selector(chooseFilter(_:))
            popUp.setAccessibilityLabel("Accounts")
            item = NSToolbarItem(itemIdentifier: identifier)
            item.view = popUp
            item.label = "Accounts"
            item.toolTip = "Show every account or one account in the table and calendar."
        case .homePeriodLength:
            let group = NSToolbarItemGroup(itemIdentifier: identifier, titles: ["Month", "2 Weeks"], selectionMode: .selectOne,
                                           labels: ["Month", "2 Weeks"], target: self, action: #selector(choosePeriodLength(_:)))
            group.label = "Calendar Length"
            group.paletteLabel = "Calendar Length"
            for subitem in group.subitems { subitem.autovalidates = false }
            item = group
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
            ? [.homePeriodNavigation, .homeToday, .flexibleSpace, .homeAccountFilter, .homePeriodLength, .homeRefreshAll]
            : []
        let changed = identifiers != toolbarItemIdentifiers || subtitle != windowSubtitle
        toolbarItemIdentifiers = identifiers
        windowSubtitle = subtitle
        syncToolbarItems()
        if changed { onToolbarStateChange?() }
    }

    private func syncToolbarItems() {
        if let group = toolbarItems[.homePeriodLength] as? NSToolbarItemGroup {
            let index = mode == .month ? 0 : 1
            if group.selectedIndex != index { group.selectedIndex = index }
        }
        if let refresh = toolbarItems[.homeRefreshAll] {
            let enabled = !model.isDemo && !model.profiles.isEmpty && !model.isRefreshing && !model.isChangingAccounts
            if refresh.isEnabled != enabled { refresh.isEnabled = enabled }
            let help = model.isRefreshing ? "Refreshing every account…" : "Read every account again."
            if refresh.toolTip != help { refresh.toolTip = help }
        }
        if let item = toolbarItems[.homeAccountFilter], let popUp = item.view as? NSPopUpButton {
            let titles = ["All Accounts"] + filterChoices.map(\.title)
            if popUp.itemTitles != titles {
                popUp.menu = filterMenu(titles: titles, action: #selector(chooseFilter(_:)))
                let overflow = NSMenuItem(title: "Accounts", action: nil, keyEquivalent: "")
                overflow.submenu = filterMenu(titles: titles, action: #selector(chooseFilter(_:)))
                item.menuFormRepresentation = overflow
            }
            if popUp.indexOfSelectedItem != selectedFilterIndex { popUp.selectItem(at: selectedFilterIndex) }
        }
    }

    private func filterMenu(titles: [String], action: Selector) -> NSMenu {
        let menu = NSMenu()
        for (index, title) in titles.enumerated() {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
            entry.target = self
            entry.tag = index
            menu.addItem(entry)
        }
        return menu
    }

    private var selectedFilterIndex: Int {
        switch filter {
        case .all: 0
        case .account(let id): (filterChoices.firstIndex { $0.id == id } ?? -1) + 1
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
            menuItem.state = menuItem.tag == selectedFilterIndex ? .on : .off
            return showsReadings
        case #selector(chooseAccountSortOrder(_:)):
            menuItem.state = AccountSortOrder.allCases.firstIndex(of: sortOrder) == menuItem.tag ? .on : .off
            return showsReadings
        default:
            return true
        }
    }

    @objc private func navigatePeriod(_ sender: Any?) {
        guard let group = toolbarItems[.homePeriodNavigation] as? NSToolbarItemGroup else { return }
        let index = (sender as? NSToolbarItem).flatMap { item in group.subitems.firstIndex { $0 === item } } ?? group.selectedIndex
        if index == 0 { showPreviousPeriod(sender) } else if index == 1 { showNextPeriod(sender) }
    }

    @objc private func choosePeriodLength(_ sender: Any?) {
        guard let group = toolbarItems[.homePeriodLength] as? NSToolbarItemGroup else { return }
        let index = (sender as? NSToolbarItem).flatMap { item in group.subitems.firstIndex { $0 === item } } ?? group.selectedIndex
        if index == 0 { showMonthPeriod(sender) } else if index == 1 { showTwoWeekPeriod(sender) }
    }

    @objc private func chooseFilter(_ sender: Any?) {
        let index = (sender as? NSPopUpButton)?.selectedTag() ?? (sender as? NSMenuItem)?.tag ?? 0
        let choice = index - 1
        filter = filterChoices.indices.contains(choice) ? .account(filterChoices[choice].id) : .all
        render()
    }

    @objc func chooseAccountSortOrder(_ sender: Any?) {
        guard showsReadings, let tag = (sender as? NSMenuItem)?.tag, AccountSortOrder.allCases.indices.contains(tag) else { return }
        let order = AccountSortOrder.allCases[tag]
        guard order != sortOrder else { return }
        sortOrder = order
        render()
    }

    @objc private func addClaudeAccount(_ sender: Any?) { requestAccount(.claude, sender: sender) }
    @objc private func addCodexAccount(_ sender: Any?) { requestAccount(.codex, sender: sender) }
    @objc private func addGoogleAccount(_ sender: Any?) { requestAccount(.google, sender: sender) }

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
        case .reconnect: onReconnectAccount?(item.id)
        case .refresh: model.refreshAccount(item.id)
        }
    }

    // MARK: Content

    private func configureControls() {
        bind(retryButton, action: #selector(retryLoad(_:)), help: "Try loading accounts again.")
        bind(addClaudeButton, action: #selector(addClaudeAccount(_:)), help: "Sign in to a Claude account.")
        bind(addCodexButton, action: #selector(addCodexAccount(_:)), help: "Add a Codex account signed in with the Codex CLI.")
        bind(addGoogleButton, action: #selector(addGoogleAccount(_:)), help: "Add a Google account from Antigravity CLI.")
        styleMainAction(addClaudeButton)
        styleMainAction(retryButton)
        emptyPeriodLabel.font = .systemFont(ofSize: 13)
        emptyPeriodLabel.textColor = BrandPalette.secondaryLabel
        demoLabel.font = .systemFont(ofSize: 12)
        demoLabel.textColor = BrandPalette.secondaryLabel
        calendarView.onActivate = { [weak self] id in self?.activate(id) }
    }

    private func styleMainAction(_ button: NSButton) {
        button.keyEquivalent = "\r"
        button.bezelColor = BrandPalette.accentFill
        button.contentTintColor = BrandPalette.labelOnAccent
        button.attributedTitle = NSAttributedString(string: button.title, attributes: [
            .foregroundColor: BrandPalette.labelOnAccent,
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        ])
    }

    private func configurePopover() {
        popover.behavior = .transient
        popover.animates = false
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
            stateTitle.isHidden = false
            stateTitle.stringValue = HomeInterfaceFormatting.loadErrorTitle
            stateMessage.stringValue = HomeInterfaceFormatting.loadErrorMessage
            stateDetail.stringValue = model.message ?? ""
            stateDetail.isHidden = stateDetail.stringValue.isEmpty
            addButtons.isHidden = true
            retryButton.isHidden = false
            retryButton.isEnabled = loaded && onRetryAccountLoad != nil
        } else if !hasAccounts && !loaded {
            stateTitle.isHidden = true
            stateMessage.stringValue = HomeInterfaceFormatting.loadingMessage
            stateDetail.isHidden = true
            addButtons.isHidden = true
            retryButton.isHidden = true
        } else if !hasAccounts {
            stateTitle.isHidden = false
            stateTitle.stringValue = HomeInterfaceFormatting.addAccountTitle
            stateMessage.stringValue = HomeInterfaceFormatting.addAccountMessage(includesGoogle: model.allowsGoogleAccounts)
            stateDetail.isHidden = true
            addButtons.isHidden = false
            addGoogleButton.isHidden = !model.allowsGoogleAccounts
            addClaudeButton.isEnabled = canChange
            addCodexButton.isEnabled = canChange
            addGoogleButton.isEnabled = canChange
            retryButton.isHidden = true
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
            let title = item.action == .reconnect ? "Reconnect…" : "Refresh"
            let button = NSButton(title: title, target: self, action: #selector(performAttentionAction(_:)))
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
            button.identifier = NSUserInterfaceItemIdentifier(item.id.uuidString)
            button.toolTip = item.help
            button.setAccessibilityLabel(item.action == .reconnect ? "Reconnect \(item.account)" : "Refresh \(item.account)")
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
                button.isEnabled = canAct && (item?.action != .reconnect || onReconnectAccount != nil)
            }
        }
    }

    private func filteredEvents(_ events: [UsageResetEvent]) -> [UsageResetEvent] {
        switch filter {
        case .all:
            return events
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
    case account(UUID)
}

private struct FilterChoice: Equatable {
    var id: UUID
    var title: String
}

@MainActor
private final class HomeDocumentView: NSView {
    override var isFlipped: Bool { true }
}
