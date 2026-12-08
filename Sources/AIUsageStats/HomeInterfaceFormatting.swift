import AppKit
import UsageCore

enum HomeReadingTone: Equatable {
    case neutral
    case useSoon
    case warning
    case almostOut
    case critical

    init(_ level: QuotaLevel?) {
        switch level {
        case nil: self = .neutral
        case .useSoon: self = .useSoon
        case .low: self = .warning
        case .almostOut: self = .almostOut
        case .limitReached: self = .critical
        }
    }

    var word: String? {
        switch self {
        case .neutral: nil
        case .useSoon: QuotaLevel.useSoon.word
        case .warning: QuotaLevel.low.word
        case .almostOut: QuotaLevel.almostOut.word
        case .critical: QuotaLevel.limitReached.word
        }
    }

    var symbolName: String? {
        switch self {
        case .neutral: nil
        case .useSoon: "hourglass"
        case .warning: "exclamationmark.triangle.fill"
        case .almostOut, .critical: "exclamationmark.octagon.fill"
        }
    }

    var symbolColor: NSColor {
        switch self {
        case .neutral: BrandPalette.label
        case .useSoon: BrandPalette.markBlue
        case .warning: StateSymbolColor.warning
        case .almostOut, .critical: StateSymbolColor.critical
        }
    }
}

enum StateSymbolColor {
    static let warning = NSColor(name: nil) { appearance in
        let value = switch appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua,
                                                       .accessibilityHighContrastDarkAqua]) {
        case .darkAqua: 0xff9f0a
        case .accessibilityHighContrastAqua: 0x8f4e00
        case .accessibilityHighContrastDarkAqua: 0xffb340
        default: 0xa35a00
        }
        return NSColor(srgbRed: CGFloat((value >> 16) & 0xff) / 255, green: CGFloat((value >> 8) & 0xff) / 255,
                       blue: CGFloat(value & 0xff) / 255, alpha: 1)
    }
    static let critical = BrandPalette.destructive
}

enum HomeAccountState: Equatable {
    case keychainAccessNeeded
    case signInRequired
    case stale
    case unavailable
    case unknown

    var symbolName: String {
        switch self {
        case .keychainAccessNeeded: "key.fill"
        case .signInRequired: "person.crop.circle.badge.exclamationmark.fill"
        case .stale: "clock"
        case .unavailable: "exclamationmark.circle"
        case .unknown: "questionmark.circle"
        }
    }

    @MainActor var symbolColor: NSColor {
        switch self {
        case .keychainAccessNeeded, .signInRequired: StateSymbolColor.critical
        case .stale, .unavailable, .unknown: BrandPalette.secondaryLabel
        }
    }
}

struct HomeReadingLine: Equatable {
    var preface: [String] = []
    var primary: String
    var secondary: String?
    var tertiary: String?
    var tone: HomeReadingTone
    var accessibilityLabel: String
    var toolTip: String
    var isQuiet = false
    var remainingFraction: Double? = nil
    var paceFraction: Double? = nil
    var isStale = false
}

enum HomeMeterCell: Equatable {
    case message(HomeReadingLine)
    case meters([HomeReadingLine])
}

struct HomeColumnHeadings: Equatable {
    var session: String
    var weekly: String
    var other: String
}

struct HomeAccountRow: Equatable, Identifiable {
    var id: UUID
    var provider: Provider
    var title: String
    var identity: String
    var identityIsEmail: Bool
    var plan: String?
    var status: String?
    var state: HomeAccountState?
    var isUseFirst = false
    var useFirstReason: String?
    var needsKeychainPermission = false
    var canReconnect = false
    var session: HomeMeterCell
    var weekly: HomeMeterCell
    var other: HomeMeterCell
    var earned: HomeMeterCell
    var updatedPrimary: String
    var updatedSecondary: String?
    var accessibilityLabel: String
    var toolTip: String
}

struct HomeCalendarEventModel: Equatable, Identifiable {
    var id: String
    var provider: Provider
    var timeText: String
    var scopeText: String
    var remainingText: String
    var tone: HomeReadingTone
    var isWeekly = false
    var shortIdentity: String
    var accessibilityLabel: String
    var toolTip: String
    var dayIndex: Int
}

struct HomeTotalLine: Equatable {
    var provider: Provider?
    var label: String
    var value: String
    var detail: String
    var accessibilityLabel: String
    var toolTip: String
}

struct HomeProviderSummary: Equatable {
    struct Segment: Equatable {
        var accountID: UUID
        var remainingFraction: Double
        var tone: HomeReadingTone
        var isStale: Bool
        var toolTip: String
    }

    struct UseFirstSummary: Equatable {
        var accountID: UUID?
        var accountName: String
        var context: String
        var isNoneUsable: Bool
        var toolTip: String
        var accessibilityLabel: String
    }

    struct ScopedLine: Equatable {
        var label: String
        var value: String
        var detail: String
        var segments: [Segment]
        var toolTip: String
        var accessibilityLabel: String
    }

    var provider: Provider
    var accountCountText: String
    var headlineValue: String
    var headlineDetail: String
    var headlineAccessibilityLabel: String
    var headlineToolTip: String
    var segments: [Segment]
    var useFirst: UseFirstSummary?
    var nextResetValue: String
    var nextResetDetail: String
    var nextResetHelp: String
    var forecastSummary: String?
    var forecastIsAlert = false
    var forecastToolTip: String?
    var scopedLines: [ScopedLine]
}

struct HomeAttentionItem: Equatable, Identifiable {
    enum Action: Equatable {
        case allowKeychain
        case reconnect
        case refresh
    }

    var id: UUID
    var state: HomeAccountState
    var word: String
    var account: String
    var detail: String?
    var action: Action
    var help: String
}

struct HomeDetailContent: Equatable {
    struct Row: Equatable {
        var label: String
        var value: String
        var detail: String?
        var tone: HomeReadingTone
        var toolTip: String
        var remainingFraction: Double? = nil
        var paceFraction: Double? = nil
        var isStale = false
    }

    var accountID: UUID
    var heading: String
    var rows: [Row]
    var updated: String
    var updatedToolTip: String
}

@MainActor
enum HomeText {
    static func label(_ string: String, size: CGFloat, weight: NSFont.Weight = .regular,
                      digits: Bool = false, color: NSColor = BrandPalette.label) -> NSTextField {
        let field = HomeStaticTextField(labelWithString: string)
        field.font = digits ? .monospacedDigitSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.required, for: .vertical)
        return field
    }

    static func stateSymbol(_ tone: HomeReadingTone, color: NSColor? = nil, size: CGFloat = 11) -> NSImageView? {
        guard let name = tone.symbolName, let word = tone.word else { return nil }
        return symbol(name, description: word, color: color ?? tone.symbolColor, size: size)
    }

    static func stateSymbol(_ state: HomeAccountState, description: String, size: CGFloat = 11) -> NSImageView? {
        symbol(state.symbolName, description: description, color: state.symbolColor, size: size)
    }

    private static func symbol(_ name: String, description: String, color: NSColor, size: CGFloat) -> NSImageView? {
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: description)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .semibold)) else { return nil }
        let view = HomePassImageView(image: image)
        view.contentTintColor = color
        view.setContentHuggingPriority(.required, for: .horizontal)
        view.setContentCompressionResistancePriority(.required, for: .horizontal)
        view.setAccessibilityElement(false)
        return view
    }
}

@MainActor
class HomeNestedScrollView: NSScrollView {
    override var automaticallyAdjustsContentInsets: Bool {
        get { false }
        set {}
    }

    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) {
            nextResponder?.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

@MainActor
final class HomeStaticTextField: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var acceptsFirstResponder: Bool { false }
}

@MainActor
final class HomePassImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

enum HomeInterfaceFormatting {
    static let emptyPeriodText = "No reported resets in this period."
    static let addAccountTitle = "Add an Account"
    static let addAccountMessage = "See how much is left on each Claude and Codex account, and when it resets."
    static func addAccountMessage(includesGoogle: Bool) -> String {
        includesGoogle
            ? "See how much is left on each Claude, Codex, and Google account, and when it resets."
            : addAccountMessage
    }
    static let loadingMessage = "Loading accounts…"
    static let loadErrorTitle = "Accounts Could Not Be Loaded"
    static let loadErrorMessage = "Your saved accounts were not changed."
    static let sessionColumnHelp = "Remaining quota for the 5-hour window. A window is placed here only when its reported duration is 5 hours, or when its name says 5 hours and no duration was reported."
    static let weeklyColumnHelp = "Remaining quota for the weekly window. Other durations stay in the last quota column."
    static let otherColumnHelp = "Every other reported quota window, including model-scoped limits such as Weekly · Fable 5. Names come from the reading."
    static let earnedColumnHelp = "Earned resets available and their next expiry. Expiry is separate from usage window resets and is not placed on the calendar."
    static var updatedColumnHelp: String {
        let zone = TimeZone.current
        return "When this account's usage was last read. Times are in \(zone.abbreviation() ?? zone.identifier)."
    }
    static let unknownResetText = "Reset time unknown"
    static let noPendingResetText = "No reset pending"

    static func periodTitle(mode: UsageCalendarMode, period: UsageCalendarPeriod, anchor: Date, calendar: Calendar) -> String {
        switch mode {
        case .month:
            return anchor.formatted(.dateTime.month(.wide).year())
        case .twoWeeks:
            guard let first = period.days.first, let last = period.days.last else { return "" }
            return rangeTitle(from: first, to: last, calendar: calendar)
        }
    }

    static func rangeTitle(from start: Date, to end: Date, calendar: Calendar) -> String {
        let startYear = calendar.component(.year, from: start)
        let endYear = calendar.component(.year, from: end)
        let startMonth = calendar.component(.month, from: start)
        let endMonth = calendar.component(.month, from: end)
        let startDay = calendar.component(.day, from: start)
        let endDay = calendar.component(.day, from: end)
        let startMonthText = start.formatted(.dateTime.month(.abbreviated))
        let endMonthText = end.formatted(.dateTime.month(.abbreviated))
        if startYear == endYear, startMonth == endMonth {
            return "\(startMonthText) \(startDay) – \(endDay), \(startYear)"
        }
        if startYear == endYear {
            return "\(startMonthText) \(startDay) – \(endMonthText) \(endDay), \(startYear)"
        }
        return "\(startMonthText) \(startDay), \(startYear) – \(endMonthText) \(endDay), \(endYear)"
    }

    static func weekdayTitles(days: [Date], calendar: Calendar) -> [String] {
        let symbols = calendar.shortWeekdaySymbols
        return (0..<7).map { column in
            guard days.indices.contains(column) else { return "" }
            let weekday = calendar.component(.weekday, from: days[column])
            let index = weekday - 1
            guard symbols.indices.contains(index) else { return "" }
            return symbols[index]
        }
    }

    static func headings(for accounts: [UsageOverviewAccount]) -> HomeColumnHeadings {
        let windows = accounts.flatMap { $0.snapshot?.windows ?? [] }
        let sessions = windows.filter { $0.role == .session }
        let others = otherScopeLabels(accounts)
        let otherTitle = others.count == 1 ? others.first ?? "Other limits" : "Other limits"
        return HomeColumnHeadings(session: sharedDurationTitle(sessions) ?? "Session", weekly: "Weekly", other: otherTitle)
    }

    static func rows(for accounts: [UsageOverviewAccount], allAccounts: [UsageOverviewAccount]? = nil,
                     now: Date, calendar: Calendar) -> [HomeAccountRow] {
        let namesOther = otherScopeLabels(accounts).count > 1
        let reference = allAccounts ?? accounts
        let useFirstByProvider = useFirstPicks(in: reference, now: now, calendar: calendar)
        return accounts.map { account in
            let pick = useFirstByProvider[account.profile.provider]
            let isUseFirst = pick?.accountID == account.id
            return accountRow(account, namesOther: namesOther, isUseFirst: isUseFirst,
                              useFirstReason: isUseFirst ? pick?.reason : nil, now: now, calendar: calendar)
        }
    }

    static func pickedAccount(for pick: UseNowPick, in accounts: [UsageOverviewAccount]) -> UsageOverviewAccount? {
        pick.pickedAccount(in: accounts)
    }

    private static func useFirstPicks(in accounts: [UsageOverviewAccount], now: Date,
                                      calendar: Calendar) -> [Provider: (accountID: UUID, reason: String)] {
        var result: [Provider: (accountID: UUID, reason: String)] = [:]
        for provider in Provider.allCases {
            let members = accounts.filter { $0.profile.provider == provider }
            guard members.count > 1 else { continue }
            let pick = UseNowRule.pick(provider: provider, accounts: members, now: now, calendar: calendar)
            if let matched = pickedAccount(for: pick, in: members) {
                result[provider] = (matched.id, pick.reason)
            }
        }
        return result
    }

    static func paceRemainingFraction(for window: UsageWindow, now: Date) -> Double? {
        guard window.role == .weekly, let pace = QuotaPace(window: window, now: now) else { return nil }
        return min(1, max(0, 1 - pace.elapsedPercent / 100))
    }

    static func remainingFraction(for window: UsageWindow) -> Double? {
        guard window.isActive != false, let remaining = remainingPercent(window) else { return nil }
        return min(1, max(0, remaining / 100))
    }

    private static func otherScopeLabels(_ accounts: [UsageOverviewAccount]) -> Set<String> {
        Set(accounts.flatMap { $0.snapshot?.windows ?? [] }.filter { $0.role == .other }.map(scopeLabel))
    }

    static func calendarEvents(_ events: [UsageResetEvent], days: [Date], now: Date, calendar: Calendar) -> [HomeCalendarEventModel] {
        events.compactMap { event in
            guard event.remainingPercent.isFinite, event.resetsAt > now,
                  let dayIndex = days.firstIndex(where: { calendar.isDate($0, inSameDayAs: event.resetsAt) }) else { return nil }
            let scope = scopeLabel(event.window)
            let exact = InterfaceFormatting.exactDate(event.resetsAt)
            let eventTone = tone(for: event.window, now: now)
            let value = remainingText(event.remainingPercent, tone: eventTone)
            let label = "\(scope) resets \(exact). \(event.provider.title) \(event.identity), \(value) now"
            return HomeCalendarEventModel(id: event.id, provider: event.provider, timeText: timeText(event.resetsAt),
                                          scopeText: calendarScope(event.window), remainingText: "\(RemainingPercentText.format(event.remainingPercent)) left",
                                          tone: eventTone, isWeekly: event.window.role == .weekly || event.window.durationMinutes == 10_080,
                                          shortIdentity: event.shortIdentity,
                                          accessibilityLabel: label,
                                          toolTip: "\(label). Latest reading, not a forecast.", dayIndex: dayIndex)
        }
    }

    static func detailContent(account: UsageOverviewAccount, now: Date, calendar: Calendar) -> HomeDetailContent {
        HomeDetailContent(accountID: account.id, heading: heading(account),
                          rows: detailRows(account, now: now, calendar: calendar),
                          updated: updatedSentence(account, now: now),
                          updatedToolTip: updatedToolTip(account, now: now))
    }

    static func attentionItems(_ accounts: [UsageOverviewAccount], now: Date) -> [HomeAttentionItem] {
        accounts.compactMap { account in
            switch account.summary {
            case .available, .inactive: return nil
            case .unknown, .stale, .unavailable, .authenticationRequired: break
            }
            let name = "\(account.profile.provider.title) \(account.shortIdentity)"
            if isKeychainPermissionNeeded(account) {
                return HomeAttentionItem(
                    id: account.id,
                    state: .keychainAccessNeeded,
                    word: "Keychain access needed",
                    account: name,
                    detail: nil,
                    action: .allowKeychain,
                    help: "Read the saved credential for \(name) from Keychain without signing in again.")
            }
            let basis = readingBasis(account, now: now)
            let reconnectable = account.profile.source != .codexDefaultLogin
            let state = accountState(account, basis: basis) ?? .unknown
            let word: String
            var detail: String?
            let help: String
            switch basis {
            case .authentication:
                word = "Sign-in required"
                detail = reconnectable ? nil : "Sign in to the Codex CLI first"
                help = reconnectable ? "Sign in to \(name) again." : "Sign in to the Codex CLI in Terminal, then refresh \(name)."
            case .historical:
                word = "Stale"
                detail = account.snapshot?.fetchedAt.flatMap { $0 <= now ? "last read \(timeText($0))" : nil }
                help = "Read \(name) again."
            case .unavailable:
                word = "Unavailable"
                help = "Try reading \(name) again."
            case .absent:
                word = absentStatus(account)
                help = "Try reading \(name) again."
            case .current:
                word = accountStatus(account, basis: basis, now: now) ?? "Some usage unknown"
                help = "Read \(name) again."
            }
            return HomeAttentionItem(id: account.id, state: state, word: word, account: name, detail: detail,
                                     action: basis == .authentication && reconnectable ? .reconnect : .refresh, help: help)
        }
    }

    static func isKeychainPermissionNeeded(_ account: UsageOverviewAccount) -> Bool {
        account.profile.source == .claudeOAuth && account.snapshot?.needsKeychainPermission == true
    }

    // MARK: Weekly totals

    static func providerSummaries(_ overview: UsageOverview,
                                  forecasts: [Provider: (summary: String, isAlert: Bool, toolTip: String)] = [:],
                                  providerFilter: Provider? = nil,
                                  now: Date, calendar: Calendar) -> [HomeProviderSummary] {
        let names = Dictionary(uniqueKeysWithValues: overview.accounts.map {
            ($0.id, "\($0.profile.provider.title) \($0.shortIdentity)")
        })
        let accountsByID = Dictionary(uniqueKeysWithValues: overview.accounts.map { ($0.id, $0) })
        let providers = overview.providers.filter { provider in
            provider.accountCount > 1 && (providerFilter == nil || providerFilter == provider.provider)
        }
        return providers.map { provider in
            let members = overview.accounts.filter { $0.profile.provider == provider.provider }
            let weeklyPool = provider.weekly
            let headlineValue = poolShareValue(weeklyPool)
            let headlineDetail = poolShareDetail(weeklyPool)
            let headlineHelp = poolHelp(weeklyPool, names: names)
            let segments = poolSegments(weeklyPool, accountsByID: accountsByID, now: now)
            let useFirst = useFirstSummary(for: provider.provider, members: members, now: now, calendar: calendar)
            let reset = nextResetText(provider.nextReset, names: names, now: now, calendar: calendar,
                                      shareOf: weeklyPool.capacityPercent)
            let scopedPools = provider.scopedWeekly.filter { $0.countedAccountIDs.count + $0.unknownAccountIDs.count > 1 }
            let scopedLines = scopedPools.map { pool -> HomeProviderSummary.ScopedLine in
                let label = poolLabel(pool)
                let value = poolShareValue(pool)
                let detail = poolShareDetail(pool)
                let help = poolHelp(pool, names: names)
                return HomeProviderSummary.ScopedLine(
                    label: label,
                    value: value,
                    detail: detail,
                    segments: poolSegments(pool, accountsByID: accountsByID, now: now),
                    toolTip: help,
                    accessibilityLabel: "\(provider.provider.title) \(label) total, \(value)\(detail.isEmpty ? "" : ", \(detail)")")
            }
            let forecast = forecasts[provider.provider]
            return HomeProviderSummary(
                provider: provider.provider,
                accountCountText: "\(provider.accountCount) account\(provider.accountCount == 1 ? "" : "s")",
                headlineValue: headlineValue,
                headlineDetail: headlineDetail,
                headlineAccessibilityLabel: "\(provider.provider.title) weekly total, \(headlineValue)\(headlineDetail.isEmpty ? "" : ", \(headlineDetail)")",
                headlineToolTip: headlineHelp,
                segments: segments,
                useFirst: useFirst,
                nextResetValue: reset.value,
                nextResetDetail: reset.detail,
                nextResetHelp: reset.help,
                forecastSummary: forecast?.summary,
                forecastIsAlert: forecast?.isAlert ?? false,
                forecastToolTip: forecast?.toolTip,
                scopedLines: scopedLines)
        }
    }

    private static func poolSegments(_ pool: QuotaPool, accountsByID: [UUID: UsageOverviewAccount],
                                     now: Date) -> [HomeProviderSummary.Segment] {
        pool.countedAccountIDs.compactMap { id in
            guard let account = accountsByID[id] else { return nil }
            let window: UsageWindow?
            if let scopeName = pool.scopeName {
                window = account.snapshot?.windows.first { $0.isActive != false && $0.weeklyScopeName == scopeName }
            } else {
                window = account.snapshot?.windows.first { $0.isActive != false && $0.role == .weekly }
            }
            guard let window, let remaining = remainingPercent(window) else { return nil }
            let windowTone = tone(for: window, now: now)
            let resetPart = window.resetsAt.map { " · resets \(relativeText($0, now: now))" } ?? ""
            let label = "\(account.shortIdentity): \(RemainingPercentText.format(remaining)) left\(resetPart)"
            return HomeProviderSummary.Segment(
                accountID: id,
                remainingFraction: min(1, max(0, remaining / 100)),
                tone: windowTone,
                isStale: false,
                toolTip: label)
        }
    }

    private static func useFirstSummary(for provider: Provider, members: [UsageOverviewAccount],
                                        now: Date, calendar: Calendar) -> HomeProviderSummary.UseFirstSummary? {
        let pick = UseNowRule.pick(provider: provider, accounts: members, now: now, calendar: calendar)
        switch pick.outcome {
        case .noAccounts:
            return nil
        case .picked:
            let matched = pickedAccount(for: pick, in: members)
            let accountName = matched?.shortIdentity ?? pick.shortLabel ?? pick.account ?? "Account"
            var contextParts: [String] = []
            if let weekly = matched?.snapshot?.currentWindows.first(where: { $0.role == .weekly }),
               let remaining = remainingPercent(weekly) {
                contextParts.append("\(RemainingPercentText.format(remaining)) left")
                if let resetsAt = weekly.resetsAt, resetsAt > now {
                    contextParts.append("resets in \(UsageFormatting.countdown(to: resetsAt, now: now))")
                }
            }
            let context = contextParts.joined(separator: " · ")
            let spoken = "Use first for \(provider.title): \(accountName)\(context.isEmpty ? "" : ", \(context)"). \(pick.reason)"
            return HomeProviderSummary.UseFirstSummary(
                accountID: matched?.id,
                accountName: accountName,
                context: context,
                isNoneUsable: false,
                toolTip: pick.reason,
                accessibilityLabel: spoken)
        case .noneUsable:
            let context = pick.usableAt.map { usableText($0, now: now) } ?? "No current account with room"
            let spoken = "Use first for \(provider.title): None usable. \(context). \(pick.reason)"
            return HomeProviderSummary.UseFirstSummary(
                accountID: nil,
                accountName: "None usable",
                context: context,
                isNoneUsable: true,
                toolTip: pick.reason,
                accessibilityLabel: spoken)
        }
    }

    static func totalLines(_ overview: UsageOverview, now: Date, calendar: Calendar) -> [HomeTotalLine] {
        let names = Dictionary(uniqueKeysWithValues: overview.accounts.map { ($0.id, "\($0.profile.provider.title) \($0.shortIdentity)") })
        return overview.providers.filter { $0.accountCount > 1 }.flatMap { provider -> [HomeTotalLine] in
            let pools = [provider.weekly] + provider.scopedWeekly.filter { $0.countedAccountIDs.count + $0.unknownAccountIDs.count > 1 }
            var lines = pools.map { pool in
                let label = poolLabel(pool)
                let value = poolShareValue(pool)
                let detail = poolShareDetail(pool)
                let help = poolHelp(pool, names: names)
                return HomeTotalLine(label: label, value: value, detail: detail,
                                     accessibilityLabel: "\(provider.provider.title) \(label) total, \(value)\(detail.isEmpty ? "" : ", \(detail)")",
                                     toolTip: help)
            }
            let reset = nextResetText(provider.nextReset, names: names, now: now, calendar: calendar,
                                      shareOf: provider.weekly.capacityPercent)
            lines.append(HomeTotalLine(label: "Next reset", value: reset.value, detail: reset.detail,
                                       accessibilityLabel: "\(provider.provider.title) next weekly reset, \(reset.value), \(reset.help)",
                                       toolTip: reset.help))
            lines[0].provider = provider.provider
            return lines
        }
    }

    static func poolLabel(_ pool: QuotaPool) -> String {
        pool.scopeName.map { "Weekly · \($0)" } ?? "Weekly"
    }

    static func poolValue(_ pool: QuotaPool) -> String {
        if pool.countedAccountIDs.isEmpty, pool.unknownAccountIDs.isEmpty { return "Not supported" }
        guard let remaining = pool.remainingPercent else { return "Unknown" }
        return "\(RemainingPercentText.format(remaining)) of \(Int(pool.capacityPercent))% left"
    }

    static func poolShareValue(_ pool: QuotaPool) -> String {
        guard let remaining = pool.remainingPercent, pool.capacityPercent > 0 else { return poolValue(pool) }
        return "\(RemainingPercentText.format(remaining / pool.capacityPercent * 100)) left"
    }

    static func poolShareDetail(_ pool: QuotaPool) -> String {
        var parts: [String] = []
        let counted = pool.countedAccountIDs.count
        if pool.remainingPercent != nil, pool.capacityPercent > 0, counted > 0 {
            parts.append("of \(counted) account\(counted == 1 ? "" : "s")")
        }
        if let unknown = poolUnknownText(pool) { parts.append(unknown) }
        return parts.joined(separator: " · ")
    }

    static func poolUnknownText(_ pool: QuotaPool) -> String? {
        let count = pool.unknownAccountIDs.count
        guard count > 0 else { return nil }
        return "\(count) account\(count == 1 ? "" : "s") unknown"
    }

    static func poolHelp(_ pool: QuotaPool, names: [UUID: String]) -> String {
        let label = poolLabel(pool)
        var parts = ["\(label) remaining quota summed over accounts with a current reading: \(poolValue(pool))."]
        if !pool.countedAccountIDs.isEmpty {
            parts.append("Counted: \(pool.countedAccountIDs.compactMap { names[$0] }.joined(separator: ", ")).")
        }
        if !pool.unknownAccountIDs.isEmpty {
            parts.append("Not counted because the reading is stale, failed, missing, or unmeasured: "
                + "\(pool.unknownAccountIDs.compactMap { names[$0] }.joined(separator: ", ")). Unknown is not zero.")
        }
        return parts.joined(separator: " ")
    }

    static func nextResetText(_ reset: NextQuotaReset, names: [UUID: String], now: Date, calendar: Calendar,
                              shareOf capacityPercent: Double? = nil) -> (value: String, detail: String, help: String) {
        switch reset {
        case .reset(let reset):
            let accounts = reset.accountIDs.count == 1 ? names[reset.accountIDs[0]] ?? "1 account" : "\(reset.accountIDs.count) accounts"
            let relative = relativeText(reset.resetsAt, now: now)
            let gain = percentText(capacityPercent.map { $0 > 0 ? reset.gainPercent / $0 * 100 : reset.gainPercent } ?? reset.gainPercent)
            return (leadingSchedule(reset.resetsAt, now: now, calendar: calendar), "\(relative), adds \(gain) · \(accounts)",
                    "\(accounts) resets \(relative), \(InterfaceFormatting.exactDate(reset.resetsAt)), adding \(gain) to the weekly total.")
        case .nonePending:
            return (noPendingResetText, "", "Every counted account has 100% of its weekly quota left.")
        case .unknown:
            return ("Unknown", "", "No current weekly reading under 100% left reports when its quota comes back.")
        }
    }

    static func relativeText(_ date: Date, now: Date) -> String {
        let seconds = date.timeIntervalSince(now)
        guard seconds > 0 else { return "now" }
        if seconds >= 86_400 {
            let days = Int((seconds / 86_400).rounded())
            return "in \(days) day\(days == 1 ? "" : "s")"
        }
        if seconds >= 3_600 {
            let hours = Int((seconds / 3_600).rounded())
            return "in \(hours) hour\(hours == 1 ? "" : "s")"
        }
        return "in \(max(1, Int((seconds / 60).rounded(.up)))) min"
    }

    static func clockText(_ date: Date, calendar: Calendar) -> String {
        timeText(date, calendar: calendar)
    }

    static func leadingSchedule(_ date: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today \(timeText(date, calendar: calendar))" }
        return scheduleText(date, now: now, calendar: calendar)
    }

    static func paceText(_ verdict: QuotaPace.Verdict) -> String {
        switch verdict {
        case .ahead: "Ahead of pace"
        case .onPace: "On pace"
        case .under: "Under pace"
        }
    }

    static func paceSentence(_ pace: QuotaPace) -> String {
        "\(paceText(pace.verdict)): \(percentText(100 - pace.usedPercent)) left with \(percentText(100 - pace.elapsedPercent)) of the window to go"
    }

    static func usableText(_ date: Date?, now: Date) -> String {
        guard let date else { return "Usable time unknown" }
        return "Usable in \(UsageFormatting.countdown(to: date, now: now))"
    }

    static func remainingText(_ remaining: Double, tone: HomeReadingTone) -> String {
        let value = "\(RemainingPercentText.format(remaining)) left"
        return tone.word.map { "\(value), \($0)" } ?? value
    }

    static func percentText(_ value: Double) -> String {
        guard value.isFinite else { return "Unknown" }
        if value > 0, value < 0.1 {
            let tenth = (value * 10).rounded() / 10
            if tenth < 0.1 { return "<0.1%" }
        }
        let nearest = value.rounded()
        if abs(value - nearest) < 0.05 {
            let whole = Int(nearest)
            if value > 0, whole <= 0 { return "<0.1%" }
            return "\(whole)%"
        }
        let fractional = String(format: "%.1f%%", value)
        if value > 0, fractional == "0.0%" || fractional == "0%" { return "<0.1%" }
        return fractional
    }

    static func tone(for window: UsageWindow, now: Date) -> HomeReadingTone {
        HomeReadingTone(QuotaLevel(window: window, now: now))
    }

    static func scopeLabel(_ window: UsageWindow) -> String {
        if let scoped = window.modelScope {
            return "\(baseName(scoped.base, duration: window.windowDurationMinutes)) · \(scoped.name)"
        }
        if let named = window.namedMeter {
            let duration = window.windowDurationMinutes.map(durationLabel) ?? baseName(named.suffix, duration: nil)
            return window.isOrdinaryCodexMeter ? duration : "\(duration) · \(named.prefix)"
        }
        if let minutes = window.windowDurationMinutes { return durationLabel(minutes) }
        return InterfaceFormatting.usageTitle(window)
    }

    static func durationLabel(_ minutes: Int) -> String {
        if minutes == 300 { return "5-hour" }
        if minutes == 10_080 { return "Weekly" }
        if minutes > 0, minutes % 1_440 == 0 {
            let days = minutes / 1_440
            return days == 7 ? "Weekly" : "\(days)-day"
        }
        if minutes > 0, minutes % 60 == 0 { return "\(minutes / 60)-hour" }
        return minutes == 1 ? "1-minute" : "\(minutes)-minute"
    }

    private static func accountRow(_ account: UsageOverviewAccount, namesOther: Bool, isUseFirst: Bool,
                                   useFirstReason: String?, now: Date, calendar: Calendar) -> HomeAccountRow {
        let email = InterfaceFormatting.accountEmail(account.profile)
        let identityIsEmail = email != "Email unavailable"
        let identity = identityIsEmail ? email : "Email unavailable"
        let basis = readingBasis(account, now: now)
        let plan = planName(account)
        let status = accountStatus(account, basis: basis, now: now)
        let state = accountState(account, basis: basis)
        let updated = updatedParts(account, now: now, basis: basis)
        var spoken = ["\(account.profile.provider.title) \(account.shortIdentity)"]
        if isUseFirst { spoken.append("Use first") }
        spoken.append(identityIsEmail ? "Verified email \(identity)" : "Email unavailable. Saved name \(account.identity)")
        if let plan { spoken.append("Plan \(plan)") }
        if let status { spoken.append(status) }
        if !updated.primary.isEmpty {
            spoken.append("Updated \(updated.primary)\(updated.secondary.map { ", \($0)" } ?? "")")
        }
        let toolTip = spoken.joined(separator: ". ")
        func cell(_ role: UsageWindowRole) -> HomeMeterCell {
            meterCell(role, account: account, namesWindow: role == .other && namesOther, now: now, calendar: calendar, basis: basis)
        }
        return HomeAccountRow(id: account.id, provider: account.profile.provider,
                              title: "\(account.profile.provider.title) \(account.shortIdentity)",
                              identity: identity, identityIsEmail: identityIsEmail, plan: plan, status: status, state: state,
                              isUseFirst: isUseFirst, useFirstReason: useFirstReason,
                              needsKeychainPermission: isKeychainPermissionNeeded(account),
                              canReconnect: account.profile.source != .codexDefaultLogin,
                              session: cell(.session), weekly: cell(.weekly), other: cell(.other),
                              earned: earnedCell(account, now: now, calendar: calendar),
                              updatedPrimary: updated.primary, updatedSecondary: updated.secondary,
                              accessibilityLabel: toolTip, toolTip: toolTip)
    }

    private enum ReadingBasis: Equatable {
        case current
        case historical
        case unavailable
        case authentication
        case absent
    }

    private static func readingBasis(_ account: UsageOverviewAccount, now: Date) -> ReadingBasis {
        guard let snapshot = account.snapshot, snapshot.profileID == account.id else { return .absent }
        switch snapshot.state {
        case .authenticationRequired: return .authentication
        case .unavailable: return .unavailable
        case .stale, .available: break
        }
        guard let fetchedAt = snapshot.fetchedAt, fetchedAt <= now else { return .absent }
        if snapshot.state == .stale { return .historical }
        if !AccountSnapshot.isObservationCurrent(fetchedAt, now: now) { return .historical }
        if snapshot.currentWindows.contains(where: { $0.resetsAt.map { $0 <= now } == true }) {
            return .historical
        }
        if snapshot.windows.isEmpty { return .absent }
        return .current
    }

    private static func meterCell(_ role: UsageWindowRole, account: UsageOverviewAccount, namesWindow: Bool,
                                  now: Date, calendar: Calendar, basis: ReadingBasis) -> HomeMeterCell {
        let windows = account.snapshot?.windows ?? []
        let matching = windows.filter { $0.role == role }
        func preface(_ window: UsageWindow) -> [String] { namesWindow ? [scopeLabel(window)] : [] }
        switch basis {
        case .unavailable:
            return .message(quietEmpty(help: "The provider did not return this quota. Refresh the account to try again."))
        case .authentication where windows.isEmpty:
            return .message(quietEmpty(help: "Sign-in required. Reconnect the account to read this quota."))
        case .absent:
            if windows.isEmpty { return .message(quietEmpty(help: noReadingHelp)) }
            if matching.isEmpty {
                var line = message("Unknown", help: "No measured value. Unknown is not zero.")
                line.isQuiet = true
                return .message(line)
            }
            return .meters(matching.map { window in
                if window.isActive == false { return inactiveLine(window, now: now, calendar: calendar) }
                let scope = scopeLabel(window)
                return HomeReadingLine(preface: preface(window), primary: "Unknown", secondary: "Reading time unknown", tertiary: nil,
                                       tone: .neutral, accessibilityLabel: "\(scope), unknown remaining. Reading time unknown.",
                                       toolTip: "No trustworthy observation time was reported. Unknown is not zero.", isQuiet: true)
            })
        case .authentication, .current, .historical:
            if matching.isEmpty {
                var line = message("Not supported", help: "This account does not report a quota for this column.")
                line.isQuiet = true
                return .message(line)
            }
            return .meters(matching.map { window -> HomeReadingLine in
                if window.isActive == false { return inactiveLine(window, now: now, calendar: calendar) }
                let scope = scopeLabel(window)
                let schedule = basis == .authentication ? nil
                    : window.resetsAt.map { resetText($0, now: now, calendar: calendar) }
                    ?? (basis == .current && window.hasNoPendingReset ? noPendingResetText : unknownResetText)
                let exact = exactReset(window.resetsAt)
                guard let remaining = remainingPercent(window) else {
                    let spokenSchedule = schedule == nil || window.resetsAt == nil ? schedule : exact
                    return HomeReadingLine(preface: preface(window), primary: "Unknown", secondary: schedule, tertiary: nil, tone: .neutral,
                                           accessibilityLabel: "\(scope), unknown remaining\(spokenSchedule.map { ", \($0)" } ?? ""). Unknown is not zero.",
                                           toolTip: "\(scope). Remaining quota is unknown. \(exact)", isQuiet: true)
                }
                let fraction = min(1, max(0, remaining / 100))
                if basis != .current {
                    let reason = basis == .authentication ? "Sign-in required" : "Stale reading"
                    let spoken = "\(scope), Last known \(RemainingPercentText.format(remaining)) left. \(exact). \(reason)."
                    return HomeReadingLine(preface: preface(window) + ["Last known"], primary: "\(RemainingPercentText.format(remaining)) left",
                                           secondary: schedule, tertiary: nil, tone: .neutral,
                                           accessibilityLabel: spoken, toolTip: spoken,
                                           remainingFraction: fraction, paceFraction: nil, isStale: true)
                }
                let lineTone = tone(for: window, now: now)
                let pace = role == .weekly && lineTone != .critical ? QuotaPace(window: window, now: now) : nil
                let paceFraction = pace.map { min(1, max(0, 1 - $0.elapsedPercent / 100)) }
                let spoken = "\(scope), \(remainingText(remaining, tone: lineTone)), \(exact)" + (pace.map { ". \(paceSentence($0))" } ?? "")
                return HomeReadingLine(preface: preface(window), primary: "\(RemainingPercentText.format(remaining)) left", secondary: schedule,
                                       tertiary: pace.map { paceText($0.verdict) },
                                       tone: lineTone, accessibilityLabel: spoken, toolTip: spoken,
                                       remainingFraction: fraction, paceFraction: paceFraction, isStale: false)
            })
        }
    }

    private static func inactiveLine(_ window: UsageWindow, now: Date, calendar: Calendar) -> HomeReadingLine {
        let scope = scopeLabel(window)
        let reported = window.resetsAt.map { "Reported reset \(scheduleText($0, now: now, calendar: calendar))" }
        let exact = window.resetsAt.map { InterfaceFormatting.exactDate($0) } ?? unknownResetText
        let help = "\(scope), inactive. \(exact). The provider marked this quota inactive."
        return HomeReadingLine(primary: "\(scope) · Inactive", secondary: reported, tertiary: nil, tone: .neutral,
                               accessibilityLabel: help, toolTip: help)
    }

    private static func earnedCell(_ account: UsageOverviewAccount, now: Date, calendar: Calendar) -> HomeMeterCell {
        let facts = earnedFacts(account, now: now, calendar: calendar)
        if facts.unavailableReason == "Unavailable" {
            return .message(quietEmpty(help: facts.help))
        }
        if let reason = facts.unavailableReason {
            var line = message(reason, help: facts.help)
            line.isQuiet = !facts.isSupported || reason == "Unknown"
            return .message(line)
        }
        let stale = facts.staleReadTime != nil
        return .meters([HomeReadingLine(preface: stale ? ["Last known"] : [], primary: facts.availableText ?? "Unknown",
                                        secondary: facts.expiryText, tertiary: facts.staleReadTime.map { "Last read \($0)" },
                                        tone: .neutral, accessibilityLabel: facts.help, toolTip: facts.help)])
    }

    private struct EarnedFacts {
        var countText: String?
        var availableText: String?
        var expiryText: String?
        var expiryLabel: String?
        var expiryExact: String?
        var unavailableReason: String?
        var staleReadTime: String?
        var isSupported = true
        var help: String
    }

    private static func earnedFacts(_ account: UsageOverviewAccount, now: Date, calendar: Calendar) -> EarnedFacts {
        let basis = readingBasis(account, now: now)
        let credits = account.snapshot?.credits.filter { $0.unit == .resets } ?? []
        if credits.isEmpty, account.profile.provider == .claude {
            return EarnedFacts(unavailableReason: "Not read yet", isSupported: false,
                               help: "Little Limits does not read Claude limit resets yet.")
        }
        if credits.isEmpty, account.profile.provider == .google {
            return EarnedFacts(unavailableReason: "Not supported", isSupported: false,
                               help: "Google Antigravity does not offer earned quota resets.")
        }
        switch basis {
        case .authentication:
            return EarnedFacts(unavailableReason: "Unavailable", help: "Sign-in required. Reconnect the account to read earned resets.")
        case .unavailable:
            return EarnedFacts(unavailableReason: "Unavailable", help: "The provider did not return earned resets.")
        case .absent, .historical, .current:
            break
        }
        if credits.isEmpty {
            if basis == .absent, (account.snapshot?.windows ?? []).isEmpty {
                return EarnedFacts(unavailableReason: "Unavailable", help: noReadingHelp)
            }
            return EarnedFacts(unavailableReason: "Unknown", help: "No earned reset count was reported. Unknown is not zero.")
        }
        guard let aggregate = credits.first(where: { $0.id == "quota_reset_credits" }),
              let amount = aggregate.amount, amount >= 0,
              let observed = aggregate.asOf, observed <= now else {
            return EarnedFacts(unavailableReason: "Unknown", help: "An earned reset count and a trustworthy observation time are required.")
        }
        let reportedGrants = credits.filter { credit in
            guard credit.id != "quota_reset_credits", credit.status?.lowercased() == "available",
                  let date = credit.asOf, date <= now else { return false }
            return true
        }
        let passedExpiry = reportedGrants.compactMap(\.expiresAt).filter { $0 > observed && $0 <= now }.min()
        let stale = !AccountSnapshot.isObservationCurrent(observed, now: now) || aggregate.status?.lowercased() == "stale" || passedExpiry != nil
        let grants = reportedGrants.filter { credit in
            stale || credit.asOf.map { AccountSnapshot.isObservationCurrent($0, now: now) } == true
        }
        let earliest = passedExpiry ?? grants.compactMap(\.expiresAt).filter { $0 > now }.min()
        let count = wholeNumber(amount)
        let availableText = "\(count) available"
        let countText = stale ? "Last known \(availableText)" : availableText
        let expiryLabel: String?
        let expiryText: String?
        let expiryExact: String?
        if amount > 0, let earliest {
            expiryLabel = "Next expires"
            expiryText = compactExpiry(earliest, label: passedExpiry != nil ? "Expired" : "Next expires", now: now, calendar: calendar)
            expiryExact = InterfaceFormatting.exactDate(earliest) + (passedExpiry != nil ? " (expired)" : "")
        } else if amount > 0, !grants.isEmpty, amount == Decimal(grants.count),
                  grants.allSatisfy({ $0.doesNotExpire }) {
            expiryLabel = "Expiry"
            expiryText = "No expiry"
            expiryExact = "The provider reported no expiry for all counted available grants."
        } else if amount == 0 {
            expiryLabel = nil
            expiryText = nil
            expiryExact = nil
        } else {
            expiryLabel = "Expiry"
            expiryText = "Expiry unavailable"
            expiryExact = "The expiry of the available earned resets is unknown."
        }
        var help = "Earned resets: \(countText). Observed \(InterfaceFormatting.exactDate(observed))"
        if let expiryExact { help += ". \(expiryLabel ?? "Expiry") \(expiryExact)" }
        if stale { help += ". Stale" }
        if passedExpiry != nil { help += ". An earned reset expired after this reading. Refresh to check current availability." }
        help += ". Earned reset expiry is separate from usage window resets."
        return EarnedFacts(countText: countText, availableText: availableText, expiryText: expiryText, expiryLabel: expiryLabel,
                           expiryExact: expiryExact,
                           staleReadTime: stale ? timeText(observed) : nil, help: help)
    }

    private static func detailRows(_ account: UsageOverviewAccount, now: Date, calendar: Calendar) -> [HomeDetailContent.Row] {
        let basis = readingBasis(account, now: now)
        let windows = account.snapshot?.windows ?? []
        var rows: [HomeDetailContent.Row] = windows.map { window in
            let scope = scopeLabel(window)
            let value = detailValue(window, basis: basis, now: now)
            let detail = detailSchedule(window, now: now, basis: basis)
            let tone: HomeReadingTone
            let fraction: Double?
            let pace: Double?
            let isStale: Bool
            if window.isActive != false, let remaining = remainingPercent(window), basis == .current || basis == .historical || basis == .authentication {
                fraction = min(1, max(0, remaining / 100))
                if basis == .current {
                    tone = Self.tone(for: window, now: now)
                    pace = tone != .critical ? paceRemainingFraction(for: window, now: now) : nil
                    isStale = false
                } else {
                    tone = .neutral
                    pace = nil
                    isStale = true
                }
            } else {
                tone = .neutral
                fraction = nil
                pace = nil
                isStale = false
            }
            return HomeDetailContent.Row(label: scope, value: value, detail: detail, tone: tone,
                                         toolTip: "\(scope). \(value). \(detail ?? "")",
                                         remainingFraction: fraction, paceFraction: pace, isStale: isStale)
        }
        let status = accountStatus(account, basis: basis, now: now)
        if windows.isEmpty {
            let value = status ?? "Unavailable"
            rows.append(HomeDetailContent.Row(label: "Usage", value: value, detail: nil, tone: .neutral,
                                              toolTip: "No quota windows were reported. \(value). Unknown is not zero."))
        } else if let status {
            rows.append(HomeDetailContent.Row(label: "Status", value: status, detail: nil, tone: .neutral,
                                              toolTip: status))
        }
        let earned = earnedFacts(account, now: now, calendar: calendar)
        if !earned.isSupported {
            return rows
        }
        if let reason = earned.unavailableReason {
            rows.append(HomeDetailContent.Row(label: "Earned resets", value: reason, detail: nil, tone: .neutral, toolTip: earned.help))
        } else {
            rows.append(HomeDetailContent.Row(label: "Earned resets", value: earned.countText ?? "Unknown",
                                              detail: earned.staleReadTime.map { "Stale · last read \($0)" }, tone: .neutral,
                                              toolTip: earned.help))
            if let label = earned.expiryLabel {
                rows.append(HomeDetailContent.Row(label: label, value: earned.expiryExact ?? earned.expiryText ?? "Expiry unavailable",
                                                  detail: nil, tone: .neutral, toolTip: earned.help))
            }
        }
        return rows
    }

    private static func detailValue(_ window: UsageWindow, basis: ReadingBasis, now: Date) -> String {
        if window.isActive == false { return "Inactive" }
        switch basis {
        case .unavailable: return "Unavailable"
        case .absent: return "Unknown"
        case .historical, .authentication:
            if let remaining = remainingPercent(window) { return "Last known \(RemainingPercentText.format(remaining)) left" }
            return "Unknown"
        case .current:
            guard let remaining = remainingPercent(window) else { return "Unknown" }
            return remainingText(remaining, tone: tone(for: window, now: now))
        }
    }

    private static func detailSchedule(_ window: UsageWindow, now: Date, basis: ReadingBasis) -> String? {
        if window.isActive == false {
            return window.resetsAt.map { "Reported reset \(InterfaceFormatting.exactDate($0))" } ?? unknownResetText
        }
        guard let date = window.resetsAt else { return basis == .current && window.hasNoPendingReset ? noPendingResetText : unknownResetText }
        switch basis {
        case .historical, .authentication:
            return "Last reported reset \(InterfaceFormatting.exactDate(date))"
        case .unavailable, .absent:
            return InterfaceFormatting.exactDate(date)
        case .current:
            if date <= now { return "Reset due \(InterfaceFormatting.exactDate(date))" }
            let base = "Resets \(InterfaceFormatting.exactDate(date))"
            if let used = window.utilizationPercent, used.isFinite, used > 0 {
                return "\(base) · +\(RemainingPercentText.format(used)) returning"
            }
            return base
        }
    }

    private static func heading(_ account: UsageOverviewAccount) -> String {
        var parts = ["\(account.profile.provider.title) \(account.shortIdentity)"]
        let email = InterfaceFormatting.accountEmail(account.profile)
        if email != "Email unavailable" {
            parts.append(email)
        } else {
            parts.append("Email unavailable")
            if account.identity != account.shortIdentity { parts.append(account.identity) }
        }
        if let plan = planName(account) { parts.append(plan) }
        return parts.joined(separator: " · ")
    }

    private static func planName(_ account: UsageOverviewAccount) -> String? {
        let plan = account.snapshot?.planName?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let plan, !plan.isEmpty else { return nil }
        return plan
    }

    private static func accountStatus(_ account: UsageOverviewAccount, basis: ReadingBasis, now: Date) -> String? {
        if isKeychainPermissionNeeded(account) { return "Keychain access needed" }
        switch basis {
        case .authentication: return "Sign-in required"
        case .unavailable: return "Unavailable"
        case .absent: return absentStatus(account)
        case .historical:
            if case .exhausted(let usableAt) = AccountUsability(snapshot: account.snapshot, now: now) {
                return "\(staleText(account, now: now)) · \(usableText(usableAt, now: now))"
            }
            return staleText(account, now: now)
        case .current:
            let active = account.snapshot?.currentWindows ?? []
            if case .exhausted(let usableAt) = AccountUsability(snapshot: account.snapshot, now: now) {
                return usableText(usableAt, now: now)
            }
            if active.contains(where: { remainingPercent($0) == nil }) { return "Some usage unknown" }
            if active.isEmpty { return "Inactive" }
            return nil
        }
    }

    private static func accountState(_ account: UsageOverviewAccount, basis: ReadingBasis) -> HomeAccountState? {
        if isKeychainPermissionNeeded(account) { return .keychainAccessNeeded }
        return switch basis {
        case .authentication: .signInRequired
        case .historical: .stale
        case .unavailable: .unavailable
        case .absent: (account.snapshot?.windows ?? []).isEmpty ? .unavailable : .unknown
        case .current: nil
        }
    }

    private static func absentStatus(_ account: UsageOverviewAccount) -> String {
        (account.snapshot?.windows ?? []).isEmpty ? "Unavailable" : "Observation time unknown"
    }

    static let noReadingHelp = "No usage reading yet. Choose Refresh All to read usage."

    private static func updatedParts(_ account: UsageOverviewAccount, now: Date, basis: ReadingBasis) -> (primary: String, secondary: String?) {
        guard let observed = account.snapshot?.fetchedAt, observed <= now else { return ("", nil) }
        let time = timeText(observed)
        switch basis {
        case .authentication, .unavailable: return (time, "Not refreshed")
        case .historical: return (time, "Stale")
        case .absent, .current: return (time, nil)
        }
    }

    private static func updatedSentence(_ account: UsageOverviewAccount, now: Date) -> String {
        guard let date = account.snapshot?.fetchedAt, date <= now else { return "Observation time unknown" }
        let prefix = readingBasis(account, now: now) == .current ? "Updated" : "Last read"
        return "\(prefix) \(InterfaceFormatting.exactDate(date))"
    }

    private static func staleText(_ account: UsageOverviewAccount, now: Date) -> String {
        guard let date = account.snapshot?.fetchedAt, date <= now else { return "Stale" }
        return "Stale · last read \(timeText(date))"
    }

    private static func updatedToolTip(_ account: UsageOverviewAccount, now: Date) -> String {
        guard let date = account.snapshot?.fetchedAt else { return "No observation time was reported." }
        if date > now { return "The observation time is in the future, so it is not shown as current." }
        return "Observed \(InterfaceFormatting.exactDate(date))."
    }

    private static func message(_ primary: String, help: String) -> HomeReadingLine {
        HomeReadingLine(primary: primary, secondary: nil, tertiary: nil, tone: .neutral,
                        accessibilityLabel: help, toolTip: help)
    }

    private static func quietEmpty(help: String) -> HomeReadingLine {
        var line = message("", help: help)
        line.isQuiet = true
        return line
    }

    private static func sharedDurationTitle(_ windows: [UsageWindow]) -> String? {
        let labels = Set(windows.map { durationLabel(forSessionHeading: $0) })
        guard labels.count == 1, let label = labels.first else { return nil }
        return label
    }

    private static func durationLabel(forSessionHeading window: UsageWindow) -> String {
        if let minutes = window.windowDurationMinutes { return durationLabel(minutes) }
        let title = scopeLabel(window)
        return title == "5-hour" ? "5-hour" : title
    }

    static func calendarScope(_ window: UsageWindow) -> String {
        if let scoped = window.modelScope { return scoped.name }
        if let named = window.namedMeter, !window.isOrdinaryCodexMeter { return named.prefix }
        return scopeLabel(window)
    }

    private static func baseName(_ base: String, duration: Int?) -> String {
        if let duration { return durationLabel(duration) }
        if base == "5 hours" || base == "5-hour" { return "5-hour" }
        if base == "7 days" || base == "Weekly" { return "Weekly" }
        if let hours = hourCount(in: base) { return "\(hours)-hour" }
        if let days = dayCount(in: base) { return days == 7 ? "Weekly" : "\(days)-day" }
        return base
    }

    private static func hourCount(in title: String) -> Int? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix(" hours") else { return nil }
        return Int(trimmed.dropLast(" hours".count))
    }

    private static func dayCount(in title: String) -> Int? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix(" days") else { return nil }
        return Int(trimmed.dropLast(" days".count))
    }

    private static func remainingPercent(_ window: UsageWindow) -> Double? {
        guard let used = window.utilizationPercent, used.isFinite else { return nil }
        let remaining = 100 - used
        guard remaining.isFinite else { return nil }
        return remaining
    }

    private static func resetText(_ date: Date, now: Date, calendar: Calendar) -> String {
        guard date > now else { return "Reset passed" }
        if calendar.isDate(date, inSameDayAs: now) { return "Today \(timeText(date, calendar: calendar))" }
        return scheduleText(date, now: now, calendar: calendar)
    }

    static func scheduleText(_ date: Date, now: Date, calendar: Calendar) -> String {
        let time = timeText(date, calendar: calendar)
        if calendar.isDate(date, inSameDayAs: now) { return "today \(time)" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? .max
        if abs(days) < 7 { return "\(date.formatted(dateStyle(calendar).weekday(.abbreviated))) \(time)" }
        let month = date.formatted(dateStyle(calendar).month(.abbreviated))
        let day = calendar.component(.day, from: date)
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return "\(month) \(day) \(time)"
        }
        return "\(month) \(day), \(calendar.component(.year, from: date))"
    }

    private static func compactExpiry(_ date: Date, label: String, now: Date, calendar: Calendar) -> String {
        let month = date.formatted(.dateTime.month(.abbreviated))
        let day = calendar.component(.day, from: date)
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return "\(label) \(month) \(day)"
        }
        return "\(label) \(month) \(day), \(calendar.component(.year, from: date))"
    }

    private static func timeText(_ date: Date, calendar: Calendar = .current) -> String {
        date.formatted(dateStyle(calendar).hour().minute())
    }

    private static func dateStyle(_ calendar: Calendar) -> Date.FormatStyle {
        Date.FormatStyle(locale: calendar.locale ?? .current, calendar: calendar, timeZone: calendar.timeZone)
    }

    private static func exactReset(_ date: Date?) -> String {
        date.map { "Resets \(InterfaceFormatting.exactDate($0))" } ?? unknownResetText
    }

    private static func wholeNumber(_ value: Decimal) -> String {
        var source = value
        var rounded = Decimal()
        NSDecimalRound(&rounded, &source, 0, .plain)
        let number = NSDecimalNumber(decimal: value)
        if rounded == value { return "\(NSDecimalNumber(decimal: rounded).intValue)" }
        return number.stringValue
    }
}
