import Foundation
import Observation
import UsageCore
import UsageHistory
import UsageHistoryStore

@MainActor @Observable
final class AccountHistoryModel {
    enum RangeOption: Int, CaseIterable, Identifiable, Sendable {
        case day
        case week
        case month

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .day: "1 Day"
            case .week: "7 Days"
            case .month: "30 Days"
            }
        }

        var duration: TimeInterval {
            switch self {
            case .day: 86_400
            case .week: 7 * 86_400
            case .month: 30 * 86_400
            }
        }
    }

    struct WindowOption: Equatable, Hashable, Identifiable, Sendable {
        enum Kind: Equatable, Hashable, Sendable {
            case weekly
            case session
            case scoped(String)
        }

        let kind: Kind
        let title: String
        var id: Kind { kind }
    }

    struct ChartPoint: Equatable, Identifiable, Sendable {
        let id: String
        let date: Date
        let remainingPercent: Double
        let isProjected: Bool
    }

    struct ChartSegment: Equatable, Identifiable, Sendable {
        let id: Int
        let points: [ChartPoint]
    }

    struct DisplayState: Equatable, Sendable {
        let windowOptions: [WindowOption]
        let selectedWindow: WindowOption?
        let range: RangeOption
        let hasData: Bool
        let burnRatePrimary: String
        let burnRateSecondary: String?
        let pacePrimary: String
        let paceSecondary: String?
        let paceIsDestructive: Bool
        let limitHitsPrimary: String
        let limitHitsSecondary: String?
        let historySegments: [ChartSegment]
        let projectionPoints: [ChartPoint]
        let exhaustionPoints: [ChartPoint]
        let nowPoint: ChartPoint?
        let reachesZeroPoint: ChartPoint?
        let startDate: Date
        let endDate: Date
        let now: Date
        let showsProjection: Bool
        let accessibilityLabel: String
        let emptyMessage: String

        static let empty = DisplayState(
            windowOptions: [],
            selectedWindow: nil,
            range: .week,
            hasData: false,
            burnRatePrimary: "Unknown",
            burnRateSecondary: nil,
            pacePrimary: "Unknown",
            paceSecondary: nil,
            paceIsDestructive: false,
            limitHitsPrimary: "None in 7 days",
            limitHitsSecondary: nil,
            historySegments: [],
            projectionPoints: [],
            exhaustionPoints: [],
            nowPoint: nil,
            reachesZeroPoint: nil,
            startDate: Date().addingTimeInterval(-7 * 86_400),
            endDate: Date(),
            now: Date(),
            showsProjection: false,
            accessibilityLabel: "No usage history yet.",
            emptyMessage: "Your history appears here after a few readings.")
    }

    private struct LoadKey: Equatable {
        let accountID: UUID
        let fetchedAt: Date?
        let isDemo: Bool
        let windowIDs: [String]
    }

    private(set) var display = DisplayState.empty
    var selectedRange: RangeOption = .week {
        didSet {
            guard oldValue != selectedRange else { return }
            recompute()
        }
    }
    var selectedWindowKind: WindowOption.Kind? {
        didSet {
            guard oldValue != selectedWindowKind else { return }
            recompute()
        }
    }

    private var currentProfile: AccountProfile?
    private var currentSnapshot: AccountSnapshot?
    private var currentNow = Date()
    private var rawReadings: [QuotaReading] = []
    private var lastLoadKey: LoadKey?
    private var loadTask: Task<Void, Never>?

    func update(profile: AccountProfile?, snapshot: AccountSnapshot?, isDemo: Bool,
                database: HistoryDatabase?, now: Date = Date()) {
        guard let profile else {
            loadTask?.cancel()
            loadTask = nil
            currentProfile = nil
            currentSnapshot = nil
            rawReadings = []
            lastLoadKey = nil
            selectedWindowKind = nil
            display = .empty
            return
        }

        let switchedAccount = currentProfile?.id != profile.id
        currentProfile = profile
        currentSnapshot = snapshot
        currentNow = now
        if switchedAccount {
            selectedWindowKind = nil
        }

        let key = LoadKey(
            accountID: profile.id,
            fetchedAt: snapshot?.fetchedAt,
            isDemo: isDemo,
            windowIDs: snapshot?.windows.map(\.id) ?? [])

        guard key != lastLoadKey else {
            recompute()
            return
        }
        lastLoadKey = key
        loadTask?.cancel()
        loadTask = nil

        if isDemo {
            rawReadings = HomeForecastDemonstration.accountReadings(for: profile, snapshot: snapshot, now: now)
            recompute()
            return
        }

        guard let database else {
            rawReadings = []
            recompute()
            return
        }

        if switchedAccount {
            rawReadings = []
            recompute()
        }

        let accountID = profile.id
        let since = now.addingTimeInterval(-31 * 86_400)
        loadTask = Task { [weak self] in
            do {
                let fetched = try await database.accountQuotaHistory(accountID: accountID, since: since)
                guard !Task.isCancelled, let self, self.currentProfile?.id == accountID else { return }
                self.rawReadings = fetched
                self.recompute()
            } catch is CancellationError {
            } catch {
                guard let self, self.currentProfile?.id == accountID else { return }
                self.rawReadings = []
                self.recompute()
            }
        }
    }

    func cancel() {
        loadTask?.cancel()
        loadTask = nil
    }

    private func recompute() {
        guard let profile = currentProfile else {
            display = .empty
            return
        }
        let now = currentNow
        let calendar = Calendar.current
        let snapshot = currentSnapshot
        let titlesByWindowID = Dictionary(
            (snapshot?.windows ?? []).map { ($0.id, $0.title) },
            uniquingKeysWith: { first, _ in first })

        var hasWeekly = false
        var hasSession = false
        var scopedTitles: [String: String] = [:]
        var snapshotWindowByKind: [WindowOption.Kind: UsageWindow] = [:]

        for window in snapshot?.windows ?? [] {
            let kind = Self.kind(for: window)
            if snapshotWindowByKind[kind] == nil {
                snapshotWindowByKind[kind] = window
            }
            switch kind {
            case .weekly: hasWeekly = true
            case .session: hasSession = true
            case .scoped(let id): scopedTitles[id] = InterfaceFormatting.usageTitle(window)
            }
        }

        for reading in rawReadings {
            let kind = Self.kind(for: reading, titlesByWindowID: titlesByWindowID)
            switch kind {
            case .weekly: hasWeekly = true
            case .session: hasSession = true
            case .scoped(let id):
                if scopedTitles[id] == nil {
                    scopedTitles[id] = titlesByWindowID[id].map(InterfaceFormatting.usageTitle)
                        ?? InterfaceFormatting.usageTitle(id)
                }
            }
        }

        var options: [WindowOption] = []
        if hasWeekly { options.append(WindowOption(kind: .weekly, title: "Weekly")) }
        if hasSession { options.append(WindowOption(kind: .session, title: "5-hour")) }
        let sortedScoped = scopedTitles
            .map { WindowOption(kind: .scoped($0.key), title: $0.value) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        options.append(contentsOf: sortedScoped)

        let chosenWindow: WindowOption?
        if let selectedWindowKind, let match = options.first(where: { $0.kind == selectedWindowKind }) {
            chosenWindow = match
        } else if let weekly = options.first(where: { $0.kind == .weekly }) {
            chosenWindow = weekly
        } else {
            chosenWindow = options.first
        }

        if selectedWindowKind != chosenWindow?.kind {
            selectedWindowKind = chosenWindow?.kind
        }

        let startDate = now.addingTimeInterval(-selectedRange.duration)
        guard let chosenWindow else {
            display = DisplayState(
                windowOptions: [],
                selectedWindow: nil,
                range: selectedRange,
                hasData: false,
                burnRatePrimary: "Unknown",
                burnRateSecondary: nil,
                pacePrimary: "Unknown",
                paceSecondary: nil,
                paceIsDestructive: false,
                limitHitsPrimary: "None in \(selectedRange.title.lowercased())",
                limitHitsSecondary: nil,
                historySegments: [],
                projectionPoints: [],
                exhaustionPoints: [],
                nowPoint: nil,
                reachesZeroPoint: nil,
                startDate: startDate,
                endDate: now,
                now: now,
                showsProjection: false,
                accessibilityLabel: "No usage history yet.",
                emptyMessage: "Your history appears here after a few readings.")
            return
        }

        let windowReadings = rawReadings
            .filter { Self.kind(for: $0, titlesByWindowID: titlesByWindowID) == chosenWindow.kind }
            .sorted { $0.observedAt < $1.observedAt }
        let rangedReadings = windowReadings.filter { $0.observedAt >= startDate && $0.observedAt <= now }

        let activeWindow = snapshotWindowByKind[chosenWindow.kind]
        let isSnapshotCurrent = snapshot?.isCurrent(at: now) == true
        let currentRemaining: Double? = {
            if let activeWindow, activeWindow.isActive != false,
               let used = activeWindow.utilizationPercent, used.isFinite {
                return min(100, max(0, 100 - used))
            }
            if let latest = windowReadings.last, now.timeIntervalSince(latest.observedAt) <= 3_600 {
                return min(100, max(0, 100 - latest.usedPercent))
            }
            return nil
        }()

        let historyProvider = Self.historyProvider(for: profile.provider)
        let counted = [CountedQuota(
            accountID: profile.id,
            remainingPercent: currentRemaining ?? 0,
            resetsAt: activeWindow?.resetsAt)]
        let drain24h = QuotaForecast.drainRate(
            provider: historyProvider,
            history: windowReadings,
            counted: counted,
            now: now,
            lookbackHours: 24)
        let drain7d = QuotaForecast.drainRate(
            provider: historyProvider,
            history: windowReadings,
            counted: counted,
            now: now,
            lookbackHours: 168)

        let rawSegments = QuotaForecast.historySegments(readings: windowReadings, now: now)
        let clippedSegments = Self.clipSegments(rawSegments, start: startDate, end: now)
        let totalHistoryPoints = clippedSegments.reduce(0) { $0 + $1.points.count }

        let isWeeklyProjectionEligible = chosenWindow.kind == .weekly
        let fullProjection: AccountProjection? = if isWeeklyProjectionEligible,
                                                    let currentRemaining,
                                                    let drain24h {
            QuotaForecast.accountProjection(
                currentRemaining: currentRemaining,
                resetsAt: activeWindow?.resetsAt,
                drainPerHour: drain24h.percentPerHour,
                now: now)
        } else {
            nil
        }

        let chartProjectionEnd: Date
        let projectionPoints: [ChartPoint]
        if let fullProjection, fullProjection.points.count >= 2 {
            let fullEnd = fullProjection.points.last?.date ?? now
            let cappedEnd = selectedRange == .day
                ? min(fullEnd, now.addingTimeInterval(86_400))
                : fullEnd
            chartProjectionEnd = max(now, cappedEnd)
            projectionPoints = Self.clipProjection(fullProjection.points, end: chartProjectionEnd)
        } else {
            chartProjectionEnd = now
            projectionPoints = []
        }

        let endDate = max(now, chartProjectionEnd)
        let exhaustionCount = QuotaForecast.countExhaustions(readings: rangedReadings)
        let exhaustionPoints = chosenWindow.kind == .session
            ? Self.exhaustionHitPoints(from: rangedReadings)
            : []

        let nowPoint: ChartPoint? = if !projectionPoints.isEmpty, let first = projectionPoints.first {
            ChartPoint(id: "now", date: first.date, remainingPercent: first.remainingPercent, isProjected: false)
        } else {
            nil
        }

        let reachesZeroPoint: ChartPoint? = if let zeroAt = fullProjection?.reachesZeroAt,
                                               zeroAt >= now, zeroAt <= endDate {
            ChartPoint(id: "reaches-zero", date: zeroAt, remainingPercent: 0, isProjected: true)
        } else {
            nil
        }

        let burnRatePrimary: String
        let burnRateSecondary: String?
        if let drain24h {
            burnRatePrimary = "About \(HomeInterfaceFormatting.percentText(drain24h.percentPerHour)) per hour"
            if let drain7d {
                burnRateSecondary = "Usually \(HomeInterfaceFormatting.percentText(drain7d.percentPerHour)) per hour"
            } else if drain24h.isShortLookback {
                burnRateSecondary = "Based on the last \(UsageFormatting.countdown(to: now.addingTimeInterval(drain24h.lookback), now: now))"
            } else {
                burnRateSecondary = "Based on the last 24 hours"
            }
        } else {
            burnRatePrimary = "Unknown"
            burnRateSecondary = drain7d.map { "Usually \(HomeInterfaceFormatting.percentText($0.percentPerHour)) per hour" }
                ?? "Needs a few more readings"
        }

        let pacePrimary: String
        let paceSecondary: String?
        let paceIsDestructive: Bool
        if let fullProjection {
            if let zeroAt = fullProjection.reachesZeroAt {
                pacePrimary = zeroAt <= now
                    ? "Used up right now"
                    : "Runs out \(HomeInterfaceFormatting.leadingSchedule(zeroAt, now: now, calendar: calendar))"
                paceSecondary = activeWindow?.resetsAt.map {
                    "Resets \(HomeInterfaceFormatting.scheduleText($0, now: now, calendar: calendar))"
                }
                paceIsDestructive = true
            } else if let remainingAtReset = fullProjection.remainingAtReset {
                pacePrimary = "About \(RemainingPercentText.format(remainingAtReset)) left at reset"
                paceSecondary = activeWindow?.resetsAt.map {
                    "Resets \(HomeInterfaceFormatting.scheduleText($0, now: now, calendar: calendar))"
                }
                paceIsDestructive = false
            } else {
                pacePrimary = "Should last"
                paceSecondary = nil
                paceIsDestructive = false
            }
        } else if let currentRemaining, isSnapshotCurrent {
            pacePrimary = "\(RemainingPercentText.format(currentRemaining)) left now"
            if let resetsAt = activeWindow?.resetsAt {
                paceSecondary = resetsAt > now
                    ? "Resets in \(UsageFormatting.countdown(to: resetsAt, now: now))"
                    : "Reset time passed"
            } else {
                paceSecondary = nil
            }
            paceIsDestructive = currentRemaining <= 0
        } else {
            pacePrimary = "Unknown"
            paceSecondary = nil
            paceIsDestructive = false
        }

        let limitHitsPrimary = exhaustionCount == 0
            ? "None in \(selectedRange.title.lowercased())"
            : "\(exhaustionCount) time\(exhaustionCount == 1 ? "" : "s") in \(selectedRange.title.lowercased())"
        let limitHitsSecondary: String? = nil

        let hasData = totalHistoryPoints >= 2 || projectionPoints.count >= 2
        let accessibility = "\(chosenWindow.title) usage history over \(selectedRange.title.lowercased()). "
            + "Lately \(burnRatePrimary). If you keep going \(pacePrimary). Ran out \(limitHitsPrimary)."

        display = DisplayState(
            windowOptions: options,
            selectedWindow: chosenWindow,
            range: selectedRange,
            hasData: hasData,
            burnRatePrimary: burnRatePrimary,
            burnRateSecondary: burnRateSecondary,
            pacePrimary: pacePrimary,
            paceSecondary: paceSecondary,
            paceIsDestructive: paceIsDestructive,
            limitHitsPrimary: limitHitsPrimary,
            limitHitsSecondary: limitHitsSecondary,
            historySegments: clippedSegments,
            projectionPoints: projectionPoints,
            exhaustionPoints: exhaustionPoints,
            nowPoint: nowPoint,
            reachesZeroPoint: reachesZeroPoint,
            startDate: startDate,
            endDate: endDate,
            now: now,
            showsProjection: !projectionPoints.isEmpty,
            accessibilityLabel: accessibility,
            emptyMessage: "Your history appears here after a few readings.")
    }

    private static func historyProvider(for provider: Provider) -> HistoryProvider {
        switch provider {
        case .claude: .claude
        case .codex: .codex
        case .google: .google
        }
    }

    private static func kind(for window: UsageWindow) -> WindowOption.Kind {
        switch window.role {
        case .weekly: .weekly
        case .session: .session
        case .other: .scoped(window.id)
        }
    }

    private static func kind(for reading: QuotaReading, titlesByWindowID: [String: String]) -> WindowOption.Kind {
        let synthetic = UsageWindow(
            id: reading.windowID,
            title: titlesByWindowID[reading.windowID] ?? "",
            utilizationPercent: reading.usedPercent,
            resetsAt: reading.resetsAt,
            windowDurationMinutes: reading.windowDurationMinutes)
        return kind(for: synthetic)
    }

    private static func clipSegments(_ segments: [QuotaHistorySegment], start: Date, end: Date) -> [ChartSegment] {
        var result: [ChartSegment] = []
        var nextID = 0
        for segment in segments {
            let source = segment.points
            guard !source.isEmpty else { continue }
            var clipped: [ChartPoint] = []
            for index in source.indices {
                let point = source[index]
                if point.date < start {
                    if index + 1 < source.count, source[index + 1].date > start {
                        let next = source[index + 1]
                        let span = next.date.timeIntervalSince(point.date)
                        if span > 0 {
                            let fraction = start.timeIntervalSince(point.date) / span
                            let value = point.remainingPercent + (next.remainingPercent - point.remainingPercent) * fraction
                            clipped.append(ChartPoint(
                                id: "h-\(nextID)-start",
                                date: start,
                                remainingPercent: min(100, max(0, value)),
                                isProjected: false))
                        }
                    }
                    continue
                }
                if point.date > end {
                    if index > 0, source[index - 1].date < end {
                        let prev = source[index - 1]
                        let span = point.date.timeIntervalSince(prev.date)
                        if span > 0 {
                            let fraction = end.timeIntervalSince(prev.date) / span
                            let value = prev.remainingPercent + (point.remainingPercent - prev.remainingPercent) * fraction
                            clipped.append(ChartPoint(
                                id: "h-\(nextID)-end",
                                date: end,
                                remainingPercent: min(100, max(0, value)),
                                isProjected: false))
                        }
                    }
                    break
                }
                clipped.append(ChartPoint(
                    id: "h-\(nextID)-\(index)",
                    date: point.date,
                    remainingPercent: min(100, max(0, point.remainingPercent)),
                    isProjected: false))
            }
            if clipped.count >= 2 {
                result.append(ChartSegment(id: nextID, points: clipped))
                nextID += 1
            }
        }
        return result
    }

    private static func clipProjection(_ points: [QuotaPoint], end: Date) -> [ChartPoint] {
        var result: [ChartPoint] = []
        for index in points.indices {
            let point = points[index]
            if point.date <= end {
                result.append(ChartPoint(
                    id: "p-\(index)",
                    date: point.date,
                    remainingPercent: min(100, max(0, point.remainingPercent)),
                    isProjected: true))
            } else {
                if index > 0, points[index - 1].date < end {
                    let prev = points[index - 1]
                    let span = point.date.timeIntervalSince(prev.date)
                    if span > 0 {
                        let fraction = end.timeIntervalSince(prev.date) / span
                        let value = prev.remainingPercent + (point.remainingPercent - prev.remainingPercent) * fraction
                        result.append(ChartPoint(
                            id: "p-end",
                            date: end,
                            remainingPercent: min(100, max(0, value)),
                            isProjected: true))
                    }
                }
                break
            }
        }
        return result
    }

    private static func exhaustionHitPoints(from readings: [QuotaReading]) -> [ChartPoint] {
        var hits: [ChartPoint] = []
        var inExhaustedState = false
        var lastReset: Date?
        var hasPrevious = false
        for (index, reading) in readings.enumerated() {
            guard reading.usedPercent.isFinite else { continue }
            if hasPrevious {
                let resetChanged = !QuotaForecast.isSameReset(lastReset, reading.resetsAt)
                let previousResetPassed = lastReset.map { $0 <= reading.observedAt } ?? false
                if resetChanged || previousResetPassed {
                    inExhaustedState = false
                }
            }
            let remaining = 100 - reading.usedPercent
            if remaining <= 0 {
                if !inExhaustedState {
                    hits.append(ChartPoint(id: "hit-\(index)", date: reading.observedAt, remainingPercent: 0, isProjected: false))
                    inExhaustedState = true
                }
            } else {
                inExhaustedState = false
            }
            lastReset = reading.resetsAt
            hasPrevious = true
        }
        return hits
    }
}
