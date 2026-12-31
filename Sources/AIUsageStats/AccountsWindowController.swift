import AppKit
import UsageCore

@MainActor
final class AccountsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate,
                                      NSToolbarDelegate, NSMenuItemValidation, WindowCommandHandling {
    private enum Section: Equatable { case home, models, account, settings, platform }
    private static let accountPasteboardType = NSPasteboard.PasteboardType("com.parkerrex.ai-usage-stats.account-id")
    private static let homeRow = 0
    private static let modelsRow = 1
    private static let accountsHeaderRow = 2
    private static let windowMinimumSize = NSSize(width: 1020, height: 640)
    private static let windowMaximumSize = NSSize(width: 1680, height: 1040)
    private static let windowDefaultSize = NSSize(width: 1280, height: 780)
    private static let sidebarDefaultWidth: CGFloat = 260
    private static let fixedToolbarItems: [NSToolbarItem.Identifier] = [.toggleSidebar, .sidebarTrackingSeparator]
    private let model: ApplicationModel
    private let home: HomeViewController
    private let models: ModelsViewController
    private let detail: AccountDetailViewController
    private let settings: GeneralSettingsViewController
    private var platform: ClaudePlatformViewController?
    private let splitController = PageCommandSplitViewController()
    private let pageContainer = BrandBackgroundView(color: BrandPalette.contentBackground)
    private let sidebarBackgroundView = BrandBackgroundView(color: nil)
    private let table = AccountSidebarTableView()
    private let addAccountButton = NSButton(title: "", target: nil, action: nil)
    private let removeAccountButton = NSButton(title: "", target: nil, action: nil)
    private let settingsButton = NSButton(title: "", target: nil, action: nil)
    private let accountsUndoManager = UndoManager()
    private weak var activeAddAccountSheet: AddAccountSheetController?
    private var section = Section.home
    private var selectedID: UUID?
    private var displayedProfiles: [AccountProfile] = []
    private var sidebarDisplays: [UUID: AccountSidebarCellView.Display] = [:]
    private var isUpdatingSelection = false
    private var toolbarPageIdentifiers: [NSToolbarItem.Identifier] = []
    private var opensModelsOnFirstShow = CommandLine.arguments.contains("--show-models")
    private weak var toolbarContributor: (any WindowToolbarContributor)?
    var onClaudeConnection: ((UUID?, String, String?) -> Void)?
    var onConsoleConnection: ((UUID) -> Void)?
    var onConsoleDisconnection: ((UUID) -> Void)?
    var isAccountLoadComplete: () -> Bool = { false }
    var onRetryAccountLoad: (() -> Void)?

    private var hasAccountsSectionHeader: Bool { !displayedProfiles.isEmpty }
    private var firstAccountRow: Int { hasAccountsSectionHeader ? 3 : 2 }
    private var totalSidebarRows: Int { firstAccountRow + displayedProfiles.count }

    init(model: ApplicationModel, morningDigest: MorningDigest, quotaAlerts: QuotaAlerts) {
        self.model = model
        home = HomeViewController(model: model)
        models = ModelsViewController(model: model)
        detail = AccountDetailViewController(model: model)
        settings = GeneralSettingsViewController(model: model, storesIconChoice: !model.isDemo,
                                                 morningDigest: morningDigest, quotaAlerts: quotaAlerts)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.windowDefaultSize),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Home"
        window.toolbarStyle = .unified
        window.backgroundColor = BrandPalette.windowBackground
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        configure()
        window.center()
    }
    required init?(coder: NSCoder) { nil }

    private func configure() {
        home.onViewAccount = { [weak self] id in self?.showAccount(id: id) }
        home.onReconnectAccount = { [weak self] id in self?.reconnectAccount(id: id) }
        home.onRetryAccountLoad = { [weak self] in self?.onRetryAccountLoad?() }
        home.onAddAccount = { [weak self] provider in self?.connect(provider) }
        home.isAccountLoadComplete = { [weak self] in self?.isAccountLoadComplete() ?? false }
        home.onAllowKeychain = { [weak self] id in self?.model.allowKeychainAccess(id) }
        home.onQuickConnectCodexCurrentLogin = { [weak self] in self?.model.importCodexUsingCurrentLogin() }
        home.onToggleMenuBar = { [weak self] id in self?.toggleMenuBar(for: id) }
        home.onRenameAccount = { [weak self] id in self?.renameAccount(id: id) }

        detail.onReconnect = { [weak self] id in self?.reconnectAccount(id: id) }
        detail.onConsoleConnection = { [weak self] id in self?.onConsoleConnection?(id) }
        detail.onConsoleDisconnection = { [weak self] id in self?.onConsoleDisconnection?(id) }
        detail.onRetryAccountLoad = { [weak self] in self?.onRetryAccountLoad?() }
        detail.isAccountLoadComplete = { [weak self] in self?.isAccountLoadComplete() ?? false }
        detail.onRenameAccount = { [weak self] id, label in self?.performRenameAccount(id: id, to: label) }
        detail.onDeleteAccount = { [weak self] id in self?.confirmAccountRemoval(id: id) }
        detail.onToggleMenuBar = { [weak self] id, shows in self?.performSetShowsInMenuBar(shows, for: id) }

        for page in [home, models, detail] as [NSViewController] {
            (page as? any WindowToolbarContributor)?.onToolbarStateChange = { [weak self] in self?.updateToolbar() }
        }
        splitController.commandPage = { [weak self] in self?.visiblePage }
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(accessibilityDisplayOptionsChanged(_:)),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
        guard let window else { return }

        let sidebarController = NSViewController()
        sidebarController.view = makeSidebarView()
        sidebarController.view.frame.size = NSSize(width: Self.sidebarDefaultWidth, height: Self.windowDefaultSize.height)
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarController)
        sidebarItem.canCollapse = true
        sidebarItem.allowsFullHeightLayout = true
        sidebarItem.minimumThickness = 200
        sidebarItem.maximumThickness = 340
        let contentController = NSViewController()
        contentController.view = pageContainer
        pageContainer.frame.size = NSSize(width: Self.windowDefaultSize.width - Self.sidebarDefaultWidth,
                                          height: Self.windowDefaultSize.height)
        splitController.addSplitViewItem(sidebarItem)
        splitController.addSplitViewItem(NSSplitViewItem(viewController: contentController))
        window.contentViewController = splitController
        window.contentMinSize = Self.windowMinimumSize
        window.contentMaxSize = Self.windowMaximumSize

        let toolbar = NSToolbar(identifier: "AccountsWindowToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar

        window.initialFirstResponder = table
        window.setContentSize(fittedContentSize(Self.windowDefaultSize))
        table.sizeLastColumnToFit()
        installPage(home)
        render()
    }

    private func makeSidebarView() -> NSView {
        let accountColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("account"))
        accountColumn.resizingMask = .autoresizingMask
        table.addTableColumn(accountColumn)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.headerView = nil
        table.dataSource = self
        table.delegate = self
        table.style = .sourceList
        table.selectionHighlightStyle = .none
        table.backgroundColor = .clear
        table.rowSizeStyle = .default
        table.allowsEmptySelection = true
        table.setAccessibilityLabel("Sidebar")
        table.setAccessibilityHelp("Select Home, Models, or an account. Drag an account, or choose Move Up or Move Down, to change its order. Use Add Account below the list. Delete asks for confirmation.")
        table.registerForDraggedTypes([Self.accountPasteboardType])
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.draggingDestinationFeedbackStyle = .gap
        table.target = self
        table.action = #selector(selectClickedSidebarRow(_:))
        table.accountMenu = { [weak self] row in self?.accountContextMenu(row: row) }
        table.removeSelectedAccount = { [weak self] in self?.removeSelectedAccount(nil) }
        let accountScroll = NSScrollView()
        accountScroll.documentView = table
        accountScroll.hasVerticalScroller = true
        accountScroll.autohidesScrollers = true
        accountScroll.drawsBackground = false
        accountScroll.translatesAutoresizingMaskIntoConstraints = false

        for (button, symbol, label, tip, action) in [
            (addAccountButton, "plus", "Add Account", "Add Account (⌘N)", #selector(addAccount(_:))),
            (removeAccountButton, "minus", "Delete Account", "Delete Account…", #selector(removeSelectedAccount(_:))),
            (settingsButton, "gearshape", "Settings", "Settings… (⌘,)", #selector(openSettingsFromSidebar(_:)))
        ] {
            button.target = self
            button.action = action
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            button.imagePosition = .imageOnly
            button.bezelStyle = .rounded
            button.toolTip = tip
            button.setAccessibilityLabel(label)
            button.contentTintColor = BrandPalette.label
            button.translatesAutoresizingMaskIntoConstraints = false
            button.heightAnchor.constraint(equalToConstant: 28).isActive = true
        }
        addAccountButton.title = "Add Account"
        addAccountButton.imagePosition = .imageLeading
        for button in [removeAccountButton, settingsButton] { button.widthAnchor.constraint(equalToConstant: 28).isActive = true }
        let sidebarActions = NSStackView(views: [addAccountButton, removeAccountButton, settingsButton])
        sidebarActions.orientation = .horizontal
        sidebarActions.alignment = .centerY
        sidebarActions.spacing = 6
        sidebarActions.translatesAutoresizingMaskIntoConstraints = false
        updateSidebarBackground()
        sidebarBackgroundView.addSubview(accountScroll)
        sidebarBackgroundView.addSubview(sidebarActions)
        NSLayoutConstraint.activate([
            accountScroll.topAnchor.constraint(equalTo: sidebarBackgroundView.topAnchor),
            accountScroll.leadingAnchor.constraint(equalTo: sidebarBackgroundView.leadingAnchor),
            accountScroll.trailingAnchor.constraint(equalTo: sidebarBackgroundView.trailingAnchor),
            accountScroll.bottomAnchor.constraint(equalTo: sidebarActions.topAnchor, constant: -8),
            sidebarActions.leadingAnchor.constraint(equalTo: sidebarBackgroundView.leadingAnchor, constant: 12),
            sidebarActions.bottomAnchor.constraint(equalTo: sidebarBackgroundView.bottomAnchor, constant: -12),
            sidebarActions.trailingAnchor.constraint(lessThanOrEqualTo: sidebarBackgroundView.trailingAnchor, constant: -12)
        ])
        return sidebarBackgroundView
    }

    private func updateSidebarBackground() {
        sidebarBackgroundView.color = BrandPalette.usesLiquidGlassSidebar ? nil : BrandPalette.sidebarBackground
    }

    @objc private func accessibilityDisplayOptionsChanged(_ notification: Notification) {
        updateSidebarBackground()
    }

    @objc private func openSettingsFromSidebar(_ sender: Any?) {
        showSettings()
    }

    func render() {
        activeAddAccountSheet?.updateDiscovery(model.localDiscovery)
        let previousID = selectedID
        let now = Date()
        let names = InterfaceFormatting.accountNames(model.profiles)
        let nextDisplays = Dictionary(uniqueKeysWithValues: model.profiles.map { profile in
            (profile.id, sidebarDisplay(profile: profile, name: names[profile.id] ?? InterfaceFormatting.accountIdentity(profile), now: now))
        })
        isUpdatingSelection = true
        let profilesChanged = displayedProfiles != model.profiles
        if profilesChanged { displayedProfiles = model.profiles }
        if profilesChanged || table.numberOfRows != totalSidebarRows {
            sidebarDisplays = nextDisplays
            table.reloadData()
        } else {
            for (index, profile) in displayedProfiles.enumerated() where sidebarDisplays[profile.id] != nextDisplays[profile.id] {
                if let display = nextDisplays[profile.id] {
                    let row = index + firstAccountRow
                    (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? AccountSidebarCellView)?.render(display)
                }
            }
            sidebarDisplays = nextDisplays
        }
        switch section {
        case .settings:
            if !model.profiles.contains(where: { $0.id == selectedID }) { selectedID = nil }
            table.deselectAll(nil)
        case .home:
            if let selectedID, !model.profiles.contains(where: { $0.id == selectedID }) { self.selectedID = nil }
            if table.numberOfRows > Self.homeRow {
                table.selectRowIndexes(IndexSet(integer: Self.homeRow), byExtendingSelection: false)
            }
        case .models:
            if let selectedID, !model.profiles.contains(where: { $0.id == selectedID }) { self.selectedID = nil }
            if table.numberOfRows > Self.modelsRow {
                table.selectRowIndexes(IndexSet(integer: Self.modelsRow), byExtendingSelection: false)
            }
        case .account, .platform:
            if let selectedID, let row = sidebarRow(for: selectedID) {
                table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            } else if let first = model.profiles.first {
                table.selectRowIndexes(IndexSet(integer: firstAccountRow), byExtendingSelection: false)
                selectedID = first.id
            } else {
                selectedID = nil
                table.deselectAll(nil)
            }
        }
        isUpdatingSelection = false
        if section == .platform, previousID != selectedID { showAccountDetail() }
        if let platform, !model.profiles.contains(where: { $0.id == platform.accountID }) { showAccountDetail() }
        addAccountButton.isEnabled = canModifyAccounts && isAccountLoadComplete() && !model.hasAccountLoadFailure
        detail.render(accountID: selectedID)
        if section == .settings { settings.refresh() }
        updateRemoveAvailability()
        updateToolbar()
        if section == .home {
            window?.contentView?.layoutSubtreeIfNeeded()
            home.render()
        }
    }

    // MARK: Pages

    private var visiblePage: NSViewController {
        switch section {
        case .home: home
        case .models: models
        case .account: detail
        case .settings: settings
        case .platform: platform ?? detail
        }
    }

    private func installPage(_ page: NSViewController) {
        for view in pageContainer.subviews where view !== page.view { view.removeFromSuperview() }
        guard page.view.superview !== pageContainer else { return }
        page.view.translatesAutoresizingMaskIntoConstraints = false
        pageContainer.addSubview(page.view)
        NSLayoutConstraint.activate([
            page.view.leadingAnchor.constraint(equalTo: pageContainer.leadingAnchor),
            page.view.trailingAnchor.constraint(equalTo: pageContainer.trailingAnchor),
            page.view.topAnchor.constraint(equalTo: pageContainer.topAnchor),
            page.view.bottomAnchor.constraint(equalTo: pageContainer.bottomAnchor)
        ])
    }

    func showHome() {
        guard window?.attachedSheet == nil else { return }
        let entering = section != .home
        leavePlatform()
        installPage(home)
        setSection(.home)
        render()
        guard entering, let window, window.isVisible else { return }
        window.contentView?.layoutSubtreeIfNeeded()
        if !home.focusInitialControl() { window.makeFirstResponder(table) }
    }

    func showModels() {
        guard window?.attachedSheet == nil else { return }
        leavePlatform()
        hideHome()
        installPage(models)
        models.activate()
        setSection(.models)
        render()
        window?.recalculateKeyViewLoop()
        window?.makeFirstResponder(table)
    }

    func showSettings() {
        guard window?.attachedSheet == nil else { return }
        leavePlatform()
        hideHome()
        installPage(settings)
        settings.refresh()
        setSection(.settings)
        isUpdatingSelection = true
        table.deselectAll(nil)
        isUpdatingSelection = false
        window?.recalculateKeyViewLoop()
        settings.focusInitialControl()
    }

    func showPlatform(_ controller: ClaudePlatformViewController, accountID: UUID) {
        guard window?.attachedSheet == nil else { return }
        leavePlatform()
        hideHome()
        selectedID = accountID
        platform = controller
        controller.onBack = { [weak self] in self?.showAccountDetail(); self?.render() }
        controller.onToolbarStateChange = { [weak self] in self?.updateToolbar() }
        installPage(controller)
        setSection(.platform)
        controller.presentPane()
        render()
        window?.recalculateKeyViewLoop()
    }

    private func leavePlatform() {
        platform?.hidePane()
        platform?.onBack = nil
        platform?.onToolbarStateChange = nil
        if let platform, platform.isViewLoaded { platform.view.removeFromSuperview() }
        platform = nil
    }

    private func hideHome() {
        guard home.isViewLoaded, home.view.superview != nil else { return }
        home.dismissDetails()
        home.view.removeFromSuperview()
    }

    private func showAccountDetail() {
        leavePlatform()
        hideHome()
        installPage(detail)
        setSection(.account)
        window?.recalculateKeyViewLoop()
    }

    func showAccount(id: UUID) {
        guard window?.attachedSheet == nil, model.profiles.contains(where: { $0.id == id }) else { return }
        selectedID = id
        showAccountDetail()
        render()
    }

    func reconnectAccount(id: UUID) {
        guard canModifyAccounts, window?.attachedSheet == nil,
              let profile = model.profiles.first(where: { $0.id == id }) else { return }
        switch profile.provider {
        case .claude: onClaudeConnection?(id, InterfaceFormatting.accountIdentity(profile), nil)
        case .codex: model.signInCodex(id)
        case .google: model.reconnectGoogleAccount(id)
        }
    }

    private func setSection(_ newSection: Section) {
        section = newSection
        updateRemoveAvailability()
        updateToolbar()
    }

    // MARK: Toolbar

    private var currentToolbarContributor: (any WindowToolbarContributor)? {
        switch section {
        case .home, .models, .account, .platform: visiblePage as? any WindowToolbarContributor
        case .settings: nil
        }
    }

    private func updateToolbar() {
        guard let window else { return }
        let contributor = currentToolbarContributor
        let identifiers = contributor?.toolbarItemIdentifiers ?? []
        if let toolbar = window.toolbar, contributor !== toolbarContributor || identifiers != toolbarPageIdentifiers {
            toolbarContributor = contributor
            toolbarPageIdentifiers = identifiers
            while toolbar.items.count > Self.fixedToolbarItems.count { toolbar.removeItem(at: toolbar.items.count - 1) }
            for identifier in identifiers { toolbar.insertItem(withItemIdentifier: identifier, at: toolbar.items.count) }
        }
        let title: String
        var subtitle = contributor?.windowSubtitle ?? ""
        switch section {
        case .home: title = "Home"
        case .models: title = "Models"
        case .settings: title = "Settings"
        case .account, .platform:
            title = selectedID.flatMap { InterfaceFormatting.accountNames(model.profiles)[$0] } ?? "Accounts"
            if section == .platform, subtitle.isEmpty { subtitle = "API Credits" }
        }
        if window.title != title { window.title = title }
        if window.subtitle != subtitle { window.subtitle = subtitle }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Self.fixedToolbarItems + toolbarPageIdentifiers
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Self.fixedToolbarItems + [.flexibleSpace, .space] + toolbarPageIdentifiers
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        toolbarContributor?.makeToolbarItem(itemIdentifier)
    }

    // MARK: Window

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        accountsUndoManager
    }

    func windowWillClose(_ notification: Notification) {
        platform?.hidePane(pauseRefresh: true)
        if home.isViewLoaded { home.dismissDetails() }
    }

    override func showWindow(_ sender: Any?) {
        let wasVisible = window?.isVisible == true
        if section == .platform { platform?.presentPane() }
        super.showWindow(sender)
        if opensModelsOnFirstShow {
            opensModelsOnFirstShow = false
            showModels()
        }
        guard section == .home, !wasVisible else { return }
        window?.contentView?.layoutSubtreeIfNeeded()
        if !home.focusInitialControl() { window?.makeFirstResponder(table) }
    }

    func accountFilterMenuItems() -> [NSMenuItem] {
        section == .home ? home.accountFilterMenuItems() : []
    }

    private func fittedContentSize(_ proposed: NSSize) -> NSSize {
        let bounded = NSSize(width: min(max(proposed.width, Self.windowMinimumSize.width), Self.windowMaximumSize.width),
                             height: min(max(proposed.height, Self.windowMinimumSize.height), Self.windowMaximumSize.height))
        guard let window, let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return bounded }
        let chrome = window.frame.height - window.contentRect(forFrameRect: window.frame).height
        return NSSize(width: min(bounded.width, max(Self.windowMinimumSize.width, visible.width - 24)),
                      height: min(bounded.height, max(Self.windowMinimumSize.height, visible.height - max(28, chrome) - 8)))
    }

    // MARK: Sidebar

    func numberOfRows(in tableView: NSTableView) -> Int { totalSidebarRows }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        hasAccountsSectionHeader && row == Self.accountsHeaderRow
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        !(hasAccountsSectionHeader && row == Self.accountsHeaderRow)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if row == Self.homeRow {
            let identifier = NSUserInterfaceItemIdentifier("home")
            let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? HomeSidebarCellView ?? HomeSidebarCellView()
            cell.identifier = identifier
            return cell
        }
        if row == Self.modelsRow {
            let identifier = NSUserInterfaceItemIdentifier("models")
            let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? ModelsSidebarCellView ?? ModelsSidebarCellView()
            cell.identifier = identifier
            cell.imageView?.contentTintColor = BrandPalette.label
            cell.textField?.textColor = BrandPalette.label
            return cell
        }
        if hasAccountsSectionHeader, row == Self.accountsHeaderRow {
            let identifier = NSUserInterfaceItemIdentifier("accountsHeader")
            let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? SidebarSectionHeaderCellView
                ?? SidebarSectionHeaderCellView(title: "Accounts")
            cell.identifier = identifier
            return cell
        }
        guard let index = profileIndex(forSidebarRow: row), let display = sidebarDisplays[displayedProfiles[index].id] else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("account")
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? AccountSidebarCellView ?? AccountSidebarCellView()
        cell.identifier = identifier
        cell.render(display)
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let identifier = NSUserInterfaceItemIdentifier("sidebarRow")
        let rowView = tableView.makeView(withIdentifier: identifier, owner: self) as? SidebarRowView ?? SidebarRowView()
        rowView.identifier = identifier
        rowView.isHoverable = !(hasAccountsSectionHeader && row == Self.accountsHeaderRow)
        return rowView
    }

    private func sidebarDisplay(profile: AccountProfile, name: String, now: Date) -> AccountSidebarCellView.Display {
        let snapshot = model.snapshots[profile.id]
        let summary = AccountQuotaSummary(snapshot: snapshot, accountID: profile.id, now: now)
        let lastRead = snapshot.flatMap { $0.profileID == profile.id ? $0.fetchedAt : nil }
        var text: String
        var indicator = AccountSidebarCellView.Indicator.none
        var state: String
        var remainingFraction: Double?
        var barColor: NSColor?
        switch summary {
        case let .available(remaining, _, windowTitle):
            let limiting = snapshot?.currentWindows.first(where: { $0.title == windowTitle })
            let window = limiting.map(InterfaceFormatting.usageTitle) ?? windowTitle
            let value = "\(RemainingPercentText.format(remaining)) left"
            let tone = limiting.map { HomeInterfaceFormatting.tone(for: $0, now: now) } ?? .neutral
            indicator = AccountSidebarCellView.Indicator(tone)
            if case .exhausted(let ready?) = AccountUsability(snapshot: snapshot, now: now) {
                text = "Ready again \(HomeInterfaceFormatting.scheduleText(ready, now: now, calendar: .current))"
            } else {
                let span = switch limiting?.role {
                case .session: "\(value) for now"
                case .weekly: "\(value) this week"
                case .other, nil: "\(value) · \(window)"
                }
                text = ([tone.word].compactMap { $0 } + [span]).joined(separator: " · ")
            }
            state = ([tone.word].compactMap { $0 } + [value]).joined(separator: ". ") + ". This is your tightest limit right now: \(window)."
            remainingFraction = max(0, min(1, remaining / 100))
            barColor = BrandPalette.quotaFillColor(for: tone, isStale: false)
        case .unknown:
            indicator = .unavailable
            text = "No full reading yet"
            state = "No full reading yet. Choose Refresh All to check again."
        case .inactive:
            indicator = .inactive
            text = "Not in use"
            state = "Not in use. None of this account's limits count right now."
        case .stale:
            indicator = .stale
            text = lastRead.map { "Out of date · read \(Self.shortTime($0))" } ?? "Out of date"
            state = "Out of date. The last reading is more than five minutes old, or a reset has passed. Choose Refresh All to check again."
            if let used = snapshot?.currentWindows.compactMap(\.utilizationPercent).filter(\.isFinite).max() {
                remainingFraction = max(0, min(1, (100 - used) / 100))
                barColor = BrandPalette.quotaFillColor(for: .neutral, isStale: true)
            }
        case .unavailable:
            indicator = .unavailable
            text = "No reading right now"
            state = "No reading right now. Little Limits will keep trying."
        case .authenticationRequired:
            indicator = .signInRequired
            if profile.source == .claudeOAuth, snapshot?.needsKeychainPermission == true {
                text = "Permission needed"
                state = "Permission needed. Choose Allow Access… to show readings again."
            } else {
                text = "Sign-in required"
                state = "Sign-in required. Choose Reconnect… on the account page."
            }
        }
        if model.isAwaitingCodexSignIn(profile.id) {
            indicator = .waitingForSignIn
            text = "Waiting for sign-in"
            state = "Waiting for Codex sign-in in Terminal."
            remainingFraction = nil
            barColor = nil
        }
        var description = "\(name), \(InterfaceFormatting.accountIdentity(profile)). \(state)"
        if let lastRead { description += " Last read \(InterfaceFormatting.exactDate(lastRead))." }
        if InterfaceFormatting.accountEmail(profile) == "Email unavailable" { description += " Email unavailable." }
        let showsMenuBarPin = model.showsInMenuBar(profile.id)
        if showsMenuBarPin { description += " Shown in menu bar." }
        return AccountSidebarCellView.Display(
            identity: name,
            provider: profile.provider,
            quotaText: text,
            indicator: indicator,
            description: description,
            remainingFraction: remainingFraction,
            barColor: barColor,
            showsMenuBarPin: showsMenuBarPin
        )
    }

    private static func shortTime(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if row == Self.homeRow || row == Self.modelsRow { return tableView.rowHeight + 8 }
        if hasAccountsSectionHeader, row == Self.accountsHeaderRow { return 32 }
        let identitySize: CGFloat = switch tableView.effectiveRowSizeStyle {
        case .small: 11
        case .large: 15
        default: NSFont.systemFontSize
        }
        let quotaFont = AccountSidebarCellView.quotaFont(identitySize: identitySize)
        return tableView.rowHeight
            + ceil(NSLayoutManager().defaultLineHeight(for: quotaFont))
            + AccountSidebarCellView.lineSpacing
            + AccountSidebarCellView.barExtraHeight
    }

    @objc private func selectClickedSidebarRow(_ sender: Any?) {
        let row = table.clickedRow
        guard section == .platform, row == table.selectedRow, let id = accountID(forSidebarRow: row), id == selectedID else { return }
        showAccountDetail()
        render()
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isUpdatingSelection else { return }
        let row = table.selectedRow
        if row == Self.homeRow {
            showHome()
            return
        }
        if row == Self.modelsRow {
            showModels()
            return
        }
        guard let accountID = accountID(forSidebarRow: row) else { return }
        selectedID = accountID
        showAccountDetail()
        detail.render(accountID: accountID)
        updateRemoveAvailability()
        updateToolbar()
    }

    private func updateRemoveAvailability() {
        removeAccountButton.isEnabled = canModifyAccounts && selectedSidebarAccountID != nil && window?.attachedSheet == nil
    }

    // MARK: Account changes

    func connect(_ provider: Provider) {
        presentAddAccountSheet(provider: provider)
    }

    @objc func addAccount(_ sender: Any?) {
        presentAddAccountSheet(provider: .claude)
    }

    private func presentAddAccountSheet(provider: Provider) {
        guard canModifyAccounts, isAccountLoadComplete(), !model.hasAccountLoadFailure,
              let window, window.attachedSheet == nil else { return }
        if !model.isDemo { model.refreshLocalDiscovery() }
        let existingClaudeCount = model.profiles.filter { $0.provider == .claude }.count
        let existingGooglePaths = Set(model.profiles.filter { $0.provider == .google }.compactMap(\.sourcePath))
        let sheet = AddAccountSheetController(
            provider: provider,
            availableProviders: model.availableProviders,
            existingClaudeCount: existingClaudeCount,
            existingGooglePaths: existingGooglePaths,
            localDiscovery: model.localDiscovery,
            onRefreshDiscovery: { [weak self] in self?.model.refreshLocalDiscovery() }
        )
        activeAddAccountSheet = sheet
        sheet.present(in: window) { [weak self] choice in
            self?.beginAccountConnection(choice)
        }
    }

    private func beginAccountConnection(_ choice: AddAccountSheetController.Choice) {
        guard canModifyAccounts, isAccountLoadComplete(), !model.hasAccountLoadFailure else { return }
        switch choice {
        case .claude(let customLabel):
            onClaudeConnection?(nil, customLabel ?? "Claude Account", customLabel)
        case .codexCurrentLogin(let customLabel):
            model.importCodexUsingCurrentLogin(customLabel: customLabel)
        case .codexSeparate(let customLabel):
            model.importCodexSeparately(customLabel: customLabel)
        case .google(let directory, let customLabel):
            model.importGoogle(directory: directory, customLabel: customLabel)
        }
    }

    func windowWillBeginSheet(_ notification: Notification) { updateRemoveAvailability() }
    func windowDidEndSheet(_ notification: Notification) { updateRemoveAvailability() }

    private var canModifyAccounts: Bool { !model.isDemo && !model.isChangingAccounts && !model.isRefreshing }

    private func accountContextMenu(row: Int) -> NSMenu? {
        guard let id = accountID(forSidebarRow: row),
              let profile = model.profiles.first(where: { $0.id == id }) else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let noSheet = window?.attachedSheet == nil
        let canChange = canModifyAccounts && noSheet
        let canEditMetadata = model.canEditAccountMetadata && noSheet
        let index = displayedProfiles.firstIndex { $0.id == id }

        let refresh = NSMenuItem(title: "Refresh Account", action: #selector(refreshAccountFromMenu(_:)), keyEquivalent: "")
        refresh.target = self
        refresh.representedObject = id
        refresh.isEnabled = canChange
        menu.addItem(refresh)

        if profile.source == .claudeOAuth, model.snapshots[id]?.needsKeychainPermission == true {
            let keychain = NSMenuItem(title: "Allow Access…", action: #selector(allowKeychainFromMenu(_:)), keyEquivalent: "")
            keychain.target = self
            keychain.representedObject = id
            keychain.isEnabled = canChange
            menu.addItem(keychain)
        }

        if profile.source != .codexDefaultLogin {
            let reconnect = NSMenuItem(title: "Reconnect…", action: #selector(reconnectAccountFromMenu(_:)), keyEquivalent: "")
            reconnect.target = self
            reconnect.representedObject = id
            reconnect.isEnabled = canChange
            menu.addItem(reconnect)
        }

        let billing = NSMenuItem(title: "Open Billing", action: #selector(openBillingFromMenu(_:)), keyEquivalent: "")
        billing.target = self
        billing.representedObject = id
        billing.isEnabled = noSheet
        menu.addItem(billing)

        menu.addItem(.separator())

        let rename = NSMenuItem(title: "Rename…", action: #selector(renameAccountFromMenu(_:)), keyEquivalent: "")
        rename.target = self
        rename.representedObject = id
        rename.isEnabled = canEditMetadata
        menu.addItem(rename)

        let menuBar = NSMenuItem(title: "Show in Menu Bar", action: #selector(toggleMenuBarFromMenu(_:)), keyEquivalent: "")
        menuBar.target = self
        menuBar.representedObject = id
        menuBar.state = model.showsInMenuBar(id) ? .on : .off
        menuBar.isEnabled = !model.isDemo
        menu.addItem(menuBar)

        for (title, action, key, enabled) in [
            ("Move Up", #selector(moveAccountUpFromMenu(_:)), NSUpArrowFunctionKey, (index ?? 0) > 0),
            ("Move Down", #selector(moveAccountDownFromMenu(_:)), NSDownArrowFunctionKey, (index ?? displayedProfiles.count) < displayedProfiles.count - 1)
        ] {
            let move = NSMenuItem(title: title, action: action, keyEquivalent: String(UnicodeScalar(key)!))
            move.keyEquivalentModifierMask = [.command, .option]
            move.target = self
            move.representedObject = id
            move.isEnabled = canEditMetadata && enabled
            menu.addItem(move)
        }

        menu.addItem(.separator())

        let item = NSMenuItem(title: "Delete…", action: #selector(removeAccountFromMenu(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = id
        item.isEnabled = canChange
        menu.addItem(item)
        return menu
    }

    private var selectedSidebarAccountID: UUID? {
        guard section == .account || section == .platform else { return nil }
        return accountID(forSidebarRow: table.selectedRow)
    }

    @objc func removeSelectedAccount(_ sender: Any?) {
        guard let id = selectedSidebarAccountID else { return }
        confirmAccountRemoval(id: id)
    }

    @objc func reconnectSelectedAccount(_ sender: Any?) {
        guard let id = selectedSidebarAccountID else { return }
        reconnectAccount(id: id)
    }

    @objc func renameSelectedAccount(_ sender: Any?) {
        guard model.canEditAccountMetadata, window?.attachedSheet == nil,
              let id = selectedSidebarAccountID else { return }
        renameAccount(id: id)
    }

    private func renameAccount(id: UUID) {
        guard model.canEditAccountMetadata, window?.attachedSheet == nil,
              model.profiles.contains(where: { $0.id == id }) else { return }
        showAccount(id: id)
        detail.focusNameEditor()
    }

    private func performRenameAccount(id: UUID, to customLabel: String?) {
        guard model.canEditAccountMetadata,
              let profile = model.profiles.first(where: { $0.id == id }) else { return }
        let normalizedNext = customLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedNext = normalizedNext?.isEmpty == false ? normalizedNext : nil
        let previousLabel = profile.customLabel
        guard previousLabel != resolvedNext else { return }
        accountsUndoManager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                target.performRenameAccount(id: id, to: previousLabel)
            }
        }
        accountsUndoManager.setActionName("Rename Account")
        model.renameAccount(id: id, customLabel: resolvedNext)
    }

    private func toggleMenuBar(for id: UUID) {
        performSetShowsInMenuBar(!model.showsInMenuBar(id), for: id)
    }

    private func performSetShowsInMenuBar(_ shows: Bool, for id: UUID) {
        guard !model.isDemo, model.profiles.contains(where: { $0.id == id }) else { return }
        let previous = model.showsInMenuBar(id)
        guard previous != shows else { return }
        accountsUndoManager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                target.performSetShowsInMenuBar(previous, for: id)
            }
        }
        accountsUndoManager.setActionName("Show in Menu Bar")
        model.setShowsInMenuBar(shows, for: id)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(removeSelectedAccount(_:)):
            canModifyAccounts && window?.attachedSheet == nil && selectedSidebarAccountID != nil
        case #selector(reconnectSelectedAccount(_:)):
            canModifyAccounts && window?.attachedSheet == nil
                && selectedSidebarAccountID.flatMap { id in model.profiles.first { $0.id == id } }.map { $0.source != .codexDefaultLogin } == true
        case #selector(renameSelectedAccount(_:)):
            model.canEditAccountMetadata && window?.attachedSheet == nil && selectedSidebarAccountID != nil
        case #selector(addAccount(_:)):
            canModifyAccounts && isAccountLoadComplete() && !model.hasAccountLoadFailure && window?.attachedSheet == nil
        case #selector(moveSelectedAccountUp(_:)):
            canMoveSelectedAccount(by: -1)
        case #selector(moveSelectedAccountDown(_:)):
            canMoveSelectedAccount(by: 1)
        default: true
        }
    }

    @objc private func refreshAccountFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        model.refreshAccount(id)
    }

    @objc private func allowKeychainFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        model.allowKeychainAccess(id)
    }

    @objc private func reconnectAccountFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        reconnectAccount(id: id)
    }

    @objc private func openBillingFromMenu(_ sender: NSMenuItem) {
        guard window?.attachedSheet == nil,
              let id = sender.representedObject as? UUID,
              let profile = model.profiles.first(where: { $0.id == id }) else { return }
        let address = switch profile.provider {
        case .claude: "https://platform.claude.com/settings/billing"
        case .codex: "https://platform.openai.com/settings/organization/billing/overview"
        case .google: "https://one.google.com/ai"
        }
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }

    @objc private func renameAccountFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        renameAccount(id: id)
    }

    @objc private func toggleMenuBarFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        toggleMenuBar(for: id)
    }

    @objc private func removeAccountFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        confirmAccountRemoval(id: id)
    }

    private func confirmAccountRemoval(id: UUID) {
        guard canModifyAccounts, let window, window.attachedSheet == nil,
              let profile = model.profiles.first(where: { $0.id == id }) else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete \(InterfaceFormatting.accountIdentity(profile))?"
        alert.informativeText = Self.removalExplanation(for: profile.source)
        let deleteButton = alert.addButton(withTitle: "Delete")
        deleteButton.hasDestructiveAction = true
        deleteButton.keyEquivalent = ""
        let cancelButton = alert.addButton(withTitle: "Cancel")
        cancelButton.keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn,
                  self.model.profiles.contains(where: { $0.id == id }) else { return }
            guard self.canModifyAccounts else { self.showAccountRemovalError(); return }
            self.model.removeAccount(id)
        }
    }

    private static func removalExplanation(for source: AccountSource) -> String {
        switch source {
        case .claudeOAuth:
            "Removes this profile, its saved usage, and its saved sign-in from Little Limits. Your Claude account and local usage history are not affected."
        case .claudeCLI:
            "Removes this profile and its capture hook from Little Limits. Your Claude Code login and local usage history are not affected."
        case .codexDefaultLogin:
            "Removes this profile and its saved usage from Little Limits. Your Codex CLI login on this Mac and local usage history are not affected."
        case .codexCLI:
            "Removes this profile, its isolated Codex folder, and its saved usage from Little Limits. Your default Codex CLI login and local usage history are not affected."
        case .antigravityCLI:
            "Removes this profile and its Antigravity capture hook from Little Limits. Your Google login and local usage history are not affected."
        case .manual, .demo:
            "Removes this profile and its saved usage from Little Limits. Your provider account and local usage history are not affected."
        }
    }

    private func showAccountRemovalError() {
        let alert = NSAlert()
        alert.messageText = "Could Not Delete Account"
        alert.informativeText = model.isDemo ? "Demo accounts cannot be deleted."
            : model.isRefreshing ? "Usage is refreshing. Delete the account again after the refresh finishes."
            : "An account update is in progress. Delete the account again after the update finishes."
        if let window { alert.beginSheetModal(for: window) }
    }

    // MARK: Reordering

    @objc func moveSelectedAccountUp(_ sender: Any?) { moveSelectedAccount(by: -1) }
    @objc func moveSelectedAccountDown(_ sender: Any?) { moveSelectedAccount(by: 1) }
    @objc private func moveAccountUpFromMenu(_ sender: NSMenuItem) { moveAccount(representedBy: sender, by: -1) }
    @objc private func moveAccountDownFromMenu(_ sender: NSMenuItem) { moveAccount(representedBy: sender, by: 1) }

    private func moveSelectedAccount(by offset: Int) {
        guard let id = selectedSidebarAccountID else { return }
        moveAccount(id: id, by: offset)
    }

    private func moveAccount(representedBy item: NSMenuItem, by offset: Int) {
        guard let id = item.representedObject as? UUID else { return }
        moveAccount(id: id, by: offset)
    }

    private func canMoveSelectedAccount(by offset: Int) -> Bool {
        guard model.canEditAccountMetadata, window?.attachedSheet == nil, let id = selectedSidebarAccountID,
              let index = displayedProfiles.firstIndex(where: { $0.id == id }) else { return false }
        return displayedProfiles.indices.contains(index + offset)
    }

    private func moveAccount(id: UUID, by offset: Int) {
        guard let index = displayedProfiles.firstIndex(where: { $0.id == id }) else { return }
        moveAccount(id: id, toIndex: index + offset)
    }

    private func moveAccount(id: UUID, toIndex index: Int) {
        guard model.canEditAccountMetadata, window?.attachedSheet == nil,
              let source = displayedProfiles.firstIndex(where: { $0.id == id }),
              displayedProfiles.indices.contains(index), index != source else { return }
        accountsUndoManager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                target.moveAccount(id: id, toIndex: source)
            }
        }
        accountsUndoManager.setActionName("Move Account")
        isUpdatingSelection = true
        table.beginUpdates()
        displayedProfiles.insert(displayedProfiles.remove(at: source), at: index)
        table.moveRow(at: source + firstAccountRow, to: index + firstAccountRow)
        table.endUpdates()
        if section == .account || section == .platform, let selectedID, let row = sidebarRow(for: selectedID) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        isUpdatingSelection = false
        model.moveAccount(id: id, toIndex: index)
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard model.canEditAccountMetadata, let id = accountID(forSidebarRow: row) else { return nil }
        let item = NSPasteboardItem()
        item.setString(id.uuidString, forType: Self.accountPasteboardType)
        return item
    }

    private func draggedAccountID(_ info: any NSDraggingInfo) -> UUID? {
        info.draggingPasteboard.string(forType: Self.accountPasteboardType).flatMap(UUID.init(uuidString:))
    }

    func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard info.draggingSource as? NSTableView === tableView, model.canEditAccountMetadata, window?.attachedSheet == nil,
              let id = draggedAccountID(info), let source = displayedProfiles.firstIndex(where: { $0.id == id }) else { return [] }
        let gap = min(max(row, firstAccountRow), displayedProfiles.count + firstAccountRow)
        if gap != row || dropOperation != .above { tableView.setDropRow(gap, dropOperation: .above) }
        let insertion = gap - firstAccountRow
        return insertion == source || insertion == source + 1 ? [] : .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        guard let id = draggedAccountID(info), let source = displayedProfiles.firstIndex(where: { $0.id == id }) else { return false }
        let insertion = row - firstAccountRow
        let destination = insertion > source ? insertion - 1 : insertion
        guard destination != source else { return false }
        moveAccount(id: id, toIndex: destination)
        return true
    }

    private func profileIndex(forSidebarRow row: Int) -> Int? {
        let index = row - firstAccountRow
        guard index >= 0, displayedProfiles.indices.contains(index) else { return nil }
        return index
    }

    private func accountID(forSidebarRow row: Int) -> UUID? {
        guard let index = profileIndex(forSidebarRow: row) else { return nil }
        let id = displayedProfiles[index].id
        guard model.profiles.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    private func sidebarRow(for accountID: UUID) -> Int? {
        guard let index = displayedProfiles.firstIndex(where: { $0.id == accountID }) else { return nil }
        return index + firstAccountRow
    }
}

@MainActor
private final class BrandBackgroundView: NSView {
    var color: NSColor? {
        didSet { needsDisplay = true }
    }

    init(color: NSColor?) {
        self.color = color
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = color?.cgColor }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

@MainActor
private final class PageCommandSplitViewController: NSSplitViewController {
    private static let pageActions: Set<Selector> = [
        #selector(WindowCommandHandling.showPreviousPeriod(_:)),
        #selector(WindowCommandHandling.showNextPeriod(_:)),
        #selector(WindowCommandHandling.showCurrentPeriod(_:)),
        #selector(WindowCommandHandling.showMonthPeriod(_:)),
        #selector(WindowCommandHandling.showTwoWeekPeriod(_:)),
        #selector(WindowCommandHandling.chooseAccountSortOrder(_:)),
        #selector(WindowCommandHandling.openSelectedAccountBilling(_:)),
        #selector(WindowCommandHandling.refreshSelectedAccount(_:))
    ]
    var commandPage: (() -> NSViewController?)?

    override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
        if Self.pageActions.contains(action), let page = commandPage?(), page.responds(to: action) { return page }
        return super.supplementalTarget(forAction: action, sender: sender)
    }
}
