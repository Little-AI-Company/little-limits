import Foundation
import GRDB
import UsageHistory

public struct ActivityDayBucket: Sendable, Equatable {
    public let date: Date
    public let provider: String
    public let model: String
    public let responses: Int
    public let outputTokens: Int
    public let thinkingTokens: Int
    public let shellCommands: Int

    public init(date: Date, provider: String, model: String, responses: Int, outputTokens: Int,
                thinkingTokens: Int, shellCommands: Int) {
        self.date = date
        self.provider = provider
        self.model = model
        self.responses = responses
        self.outputTokens = outputTokens
        self.thinkingTokens = thinkingTokens
        self.shellCommands = shellCommands
    }
}

public struct HourActivityBucket: Sendable, Equatable {
    public let hour: Int
    public let responses: Int
    public let outputTokens: Int
    public let shellCommands: Int

    public init(hour: Int, responses: Int, outputTokens: Int, shellCommands: Int) {
        self.hour = hour
        self.responses = responses
        self.outputTokens = outputTokens
        self.shellCommands = shellCommands
    }
}

public struct TopShellProgram: Sendable, Equatable {
    public let program: String
    public let count: Int

    public init(program: String, count: Int) {
        self.program = program
        self.count = count
    }
}

public struct ActivitySummary: Sendable, Equatable {
    public let responses: Int
    public let priorResponses: Int?
    public let outputTokens: Int
    public let thinkingTokens: Int
    public let activeDays: Int
    public let sessions: Int
    public let shellCommands: Int
    public let succeededShellCommands: Int
    public let knownSuccessShellCommands: Int

    public init(responses: Int, priorResponses: Int?, outputTokens: Int, thinkingTokens: Int,
                activeDays: Int, sessions: Int, shellCommands: Int, succeededShellCommands: Int,
                knownSuccessShellCommands: Int) {
        self.responses = responses
        self.priorResponses = priorResponses
        self.outputTokens = outputTokens
        self.thinkingTokens = thinkingTokens
        self.activeDays = activeDays
        self.sessions = sessions
        self.shellCommands = shellCommands
        self.succeededShellCommands = succeededShellCommands
        self.knownSuccessShellCommands = knownSuccessShellCommands
    }
}

public struct ActivityTrendReport: Sendable, Equatable {
    public let summary: ActivitySummary
    public let dailyBuckets: [ActivityDayBucket]
    public let hourlyBuckets: [HourActivityBucket]
    public let topPrograms: [TopShellProgram]
    public let topProgramsByProvider: [String: [TopShellProgram]]
    public let earliestDate: Date?
    public let latestDate: Date?

    public init(summary: ActivitySummary, dailyBuckets: [ActivityDayBucket],
                hourlyBuckets: [HourActivityBucket], topPrograms: [TopShellProgram],
                topProgramsByProvider: [String: [TopShellProgram]] = [:],
                earliestDate: Date?, latestDate: Date?) {
        self.summary = summary
        self.dailyBuckets = dailyBuckets
        self.hourlyBuckets = hourlyBuckets
        self.topPrograms = topPrograms
        self.topProgramsByProvider = topProgramsByProvider
        self.earliestDate = earliestDate
        self.latestDate = latestDate
    }
}

public enum UsageTrendQuery {
    public static func fetchAccountQuotaHistory(_ db: Database, accountID: String,
                                                since: Date) throws -> [QuotaReadingRecord] {
        guard let uuid = UUID(uuidString: accountID) else { return [] }
        return try fetchAccountQuotaHistory(db, accountID: uuid, since: since)
    }

    public static func fetchAccountQuotaHistory(_ db: Database, accountID: UUID,
                                                since: Date) throws -> [QuotaReadingRecord] {
        let providers = HistoryProvider.allCases.map(\.rawValue)
        let sources = QuotaReadingSource.allCases.map(\.rawValue)
        return try QuotaReading
            .filter(Column("accountID") == accountID
                    && Column("observedAt") >= since
                    && providers.contains(Column("provider"))
                    && sources.contains(Column("source")))
            .order(Column("observedAt").asc)
            .fetchAll(db)
    }

    public static func fetchActivityTrends(_ db: Database, since: Date?, now: Date, provider: String?,
                                           calendar: Calendar) throws -> ActivityTrendReport {
        struct DayKey: Hashable {
            let date: Date
            let provider: String
            let model: String
        }
        struct DayTotals {
            var responses = 0
            var outputTokens = 0
            var thinkingTokens = 0
            var shellCommands = 0
        }
        struct HourTotals {
            var responses = 0
            var outputTokens = 0
            var shellCommands = 0
        }
        struct SessionKey: Hashable {
            let provider: String
            let sessionID: String
        }

        var dayBuckets: [DayKey: DayTotals] = [:]
        var hourBuckets = Array(repeating: HourTotals(), count: 24)
        var activeDays = Set<Date>()
        var sessions = Set<SessionKey>()
        var programCounts: [String: Int] = [:]
        var programCountsByProvider: [String: [String: Int]] = [:]

        var totalResponses = 0
        var totalOutputTokens = 0
        var totalThinkingTokens = 0
        var totalShellCommands = 0
        var succeededShellCommands = 0
        var knownSuccessShellCommands = 0
        var earliestDate: Date?
        var latestDate: Date?

        func recordTimestamp(_ date: Date) {
            if earliestDate.map({ date < $0 }) ?? true { earliestDate = date }
            if latestDate.map({ date > $0 }) ?? true { latestDate = date }
        }

        var responseClauses: [String] = []
        var responseArgs: [any DatabaseValueConvertible] = []
        if let since {
            responseClauses.append("completedAt >= ?")
            responseArgs.append(since)
        }
        if let provider {
            responseClauses.append("provider = ?")
            responseArgs.append(provider)
        }
        let responseWhere = responseClauses.isEmpty ? "" : "WHERE " + responseClauses.joined(separator: " AND ")
        let responseCursor = try Row.fetchCursor(
            db,
            sql: """
                SELECT provider, model, sessionID, completedAt, outputTokens, thinkingTokens
                FROM modelResponse
                \(responseWhere)
                """,
            arguments: StatementArguments(responseArgs))
        while let row = try responseCursor.next() {
            let rowProvider: String = row[0]
            let model: String = row[1]
            let sessionID: String = row[2]
            let completedAt: Date = row[3]
            let output = max(0, (row[4] as Int?) ?? 0)
            let thinking = max(0, (row[5] as Int?) ?? 0)

            let day = calendar.startOfDay(for: completedAt)
            let hour = calendar.component(.hour, from: completedAt)

            totalResponses += 1
            totalOutputTokens += output
            totalThinkingTokens += thinking
            activeDays.insert(day)
            sessions.insert(SessionKey(provider: rowProvider, sessionID: sessionID))
            recordTimestamp(completedAt)

            let key = DayKey(date: day, provider: rowProvider, model: model)
            var totals = dayBuckets[key] ?? DayTotals()
            totals.responses += 1
            totals.outputTokens += output
            totals.thinkingTokens += thinking
            dayBuckets[key] = totals

            if (0..<24).contains(hour) {
                hourBuckets[hour].responses += 1
                hourBuckets[hour].outputTokens += output
            }
        }

        var commandClauses: [String] = []
        var commandArgs: [any DatabaseValueConvertible] = []
        if let since {
            commandClauses.append("executedAt >= ?")
            commandArgs.append(since)
        }
        if let provider {
            commandClauses.append("provider = ?")
            commandArgs.append(provider)
        }
        let commandWhere = commandClauses.isEmpty ? "" : "WHERE " + commandClauses.joined(separator: " AND ")
        let commandCursor = try Row.fetchCursor(
            db,
            sql: """
                SELECT provider, model, sessionID, executedAt, succeeded, programSequence
                FROM shellCommand
                \(commandWhere)
                """,
            arguments: StatementArguments(commandArgs))
        while let row = try commandCursor.next() {
            let rowProvider: String = row[0]
            let model: String = row[1]
            let sessionID: String = row[2]
            let executedAt: Date = row[3]
            let succeeded: Bool? = row[4]
            let sequence: String = row[5]

            let day = calendar.startOfDay(for: executedAt)
            let hour = calendar.component(.hour, from: executedAt)

            totalShellCommands += 1
            if let succeeded {
                knownSuccessShellCommands += 1
                if succeeded { succeededShellCommands += 1 }
            }
            activeDays.insert(day)
            sessions.insert(SessionKey(provider: rowProvider, sessionID: sessionID))
            recordTimestamp(executedAt)

            let key = DayKey(date: day, provider: rowProvider, model: model)
            var totals = dayBuckets[key] ?? DayTotals()
            totals.shellCommands += 1
            dayBuckets[key] = totals

            if (0..<24).contains(hour) {
                hourBuckets[hour].shellCommands += 1
            }

            if let program = primaryProgram(from: sequence) {
                programCounts[program, default: 0] += 1
                programCountsByProvider[rowProvider, default: [:]][program, default: 0] += 1
            }
        }

        let priorResponses: Int?
        if let since {
            let span = now.timeIntervalSince(since)
            if span > 0 {
                let priorStart = since.addingTimeInterval(-span)
                var priorArgs: [any DatabaseValueConvertible] = [priorStart, since]
                var priorSQL = "SELECT COUNT(*) FROM modelResponse WHERE completedAt >= ? AND completedAt < ?"
                if let provider {
                    priorSQL += " AND provider = ?"
                    priorArgs.append(provider)
                }
                priorResponses = try Int.fetchOne(db, sql: priorSQL, arguments: StatementArguments(priorArgs)) ?? 0
            } else {
                priorResponses = nil
            }
        } else {
            priorResponses = nil
        }

        let sortedDaily = dayBuckets.map { key, totals in
            ActivityDayBucket(
                date: key.date,
                provider: key.provider,
                model: key.model,
                responses: totals.responses,
                outputTokens: totals.outputTokens,
                thinkingTokens: totals.thinkingTokens,
                shellCommands: totals.shellCommands)
        }.sorted { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date < rhs.date }
            if lhs.provider != rhs.provider { return lhs.provider < rhs.provider }
            return lhs.model < rhs.model
        }

        let hourly = hourBuckets.enumerated().map { hour, totals in
            HourActivityBucket(
                hour: hour,
                responses: totals.responses,
                outputTokens: totals.outputTokens,
                shellCommands: totals.shellCommands)
        }

        let topPrograms = programCounts.map { TopShellProgram(program: $0.key, count: $0.value) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.program < rhs.program
            }
            .prefix(8)

        let topByProvider = programCountsByProvider.mapValues { counts in
            Array(counts.map { TopShellProgram(program: $0.key, count: $0.value) }
                .sorted { lhs, rhs in
                    if lhs.count != rhs.count { return lhs.count > rhs.count }
                    return lhs.program < rhs.program
                }
                .prefix(8))
        }

        let summary = ActivitySummary(
            responses: totalResponses,
            priorResponses: priorResponses,
            outputTokens: totalOutputTokens,
            thinkingTokens: totalThinkingTokens,
            activeDays: activeDays.count,
            sessions: sessions.count,
            shellCommands: totalShellCommands,
            succeededShellCommands: succeededShellCommands,
            knownSuccessShellCommands: knownSuccessShellCommands)

        return ActivityTrendReport(
            summary: summary,
            dailyBuckets: sortedDaily,
            hourlyBuckets: hourly,
            topPrograms: Array(topPrograms),
            topProgramsByProvider: topByProvider,
            earliestDate: earliestDate,
            latestDate: latestDate)
    }

    private static func primaryProgram(from sequence: String) -> String? {
        let trimmed = sequence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        for segment in splitCommandSegments(trimmed) {
            let cleaned = stripRedirectionMarkers(segment)
            guard !cleaned.isEmpty, cleaned != "<other>" else { continue }
            return cleaned
        }
        return nil
    }

    private static func splitCommandSegments(_ sequence: String) -> [String] {
        let separators = [" && ", " || ", "; ", " | ", " & "]
        var segments: [String] = []
        var remaining = sequence[...]
        while !remaining.isEmpty {
            var earliestRange: Range<Substring.Index>?
            for separator in separators {
                if let range = remaining.range(of: separator) {
                    if earliestRange == nil || range.lowerBound < earliestRange!.lowerBound {
                        earliestRange = range
                    }
                }
            }
            if let range = earliestRange {
                segments.append(String(remaining[..<range.lowerBound]))
                remaining = remaining[range.upperBound...]
            } else {
                segments.append(String(remaining))
                break
            }
        }
        return segments
    }

    private static func stripRedirectionMarkers(_ segment: String) -> String {
        var text = segment.trimmingCharacters(in: .whitespacesAndNewlines)
        var changed = true
        while changed {
            changed = false
            for suffix in [" <<heredoc", " <<<string"] where text.hasSuffix(suffix) {
                text = String(text.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
            }
        }
        return text
    }
}

extension HistoryDatabase {
    public func accountQuotaHistory(accountID: UUID, since: Date) async throws -> [QuotaReadingRecord] {
        try await pool.read { db in
            try UsageTrendQuery.fetchAccountQuotaHistory(db, accountID: accountID, since: since)
        }
    }

    public func activityTrends(since: Date?, now: Date = Date(), provider: String? = nil,
                               calendar: Calendar = .current) async throws -> ActivityTrendReport {
        try await pool.read { db in
            try UsageTrendQuery.fetchActivityTrends(db, since: since, now: now, provider: provider, calendar: calendar)
        }
    }
}
