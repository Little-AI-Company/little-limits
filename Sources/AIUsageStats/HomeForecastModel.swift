import Foundation
import UsageCore
import UsageHistory

enum HomeForecastRange: Int, CaseIterable {
    case nextDay
    case nextWeek
    case thirtyDays

    var title: String {
        switch self {
        case .nextDay: "1 Day"
        case .nextWeek: "7 Days"
        case .thirtyDays: "30 Days"
        }
    }

    var longTitle: String {
        switch self {
        case .nextDay: "Next day"
        case .nextWeek: "Next 7 days"
        case .thirtyDays: "Next 7 days"
        }
    }

    var lookbackDuration: TimeInterval {
        switch self {
        case .nextDay: 86_400
        case .nextWeek: 7 * 86_400
        case .thirtyDays: 30 * 86_400
        }
    }

    var horizon: ForecastHorizon {
        switch self {
        case .nextDay: .oneDay
        case .nextWeek, .thirtyDays: .sevenDays
        }
    }

    var plotStep: TimeInterval {
        switch self {
        case .nextDay: QuotaForecast.polledRefreshInterval
        case .nextWeek: 1_800
        case .thirtyDays: 7_200
        }
    }
}

enum HomeForecastMode: Int, CaseIterable {
    case pooled
    case byAccount

    var title: String {
        switch self {
        case .pooled: "Together"
        case .byAccount: "By Account"
        }
    }
}

struct HomeForecastChartModel: Equatable {
    struct AccountSeries: Equatable, Identifiable {
        var id: UUID
        var name: String
        var seriesIndex: Int
        var history: [[QuotaHistoryPoint]]
        var projection: [QuotaProjectionPoint]
        var resets: [QuotaResetEvent]
        var reachesZeroAt: Date?
        var currentRemaining: Double?
    }

    var provider: Provider
    var mode: HomeForecastMode
    var history: [[QuotaHistoryPoint]]
    var projection: [QuotaProjectionPoint]
    var resets: [QuotaResetEvent]
    var reachesZeroAt: Date?
    var currentRemaining: Double?
    var accountSeries: [AccountSeries]
    var accountNames: [UUID: String]
    var now: Date
    var start: Date
    var end: Date
    var capacityPercent: Double
    var accessibilityLabel: String
}

struct HomeProviderForecast: Equatable {
    var provider: Provider
    var updatedCaption: String
    var updatedToolTip: String
    var drain24hText: String
    var drain24hDetail: String
    var drain7dText: String?
    var drainToolTip: String
    var zeroText: String
    var zeroDetail: String
    var zeroIsAlert: Bool
    var zeroToolTip: String
    var summaryOneLiner: String?
    var lines: [HomeTotalLine]
    var chart: HomeForecastChartModel?
    var notice: String?
}

enum HomeForecastModel {
    static let historyStep: TimeInterval = QuotaForecast.polledRefreshInterval

    static func providers(overview: UsageOverview, readings: [QuotaReading], latestReadings: [QuotaReading] = [],
                          range: HomeForecastRange, mode: HomeForecastMode = .pooled,
                          providerFilter: Provider? = nil, accountIDFilter: UUID? = nil,
                          now: Date, calendar: Calendar) -> [HomeProviderForecast] {
        let filteredProviders = overview.providers.filter { provider in
            guard provider.accountCount > 0 else { return false }
            if let providerFilter, provider.provider != providerFilter { return false }
            if let accountIDFilter {
                return overview.accounts.contains { $0.id == accountIDFilter && $0.profile.provider == provider.provider }
            }
            return true
        }
        return filteredProviders.map { provider in
            forecast(provider, overview: overview, readings: readings, latestReadings: latestReadings,
                     range: range, mode: accountIDFilter != nil ? .byAccount : mode,
                     accountIDFilter: accountIDFilter, now: now, calendar: calendar)
        }
    }

    static func historyProvider(_ provider: Provider) -> HistoryProvider {
        switch provider {
        case .claude: .claude
        case .codex: .codex
        case .google: .google
        }
    }

    static func generalWeeklyReadings(_ readings: [QuotaReading], accounts: [UsageOverviewAccount]) -> [QuotaReading] {
        var titles: [UUID: [String: String]] = [:]
        for account in accounts {
            for window in account.snapshot?.windows ?? [] { titles[account.id, default: [:]][window.id] = window.title }
        }
        return readings.filter { reading in
            guard let accountTitles = titles[reading.accountID] else { return false }
            let window = UsageWindow(id: reading.windowID, title: accountTitles[reading.windowID] ?? "",
                                     utilizationPercent: reading.usedPercent, resetsAt: reading.resetsAt,
                                     windowDurationMinutes: reading.windowDurationMinutes)
            return window.role == .weekly
        }
    }

    static func pooledHistory(_ segments: [QuotaHistorySegment], accounts: [UUID], from start: Date,
                              to now: Date) -> [[QuotaHistoryPoint]] {
        guard !accounts.isEmpty, now > start else { return [] }
        let byAccount = Dictionary(grouping: segments, by: \.accountID)
        let accountSegments = accounts.map { byAccount[$0] ?? [] }
        guard accountSegments.allSatisfy({ !$0.isEmpty }) else { return [] }
        let count = Int(now.timeIntervalSince(start) / historyStep)
        var segCursors = Array(repeating: 0, count: accountSegments.count)
        var pointCursors = Array(repeating: 0, count: accountSegments.count)
        var runs: [[QuotaHistoryPoint]] = []
        var run: [QuotaHistoryPoint] = []
        var previousSegments: [Int]?
        for step in stride(from: count, through: 0, by: -1) {
            let date = now.addingTimeInterval(-Double(step) * historyStep)
            var total = 0.0
            var indices: [Int] = []
            indices.reserveCapacity(accountSegments.count)
            for accountIdx in accountSegments.indices {
                let segs = accountSegments[accountIdx]
                var sIdx = segCursors[accountIdx]
                while sIdx < segs.count, let lastDate = segs[sIdx].points.last?.date, lastDate < date {
                    sIdx += 1
                    pointCursors[accountIdx] = 0
                }
                segCursors[accountIdx] = sIdx
                guard sIdx < segs.count, covers(segs[sIdx], date),
                      let val = advancingValue(of: segs[sIdx], at: date, cursor: &pointCursors[accountIdx]) else { break }
                indices.append(sIdx)
                total += val
            }
            guard indices.count == accountSegments.count else {
                if !run.isEmpty { runs.append(run) }
                run = []
                previousSegments = nil
                continue
            }
            if let previousSegments, previousSegments != indices, !run.isEmpty {
                runs.append(run)
                run = []
            }
            run.append(QuotaHistoryPoint(date: date, remainingPercent: total))
            previousSegments = indices
        }
        if !run.isEmpty { runs.append(run) }
        return runs
    }

    static func adaptivePooledHistory(_ segments: [QuotaHistorySegment], accounts: [UUID], from start: Date,
                                      to now: Date, step: TimeInterval = historyStep) -> [[QuotaHistoryPoint]] {
        guard !accounts.isEmpty, now > start, step > 0 else { return [] }
        let byAccount = Dictionary(grouping: segments, by: \.accountID)
        let accountSegments = accounts.map { byAccount[$0] ?? [] }
        guard accountSegments.contains(where: { !$0.isEmpty }) else { return [] }

        let dates = sampleDates(from: start, to: now, step: step)
        var segCursors = Array(repeating: 0, count: accountSegments.count)
        var pointCursors = Array(repeating: 0, count: accountSegments.count)
        var runs: [[QuotaHistoryPoint]] = []
        var run: [QuotaHistoryPoint] = []
        var previousSignature: [Int?]?

        for date in dates {
            var total = 0.0
            var activeCount = 0
            var signature: [Int?] = []
            signature.reserveCapacity(accountSegments.count)
            for accountIdx in accountSegments.indices {
                let segs = accountSegments[accountIdx]
                var sIdx = segCursors[accountIdx]
                while sIdx < segs.count, let lastDate = segs[sIdx].points.last?.date, lastDate < date {
                    sIdx += 1
                    pointCursors[accountIdx] = 0
                }
                segCursors[accountIdx] = sIdx
                if sIdx < segs.count, covers(segs[sIdx], date),
                   let val = advancingValue(of: segs[sIdx], at: date, cursor: &pointCursors[accountIdx]) {
                    signature.append(sIdx)
                    total += val
                    activeCount += 1
                } else {
                    signature.append(nil)
                }
            }
            guard activeCount > 0 else {
                if !run.isEmpty { runs.append(run) }
                run = []
                previousSignature = nil
                continue
            }
            if let previousSignature, previousSignature != signature, !run.isEmpty {
                runs.append(run)
                run = []
            }
            run.append(QuotaHistoryPoint(date: date, remainingPercent: total))
            previousSignature = signature
        }
        if !run.isEmpty { runs.append(run) }
        return runs
    }

    static func accountHistory(_ segments: [QuotaHistorySegment], accountID: UUID, from start: Date,
                               to now: Date, step: TimeInterval = historyStep) -> [[QuotaHistoryPoint]] {
        guard now > start, step > 0 else { return [] }
        let ownSegments = segments.filter { $0.accountID == accountID }
        guard !ownSegments.isEmpty else { return [] }
        var runs: [[QuotaHistoryPoint]] = []

        for segment in ownSegments {
            guard let segFirst = segment.points.first?.date, let segLast = segment.points.last?.date else { continue }
            let clippedStart = max(start, segFirst)
            let clippedEnd = min(now, segLast)
            guard clippedEnd >= clippedStart else { continue }

            var run: [QuotaHistoryPoint] = []
            var cursor = 0
            let dates = sampleDates(from: clippedStart, to: clippedEnd, step: step)
            run.reserveCapacity(dates.count)
            for date in dates {
                if let remaining = advancingValue(of: segment, at: date, cursor: &cursor) {
                    run.append(QuotaHistoryPoint(date: date, remainingPercent: remaining))
                }
            }
            if !run.isEmpty { runs.append(run) }
        }
        return runs
    }

    private static func advancingValue(of segment: QuotaHistorySegment, at date: Date, cursor: inout Int) -> Double? {
        let points = segment.points
        let count = points.count
        guard count > 0 else { return nil }
        while cursor < count && points[cursor].date <= date {
            cursor += 1
        }
        if cursor >= count { return points[count - 1].remainingPercent }
        guard cursor > 0 else { return nil }
        let earlier = points[cursor - 1]
        let later = points[cursor]
        let span = later.date.timeIntervalSince(earlier.date)
        guard span > 0 else { return later.remainingPercent }
        let share = date.timeIntervalSince(earlier.date) / span
        return earlier.remainingPercent + (later.remainingPercent - earlier.remainingPercent) * share
    }

    private static func sampleDates(from start: Date, to end: Date, step: TimeInterval) -> [Date] {
        guard end >= start else { return [] }
        let span = end.timeIntervalSince(start)
        if span <= 0 { return [end] }
        let count = Int(span / step)
        var dates: [Date] = []
        dates.reserveCapacity(count + 2)
        let firstGrid = end.addingTimeInterval(-Double(count) * step)
        if firstGrid.timeIntervalSince(start) > 1 {
            dates.append(start)
        }
        for offset in stride(from: count, through: 0, by: -1) {
            let date = end.addingTimeInterval(-Double(offset) * step)
            if let last = dates.last, abs(date.timeIntervalSince(last)) < 0.5 { continue }
            dates.append(date)
        }
        return dates
    }

    private static func covers(_ segment: QuotaHistorySegment, _ date: Date) -> Bool {
        guard let first = segment.points.first, let last = segment.points.last else { return false }
        return first.date <= date && date <= last.date
    }

    private static func forecast(_ provider: ProviderQuotaOverview, overview: UsageOverview, readings: [QuotaReading],
                                 latestReadings: [QuotaReading], range: HomeForecastRange, mode: HomeForecastMode,
                                 accountIDFilter: UUID?, now: Date, calendar: Calendar) -> HomeProviderForecast {
        let allMembers = overview.accounts.filter { $0.profile.provider == provider.provider }
        let members = accountIDFilter.map { id in allMembers.filter { $0.id == id } } ?? allMembers
        let memberIDs = Set(members.map(\.id))
        let historyProv = historyProvider(provider.provider)
        let own = readings.filter { $0.provider == historyProv && memberIDs.contains($0.accountID) }
        let ownLatest = latestReadings.filter { $0.provider == historyProv && memberIDs.contains($0.accountID) }
        guard !own.isEmpty || !ownLatest.isEmpty else {
            return HomeProviderForecast(
                provider: provider.provider,
                updatedCaption: "",
                updatedToolTip: "",
                drain24hText: "Unknown",
                drain24hDetail: "",
                drain7dText: nil,
                drainToolTip: "",
                zeroText: "Unknown",
                zeroDetail: "",
                zeroIsAlert: false,
                zeroToolTip: "",
                summaryOneLiner: nil,
                lines: [],
                chart: nil,
                notice: "\(provider.provider.title): \(noHistoryText)")
        }

        let weekly = generalWeeklyReadings(own, accounts: members)
        let countedIDs = provider.weekly.countedAccountIDs.filter { memberIDs.contains($0) }
        let counted = countedIDs.compactMap { id -> CountedQuota? in
            guard let window = members.first(where: { $0.id == id })?.snapshot?.windows
                .first(where: { $0.isActive != false && $0.role == .weekly }),
                  let used = window.utilizationPercent else { return nil }
            return CountedQuota(accountID: id, remainingPercent: 100 - used, resetsAt: window.resetsAt)
        }

        let result = QuotaForecast.forecast(QuotaForecastInput(provider: historyProv, history: weekly,
                                                               counted: counted, now: now, horizon: range.horizon))
        let drain7d = QuotaForecast.drainRate(provider: historyProv, history: weekly, counted: counted,
                                              now: now, lookbackHours: 168)
        let title = provider.provider.title
        let rateLine = usageRateLine(result.drain, title: title, countedAccounts: counted.count, now: now)
        let reachesZeroLine = zeroLine(result.projection, title: title, range: range, now: now, calendar: calendar)
        let latest = Dictionary(grouping: own + ownLatest, by: \.accountID).mapValues { group in
            group.max { $0.observedAt < $1.observedAt }
        }
        let updated = updatedLine(members.map { ($0, latest[$0.id] ?? nil) }, now: now, calendar: calendar)
        var lines = [rateLine, reachesZeroLine, updated]
        lines[0].provider = provider.provider

        let updatedCaption = updated.value == "No recorded reading" ? "No reading yet" : "Updated \(updated.value)"
        let drain7dText = drain7d.map { rateText($0, accounts: counted.count) }

        let zeroSummaryText: String
        let zeroIsAlert = result.projection?.reachesZeroAt != nil
        if let projection = result.projection {
            if let zeroDate = projection.reachesZeroAt {
                zeroSummaryText = "\(HomeInterfaceFormatting.leadingSchedule(zeroDate, now: now, calendar: calendar))"
            } else {
                zeroSummaryText = "Not in the \(range.longTitle.lowercased())"
            }
        } else {
            zeroSummaryText = "Unknown"
        }

        let summaryOneLiner = result.projection.map { projection in
            guard let zeroDate = projection.reachesZeroAt else { return "Should last through the \(range.longTitle.lowercased())" }
            guard zeroDate > now else { return "Out of room now" }
            return "Could run out \(HomeInterfaceFormatting.scheduleText(zeroDate, now: now, calendar: calendar))"
        }

        let start = now.addingTimeInterval(-range.lookbackDuration)
        let end = now.addingTimeInterval(range.horizon.duration)
        let segments = QuotaForecast.historySegments(readings: weekly, now: now)
        let historyAccountIDs = counted.isEmpty ? members.map(\.id) : counted.map(\.accountID)
        let pooledRuns = adaptivePooledHistory(segments, accounts: historyAccountIDs, from: start, to: now, step: range.plotStep)
        let accountNames = Dictionary(uniqueKeysWithValues: members.map { ($0.id, $0.shortIdentity) })

        let countedByID = Dictionary(uniqueKeysWithValues: counted.map { ($0.accountID, $0) })
        let accountSeries: [HomeForecastChartModel.AccountSeries] = members.enumerated().compactMap { index, account in
            let ownHistory = accountHistory(segments, accountID: account.id, from: start, to: now, step: range.plotStep)
            let singleCounted = countedByID[account.id]
            let accountDrain = singleCounted.flatMap {
                QuotaForecast.drainRate(provider: historyProv, history: weekly, counted: [$0], now: now, lookbackHours: 24)
            }
            let accountProjection = singleCounted.flatMap { single in
                accountDrain.map { drain in
                    QuotaForecast.project(counted: [single], percentPerHour: drain.percentPerHour, now: now, horizon: range.horizon)
                }
            }
            if ownHistory.isEmpty && accountProjection == nil { return nil }
            return HomeForecastChartModel.AccountSeries(
                id: account.id,
                name: account.shortIdentity,
                seriesIndex: index,
                history: ownHistory,
                projection: accountProjection?.points ?? [],
                resets: accountProjection?.resets ?? [],
                reachesZeroAt: accountProjection?.reachesZeroAt,
                currentRemaining: singleCounted?.remainingPercent ?? ownHistory.last?.last?.remainingPercent)
        }

        let effectiveMode: HomeForecastMode = members.count <= 1 ? .byAccount : mode
        let hasProjectionCurves = effectiveMode == .byAccount
            ? accountSeries.contains { $0.projection.count >= 2 }
            : (result.projection != nil)
        let chartEnd = hasProjectionCurves ? end : now
        let hasChartData = effectiveMode == .byAccount
            ? !accountSeries.isEmpty
            : (!pooledRuns.isEmpty || result.projection != nil)

        var chart: HomeForecastChartModel?
        if hasChartData {
            let maxPooled = pooledRuns.lazy.flatMap { $0 }.map(\.remainingPercent).max() ?? 0
            let historicalAccounts = max(1, max(counted.count, Int(ceil(maxPooled / 100.0))))
            let capacity = effectiveMode == .byAccount ? 100.0 : Double(historicalAccounts) * 100
            let currentRemaining: Double?
            if effectiveMode == .byAccount {
                currentRemaining = accountSeries.first?.currentRemaining
            } else {
                currentRemaining = result.projection?.points.first?.remainingPercent
                    ?? (counted.isEmpty ? nil : counted.reduce(0) { $0 + $1.remainingPercent })
            }
            chart = HomeForecastChartModel(
                provider: provider.provider,
                mode: effectiveMode,
                history: pooledRuns,
                projection: result.projection?.points ?? [],
                resets: result.projection?.resets ?? [],
                reachesZeroAt: result.projection?.reachesZeroAt,
                currentRemaining: currentRemaining,
                accountSeries: accountSeries,
                accountNames: accountNames,
                now: now,
                start: start,
                end: chartEnd,
                capacityPercent: capacity,
                accessibilityLabel: chartLabel(title: title, mode: effectiveMode, capacity: capacity, history: pooledRuns,
                                               accountSeries: accountSeries, projection: result.projection, range: range,
                                               now: now, calendar: calendar))
        }

        return HomeProviderForecast(
            provider: provider.provider,
            updatedCaption: updatedCaption,
            updatedToolTip: updated.toolTip,
            drain24hText: rateLine.value,
            drain24hDetail: rateLine.detail,
            drain7dText: drain7dText,
            drainToolTip: rateLine.toolTip,
            zeroText: zeroSummaryText,
            zeroDetail: reachesZeroLine.detail,
            zeroIsAlert: zeroIsAlert,
            zeroToolTip: reachesZeroLine.toolTip,
            summaryOneLiner: summaryOneLiner,
            lines: lines,
            chart: chart,
            notice: nil)
    }

    static let noHistoryText = "No history yet. Your forecast appears here after Little Limits has checked your usage a few times."

    private static func rateText(_ drain: QuotaDrainRate, accounts: Int) -> String {
        "\(HomeInterfaceFormatting.percentText(drain.percentPerHour / Double(max(1, accounts)))) an hour"
    }

    static func usageRateLine(_ drain: QuotaDrainRate?, title: String, countedAccounts: Int, now: Date) -> HomeTotalLine {
        guard let drain else {
            let detail = countedAccounts > 0 ? "Needs two readings in the last day" : "No current weekly reading"
            return HomeTotalLine(label: "Usage rate", value: "Unknown", detail: detail,
                                 accessibilityLabel: "\(title) usage rate unknown, \(detail)",
                                 toolTip: "The usage rate is unknown. \(detail). Unknown is not zero.")
        }
        let value = "About \(rateText(drain, accounts: countedAccounts))"
        let detail = drain.isShortLookback
            ? "From \(UsageFormatting.countdown(to: now.addingTimeInterval(drain.lookback), now: now)) of history"
            : "Over the last day"
        return HomeTotalLine(label: "Usage rate", value: value, detail: detail,
                             accessibilityLabel: "\(title) usage rate, \(value.lowercased()), \(detail.lowercased())",
                             toolTip: "How much of your week is used up each hour, \(detail.lowercased()). Quiet hours count too.")
    }

    static func zeroLine(_ projection: QuotaProjection?, title: String, range: HomeForecastRange, now: Date,
                         calendar: Calendar) -> HomeTotalLine {
        let label = "Weekly total reaches 0%"
        guard let projection else {
            return HomeTotalLine(label: label, value: "Unknown", detail: "",
                                 accessibilityLabel: "\(title) weekly total reaches 0 percent, unknown",
                                 toolTip: "Little Limits needs a few readings before it can tell.")
        }
        guard let date = projection.reachesZeroAt else {
            let value = "Not in the \(range.longTitle.lowercased())"
            return HomeTotalLine(label: label, value: value, detail: "",
                                 accessibilityLabel: "\(title) weekly total does not reach 0 percent in the \(range.longTitle.lowercased())",
                                 toolTip: "If you keep going like this, you will not run out.")
        }
        let value = HomeInterfaceFormatting.leadingSchedule(date, now: now, calendar: calendar)
        let detail = date <= now ? "Now" : HomeInterfaceFormatting.relativeText(date, now: now)
        return HomeTotalLine(label: label, value: value, detail: detail,
                             accessibilityLabel: "\(title) weekly total reaches 0 percent \(value), \(detail)",
                             toolTip: "If you keep going like this, and counting each reset on the way: "
                                 + "\(InterfaceFormatting.exactDate(date)).")
    }

    static func updatedLine(_ accounts: [(account: UsageOverviewAccount, latest: QuotaReading?)], now: Date,
                            calendar: Calendar) -> HomeTotalLine {
        func when(_ reading: QuotaReading?) -> String {
            guard let reading else { return "No recorded reading" }
            let date = reading.observedAt
            if calendar.isDate(date, inSameDayAs: now) { return HomeInterfaceFormatting.clockText(date, calendar: calendar) }
            return HomeInterfaceFormatting.scheduleText(date, now: now, calendar: calendar)
        }
        let newest = accounts.compactMap(\.latest).max { $0.observedAt < $1.observedAt }
        let value = when(newest)
        let outliers = accounts.filter { when($0.latest) != value }
        let detail = outliers.map { "\($0.account.shortIdentity) \(when($0.latest))" }.joined(separator: " · ")
        var spoken: [String] = []
        var help: [String] = []
        for (account, latest) in accounts {
            let name = "\(account.profile.provider.title) \(account.shortIdentity)"
            guard let latest else {
                spoken.append("\(name) has no recorded reading")
                help.append("No reading of \(name) is recorded yet.")
                continue
            }
            let changesOnly = latest.source.recordsOnlyChanges
            spoken.append("\(name) updated \(when(latest))" + (changesOnly ? ", recorded only when usage changes" : ""))
            help.append("\(name): latest recorded reading \(InterfaceFormatting.exactDate(latest.observedAt))."
                + (changesOnly ? " This account is only recorded when its usage changes." : ""))
        }
        return HomeTotalLine(label: "Updated", value: value, detail: detail,
                             accessibilityLabel: spoken.joined(separator: ", "), toolTip: help.joined(separator: " "))
    }

    private static func chartLabel(title: String, mode: HomeForecastMode, capacity: Double, history: [[QuotaHistoryPoint]],
                                   accountSeries: [HomeForecastChartModel.AccountSeries], projection: QuotaProjection?,
                                   range: HomeForecastRange, now: Date, calendar: Calendar) -> String {
        let modeText = mode == .byAccount ? "per-account" : "combined"
        var parts = ["\(title) \(modeText) weekly room left, 0 to 100 percent"]
        if mode == .byAccount {
            for series in accountSeries {
                var itemParts = [series.name]
                if let start = series.projection.first, let end = series.projection.last {
                    itemParts.append("\(RemainingPercentText.format(start.remainingPercent)) now, "
                        + "projected \(RemainingPercentText.format(end.remainingPercent)) at the end of the \(range.longTitle.lowercased())")
                } else if let current = series.currentRemaining {
                    itemParts.append("\(RemainingPercentText.format(current)) now")
                } else if let first = series.history.first?.first {
                    itemParts.append("history from \(HomeInterfaceFormatting.scheduleText(first.date, now: now, calendar: calendar))")
                }
                parts.append(itemParts.joined(separator: " "))
            }
            return parts.joined(separator: "; ")
        }
        if let first = history.first?.first {
            parts.append("history from \(HomeInterfaceFormatting.scheduleText(first.date, now: now, calendar: calendar))"
                + (history.count > 1 ? " with \(history.count - 1) gap\(history.count == 2 ? "" : "s")" : ""))
        } else {
            parts.append("no history in this range")
        }
        if let projection, let start = projection.points.first, let end = projection.points.last {
            parts.append("\(RemainingPercentText.format(start.remainingPercent / capacity * 100)) now, "
                + "projected \(RemainingPercentText.format(end.remainingPercent / capacity * 100)) at the end of the \(range.longTitle.lowercased())")
        }
        return parts.joined(separator: "; ")
    }
}
