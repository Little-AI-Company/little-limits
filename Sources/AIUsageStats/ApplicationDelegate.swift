import AppKit
import ServiceManagement
import UsageCore
import UsageHistory

@MainActor
final class ApplicationDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
    private let model = ApplicationModel(isDemo: CommandLine.arguments.contains("--demo")
        || CommandLine.arguments.contains("--demo-home")
        || CommandLine.arguments.contains("--demo-empty")
        || CommandLine.arguments.contains("--demo-google")
        || CommandLine.arguments.contains("--demo-reading-states")
        || CommandLine.arguments.contains("--demo-states"))
    private let notifications = LocalNotifications()
    private lazy var morningDigest = MorningDigest(model: model, notifications: notifications)
    private lazy var quotaAlerts = QuotaAlerts(model: model, notifications: notifications)
    private let statusMenu = NSMenu(title: "Little Limits")
    private let accountFilterMenu = NSMenu(title: "Show Account")
    private var isMenuTracking = false
    private var statusItem: NSStatusItem?
    private var displayedStatusSummary: StatusItemSummary?
    private var statusAppearanceObservation: NSKeyValueObservation?
    private var accounts: AccountsWindowController?
    private var isAccountsWindowOpen = false
    private var refreshTimer: Timer?
    private var sleeping = false
    private var platformControllers: [UUID: ClaudePlatformViewController] = [:]
    private var claudeSignIn: ClaudeSignInWindowController?
    private var accountsLoaded = false
    private var hadAccountsWhenLoaded: Bool?
    private var statusItemPlacement: CheckedContinuation<Bool, Never>?
    private var statusItemPlacementTimer: Timer?
    private static let statusItemPlacementDeadline: TimeInterval = 2

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppIconChoice(defaults: .standard).apply()
        installMenu()
        statusMenu.delegate = self
        statusMenu.autoenablesItems = false
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = StatusItemImage.appGlyph
            button.imagePosition = .imageOnly
            button.setAccessibilityLabel("Little Limits")
            button.setAccessibilityHelp("See how much room you have left")
        }
        statusItem = item
        item.menu = statusMenu
        model.onChange = { [weak self] in self?.render() }
        model.onError = { [weak self] message in self?.showError(message) }
        model.onLoginCommand = { [weak self] command, id in self?.openLogin(command: command, accountID: id) ?? false }
        model.onCodexLoginChoice = { [weak self] login in await self?.chooseCodexLogin(login) ?? .cancel }
        model.onShowAccount = { [weak self] id in
            self?.revealAccountsWindow(nil)
            self?.accounts?.showAccount(id: id)
        }
        model.onConsoleRefresh = { [weak self] in self?.refreshConsoleCredits() }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(willSleep(_:)), name: NSWorkspace.willSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(didWake(_:)), name: NSWorkspace.didWakeNotification, object: nil)
        notifications.start()
        notifications.onAction = { [weak self] action, userInfo in self?.quotaAlerts.handle(action: action, userInfo: userInfo) }
        model.onRefreshFinished = { [weak self] in self?.quotaAlerts.evaluate() }
        Task { [weak self] in
            guard let self else { return }
            await model.load()
            accountsLoaded = true
            hadAccountsWhenLoaded = model.hasAccountLoadFailure ? nil : !model.profiles.isEmpty
            render()
            model.refreshIfNeeded()
            startRefreshTimer()
            morningDigest.check()
            quotaAlerts.evaluate()
            if CommandLine.arguments.contains("--show-home") || CommandLine.arguments.contains("--show-accounts") {
                showAccounts(nil)
            }
            if CommandLine.arguments.contains("--show-settings") { showSettings(nil) }
            if CommandLine.arguments.contains("--show-about") { showAbout(nil) }
            if CommandLine.arguments.contains("--show-menu") || CommandLine.arguments.contains("--show-panel") {
                if await statusItemPlaced() {
                    showStatusMenu()
                } else {
                    FileHandle.standardError.write(Data("Little Limits: the status item is not visible, so the menu was not opened.\n".utf8))
                }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        refreshTimer?.invalidate()
        morningDigest.stop()
        model.cancelRefresh()
        model.cancelCodexSignInWaits()
        claudeSignIn?.stop()
        platformControllers.values.forEach { $0.pause() }
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        presentAccountsWindow(nil, presentation: .preserve)
        return false
    }

    private func startAtLoginWithFirstAccount() {
        guard hadAccountsWhenLoaded == false, !model.isDemo, !model.profiles.isEmpty else { return }
        hadAccountsWhenLoaded = true
        guard SMAppService.mainApp.status == .notRegistered else { return }
        try? SMAppService.mainApp.register()
    }

    private func render() {
        startAtLoginWithFirstAccount()
        let activeAccountIDs = Set(model.profiles.map(\.id))
        for id in platformControllers.keys.filter({ !activeAccountIDs.contains($0) }) {
            platformControllers.removeValue(forKey: id)?.retire()
        }
        if accounts?.window?.isVisible == true { accounts?.render() }
        if isMenuTracking {
            for item in statusMenu.items where item.action == #selector(reconnectAccountFromMenu(_:))
                || item.action == #selector(refreshAccountFromMenu(_:))
                || item.action == #selector(allowKeychainAccessFromMenu(_:)) {
                item.isEnabled = validateMenuItem(item)
            }
            for item in statusMenu.items where item.action == #selector(refreshAllAccounts(_:)) {
                item.title = model.isRefreshing ? "Refreshing…" : "Refresh All"
                item.isEnabled = validateMenuItem(item)
            }
        }
        let now = Date()
        var showsLastKnown = false
        var readings: [StatusItemSummary.Reading] = []
        var descriptions: [String] = []
        let groups: [(provider: Provider, profiles: [AccountProfile])]
        if let chosen = model.menuBarAccountIDs {
            groups = model.profiles.filter { chosen.contains($0.id) }.map { ($0.provider, [$0]) }
        } else {
            groups = Provider.allCases.map { provider in (provider, model.profiles.filter { $0.provider == provider }) }
                .filter { !$0.profiles.isEmpty }
        }
        let colorsLowNumbers = model.menuBarColorsLowNumbers
        let overview = model.menuBarShowsUseFirst ? UsageOverview(profiles: model.profiles, snapshots: model.snapshots, now: now) : nil
        for (provider, profiles) in groups {
            let name = InterfaceFormatting.provider(provider)
            var fallbackReason: String?
            if let overview {
                let pick = UseNowRule.pick(provider: provider, accounts: overview.accounts, now: now, calendar: .current)
                if let account = pick.pickedAccount(in: overview.accounts),
                   let weekly = account.snapshot?.currentWindows.first(where: { $0.role == .weekly }),
                   let used = weekly.utilizationPercent {
                    let remaining = Int(min(100, max(0, 100 - used)).rounded())
                    readings.append(StatusItemSummary.Reading(provider: provider, remainingPercent: remaining,
                                                              level: colorsLowNumbers ? QuotaLevel(window: weekly, now: now) : nil))
                    descriptions.append("\(name): use \(InterfaceFormatting.accountIdentity(account.profile)) first, \(remaining)% left, "
                        + InterfaceFormatting.usageTitle(weekly) + ". " + (pick.reason.hasSuffix(".") ? String(pick.reason.dropLast()) : pick.reason))
                    continue
                }
                fallbackReason = pick.reason
            }
            let ids = profiles.map(\.id)
            let current = AccountQuotaSummary.lowestCurrent(accountIDs: ids, snapshots: model.snapshots, now: now)
            let lastKnown = current == nil ? AccountQuotaSummary.lowestLastKnown(accountIDs: ids, snapshots: model.snapshots, now: now) : nil
            if lastKnown != nil { showsLastKnown = true }
            let lowest = current ?? lastKnown
            let remaining = lowest.map { Int(min(100, max(0, $0.remainingPercent)).rounded()) }
            let level = colorsLowNumbers ? current.flatMap { QuotaLevel(window: $0.window, now: now) } : nil
            readings.append(StatusItemSummary.Reading(provider: provider, remainingPercent: remaining, level: level))
            let notCurrent = profiles.compactMap { profile -> String? in
                let summary = AccountQuotaSummary(snapshot: model.snapshots[profile.id]?.generalWindowsOnly, accountID: profile.id, now: now)
                guard let reason = Self.notCurrentReason(summary) else { return nil }
                return "\(InterfaceFormatting.accountIdentity(profile)): \(reason)"
            }
            let fallback = fallbackReason.map { "no account to use first. \($0) Lowest: " } ?? ""
            if let current, let remaining, let profile = profiles.first(where: { $0.id == current.accountID }) {
                let others = notCurrent.isEmpty ? "" : " (\(notCurrent.count) other account\(notCurrent.count == 1 ? "" : "s") not current)"
                descriptions.append("\(name): \(fallback)\(remaining)% left on \(InterfaceFormatting.accountIdentity(profile)), "
                    + InterfaceFormatting.usageTitle(current.windowTitle) + others)
            } else if let lastKnown, let remaining, let profile = profiles.first(where: { $0.id == lastKnown.accountID }) {
                descriptions.append("\(name): \(fallback)no reading right now. Last known \(remaining)% left on \(InterfaceFormatting.accountIdentity(profile)), "
                    + InterfaceFormatting.usageTitle(lastKnown.windowTitle) + ". " + notCurrent.joined(separator: "; "))
            } else {
                descriptions.append("\(name): \(fallback)no reading right now. " + notCurrent.joined(separator: "; "))
            }
        }
        let stale = model.profiles.contains {
            guard model.menuBarAccountIDs?.contains($0.id) ?? true, let snapshot = model.snapshots[$0.id] else { return false }
            return snapshot.state == .stale || snapshot.state == .authenticationRequired
                || snapshot.fetchedAt.map { !AccountSnapshot.isObservationCurrent($0, now: now) } == true
                || snapshot.generalWindowsOnly.currentWindows.contains { $0.resetsAt.map { $0 <= now } == true }
        }
        let button = statusItem?.button
        if statusAppearanceObservation == nil, let button {
            statusAppearanceObservation = button.observe(\.effectiveAppearance) { [weak self] _, _ in
                Task { @MainActor in self?.render() }
            }
        }
        let colored = readings.contains { $0.level != nil }
        let summary = StatusItemSummary(readings: readings, isStale: stale || showsLastKnown,
                                        appearance: colored ? button?.effectiveAppearance.name : nil)
        if displayedStatusSummary != summary, let button {
            button.image = readings.isEmpty ? StatusItemImage.appGlyph : StatusItemImage.render(summary, appearance: button.effectiveAppearance)
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleProportionallyDown
            displayedStatusSummary = summary
        }
        let marked = summary.isStale
        let help = "Little Limits\n" + descriptions.joined(separator: "\n") + (marked ? "\nSome readings are out of date or need sign-in. Open for details." : "")
        if statusItem?.button?.toolTip != help {
            statusItem?.button?.toolTip = help
            statusItem?.button?.setAccessibilityValue(descriptions.joined(separator: ". ") + (marked ? ". Some readings are out of date or need sign-in." : ""))
        }
    }

    private static func notCurrentReason(_ summary: AccountQuotaSummary) -> String? {
        switch summary {
        case .available: nil
        case .authenticationRequired: "Sign-in required"
        case .stale: "Out of date"
        case .inactive: "Not in use"
        case .unavailable, .unknown: "No reading right now"
        }
    }

    private func showStatusMenu() {
        guard let button = statusItem?.button else { return }
        statusMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY), in: button)
    }

    private func statusItemPlaced() async -> Bool {
        guard statusItemPlacement == nil, let window = statusItem?.button?.window else { return false }
        if Self.isPlacedInMenuBar(window) { return true }
        return await withCheckedContinuation { continuation in
            statusItemPlacement = continuation
            NotificationCenter.default.addObserver(self, selector: #selector(statusItemWindowOcclusionChanged(_:)),
                                                   name: NSWindow.didChangeOcclusionStateNotification, object: window)
            NotificationCenter.default.addObserver(self, selector: #selector(statusItemWindowOcclusionChanged(_:)),
                                                   name: NSWindow.didMoveNotification, object: window)
            statusItemPlacementTimer = Timer.scheduledTimer(timeInterval: Self.statusItemPlacementDeadline, target: self,
                                                            selector: #selector(statusItemPlacementTimedOut(_:)),
                                                            userInfo: nil, repeats: false)
        }
    }

    @objc private func statusItemWindowOcclusionChanged(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, Self.isPlacedInMenuBar(window) else { return }
        finishStatusItemPlacement(placed: true)
    }

    private static func isPlacedInMenuBar(_ window: NSWindow) -> Bool {
        guard window.occlusionState.contains(.visible), let screen = window.screen else { return false }
        return abs(window.frame.maxY - screen.frame.maxY) < 1
    }

    @objc private func statusItemPlacementTimedOut(_ timer: Timer) {
        finishStatusItemPlacement(placed: false)
    }

    private func finishStatusItemPlacement(placed: Bool) {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didMoveNotification, object: nil)
        statusItemPlacementTimer?.invalidate()
        statusItemPlacementTimer = nil
        let placement = statusItemPlacement
        statusItemPlacement = nil
        placement?.resume(returning: placed)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === accountFilterMenu {
            let items = accounts?.accountFilterMenuItems() ?? []
            menu.items = items.isEmpty ? [NSMenuItem(title: "All Accounts", action: nil, keyEquivalent: "")] : items
            return
        }
        guard menu === statusMenu, !isMenuTracking else { return }
        rebuildStatusMenu()
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === statusMenu else { return }
        isMenuTracking = true
        if !sleeping { model.refreshIfNeeded() }
        if CommandLine.arguments.contains("--panel-diagnostics") || CommandLine.arguments.contains("--menu-diagnostics") {
            let window = statusItem?.button?.window
            let providerIconCount = statusMenu.items.filter { $0.isSectionHeader && $0.image != nil }.count
            let message = "Little Limits surface: native-menu, providerIcons=\(providerIconCount)/\(model.profiles.count), statusImageWidth=\(Int(statusItem?.button?.image?.size.width ?? 0)), statusButtonFrame=\(NSStringFromRect(statusItem?.button?.frame ?? .zero)), statusItemVisible=\(statusItem?.isVisible == true), statusButtonWindowVisible=\(window?.isVisible == true), anchorFrame=\(NSStringFromRect(window?.frame ?? .zero))\n"
            FileHandle.standardError.write(Data(message.utf8))
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        if menu === statusMenu { isMenuTracking = false }
    }

    private func startRefreshTimer() {
        refreshTimer?.invalidate()
        guard !sleeping else { return }
        refreshTimer = Timer.scheduledTimer(timeInterval: QuotaForecast.polledRefreshInterval, target: self,
                                           selector: #selector(refreshElapsed(_:)), userInfo: nil, repeats: true)
        refreshTimer?.tolerance = 15
    }
    @objc private func refreshElapsed(_ sender: Timer) {
        guard !sleeping else { return }
        model.refresh()
        morningDigest.check()
        if model.isDemo { quotaAlerts.evaluate() }
    }
    @objc private func willSleep(_ notification: Notification) {
        sleeping = true
        refreshTimer?.invalidate()
        model.cancelRefresh()
        platformControllers.values.forEach { $0.pause() }
        statusMenu.cancelTracking()
    }
    @objc private func didWake(_ notification: Notification) {
        sleeping = false
        startRefreshTimer()
        model.refreshIfNeeded()
        refreshConsoleCredits()
        morningDigest.check()
    }

    @objc private func showAccounts(_ sender: Any?) {
        presentAccountsWindow(sender, presentation: .home)
    }

    private enum AccountsWindowPresentation { case preserve, home, settings }

    private func presentAccountsWindow(_ sender: Any?, presentation: AccountsWindowPresentation) {
        statusMenu.cancelTracking()
        if accounts == nil {
            accounts = AccountsWindowController(model: model, morningDigest: morningDigest, quotaAlerts: quotaAlerts)
            accounts?.onConsoleConnection = { [weak self] id in self?.showClaudePlatform(id) }
            accounts?.onConsoleDisconnection = { [weak self] id in self?.platformController(id)?.disconnectConnection() }
            accounts?.onClaudeConnection = { [weak self] id, label, customLabel in
                self?.showClaudeSignIn(id: id, label: label, customLabel: customLabel)
            }
            accounts?.isAccountLoadComplete = { [weak self] in self?.accountsLoaded == true }
            accounts?.onRetryAccountLoad = { [weak self] in self?.reloadAccounts(nil) }
            if let window = accounts?.window {
                let notifications = NotificationCenter.default
                notifications.addObserver(self, selector: #selector(accountsWindowWillClose(_:)),
                                          name: NSWindow.willCloseNotification, object: window)
                notifications.addObserver(self, selector: #selector(accountsWindowDidEndSheet(_:)),
                                          name: NSWindow.didEndSheetNotification, object: window)
            }
        }
        isAccountsWindowOpen = true
        updateActivationPolicy()
        switch presentation {
        case .preserve:
            accounts?.render()
        case .home:
            accounts?.showHome()
        case .settings:
            accounts?.render()
            accounts?.showSettings()
        }
        if accounts?.window?.isMiniaturized == true { accounts?.window?.deminiaturize(sender) }
        accounts?.showWindow(sender)
        accounts?.window?.makeKeyAndOrderFront(sender)
        NSApp.activate(ignoringOtherApps: true)
    }
    @objc private func accountsWindowWillClose(_ notification: Notification) {
        isAccountsWindowOpen = false
        updateActivationPolicy()
    }
    @objc private func accountsWindowDidEndSheet(_ notification: Notification) {
        updateActivationPolicy()
    }
    private func updateActivationPolicy() {
        let hasOpenWindow = isAccountsWindowOpen || accounts?.window?.attachedSheet != nil
        let policy: NSApplication.ActivationPolicy = hasOpenWindow ? .regular : .accessory
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }
    @objc private func showAbout(_ sender: Any?) {
        NSApp.orderFrontStandardAboutPanel(options: [.applicationIcon: BrandArtwork.mascot as Any])
    }
    @objc private func showSettings(_ sender: Any?) {
        presentAccountsWindow(sender, presentation: .settings)
    }
    @objc func refreshAllAccounts(_ sender: Any?) { model.refresh() }

    private func menuBarAccountsItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Show in Menu Bar", action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: "Show in Menu Bar")
        submenu.autoenablesItems = false
        let lowest = NSMenuItem(title: "Tightest Limit for Each Service", action: #selector(showLowestPerProvider(_:)), keyEquivalent: "")
        lowest.target = self
        lowest.state = model.menuBarAccountIDs == nil && !model.menuBarShowsUseFirst ? .on : .off
        submenu.addItem(lowest)
        let useFirst = NSMenuItem(title: "Account to Use First", action: #selector(showUseFirstPerProvider(_:)), keyEquivalent: "")
        useFirst.target = self
        useFirst.state = model.menuBarShowsUseFirst ? .on : .off
        submenu.addItem(useFirst)
        submenu.addItem(.separator())
        let names = Dictionary(uniqueKeysWithValues: UsageOverview(profiles: model.profiles, snapshots: [:]).accounts.map { ($0.id, $0.shortIdentity) })
        for profile in model.profiles {
            let account = NSMenuItem(title: "\(InterfaceFormatting.provider(profile.provider)) · \(names[profile.id] ?? InterfaceFormatting.accountIdentity(profile))",
                                     action: #selector(toggleMenuBarAccount(_:)), keyEquivalent: "")
            account.target = self
            account.representedObject = profile.id
            account.state = model.showsInMenuBar(profile.id) ? .on : .off
            submenu.addItem(account)
        }
        submenu.addItem(.separator())
        let colors = NSMenuItem(title: "Color Low Numbers", action: #selector(toggleMenuBarColorsLowNumbers(_:)), keyEquivalent: "")
        colors.target = self
        colors.state = model.menuBarColorsLowNumbers ? .on : .off
        submenu.addItem(colors)
        item.submenu = submenu
        return item
    }

    @objc private func showLowestPerProvider(_ sender: NSMenuItem) { model.showLowestPerProviderInMenuBar() }

    @objc private func showUseFirstPerProvider(_ sender: NSMenuItem) { model.showUseFirstPerProviderInMenuBar() }

    @objc private func toggleMenuBarColorsLowNumbers(_ sender: NSMenuItem) {
        model.setMenuBarColorsLowNumbers(!model.menuBarColorsLowNumbers)
    }

    @objc private func toggleMenuBarAccount(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        model.setShowsInMenuBar(!model.showsInMenuBar(id), for: id)
    }

    @objc private func openAccountFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        presentAccountsWindow(sender, presentation: .preserve)
        accounts?.showAccount(id: id)
    }
    @objc private func reconnectAccountFromMenu(_ sender: NSMenuItem) {
        guard canReconnectFromMenu, let id = sender.representedObject as? UUID else { return }
        presentAccountsWindow(sender, presentation: .preserve)
        accounts?.reconnectAccount(id: id)
    }
    @objc private func refreshAccountFromMenu(_ sender: NSMenuItem) {
        guard validateMenuItem(sender), let id = sender.representedObject as? UUID else { return }
        model.refreshAccount(id)
    }
    @objc private func allowKeychainAccessFromMenu(_ sender: NSMenuItem) {
        guard validateMenuItem(sender), let id = sender.representedObject as? UUID else { return }
        model.allowKeychainAccess(id)
    }
    @objc private func quitApplication(_ sender: Any?) { NSApp.terminate(sender) }

    @objc private func addClaudeAccount(_ sender: Any?) { addAccount(.claude) }
    @objc private func addCodexAccount(_ sender: Any?) { addAccount(.codex) }
    @objc private func addGoogleAccount(_ sender: Any?) { addAccount(.google) }
    private func addAccount(_ provider: Provider) {
        guard accountsLoaded, !model.hasAccountLoadFailure, !model.isDemo,
              !model.isRefreshing, !model.isChangingAccounts else { return }
        revealAccountsWindow(nil)
        accounts?.connect(provider)
    }

    @objc private func reloadAccounts(_ sender: Any?) {
        guard accountsLoaded else { return }
        accountsLoaded = false
        render()
        Task { [weak self] in
            guard let self else { return }
            await model.load()
            accountsLoaded = true
            render()
            model.refreshIfNeeded()
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(refreshAllAccounts(_:)):
            return accountsLoaded && !model.profiles.isEmpty && !model.isDemo && !model.isRefreshing && !model.isChangingAccounts
        case #selector(addClaudeAccount(_:)), #selector(addCodexAccount(_:)), #selector(addGoogleAccount(_:)):
            return accountsLoaded && !model.hasAccountLoadFailure && !model.isDemo
                && !model.isRefreshing && !model.isChangingAccounts
        case #selector(reloadAccounts(_:)):
            return accountsLoaded
        case #selector(reconnectAccountFromMenu(_:)):
            return canReconnectFromMenu
        case #selector(refreshAccountFromMenu(_:)), #selector(allowKeychainAccessFromMenu(_:)):
            return accountsLoaded && !model.isDemo && !model.isRefreshing && !model.isChangingAccounts
        default:
            return true
        }
    }

    private var canReconnectFromMenu: Bool {
        !model.isDemo && !model.isRefreshing && !model.isChangingAccounts && accounts?.window?.attachedSheet == nil
    }

    private func rebuildStatusMenu() {
        statusMenu.removeAllItems()
        statusItem?.button?.setAccessibilityHelp(model.profiles.isEmpty ? "Add an account or open settings" : "See how much room you have left")
        guard accountsLoaded else {
            statusMenu.addItem(UsageMenu.progress("Loading Accounts…"))
            statusMenu.addItem(.separator())
            appendApplicationCommands(includeRefresh: false)
            return
        }
        if model.hasAccountLoadFailure {
            statusMenu.addItem(UsageMenu.stateLine("Accounts could not be loaded", detail: model.message,
                                                   target: self, action: #selector(showAccounts(_:))))
            statusMenu.addItem(command(title: "Try Again", action: #selector(reloadAccounts(_:))))
            statusMenu.addItem(.separator())
            appendApplicationCommands(includeRefresh: false)
            return
        }
        if model.isDemo {
            statusMenu.addItem(.sectionHeader(title: "Demo · Made-up accounts and balances"))
            statusMenu.addItem(.separator())
        }
        let now = Date()
        for item in UsageMenu.accountItems(profiles: model.profiles, snapshots: model.snapshots,
                                           consoleMessages: model.consoleMessages, now: now, target: self,
                                           homeAction: #selector(showAccounts(_:)),
                                           openAction: #selector(openAccountFromMenu(_:)),
                                           reconnectAction: #selector(reconnectAccountFromMenu(_:)),
                                           refreshAction: #selector(refreshAccountFromMenu(_:)),
                                           allowKeychainAction: #selector(allowKeychainAccessFromMenu(_:))) {
            if item.action == #selector(reconnectAccountFromMenu(_:))
                || item.action == #selector(refreshAccountFromMenu(_:))
                || item.action == #selector(allowKeychainAccessFromMenu(_:)) {
                item.isEnabled = validateMenuItem(item)
            }
            statusMenu.addItem(item)
        }
        if let message = model.message {
            statusMenu.addItem(UsageMenu.stateLine(message, detail: message, target: self, action: #selector(showAccounts(_:))))
        }
        if model.isChangingAccounts { statusMenu.addItem(UsageMenu.progress("Saving account…")) }
        if !model.profiles.isEmpty, !model.isDemo, SMAppService.mainApp.status != .enabled {
            statusMenu.addItem(UsageMenu.stateLine("Open Little Limits when I log in…",
                                                   detail: "After a restart, Little Limits stays closed until you open it. You can change that in Settings.",
                                                   target: self, action: #selector(showSettings(_:))))
        }
        if !model.profiles.isEmpty { statusMenu.addItem(menuBarAccountsItem()) }
        appendApplicationCommands(includeRefresh: !model.profiles.isEmpty, includeSetup: model.profiles.isEmpty)
    }

    private func appendApplicationCommands(includeRefresh: Bool, includeSetup: Bool = false) {
        let commands = makeApplicationMenu(includeRefresh: includeRefresh, includeSetup: includeSetup, includeSettings: true)
        for item in commands.items {
            commands.removeItem(item)
            if item.action == #selector(NSApplication.terminate(_:)) {
                item.action = #selector(quitApplication(_:))
                item.target = self
                if #available(macOS 27, *) { item.preferredImageVisibility = .hidden }
            }
            statusMenu.addItem(item)
        }
    }

    private func command(title: String, action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        item.isEnabled = validateMenuItem(item)
        return item
    }

    private func platformController(_ id: UUID) -> ClaudePlatformViewController? {
        if let controller = platformControllers[id] { return controller }
        guard let profile = model.profiles.first(where: { $0.id == id && $0.provider == .claude }) else { return nil }
        let controller = ClaudePlatformViewController(profile: profile, model: model)
        platformControllers[id] = controller
        return controller
    }
    private func revealAccountsWindow(_ sender: Any?) {
        presentAccountsWindow(sender, presentation: .preserve)
    }

    private func showClaudePlatform(_ id: UUID) {
        guard let controller = platformController(id) else { return }
        revealAccountsWindow(nil)
        accounts?.showPlatform(controller, accountID: id)
    }
    private func showClaudeSignIn(id: UUID?, label: String, customLabel: String? = nil) {
        revealAccountsWindow(nil)
        guard let parent = accounts?.window else { return }
        if let controller = claudeSignIn, controller.window?.sheetParent != nil {
            parent.makeKeyAndOrderFront(nil)
            return
        }
        guard parent.attachedSheet == nil else { return }
        if let id { platformControllers.removeValue(forKey: id)?.retire() }
        let existingClaudeCount = model.profiles.filter { $0.provider == .claude }.count
        let controller = ClaudeSignInWindowController(model: model, existingProfileID: id, label: label,
                                                      customLabel: customLabel, existingClaudeCount: existingClaudeCount)
        claudeSignIn = controller
        controller.onConnected = { [weak self] id in self?.accounts?.showAccount(id: id) }
        controller.presentSheet(in: parent)
    }
    private func refreshConsoleCredits() {
        guard !sleeping, !model.isDemo else { return }
        for profile in model.profiles where profile.provider == .claude && model.consoleConnections[profile.id] != nil {
            platformController(profile.id)?.refreshInBackground()
        }
    }

    private func openLogin(command: String, accountID: UUID) -> Bool {
        accounts?.showAccount(id: accountID)
        do {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AIUsageStatsLogin", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let script = directory.appendingPathComponent("codex_login_\(accountID.uuidString).command")
            try ("#!/bin/zsh\n\(command)\n").write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            guard NSWorkspace.shared.open(script) else {
                showError("Could not open Codex sign-in in Terminal. Choose Reconnect… to try again.")
                return false
            }
            return true
        } catch {
            showError("Could not open Codex sign-in: \(error.localizedDescription)")
            return false
        }
    }

    private func chooseCodexLogin(_ login: CodexCurrentLogin) async -> CodexLoginChoice {
        revealAccountsWindow(nil)
        guard let window = accounts?.window, window.attachedSheet == nil else { return .signInSeparately }
        return await AddAccountSheetController.chooseCodexLogin(login, in: window)
    }
    private func showError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Little Limits"
        alert.informativeText = message
        revealAccountsWindow(nil)
        if let window = accounts?.window { alert.beginSheetModal(for: window) }
    }

    private func installMenu() {
        let menu = NSMenu()
        let app = NSMenuItem()
        let appMenu = makeApplicationMenu()
        let about = NSMenuItem(title: "About Little Limits", action: #selector(showAbout(_:)), keyEquivalent: "")
        about.target = self
        appMenu.insertItem(about, at: 0)
        appMenu.insertItem(.separator(), at: 1)
        let quitIndex = appMenu.numberOfItems - 1
        let hideOthers = NSMenuItem(title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        let hideGroup = [NSMenuItem(title: "Hide Little Limits", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"),
                         hideOthers,
                         NSMenuItem(title: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: ""),
                         .separator()]
        for (offset, item) in hideGroup.enumerated() { appMenu.insertItem(item, at: quitIndex + offset) }
        app.submenu = appMenu
        menu.addItem(app)
        let file = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(nilTargetItem("Add Account…", #selector(WindowCommandHandling.addAccount(_:)), "n"))
        fileMenu.addItem(.separator())
        fileMenu.addItem(nilTargetItem("Reconnect…", #selector(WindowCommandHandling.reconnectSelectedAccount(_:)), ""))
        let refreshAccount = nilTargetItem("Refresh Account", #selector(WindowCommandHandling.refreshSelectedAccount(_:)), "r")
        refreshAccount.keyEquivalentModifierMask = [.command, .shift]
        fileMenu.addItem(refreshAccount)
        fileMenu.addItem(nilTargetItem("Open Billing", #selector(WindowCommandHandling.openSelectedAccountBilling(_:)), ""))
        fileMenu.addItem(nilTargetItem("Rename Account…", #selector(WindowCommandHandling.renameSelectedAccount(_:)), ""))
        for (title, action, key) in [("Move Up", #selector(WindowCommandHandling.moveSelectedAccountUp(_:)), NSUpArrowFunctionKey),
                                     ("Move Down", #selector(WindowCommandHandling.moveSelectedAccountDown(_:)), NSDownArrowFunctionKey)] {
            let item = nilTargetItem(title, action, String(UnicodeScalar(key)!))
            item.keyEquivalentModifierMask = [.command, .option]
            fileMenu.addItem(item)
        }
        fileMenu.addItem(nilTargetItem("Delete Account…", #selector(WindowCommandHandling.removeSelectedAccount(_:)), ""))
        fileMenu.addItem(.separator())
        fileMenu.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        file.submenu = fileMenu
        menu.addItem(file)
        let edit = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redo)
        editMenu.addItem(.separator())
        for (title, action, key) in [("Cut", #selector(NSText.cut(_:)), "x"),
                                     ("Copy", #selector(NSText.copy(_:)), "c"),
                                     ("Paste", #selector(NSText.paste(_:)), "v"),
                                     ("Select All", #selector(NSText.selectAll(_:)), "a")] {
            editMenu.addItem(NSMenuItem(title: title, action: action, keyEquivalent: key))
        }
        edit.submenu = editMenu
        menu.addItem(edit)
        let view = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        let sidebar = NSMenuItem(title: "Show Sidebar", action: #selector(NSSplitViewController.toggleSidebar(_:)), keyEquivalent: "s")
        sidebar.keyEquivalentModifierMask = [.command, .control]
        viewMenu.addItem(sidebar)
        viewMenu.addItem(.separator())
        viewMenu.addItem(nilTargetItem("Month", #selector(WindowCommandHandling.showMonthPeriod(_:)), "1"))
        viewMenu.addItem(nilTargetItem("2 Weeks", #selector(WindowCommandHandling.showTwoWeekPeriod(_:)), "2"))
        viewMenu.addItem(.separator())
        viewMenu.addItem(nilTargetItem("Previous", #selector(WindowCommandHandling.showPreviousPeriod(_:)), "["))
        viewMenu.addItem(nilTargetItem("Next", #selector(WindowCommandHandling.showNextPeriod(_:)), "]"))
        viewMenu.addItem(nilTargetItem("Today", #selector(WindowCommandHandling.showCurrentPeriod(_:)), "t"))
        viewMenu.addItem(.separator())
        let sortAccounts = NSMenuItem(title: "Sort Accounts", action: nil, keyEquivalent: "")
        let sortMenu = NSMenu(title: "Sort Accounts")
        for (index, order) in AccountSortOrder.allCases.enumerated() {
            let item = nilTargetItem(order.title, #selector(WindowCommandHandling.chooseAccountSortOrder(_:)), "")
            item.tag = index
            sortMenu.addItem(item)
        }
        sortAccounts.submenu = sortMenu
        viewMenu.addItem(sortAccounts)
        let showAccount = NSMenuItem(title: "Show Account", action: nil, keyEquivalent: "")
        accountFilterMenu.delegate = self
        showAccount.submenu = accountFilterMenu
        viewMenu.addItem(showAccount)
        view.submenu = viewMenu
        menu.addItem(view)
        let window = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        windowMenu.addItem(NSMenuItem(title: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: ""))
        window.submenu = windowMenu
        menu.addItem(window)
        NSApp.windowsMenu = windowMenu
        NSApp.mainMenu = menu
    }
    private func nilTargetItem(_ title: String, _ action: Selector, _ key: String) -> NSMenuItem {
        NSMenuItem(title: title, action: action, keyEquivalent: key)
    }

    private func makeApplicationMenu(includeRefresh: Bool = true, includeSetup: Bool = false, includeSettings: Bool = true) -> NSMenu {
        let menu = NSMenu(title: "Little Limits")
        if includeSetup {
            menu.addItem(command(title: "Add Claude Account…", action: #selector(addClaudeAccount(_:))))
            menu.addItem(command(title: "Add Codex Account…", action: #selector(addCodexAccount(_:))))
            if model.allowsGoogleAccounts {
                menu.addItem(command(title: "Add Antigravity (Google) Account…", action: #selector(addGoogleAccount(_:))))
            }
            menu.addItem(.separator())
        }
        if includeRefresh { menu.addItem(command(title: model.isRefreshing ? "Refreshing…" : "Refresh All", action: #selector(refreshAllAccounts(_:)), key: "r")) }
        menu.addItem(command(title: "Open Little Limits", action: #selector(showAccounts(_:))))
        if includeSettings { menu.addItem(command(title: "Settings…", action: #selector(showSettings(_:)), key: ",")) }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Little Limits", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        return menu
    }
}
