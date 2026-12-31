import Foundation
import OSLog
import UsageCore
import UsageHistory
import UsageHistoryStore

enum CodexLoginChoice {
    case useCurrentLogin
    case signInSeparately
    case cancel
}

@MainActor
final class ApplicationModel {
    let isDemo: Bool
    private let service = UsageService()
    private(set) var profiles: [AccountProfile] = []
    private(set) var snapshots: [UUID: AccountSnapshot] = [:]
    private(set) var isRefreshing = false
    private(set) var isChangingAccounts = false
    private(set) var isAllowingKeychainAccess = false
    private(set) var message: String?
    private(set) var completedAccountChanges = 0
    private(set) var consoleConnections: [UUID: String] = [:]
    private(set) var consoleMessages: [UUID: String] = [:]
    private(set) var manualCredits: [UUID: [CreditBalance]] = [:]
    private(set) var pendingManualCredits: [UUID: [CreditBalance]] = [:]
    private(set) var awaitingCodexSignIns: Set<UUID> = []
    private(set) var localDiscovery: LocalAccountDiscovery?
    let historyDatabase: HistoryDatabase?
    let historyDatabaseError: String?
    private(set) var cachedModelMetrics: ModelMetricsReport?
    private let logIngestor: LogIngestor?
    private var logIngestion: Task<Void, Never>?
    private var modelMetricsWarmup: Task<Void, Never>?
    private var digestWrite: Task<Void, Never>?
    private var localDiscoveryTask: Task<Void, Never>?
    var onChange: (() -> Void)?
    var onError: ((String) -> Void)?
    var onLoginCommand: ((String, UUID) -> Bool)?
    var onCodexLoginChoice: (@MainActor (CodexCurrentLogin) async -> CodexLoginChoice)?
    var onShowAccount: ((UUID) -> Void)?
    var onConsoleRefresh: (() -> Void)?
    var onRefreshFinished: (() -> Void)?
    private var refreshTask: Task<Void, Never>?
    private var codexSignInWaits: [UUID: Task<Void, Never>] = [:]
    private var pendingCodexLoginCommands: [UUID: String] = [:]
    private var refreshRequested = false
    private var refreshWaiters: [CheckedContinuation<Void, Never>] = []
    private var claudeAuthorizationID: UUID?
    private var hasPresentedDemoLoadError = false
    var isSigningInClaude: Bool { claudeAuthorizationID != nil }
    var hasAccountLoadFailure: Bool { profiles.isEmpty && message != nil }
    var canEditAccountMetadata: Bool { !isDemo && !isChangingAccounts }

    init(isDemo: Bool) {
        self.isDemo = isDemo
        (historyDatabase, historyDatabaseError) = isDemo ? (nil, nil) : Self.openHistoryDatabase()
        logIngestor = historyDatabase.map { LogIngestor(database: $0) }
        let defaults = UserDefaults.standard
        chosenMenuBarAccountIDs = isDemo ? nil
            : defaults.stringArray(forKey: Self.menuBarAccountsKey).map { Set($0.compactMap(UUID.init(uuidString:))) }
        let legacy = isDemo ? [] : defaults.stringArray(forKey: Self.legacyMenuBarHiddenKey) ?? []
        legacyMenuBarHiddenAccountIDs = Set(legacy.compactMap(UUID.init(uuidString:)))
        menuBarPrefersUseFirst = defaults.bool(forKey: Self.menuBarUseFirstKey)
        menuBarColorsLowNumbers = defaults.bool(forKey: Self.menuBarColorsLowNumbersKey)
        googleSupportEnabled = isDemo || defaults.object(forKey: Self.googleSupportEnabledKey) as? Bool ?? true
    }

    nonisolated private static let logger = Logger(subsystem: "com.parkerrex.ai-usage-stats", category: "History")

    private static func openHistoryDatabase() -> (HistoryDatabase?, String?) {
        let url = UsagePaths.applicationSupport.appendingPathComponent("history.sqlite")
        do {
            return (try HistoryDatabase(url: url), nil)
        } catch {
            logger.error("Could not open the usage history database: \(error.localizedDescription, privacy: .public)")
            return (nil, "Could not open the usage history: \(error.localizedDescription)")
        }
    }

    private func recordHistory() {
        guard let historyDatabase else { return }
        let readings = profiles.flatMap { profile in
            snapshots[profile.id].map { Self.quotaReadings(profile: profile, snapshot: $0) } ?? []
        }
        Task.detached(priority: .utility) {
            do { try historyDatabase.recordQuotaReadings(readings) } catch {
                Self.logger.error("Could not save quota history: \(error.localizedDescription, privacy: .public)")
            }
        }
        ingestLogs()
    }

    func ingestLogs() {
        guard let historyDatabase, let logIngestor, logIngestion == nil else { return }
        let codexAccounts = profiles.compactMap { profile -> CodexAccountLink? in
            guard profile.source == .codexCLI || profile.source == .codexDefaultLogin,
                  let providerAccountID = profile.providerAccountID else { return nil }
            return CodexAccountLink(accountID: profile.id, providerAccountID: providerAccountID)
        }
        let includeGoogle = googleSupportEnabled
        let googleDirectories = profiles.compactMap { profile -> URL? in
            guard profile.provider == .google, let path = profile.sourcePath else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        logIngestion = Task.detached(priority: .utility) { [weak self] in
            let started = ContinuousClock.now
            let summary = await logIngestor.ingest(codexAccounts: codexAccounts, includeGoogle: includeGoogle,
                                                   googleAppDataDirectories: googleDirectories)
            let duration = ContinuousClock.now - started
            if summary.filesRead > 0 { Self.logger.notice("""
                Read \(summary.filesRead) log files (\(summary.filesUnchanged) unchanged, \(summary.filesFailed) failed) \
                in \(duration, privacy: .public): \(summary.responses) responses, \(summary.commands) commands, \
                \(summary.quotaReadingsAdded) quota readings added
                """) }
            if let failure = summary.lastFailure {
                Self.logger.error("Could not read a log file: \(failure, privacy: .private)")
            }
            if summary.responses > 0 || summary.commands > 0 {
                if let report = try? await historyDatabase.modelMetrics() {
                    await self?.recordCachedModelMetrics(report)
                }
            }
            await self?.finishLogIngestion()
        }
    }

    private func finishLogIngestion() { logIngestion = nil }

    func recordCachedModelMetrics(_ report: ModelMetricsReport) {
        cachedModelMetrics = report
    }

    private func warmModelMetrics() {
        guard !isDemo, let historyDatabase, modelMetricsWarmup == nil else { return }
        modelMetricsWarmup = Task.detached(priority: .utility) { [weak self] in
            let report = try? await historyDatabase.modelMetrics()
            await self?.finishModelMetricsWarmup(report)
        }
    }

    private func finishModelMetricsWarmup(_ report: ModelMetricsReport?) {
        modelMetricsWarmup = nil
        if let report { cachedModelMetrics = report }
    }

    private func writeLimitsDigest(now: Date = Date()) {
        guard !isDemo else { return }
        let digest = LimitsDigest(overview: UsageOverview(profiles: profiles, snapshots: snapshots, now: now), now: now, calendar: .current,
                                  appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                                  appPath: Bundle.main.bundleURL.path)
        let previous = digestWrite
        digestWrite = Task.detached(priority: .utility) {
            await previous?.value
            do { try digest.write() } catch {
                Self.logger.error("Could not write the limits file: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private static func quotaReadings(profile: AccountProfile, snapshot: AccountSnapshot) -> [QuotaReading] {
        let source: QuotaReadingSource
        switch profile.source {
        case .claudeOAuth: source = .claudeOAuth
        case .claudeCLI: source = .claudeStatusLine
        case .codexCLI, .codexDefaultLogin: source = .codexAppServer
        case .antigravityCLI:
            let hasLiveToken = profile.sourcePath.map { AntigravityDiscovery.tokenFile(in: URL(fileURLWithPath: $0)) != nil } ?? false
            source = (hasLiveToken || snapshot.detail == "Live Antigravity subscription limits.") ? .antigravityAPI : .antigravityStatusLine
        case .manual, .demo: return []
        }
        guard snapshot.state == .available, let fetchedAt = snapshot.fetchedAt else { return [] }
        let provider: HistoryProvider = switch profile.provider {
        case .claude: .claude
        case .codex: .codex
        case .google: .google
        }
        return snapshot.currentWindows.compactMap { window in
            window.utilizationPercent.map {
                QuotaReading(provider: provider, accountID: profile.id, windowID: window.id, usedPercent: $0,
                             resetsAt: window.resetsAt, windowDurationMinutes: window.windowDurationMinutes,
                             observedAt: fetchedAt, source: source)
            }
        }
    }

    // MARK: Menu bar accounts

    private static let menuBarAccountsKey = "MenuBarAccountIDs"
    private static let legacyMenuBarHiddenKey = "MenuBarHiddenAccountIDs"
    private var chosenMenuBarAccountIDs: Set<UUID>?
    private var legacyMenuBarHiddenAccountIDs: Set<UUID>
    private static let menuBarUseFirstKey = "MenuBarUseFirst"
    private(set) var menuBarPrefersUseFirst: Bool
    private static let menuBarColorsLowNumbersKey = "MenuBarColorsLowNumbers"
    private(set) var menuBarColorsLowNumbers: Bool
    private static let googleSupportEnabledKey = "GoogleSupportEnabled"
    private(set) var googleSupportEnabled: Bool

    var allowsGoogleAccounts: Bool {
        googleSupportEnabled || profiles.contains { $0.provider == .google }
    }

    var availableProviders: [Provider] {
        allowsGoogleAccounts ? Provider.allCases : [.claude, .codex]
    }

    func setGoogleSupportEnabled(_ enabled: Bool) {
        guard googleSupportEnabled != enabled else { return }
        googleSupportEnabled = enabled
        if !isDemo { UserDefaults.standard.set(enabled, forKey: Self.googleSupportEnabledKey) }
        if isDemo {
            Task { await load() }
        } else {
            if enabled { ingestLogs() }
            if localDiscovery != nil || profiles.isEmpty { refreshLocalDiscovery() }
            onChange?()
        }
    }

    var menuBarAccountIDs: Set<UUID>? { chosenMenuBarAccountIDs }

    var menuBarShowsUseFirst: Bool { chosenMenuBarAccountIDs == nil && menuBarPrefersUseFirst }

    func showsInMenuBar(_ id: UUID) -> Bool { menuBarAccountIDs?.contains(id) == true }

    func setShowsInMenuBar(_ shows: Bool, for id: UUID) {
        var chosen = menuBarAccountIDs ?? []
        if shows { chosen.insert(id) } else { chosen.remove(id) }
        saveMenuBarChoice(chosen)
    }

    private func convertLegacyMenuBarChoice() {
        guard chosenMenuBarAccountIDs == nil, !legacyMenuBarHiddenAccountIDs.isEmpty else { return }
        chosenMenuBarAccountIDs = Set(profiles.map(\.id)).subtracting(legacyMenuBarHiddenAccountIDs)
        legacyMenuBarHiddenAccountIDs = []
        if !isDemo, let chosen = chosenMenuBarAccountIDs {
            UserDefaults.standard.set(chosen.map(\.uuidString).sorted(), forKey: Self.menuBarAccountsKey)
            UserDefaults.standard.removeObject(forKey: Self.legacyMenuBarHiddenKey)
        }
    }

    func showLowestPerProviderInMenuBar() {
        saveMenuBarUseFirst(false)
        saveMenuBarChoice(nil)
    }

    func showUseFirstPerProviderInMenuBar() {
        saveMenuBarUseFirst(true)
        saveMenuBarChoice(nil)
    }

    func setMenuBarColorsLowNumbers(_ colors: Bool) {
        menuBarColorsLowNumbers = colors
        if !isDemo { UserDefaults.standard.set(colors, forKey: Self.menuBarColorsLowNumbersKey) }
        onChange?()
    }

    private func saveMenuBarUseFirst(_ usesFirst: Bool) {
        menuBarPrefersUseFirst = usesFirst
        if !isDemo { UserDefaults.standard.set(usesFirst, forKey: Self.menuBarUseFirstKey) }
    }

    private func saveMenuBarChoice(_ chosen: Set<UUID>?) {
        chosenMenuBarAccountIDs = chosen
        legacyMenuBarHiddenAccountIDs = []
        if !isDemo {
            let defaults = UserDefaults.standard
            defaults.removeObject(forKey: Self.legacyMenuBarHiddenKey)
            if let chosen { defaults.set(chosen.map(\.uuidString).sorted(), forKey: Self.menuBarAccountsKey) }
            else { defaults.removeObject(forKey: Self.menuBarAccountsKey) }
        }
        onChange?()
    }

    func load() async {
        if isDemo {
            message = nil
            if CommandLine.arguments.contains("--demo-load-error"), !hasPresentedDemoLoadError {
                hasPresentedDemoLoadError = true
                profiles = []
                snapshots = [:]
                message = "Could not load accounts: Demonstration load failure."
            } else if CommandLine.arguments.contains("--demo-empty") {
                profiles = []
                snapshots = [:]
            } else if CommandLine.arguments.contains("--demo-reading-states") {
                profiles = DemoFixtures.homeProfiles
                snapshots = Dictionary(uniqueKeysWithValues: DemoFixtures.homeReadingStateSnapshots.map { ($0.profileID, $0) })
            } else if CommandLine.arguments.contains("--demo-states") {
                profiles = DemoFixtures.stateProfiles
                snapshots = Dictionary(uniqueKeysWithValues: DemoFixtures.stateSnapshots.map { ($0.profileID, $0) })
            } else if CommandLine.arguments.contains("--demo-home") {
                profiles = DemoFixtures.homeProfiles + (googleSupportEnabled ? [DemoFixtures.googleDemoProfile] : [])
                let items = DemoFixtures.homeSnapshots + (googleSupportEnabled ? [DemoFixtures.googleDemoSnapshot()] : [])
                snapshots = Dictionary(uniqueKeysWithValues: items.map { ($0.profileID, $0) })
            } else {
                profiles = DemoFixtures.profiles + (googleSupportEnabled ? [DemoFixtures.googleDemoProfile] : [])
                let items = DemoFixtures.snapshots + (googleSupportEnabled ? [DemoFixtures.googleDemoSnapshot()] : [])
                snapshots = Dictionary(uniqueKeysWithValues: items.map { ($0.profileID, $0) })
            }
            onChange?()
            return
        }
        do {
            profiles = try await service.load()
            for profile in profiles {
                snapshots[profile.id] = await service.snapshot(for: profile.id)
                consoleConnections[profile.id] = await service.consoleConnection(for: profile.id)
                manualCredits[profile.id] = await service.manualCredits(for: profile.id)
                pendingManualCredits[profile.id] = await service.pendingManualCredits(for: profile.id)
            }
            message = nil
            convertLegacyMenuBarChoice()
            writeLimitsDigest()
            warmModelMetrics()
            if googleSupportEnabled { ingestLogs() }
            if profiles.isEmpty { refreshLocalDiscovery() }
        } catch {
            message = "Could not load accounts: \(error.localizedDescription)"
        }
        onChange?()
    }

    func refreshIfNeeded(now: Date = Date()) {
        guard profiles.contains(where: { profile in
            guard let snapshot = snapshots[profile.id], let date = snapshot.fetchedAt else { return true }
            if snapshot.currentWindows.contains(where: { $0.resetsAt.map { $0 <= now } == true }) { return true }
            return !AccountSnapshot.isObservationCurrent(date, now: now)
        }) else { return }
        refresh()
    }

    func refresh() {
        guard !isDemo, !isChangingAccounts, !profiles.isEmpty else { return }
        if isRefreshing { refreshRequested = true; return }
        isRefreshing = true
        onConsoleRefresh?()
        onChange?()
        refreshTask = Task { [weak self, service] in
            let results = await service.refreshAll()
            guard let self else { return }
            if !Task.isCancelled {
                self.snapshots = Dictionary(uniqueKeysWithValues: results.map { ($0.profileID, $0) })
                do {
                    self.profiles = try await service.load()
                    self.message = nil
                } catch { self.message = "Could not reload accounts: \(error.localizedDescription)" }
            }
            self.isRefreshing = false
            self.refreshTask = nil
            if !Task.isCancelled {
                self.recordHistory()
                self.writeLimitsDigest()
            }
            self.onChange?()
            self.resumeRefreshWaiters()
            if !Task.isCancelled { self.onRefreshFinished?() }
            if self.refreshRequested {
                self.refreshRequested = false
                self.refresh()
            }
        }
    }

    func refreshAccount(_ id: UUID) {
        guard !isDemo, !isChangingAccounts, !isRefreshing, profiles.contains(where: { $0.id == id }) else { return }
        isRefreshing = true
        onChange?()
        refreshTask = Task { [weak self, service] in
            let snapshot = await service.refreshAccount(id: id)
            guard let self else { return }
            if !Task.isCancelled, profiles.contains(where: { $0.id == id }) {
                snapshots[id] = snapshot
                do {
                    profiles = try await service.load()
                    message = nil
                } catch { message = "Could not reload accounts: \(error.localizedDescription)" }
                recordHistory()
                writeLimitsDigest()
            }
            isRefreshing = false
            refreshTask = nil
            onChange?()
            resumeRefreshWaiters()
            onRefreshFinished?()
            if refreshRequested {
                refreshRequested = false
                refresh()
            }
        }
    }

    func cancelRefresh() { refreshRequested = false; refreshTask?.cancel() }

    func refreshAndWait(timeout: Duration) async {
        refresh()
        guard isRefreshing else { return }
        let deadline = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            self?.resumeRefreshWaiters()
        }
        await withCheckedContinuation { refreshWaiters.append($0) }
        deadline.cancel()
    }

    private func resumeRefreshWaiters() {
        let waiters = refreshWaiters
        refreshWaiters = []
        waiters.forEach { $0.resume() }
    }

    func refreshLocalDiscovery() {
        guard !isDemo else { return }
        localDiscoveryTask?.cancel()
        let includeGoogle = googleSupportEnabled
        localDiscoveryTask = Task { [weak self, service] in
            let discovery = await service.discoverLocalSetups(includeGoogle: includeGoogle)
            guard let self, !Task.isCancelled else { return }
            self.localDiscovery = discovery
            self.localDiscoveryTask = nil
            self.onChange?()
        }
    }

    func importCodexUsingCurrentLogin(customLabel: String? = nil) {
        guard !isDemo, !isChangingAccounts, !isRefreshing else { return }
        isChangingAccounts = true
        onChange?()
        Task { [weak self, service] in
            guard let self else { return }
            var addedID: UUID?
            do {
                let profile = try await service.createCodexProfileUsingCurrentLogin(label: "Codex Account", customLabel: customLabel)
                addedID = profile.id
                await load()
                completedAccountChanges += 1
            } catch {
                onError?(error.localizedDescription)
            }
            isChangingAccounts = false
            if localDiscovery != nil { refreshLocalDiscovery() }
            onChange?()
            if let addedID { onShowAccount?(addedID) }
        }
    }

    func importCodexSeparately(customLabel: String? = nil) {
        guard !isDemo, !isChangingAccounts, !isRefreshing else { return }
        isChangingAccounts = true
        onChange?()
        Task { [weak self, service] in
            guard let self else { return }
            do {
                let profile = try await service.createCodexProfile(label: "Codex Account", customLabel: customLabel)
                let command = try await service.codexLoginCommand(accountID: profile.id)
                await load()
                openCodexLogin(command: command, accountID: profile.id)
            } catch {
                onError?(error.localizedDescription)
            }
            isChangingAccounts = false
            if localDiscovery != nil { refreshLocalDiscovery() }
            onChange?()
        }
    }

    func importGoogle(directory: URL, customLabel: String? = nil) {
        guard !isDemo, !isChangingAccounts, !isRefreshing else { return }
        isChangingAccounts = true
        onChange?()
        Task { [weak self, service] in
            guard let self else { return }
            var addedID: UUID?
            do {
                let profile = try await service.importAntigravityCLI(label: "Google Account",
                                                                     configurationURL: directory,
                                                                     customLabel: customLabel)
                addedID = profile.id
                await load()
                completedAccountChanges += 1
            } catch {
                onError?(error.localizedDescription)
            }
            isChangingAccounts = false
            if localDiscovery != nil { refreshLocalDiscovery() }
            onChange?()
            if let addedID {
                onShowAccount?(addedID)
                refreshAccount(addedID)
            }
        }
    }

    func importAccount(provider: Provider, label: String, configurationURL: URL? = nil) {
        if provider == .codex {
            guard !isDemo, !isChangingAccounts, !isRefreshing else { return }
            isChangingAccounts = true
            onChange?()
            Task { [weak self, service] in
                guard let self else { return }
                do {
                    if let login = await service.currentCodexLogin(), let onCodexLoginChoice {
                        switch await onCodexLoginChoice(login) {
                        case .cancel:
                            isChangingAccounts = false
                            onChange?()
                            return
                        case .useCurrentLogin:
                            let profile = try await service.createCodexProfileUsingCurrentLogin(label: label)
                            await load()
                            completedAccountChanges += 1
                            isChangingAccounts = false
                            onChange?()
                            onShowAccount?(profile.id)
                            return
                        case .signInSeparately: break
                        }
                    }
                    let profile = try await service.createCodexProfile(label: label)
                    let command = try await service.codexLoginCommand(accountID: profile.id)
                    await load()
                    openCodexLogin(command: command, accountID: profile.id)
                } catch { onError?(error.localizedDescription) }
                isChangingAccounts = false
                onChange?()
            }
            return
        }
        if provider == .google {
            guard !isDemo, !isChangingAccounts, !isRefreshing else { return }
            isChangingAccounts = true
            onChange?()
            Task { [weak self, service] in
                guard let self else { return }
                var addedID: UUID?
                do {
                    let profile = try await service.importAntigravityCLI(label: label, configurationURL: configurationURL)
                    addedID = profile.id
                    await load()
                    completedAccountChanges += 1
                } catch {
                    onError?(error.localizedDescription)
                }
                isChangingAccounts = false
                onChange?()
                if let addedID {
                    onShowAccount?(addedID)
                    refreshAccount(addedID)
                }
            }
            return
        }
        changeAccounts { service in
            _ = try await service.importClaudeCLI(label: label, configurationURL: configurationURL)
        }
    }

    func reconnectGoogleAccount(_ id: UUID, configurationURL: URL? = nil) {
        changeAccounts { service in
            _ = try await service.reconnectAntigravityCLI(id: id, configurationURL: configurationURL)
        }
    }

    func allowKeychainAccess(_ id: UUID) {
        guard !isDemo, !isChangingAccounts, !isRefreshing,
              profiles.contains(where: { $0.id == id && $0.source == .claudeOAuth }) else { return }
        isChangingAccounts = true
        isAllowingKeychainAccess = true
        onChange?()
        Task { [weak self, service] in
            var failure: Error?
            do { try await service.allowClaudeKeychainAccess(id: id) }
            catch { failure = error }
            guard let self else { return }
            isChangingAccounts = false
            isAllowingKeychainAccess = false
            onChange?()
            if let failure { onError?(failure.localizedDescription) }
            else { refreshAccount(id) }
        }
    }

    func signInCodex(_ id: UUID) {
        guard !isDemo, !isChangingAccounts, !isRefreshing else { return }
        isChangingAccounts = true
        onChange?()
        Task { [weak self, service] in
            do {
                let command = try await service.codexLoginCommand(accountID: id)
                self?.openCodexLogin(command: command, accountID: id)
            } catch { self?.onError?(error.localizedDescription) }
            self?.isChangingAccounts = false
            self?.onChange?()
        }
    }

    func isAwaitingCodexSignIn(_ id: UUID) -> Bool { awaitingCodexSignIns.contains(id) }

    func pendingCodexLoginCommand(for id: UUID) -> String? { pendingCodexLoginCommands[id] }

    func reopenCodexLoginTerminal(for id: UUID) {
        if let command = pendingCodexLoginCommands[id] {
            _ = onLoginCommand?(command, id)
        } else {
            signInCodex(id)
        }
    }

    func cancelCodexSignIn(id: UUID, removeIfUnread: Bool) {
        cancelCodexSignInWait(id)
        if removeIfUnread,
           let profile = profiles.first(where: { $0.id == id }),
           profile.providerAccountID == nil {
            removeAccount(id)
        } else {
            onChange?()
        }
    }

    private func openCodexLogin(command: String, accountID id: UUID) {
        guard onLoginCommand?(command, id) == true else { return }
        cancelCodexSignInWait(id)
        pendingCodexLoginCommands[id] = command
        awaitingCodexSignIns.insert(id)
        onChange?()
        codexSignInWaits[id] = Task { [weak self, service] in
            let outcome = await service.awaitCodexSignIn(id: id)
            guard let self, !Task.isCancelled else { return }
            codexSignInWaits[id] = nil
            awaitingCodexSignIns.remove(id)
            pendingCodexLoginCommands[id] = nil
            switch outcome {
            case .signedIn(let snapshot):
                snapshots[id] = snapshot
                if let loaded = try? await service.load() { profiles = loaded }
                onChange?()
                onShowAccount?(id)
            case .timedOut:
                let snapshot = await service.refreshAccount(id: id)
                if profiles.contains(where: { $0.id == id }) { snapshots[id] = snapshot }
                onChange?()
            case .cancelled, .accountRemoved:
                onChange?()
            }
        }
    }

    private func cancelCodexSignInWait(_ id: UUID) {
        codexSignInWaits.removeValue(forKey: id)?.cancel()
        awaitingCodexSignIns.remove(id)
        pendingCodexLoginCommands[id] = nil
    }

    func cancelCodexSignInWaits() {
        for id in Array(codexSignInWaits.keys) { cancelCodexSignInWait(id) }
    }

    func prepareClaudeSignIn(for profileID: UUID? = nil, customLabel: String? = nil) async throws -> ClaudeAuthorizationRequest {
        try await prepareClaudeSignIn(existingProfileID: profileID, label: "Claude Account", customLabel: customLabel)
    }

    func prepareClaudeSignIn(existingProfileID: UUID?, label: String, customLabel: String? = nil) async throws -> ClaudeAuthorizationRequest {
        guard !isDemo, !isChangingAccounts, !isRefreshing else {
            throw UsageError.providerFailure("Wait for the current account operation to finish, then try again.")
        }
        isChangingAccounts = true
        onChange?()
        do {
            let request = try await service.prepareClaudeSignIn(existingProfileID: existingProfileID, label: label,
                                                                customLabel: customLabel)
            claudeAuthorizationID = request.id
            onChange?()
            return request
        } catch {
            isChangingAccounts = false
            onChange?()
            throw error
        }
    }

    func completeClaudeSignIn(requestID: UUID, callbackURL: URL) async throws -> AccountProfile {
        defer {
            if claudeAuthorizationID == requestID {
                claudeAuthorizationID = nil
                isChangingAccounts = false
                onChange?()
            }
        }
        let profile = try await service.completeClaudeSignIn(requestID: requestID, callbackURL: callbackURL)
        if profiles.first(where: { $0.id == profile.id })?.providerAccountID == nil {
            consoleMessages[profile.id] = nil
        }
        await load()
        completedAccountChanges += 1
        return profile
    }

    func cancelClaudeSignIn(id: UUID) async {
        await service.cancelClaudeSignIn(id: id)
        guard claudeAuthorizationID == id else { return }
        claudeAuthorizationID = nil
        isChangingAccounts = false
        onChange?()
    }

    func renameAccount(id: UUID, customLabel: String?) {
        guard canEditAccountMetadata,
              profiles.contains(where: { $0.id == id }) else { return }
        isChangingAccounts = true
        onChange?()
        Task { [weak self, service] in
            do {
                let updated = try await service.renameAccount(id: id, label: customLabel)
                guard let self else { return }
                if let index = profiles.firstIndex(where: { $0.id == id }) {
                    profiles[index] = updated
                }
                writeLimitsDigest()
            } catch {
                self?.onError?(error.localizedDescription)
            }
            self?.isChangingAccounts = false
            self?.onChange?()
        }
    }

    func moveAccount(id: UUID, toIndex index: Int) {
        guard canEditAccountMetadata,
              let source = profiles.firstIndex(where: { $0.id == id }) else { return }
        let destination = min(max(index, 0), profiles.count - 1)
        guard destination != source else { return }
        profiles.insert(profiles.remove(at: source), at: destination)
        isChangingAccounts = true
        onChange?()
        Task { [weak self, service] in
            do { try await service.moveAccount(id: id, toIndex: destination) }
            catch {
                self?.onError?(error.localizedDescription)
                await self?.load()
            }
            self?.isChangingAccounts = false
            self?.onChange?()
        }
    }

    func removeAccount(_ id: UUID) {
        cancelCodexSignInWait(id)
        changeAccounts { service in try await service.removeAccount(id: id) }
    }

    func setManualCredit(accountID: UUID, credit: CreditBalance) {
        changeAccounts { service in try await service.setManualCredit(accountID: accountID, credit: credit) }
    }

    func setConsoleConnection(accountID: UUID, organizationID: String?, expectedIdentity: String?) async throws {
        try await service.setClaudeConsoleConnection(accountID: accountID, organizationID: organizationID, expectedIdentity: expectedIdentity)
        try validateConsoleIdentity(accountID: accountID, expectedIdentity: expectedIdentity)
        consoleConnections[accountID] = organizationID
        if organizationID == nil { consoleMessages[accountID] = nil }
    }

    func updateConsoleCredits(accountID: UUID, organizationID: String, responseData: Data, expectedIdentity: String?,
                              linkStateData: Data? = nil, invoicesData: Data? = nil, observedAt: Date = Date(), monthlyMetadataError: String? = nil) async throws {
        try await service.updateClaudeConsoleCredits(accountID: accountID, organizationID: organizationID, responseData: responseData,
                                                    expectedIdentity: expectedIdentity, linkStateData: linkStateData,
                                                    invoicesData: invoicesData, observedAt: observedAt, monthlyMetadataError: monthlyMetadataError)
        try validateConsoleIdentity(accountID: accountID, expectedIdentity: expectedIdentity)
        consoleMessages[accountID] = nil
        await load()
    }

    private func validateConsoleIdentity(accountID: UUID, expectedIdentity: String?) throws {
        try Task.checkCancellation()
        guard let profile = profiles.first(where: { $0.id == accountID }), profile.providerAccountID == expectedIdentity else {
            throw UsageError.authenticationRequired("The account changed during the Claude Platform request. Connect API Credits for the current account.")
        }
    }

    func recordConsoleError(accountID: UUID, message: String) {
        consoleMessages[accountID] = message
        onChange?()
    }

    private func changeAccounts(_ operation: @escaping @Sendable (UsageService) async throws -> Void) {
        guard !isDemo, !isChangingAccounts, !isRefreshing else { return }
        isChangingAccounts = true
        onChange?()
        Task { [weak self, service] in
            do {
                try await operation(service)
                await self?.load()
                self?.completedAccountChanges += 1
            } catch {
                self?.onError?(error.localizedDescription)
            }
            guard let self else { return }
            self.isChangingAccounts = false
            if self.localDiscovery != nil { self.refreshLocalDiscovery() }
            self.onChange?()
            self.refreshIfNeeded()
        }
    }
}
