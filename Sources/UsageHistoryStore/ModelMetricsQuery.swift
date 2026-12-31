import Foundation
import GRDB
import SQLite3
import UsageHistory

public struct MetricRatio: Sendable, Equatable {
    public let count: Int
    public let total: Int

    public init(count: Int, total: Int) {
        self.count = count
        self.total = total
    }

    public var value: Double? { total > 0 ? Double(count) / Double(total) : nil }
}

public struct MetricDistribution: Sendable, Equatable {
    public let sampleCount: Int
    public let mean: Double
    public let median: Double
    public let percentile90: Double

    public init?(_ values: [Double]) {
        guard !values.isEmpty else { return nil }
        var copy = values
        self.init(unsortedDoubles: &copy)
    }

    init(sampleCount: Int, mean: Double, median: Double, percentile90: Double) {
        self.sampleCount = sampleCount
        self.mean = mean
        self.median = median
        self.percentile90 = percentile90
    }

    init?(unsortedDoubles values: inout [Double]) {
        let count = values.count
        guard count > 0 else { return nil }
        sampleCount = count
        var sum = 0.0
        for value in values { sum += value }
        mean = sum / Double(count)
        let (med, p90) = Self.percentiles50And90(&values)
        median = med
        percentile90 = p90
    }

    init?(sortedDoubles sorted: [Double]) {
        guard !sorted.isEmpty else { return nil }
        func percentile(_ fraction: Double) -> Double {
            let position = fraction * Double(sorted.count - 1)
            let lower = Int(position.rounded(.down))
            let upper = min(lower + 1, sorted.count - 1)
            return sorted[lower] + (sorted[upper] - sorted[lower]) * (position - Double(lower))
        }
        sampleCount = sorted.count
        var sum = 0.0
        for value in sorted { sum += value }
        mean = sum / Double(sorted.count)
        median = percentile(0.5)
        percentile90 = percentile(0.9)
    }

    init?(integers values: [Int]) {
        let count = values.count
        guard count > 0 else { return nil }
        var copy = values
        sampleCount = count
        var sum: Int64 = 0
        for value in copy { sum &+= Int64(value) }
        mean = Double(sum) / Double(count)
        let (med, p90) = Self.intPercentiles50And90(&copy)
        median = med
        percentile90 = p90
    }

    private static func percentiles50And90(_ values: inout [Double]) -> (Double, Double) {
        let n = values.count
        if n == 1 { return (values[0], values[0]) }
        let pos90 = 0.9 * Double(n - 1)
        let low90 = Int(pos90.rounded(.down))
        let high90 = min(low90 + 1, n - 1)
        let pos50 = 0.5 * Double(n - 1)
        let low50 = Int(pos50.rounded(.down))
        let high50 = min(low50 + 1, n - 1)

        nthElement(&values, low: 0, high: n - 1, k: high90)
        let high90Val = values[high90]
        let low90Val: Double
        if low90 == high90 {
            low90Val = high90Val
        } else {
            var maxVal = values[0]
            for i in 1..<high90 where values[i] > maxVal { maxVal = values[i] }
            low90Val = maxVal
        }
        let p90 = low90Val + (high90Val - low90Val) * (pos90 - Double(low90))

        let medUpperBound = high90 > 0 ? high90 - 1 : 0
        if high50 <= medUpperBound {
            nthElement(&values, low: 0, high: medUpperBound, k: high50)
        }
        let high50Val = values[high50]
        let low50Val: Double
        if low50 == high50 {
            low50Val = high50Val
        } else {
            var maxVal = values[0]
            for i in 1..<high50 where values[i] > maxVal { maxVal = values[i] }
            low50Val = maxVal
        }
        let p50 = low50Val + (high50Val - low50Val) * (pos50 - Double(low50))
        return (p50, p90)
    }

    private static func intPercentiles50And90(_ values: inout [Int]) -> (Double, Double) {
        let n = values.count
        if n == 1 {
            let v = Double(values[0])
            return (v, v)
        }
        let pos90 = 0.9 * Double(n - 1)
        let low90 = Int(pos90.rounded(.down))
        let high90 = min(low90 + 1, n - 1)
        let pos50 = 0.5 * Double(n - 1)
        let low50 = Int(pos50.rounded(.down))
        let high50 = min(low50 + 1, n - 1)

        nthElement(&values, low: 0, high: n - 1, k: high90)
        let high90Val = values[high90]
        let low90Val: Int
        if low90 == high90 {
            low90Val = high90Val
        } else {
            var maxVal = values[0]
            for i in 1..<high90 where values[i] > maxVal { maxVal = values[i] }
            low90Val = maxVal
        }
        let p90 = Double(low90Val) + Double(high90Val - low90Val) * (pos90 - Double(low90))

        let medUpperBound = high90 > 0 ? high90 - 1 : 0
        if high50 <= medUpperBound {
            nthElement(&values, low: 0, high: medUpperBound, k: high50)
        }
        let high50Val = values[high50]
        let low50Val: Int
        if low50 == high50 {
            low50Val = high50Val
        } else {
            var maxVal = values[0]
            for i in 1..<high50 where values[i] > maxVal { maxVal = values[i] }
            low50Val = maxVal
        }
        let p50 = Double(low50Val) + Double(high50Val - low50Val) * (pos50 - Double(low50))
        return (p50, p90)
    }

    private static func nthElement<T: Comparable>(_ a: inout [T], low startLow: Int, high startHigh: Int, k: Int) {
        var low = startLow
        var high = startHigh
        while low < high {
            if high - low <= 16 {
                for i in (low + 1)...high {
                    let v = a[i]
                    var j = i - 1
                    while j >= low && a[j] > v {
                        a[j + 1] = a[j]
                        j -= 1
                    }
                    a[j + 1] = v
                }
                return
            }
            let mid = low + ((high - low) >> 1)
            if a[mid] < a[low] { a.swapAt(mid, low) }
            if a[high] < a[low] { a.swapAt(high, low) }
            if a[high] < a[mid] { a.swapAt(high, mid) }
            let pivot = a[mid]
            var lt = low
            var i = low
            var gt = high
            while i <= gt {
                if a[i] < pivot {
                    a.swapAt(lt, i)
                    lt += 1
                    i += 1
                } else if a[i] > pivot {
                    a.swapAt(i, gt)
                    gt -= 1
                } else {
                    i += 1
                }
            }
            if k < lt {
                high = lt - 1
            } else if k > gt {
                low = gt + 1
            } else {
                return
            }
        }
    }
}

public struct ModelMetrics: Sendable, Equatable, Identifiable {
    public static let reliableResponseCount = 5_000

    public struct ID: Hashable, Sendable {
        public let provider: HistoryProvider
        public let model: String
    }

    public let provider: HistoryProvider
    public let model: String
    public var id: ID { ID(provider: provider, model: model) }

    public let responseCount: Int
    public let outputSpeed: MetricDistribution?
    public let stepsPerTurn: MetricDistribution?
    public let thinkingTokens: MetricRatio
    public let parallelToolCallResponses: MetricRatio

    public let shellCommandCount: Int
    public let shellCommandSuccess: MetricRatio
    public let grepSearches: MetricRatio
    public let headOrTailPipes: MetricRatio
    public let gitStatusPerCommit: MetricRatio
    public let commandLength: MetricDistribution?

    public let inlinePython: MetricRatio
    public let inlineJavaScript: MetricRatio
    public let savedScriptRuns: MetricRatio
    public let inlineOutsideBusiestProject: MetricRatio
    public let inlinePythonPurposes: [InlineScriptPurpose: Int]
    public let inlineScriptLines: MetricDistribution?

    public var isSmallSample: Bool { responseCount < Self.reliableResponseCount }
    public var inlineCode: MetricRatio {
        MetricRatio(count: inlinePython.count + inlineJavaScript.count, total: shellCommandCount)
    }
}

public struct ModelMetricsReport: Sendable, Equatable {
    public let models: [ModelMetrics]
    public let firstResponseAt: Date?
    public let lastResponseAt: Date?

    public var isEmpty: Bool { models.isEmpty }
}

public enum ModelMetricsQuery {
    private static let cacheFormatVersion = 2

    struct FetchResult: Sendable {
        let report: ModelMetricsReport
        let generation: Int64?
        let needsCacheWrite: Bool
    }

    public static func fetch(_ db: Database, since: Date? = nil) throws -> ModelMetricsReport {
        if let since {
            return try compute(db, since: since)
        }
        return try fetchWithGeneration(db).report
    }

    static func fetchCached(_ db: Database) throws -> ModelMetricsReport? {
        try readCacheRow(db)?.report
    }

    static func fetchWithGeneration(_ db: Database) throws -> FetchResult {
        let cacheRow = try readCacheRow(db)
        if let report = cacheRow?.report {
            return FetchResult(report: report, generation: cacheRow?.generation, needsCacheWrite: false)
        }
        let report = try compute(db)
        return FetchResult(report: report, generation: cacheRow?.generation, needsCacheWrite: cacheRow != nil)
    }

    static func encodeCache(_ report: ModelMetricsReport) throws -> Data {
        try JSONEncoder().encode(CachedModelMetricsReport(report))
    }

    static func storeCache(_ data: Data, generation: Int64, in db: Database) throws {
        try db.execute(
            sql: """
                UPDATE modelMetricsCache
                SET cachedGeneration = ?, formatVersion = ?, report = ?
                WHERE id = 1 AND generation = ?
                """,
            arguments: [generation, cacheFormatVersion, data, generation])
    }

    static func compute(_ db: Database, since: Date? = nil) throws -> ModelMetricsReport {
        var models = ModelIndexTable()
        var responseTotals: [ResponseTotals] = []
        var speeds: [[Double]] = []
        var steps: [[Int]] = []
        var commandTotals: [CommandTotals] = []
        var projectCounts: [[Int: ProjectCounts]] = []
        var lengths: [[Int]] = []
        var scriptLines: [[Int]] = []
        var purposes: [[InlineScriptPurpose: Int]] = []

        func ensureSlot(_ index: Int) {
            while responseTotals.count <= index {
                responseTotals.append(ResponseTotals())
                speeds.append([])
                steps.append([])
                commandTotals.append(CommandTotals())
                projectCounts.append([:])
                lengths.append([])
                scriptLines.append([])
                purposes.append([:])
            }
        }

        var sessionTable = TaggedByteTable()
        var sessionUsesTools: [Bool] = []
        var lastSessionTag: UInt64 = UInt64.max
        var lastSessionBytes: [UInt8] = []
        var lastSessionIndex = -1

        var turnTable = TaggedByteTable()
        var turns: [TurnEntry] = []
        var lastTurnTag: UInt64 = UInt64.max
        var lastTurnBytes: [UInt8] = []
        var lastTurnIndex = -1

        var minCompletedBytes: [UInt8] = []
        var maxCompletedBytes: [UInt8] = []
        var minCompletedNumber: Double?
        var maxCompletedNumber: Double?

        do {
            let statement: Statement
            if let since {
                statement = try db.makeStatement(sql: """
                    SELECT provider, model, sessionID, turnID, requestedAt, completedAt,
                           outputTokens, thinkingTokens, toolCallCount, hasParallelToolCalls
                    FROM modelResponse
                    WHERE completedAt >= ?
                    """)
                try statement.setArguments([since])
            } else {
                statement = try db.makeStatement(sql: """
                    SELECT provider, model, sessionID, turnID, requestedAt, completedAt,
                           outputTokens, thinkingTokens, toolCallCount, hasParallelToolCalls
                    FROM modelResponse
                    """)
            }
            let sqlite = statement.sqliteStatement
            defer { sqlite3_reset(sqlite) }

            while true {
                let code = sqlite3_step(sqlite)
                if code == SQLITE_DONE { break }
                guard code == SQLITE_ROW else {
                    throw DatabaseError(resultCode: ResultCode(rawValue: code), message: db.lastErrorMessage)
                }

                guard let provider = readProvider(sqlite, column: 0) else { continue }
                let modelIndex = models.index(provider: provider, sqlite: sqlite, column: 1)
                ensureSlot(modelIndex)

                responseTotals[modelIndex].responses += 1
                responseTotals[modelIndex].parallel += Int(sqlite3_column_int64(sqlite, 9))

                let hasOutput = sqlite3_column_type(sqlite, 6) != SQLITE_NULL
                let outputTokens = hasOutput ? Int(sqlite3_column_int64(sqlite, 6)) : 0
                if hasOutput && sqlite3_column_type(sqlite, 7) != SQLITE_NULL {
                    responseTotals[modelIndex].output += outputTokens
                    responseTotals[modelIndex].thinking += Int(sqlite3_column_int64(sqlite, 7))
                }

                let completedType = sqlite3_column_type(sqlite, 5)
                if completedType == SQLITE_TEXT, let ptr = sqlite3_column_text(sqlite, 5) {
                    let length = Int(sqlite3_column_bytes(sqlite, 5))
                    if minCompletedBytes.isEmpty || compareUTF8(ptr, length, minCompletedBytes) < 0 {
                        copyBytes(ptr, length, into: &minCompletedBytes)
                    }
                    if maxCompletedBytes.isEmpty || compareUTF8(ptr, length, maxCompletedBytes) > 0 {
                        copyBytes(ptr, length, into: &maxCompletedBytes)
                    }
                } else if completedType == SQLITE_INTEGER || completedType == SQLITE_FLOAT {
                    let value = sqlite3_column_double(sqlite, 5)
                    if minCompletedNumber.map({ value < $0 }) ?? true { minCompletedNumber = value }
                    if maxCompletedNumber.map({ value > $0 }) ?? true { maxCompletedNumber = value }
                }

                if hasOutput, outputTokens > 0, sqlite3_column_type(sqlite, 4) != SQLITE_NULL,
                   let requested = parseTimestamp(sqlite, column: 4),
                   let completed = parseTimestamp(sqlite, column: 5) {
                    let seconds = completed.intervalSince(requested)
                    if seconds > 0 {
                        speeds[modelIndex].append(Double(outputTokens) / seconds)
                    }
                }

                let providerTag: UInt64 = switch provider {
                case .claude: 1
                case .codex: 2
                case .google: 3
                }
                let sessionIndex: Int
                if let sessionPtr = sqlite3_column_text(sqlite, 2) {
                    let sessionLength = Int(sqlite3_column_bytes(sqlite, 2))
                    if lastSessionTag == providerTag, equalsBytes(sessionPtr, sessionLength, lastSessionBytes) {
                        sessionIndex = lastSessionIndex
                    } else {
                        let (idx, inserted) = sessionTable.indexOrInsert(tag: providerTag, ptr: sessionPtr, length: sessionLength)
                        if inserted { sessionUsesTools.append(false) }
                        sessionIndex = idx
                        lastSessionTag = providerTag
                        copyBytes(sessionPtr, sessionLength, into: &lastSessionBytes)
                        lastSessionIndex = sessionIndex
                    }
                } else {
                    let (idx, inserted) = sessionTable.indexOrInsertEmpty(tag: providerTag)
                    if inserted { sessionUsesTools.append(false) }
                    sessionIndex = idx
                    lastSessionTag = providerTag
                    lastSessionBytes.removeAll(keepingCapacity: true)
                    lastSessionIndex = sessionIndex
                }

                if sqlite3_column_int64(sqlite, 8) > 0 {
                    sessionUsesTools[sessionIndex] = true
                }

                let session32 = Int32(sessionIndex)
                let model32 = Int32(modelIndex)
                let turnTag = (UInt64(UInt32(bitPattern: session32)) << 32) | UInt64(UInt32(bitPattern: model32))
                if let turnPtr = sqlite3_column_text(sqlite, 3) {
                    let turnLength = Int(sqlite3_column_bytes(sqlite, 3))
                    if lastTurnTag == turnTag, equalsBytes(turnPtr, turnLength, lastTurnBytes) {
                        turns[lastTurnIndex].steps += 1
                    } else {
                        let (slot, inserted) = turnTable.indexOrInsert(tag: turnTag, ptr: turnPtr, length: turnLength)
                        if inserted {
                            turns.append(TurnEntry(sessionIndex: session32, modelIndex: model32, steps: 1))
                        } else {
                            turns[slot].steps += 1
                        }
                        lastTurnTag = turnTag
                        copyBytes(turnPtr, turnLength, into: &lastTurnBytes)
                        lastTurnIndex = slot
                    }
                } else {
                    let (slot, inserted) = turnTable.indexOrInsertEmpty(tag: turnTag)
                    if inserted {
                        turns.append(TurnEntry(sessionIndex: session32, modelIndex: model32, steps: 1))
                    } else {
                        turns[slot].steps += 1
                    }
                    lastTurnTag = turnTag
                    lastTurnBytes.removeAll(keepingCapacity: true)
                    lastTurnIndex = slot
                }
            }
        }

        for turn in turns where sessionUsesTools[Int(turn.sessionIndex)] {
            steps[Int(turn.modelIndex)].append(Int(turn.steps))
        }

        var projectKeys: [String] = []
        var projectIndexByKey: [String: Int] = [:]
        var lastProjectBytes: [UInt8] = []
        var lastProjectIndex = -1

        do {
            let statement: Statement
            if let since {
                statement = try db.makeStatement(sql: """
                    SELECT provider, model, projectKey, succeeded, characterCount, searchProgram,
                           pipesIntoHeadOrTail, runsGitStatus, runsGitCommit, inlineInterpreter,
                           runsSavedScript, inlineScriptPurpose, inlineScriptLineCount
                    FROM shellCommand
                    WHERE executedAt >= ?
                    """)
                try statement.setArguments([since])
            } else {
                statement = try db.makeStatement(sql: """
                    SELECT provider, model, projectKey, succeeded, characterCount, searchProgram,
                           pipesIntoHeadOrTail, runsGitStatus, runsGitCommit, inlineInterpreter,
                           runsSavedScript, inlineScriptPurpose, inlineScriptLineCount
                    FROM shellCommand
                    """)
            }
            let sqlite = statement.sqliteStatement
            defer { sqlite3_reset(sqlite) }

            while true {
                let code = sqlite3_step(sqlite)
                if code == SQLITE_DONE { break }
                guard code == SQLITE_ROW else {
                    throw DatabaseError(resultCode: ResultCode(rawValue: code), message: db.lastErrorMessage)
                }

                guard let provider = readProvider(sqlite, column: 0) else { continue }
                let modelIndex = models.index(provider: provider, sqlite: sqlite, column: 1)
                ensureSlot(modelIndex)

                commandTotals[modelIndex].commands += 1

                if sqlite3_column_type(sqlite, 3) != SQLITE_NULL {
                    commandTotals[modelIndex].knownSuccess += 1
                    if sqlite3_column_int64(sqlite, 3) == 1 {
                        commandTotals[modelIndex].succeeded += 1
                    }
                }

                if equalsLiteral(sqlite, column: 5, "grep") {
                    commandTotals[modelIndex].grep += 1
                } else if equalsLiteral(sqlite, column: 5, "ripgrep") {
                    commandTotals[modelIndex].ripgrep += 1
                }

                commandTotals[modelIndex].headOrTail += Int(sqlite3_column_int64(sqlite, 6))
                commandTotals[modelIndex].gitStatus += Int(sqlite3_column_int64(sqlite, 7))
                if sqlite3_column_int64(sqlite, 8) != 0,
                   sqlite3_column_type(sqlite, 3) != SQLITE_NULL,
                   sqlite3_column_int64(sqlite, 3) == 1 {
                    commandTotals[modelIndex].gitCommit += 1
                }

                let hasInterpreter = sqlite3_column_type(sqlite, 9) != SQLITE_NULL
                let isPython = hasInterpreter && equalsLiteral(sqlite, column: 9, "python")
                let isJavaScript = hasInterpreter && !isPython && equalsLiteral(sqlite, column: 9, "javascript")
                let isNone = hasInterpreter && !isPython && !isJavaScript && equalsLiteral(sqlite, column: 9, "none")
                let isInline = hasInterpreter && !isNone

                if isPython { commandTotals[modelIndex].python += 1 }
                else if isJavaScript { commandTotals[modelIndex].javascript += 1 }

                commandTotals[modelIndex].savedScript += Int(sqlite3_column_int64(sqlite, 10))

                if sqlite3_column_type(sqlite, 2) != SQLITE_NULL, let projectPtr = sqlite3_column_text(sqlite, 2) {
                    let projectLength = Int(sqlite3_column_bytes(sqlite, 2))
                    let projectIndex: Int
                    if lastProjectIndex >= 0, equalsBytes(projectPtr, projectLength, lastProjectBytes) {
                        projectIndex = lastProjectIndex
                    } else {
                        let key = makeString(projectPtr, projectLength)
                        if let existing = projectIndexByKey[key] {
                            projectIndex = existing
                        } else {
                            projectIndex = projectKeys.count
                            projectIndexByKey[key] = projectIndex
                            projectKeys.append(key)
                        }
                        copyBytes(projectPtr, projectLength, into: &lastProjectBytes)
                        lastProjectIndex = projectIndex
                    }
                    var counts = projectCounts[modelIndex][projectIndex] ?? ProjectCounts()
                    counts.total += 1
                    if isInline { counts.inline += 1 }
                    projectCounts[modelIndex][projectIndex] = counts
                }

                lengths[modelIndex].append(Int(sqlite3_column_int64(sqlite, 4)))

                if isInline, sqlite3_column_type(sqlite, 12) != SQLITE_NULL {
                    scriptLines[modelIndex].append(Int(sqlite3_column_int64(sqlite, 12)))
                }

                if isPython, sqlite3_column_type(sqlite, 11) != SQLITE_NULL {
                    if let purpose = readInlineScriptPurpose(sqlite, column: 11) {
                        purposes[modelIndex][purpose, default: 0] += 1
                    }
                }
            }
        }

        let providerOrder = Dictionary(uniqueKeysWithValues: HistoryProvider.allCases.enumerated().map { ($1, $0) })
        let metrics = models.entries.enumerated().map { index, entry in
            let response = responseTotals[index]
            let command = commandTotals[index]
            let projects = projectCounts[index]
            let busiestIndex = projects.max { left, right in
                if left.value.total != right.value.total { return left.value.total < right.value.total }
                return projectKeys[left.key] > projectKeys[right.key]
            }?.key
            var otherProject = 0
            var otherProjectInline = 0
            if let busiestIndex {
                for (projectIndex, counts) in projects where projectIndex != busiestIndex {
                    otherProject += counts.total
                    otherProjectInline += counts.inline
                }
            }
            var modelSpeeds = speeds[index]
            return ModelMetrics(
                provider: entry.provider, model: entry.model, responseCount: response.responses,
                outputSpeed: MetricDistribution(unsortedDoubles: &modelSpeeds),
                stepsPerTurn: MetricDistribution(integers: steps[index]),
                thinkingTokens: MetricRatio(count: response.thinking, total: response.output),
                parallelToolCallResponses: MetricRatio(count: response.parallel, total: response.responses),
                shellCommandCount: command.commands,
                shellCommandSuccess: MetricRatio(count: command.succeeded, total: command.knownSuccess),
                grepSearches: MetricRatio(count: command.grep, total: command.grep + command.ripgrep),
                headOrTailPipes: MetricRatio(count: command.headOrTail, total: command.commands),
                gitStatusPerCommit: MetricRatio(count: command.gitStatus, total: command.gitCommit),
                commandLength: MetricDistribution(integers: lengths[index]),
                inlinePython: MetricRatio(count: command.python, total: command.commands),
                inlineJavaScript: MetricRatio(count: command.javascript, total: command.commands),
                savedScriptRuns: MetricRatio(count: command.savedScript, total: command.commands),
                inlineOutsideBusiestProject: MetricRatio(count: otherProjectInline, total: otherProject),
                inlinePythonPurposes: purposes[index],
                inlineScriptLines: MetricDistribution(integers: scriptLines[index]))
        }.sorted {
            if $0.provider != $1.provider { return providerOrder[$0.provider, default: 0] < providerOrder[$1.provider, default: 0] }
            if $0.responseCount != $1.responseCount { return $0.responseCount > $1.responseCount }
            return $0.model < $1.model
        }

        let firstResponseAt: Date? = if !minCompletedBytes.isEmpty {
            Date.fromDatabaseValue(String(decoding: minCompletedBytes, as: UTF8.self).databaseValue)
        } else if let minCompletedNumber {
            Date(timeIntervalSince1970: minCompletedNumber)
        } else {
            nil
        }
        let lastResponseAt: Date? = if !maxCompletedBytes.isEmpty {
            Date.fromDatabaseValue(String(decoding: maxCompletedBytes, as: UTF8.self).databaseValue)
        } else if let maxCompletedNumber {
            Date(timeIntervalSince1970: maxCompletedNumber)
        } else {
            nil
        }
        return ModelMetricsReport(models: metrics, firstResponseAt: firstResponseAt, lastResponseAt: lastResponseAt)
    }

    private struct CacheRow {
        let generation: Int64
        let report: ModelMetricsReport?
    }

    private static func readCacheRow(_ db: Database) throws -> CacheRow? {
        guard try db.tableExists("modelMetricsCache") else { return nil }
        guard let row = try Row.fetchOne(
            db,
            sql: "SELECT generation, cachedGeneration, formatVersion, report FROM modelMetricsCache WHERE id = 1"
        ) else { return nil }
        let generation: Int64 = row["generation"]
        let cachedGeneration: Int64? = row["cachedGeneration"]
        let formatVersion: Int? = row["formatVersion"]
        let data: Data? = row["report"]
        guard cachedGeneration == generation, formatVersion == cacheFormatVersion, let data,
              let decoded = try? JSONDecoder().decode(CachedModelMetricsReport.self, from: data) else {
            return CacheRow(generation: generation, report: nil)
        }
        return CacheRow(generation: generation, report: decoded.report)
    }

    private static func readProvider(_ sqlite: SQLiteStatement, column: Int32) -> HistoryProvider? {
        if equalsLiteral(sqlite, column: column, "claude") { return .claude }
        if equalsLiteral(sqlite, column: column, "codex") { return .codex }
        if equalsLiteral(sqlite, column: column, "google") { return .google }
        return nil
    }

    private static func readInlineScriptPurpose(_ sqlite: SQLiteStatement, column: Int32) -> InlineScriptPurpose? {
        if equalsLiteral(sqlite, column: column, "editsFileInPlace") { return .editsFileInPlace }
        if equalsLiteral(sqlite, column: column, "writesFile") { return .writesFile }
        if equalsLiteral(sqlite, column: column, "readsJSON") { return .readsJSON }
        if equalsLiteral(sqlite, column: column, "other") { return .other }
        return nil
    }

    private static func equalsLiteral(_ sqlite: SQLiteStatement, column: Int32, _ literal: StaticString) -> Bool {
        guard let ptr = sqlite3_column_text(sqlite, column) else { return false }
        let length = Int(sqlite3_column_bytes(sqlite, column))
        guard length == literal.utf8CodeUnitCount else { return false }
        return memcmp(ptr, literal.utf8Start, length) == 0
    }

    private static func equalsBytes(_ ptr: UnsafePointer<UInt8>, _ length: Int, _ buffer: [UInt8]) -> Bool {
        guard length == buffer.count else { return false }
        if length == 0 { return true }
        return buffer.withUnsafeBufferPointer { memcmp(ptr, $0.baseAddress!, length) == 0 }
    }

    private static func compareUTF8(_ ptr: UnsafePointer<UInt8>, _ length: Int, _ buffer: [UInt8]) -> Int {
        let common = min(length, buffer.count)
        if common > 0 {
            let cmp = buffer.withUnsafeBufferPointer { memcmp(ptr, $0.baseAddress!, common) }
            if cmp != 0 { return Int(cmp) }
        }
        return length - buffer.count
    }

    private static func copyBytes(_ ptr: UnsafePointer<UInt8>, _ length: Int, into buffer: inout [UInt8]) {
        buffer.removeAll(keepingCapacity: true)
        buffer.append(contentsOf: UnsafeBufferPointer(start: ptr, count: length))
    }

    private static func makeString(_ ptr: UnsafePointer<UInt8>, _ length: Int) -> String {
        String(decoding: UnsafeBufferPointer(start: ptr, count: length), as: UTF8.self)
    }

    private struct ParsedTimestamp {
        let wholeSeconds: Int64
        let fraction: Double

        func intervalSince(_ earlier: ParsedTimestamp) -> Double {
            Double(wholeSeconds - earlier.wholeSeconds) + (fraction - earlier.fraction)
        }
    }

    private static func parseTimestamp(_ sqlite: SQLiteStatement, column: Int32) -> ParsedTimestamp? {
        switch sqlite3_column_type(sqlite, column) {
        case SQLITE_INTEGER, SQLITE_FLOAT:
            let value = sqlite3_column_double(sqlite, column)
            let whole = Int64(value.rounded(.towardZero))
            return ParsedTimestamp(wholeSeconds: whole, fraction: value - Double(whole))
        case SQLITE_TEXT:
            guard let ptr = sqlite3_column_text(sqlite, column) else { return nil }
            let length = Int(sqlite3_column_bytes(sqlite, column))
            if let fast = parseISO8601UTC(ptr, length) { return fast }
            guard let date = Date(sqliteStatement: sqlite, index: column) else { return nil }
            let value = date.timeIntervalSinceReferenceDate
            let whole = Int64(value.rounded(.towardZero))
            return ParsedTimestamp(wholeSeconds: whole + 978_307_200, fraction: value - Double(whole))
        default:
            return nil
        }
    }

    private static func parseISO8601UTC(_ ptr: UnsafePointer<UInt8>, _ length: Int) -> ParsedTimestamp? {
        guard length >= 19,
              ptr[4] == 45, ptr[7] == 45,
              ptr[10] == 32 || ptr[10] == 84,
              ptr[13] == 58, ptr[16] == 58 else { return nil }
        guard let year = parseDigits(ptr, start: 0, count: 4),
              let month = parseDigits(ptr, start: 5, count: 2), (1...12).contains(month),
              let day = parseDigits(ptr, start: 8, count: 2), (1...31).contains(day),
              let hour = parseDigits(ptr, start: 11, count: 2), (0...23).contains(hour),
              let minute = parseDigits(ptr, start: 14, count: 2), (0...59).contains(minute),
              let second = parseDigits(ptr, start: 17, count: 2), (0...60).contains(second) else { return nil }
        var position = 19
        var fraction = 0.0
        if position < length, ptr[position] == 46 {
            position += 1
            var scale = 0.1
            var digits = 0
            while position < length {
                let byte = ptr[position]
                guard byte >= 48, byte <= 57 else { break }
                fraction += Double(byte - 48) * scale
                scale *= 0.1
                position += 1
                digits += 1
            }
            guard digits > 0 else { return nil }
        }
        if position < length, ptr[position] == 90 { position += 1 }
        guard position == length else { return nil }
        let adjustedYear = month <= 2 ? year - 1 : year
        let era = (adjustedYear >= 0 ? adjustedYear : adjustedYear - 399) / 400
        let yearOfEra = adjustedYear - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        let days = Int64(era * 146_097 + dayOfEra - 719_468)
        let whole = days * 86_400 + Int64(hour * 3_600 + minute * 60 + second)
        return ParsedTimestamp(wholeSeconds: whole, fraction: fraction)
    }

    private static func parseDigits(_ ptr: UnsafePointer<UInt8>, start: Int, count: Int) -> Int? {
        var value = 0
        for offset in 0..<count {
            let byte = ptr[start + offset]
            guard byte >= 48, byte <= 57 else { return nil }
            value = value * 10 + Int(byte - 48)
        }
        return value
    }

    private struct ModelEntry {
        let provider: HistoryProvider
        let model: String
        let modelBytes: [UInt8]
    }

    private struct ModelIndexTable {
        var entries: [ModelEntry] = []
        private var lastProvider: HistoryProvider?
        private var lastIndex = -1

        mutating func index(provider: HistoryProvider, sqlite: SQLiteStatement, column: Int32) -> Int {
            guard let ptr = sqlite3_column_text(sqlite, column) else {
                return index(provider: provider, empty: true)
            }
            let length = Int(sqlite3_column_bytes(sqlite, column))
            if lastIndex >= 0, lastProvider == provider,
               ModelMetricsQuery.equalsBytes(ptr, length, entries[lastIndex].modelBytes) {
                return lastIndex
            }
            for i in entries.indices where entries[i].provider == provider
                && ModelMetricsQuery.equalsBytes(ptr, length, entries[i].modelBytes) {
                lastProvider = provider
                lastIndex = i
                return i
            }
            var bytes: [UInt8] = []
            ModelMetricsQuery.copyBytes(ptr, length, into: &bytes)
            let name = String(decoding: bytes, as: UTF8.self)
            let index = entries.count
            entries.append(ModelEntry(provider: provider, model: name, modelBytes: bytes))
            lastProvider = provider
            lastIndex = index
            return index
        }

        private mutating func index(provider: HistoryProvider, empty: Bool) -> Int {
            for i in entries.indices where entries[i].provider == provider && entries[i].modelBytes.isEmpty {
                lastProvider = provider
                lastIndex = i
                return i
            }
            let index = entries.count
            entries.append(ModelEntry(provider: provider, model: "", modelBytes: []))
            lastProvider = provider
            lastIndex = index
            return index
        }
    }

    private struct TaggedByteTable {
        private struct Slot {
            var hash: UInt64 = 0
            var tag: UInt64 = 0
            var valueIndex: Int32 = -1
            var offset: Int32 = 0
            var length: Int32 = 0
        }

        private var arena: [UInt8] = []
        private var slots: [Slot] = Array(repeating: Slot(), count: 1024)
        private var mask: Int = 1023
        private var count: Int = 0

        mutating func indexOrInsert(tag: UInt64, ptr: UnsafePointer<UInt8>, length: Int) -> (Int, Bool) {
            var hash: UInt64 = 0xcbf2_9ce4_8422_2325 ^ tag
            hash &*= 0x0000_0100_0000_01b3
            hash ^= tag >> 32
            hash &*= 0x0000_0100_0000_01b3
            for i in 0..<length {
                hash ^= UInt64(ptr[i])
                hash &*= 0x0000_0100_0000_01b3
            }
            if (count + 1) * 10 >= slots.count * 7 {
                rehash()
            }
            var idx = Int(truncatingIfNeeded: hash) & mask
            while true {
                let slot = slots[idx]
                if slot.valueIndex < 0 {
                    let valueIndex = count
                    let offset = Int32(arena.count)
                    arena.append(contentsOf: UnsafeBufferPointer(start: ptr, count: length))
                    slots[idx] = Slot(hash: hash, tag: tag, valueIndex: Int32(valueIndex),
                                      offset: offset, length: Int32(length))
                    count += 1
                    return (valueIndex, true)
                }
                if slot.hash == hash && slot.tag == tag && Int(slot.length) == length {
                    let matches = length == 0 || arena.withUnsafeBufferPointer { buf in
                        memcmp(ptr, buf.baseAddress!.advanced(by: Int(slot.offset)), length) == 0
                    }
                    if matches { return (Int(slot.valueIndex), false) }
                }
                idx = (idx + 1) & mask
            }
        }

        mutating func indexOrInsertEmpty(tag: UInt64) -> (Int, Bool) {
            var dummy: UInt8 = 0
            return withUnsafePointer(to: &dummy) { ptr in
                indexOrInsert(tag: tag, ptr: ptr, length: 0)
            }
        }

        private mutating func rehash() {
            let newCap = slots.count * 2
            let newMask = newCap - 1
            var newSlots = Array(repeating: Slot(), count: newCap)
            for slot in slots where slot.valueIndex >= 0 {
                var idx = Int(truncatingIfNeeded: slot.hash) & newMask
                while newSlots[idx].valueIndex >= 0 { idx = (idx + 1) & newMask }
                newSlots[idx] = slot
            }
            slots = newSlots
            mask = newMask
        }
    }

    private struct TurnEntry {
        let sessionIndex: Int32
        let modelIndex: Int32
        var steps: Int32
    }

    private struct ResponseTotals {
        var responses = 0
        var parallel = 0
        var output = 0
        var thinking = 0
    }

    private struct CommandTotals {
        var commands = 0, succeeded = 0, knownSuccess = 0
        var grep = 0, ripgrep = 0, headOrTail = 0, gitStatus = 0, gitCommit = 0
        var python = 0, javascript = 0, savedScript = 0
    }

    private struct ProjectCounts {
        var total = 0
        var inline = 0
    }
}

private struct CachedMetricRatio: Codable {
    let count: Int
    let total: Int

    init(_ ratio: MetricRatio) {
        count = ratio.count
        total = ratio.total
    }

    var ratio: MetricRatio { MetricRatio(count: count, total: total) }
}

private struct CachedMetricDistribution: Codable {
    let sampleCount: Int
    let mean: Double
    let median: Double
    let percentile90: Double

    init(_ distribution: MetricDistribution) {
        sampleCount = distribution.sampleCount
        mean = distribution.mean
        median = distribution.median
        percentile90 = distribution.percentile90
    }

    var distribution: MetricDistribution {
        MetricDistribution(sampleCount: sampleCount, mean: mean, median: median, percentile90: percentile90)
    }
}

private struct CachedModelMetrics: Codable {
    let provider: HistoryProvider
    let model: String
    let responseCount: Int
    let outputSpeed: CachedMetricDistribution?
    let stepsPerTurn: CachedMetricDistribution?
    let thinkingTokens: CachedMetricRatio
    let parallelToolCallResponses: CachedMetricRatio
    let shellCommandCount: Int
    let shellCommandSuccess: CachedMetricRatio
    let grepSearches: CachedMetricRatio
    let headOrTailPipes: CachedMetricRatio
    let gitStatusPerCommit: CachedMetricRatio
    let commandLength: CachedMetricDistribution?
    let inlinePython: CachedMetricRatio
    let inlineJavaScript: CachedMetricRatio
    let savedScriptRuns: CachedMetricRatio
    let inlineOutsideBusiestProject: CachedMetricRatio
    let inlinePythonPurposes: [InlineScriptPurpose: Int]
    let inlineScriptLines: CachedMetricDistribution?

    init(_ metrics: ModelMetrics) {
        provider = metrics.provider
        model = metrics.model
        responseCount = metrics.responseCount
        outputSpeed = metrics.outputSpeed.map(CachedMetricDistribution.init)
        stepsPerTurn = metrics.stepsPerTurn.map(CachedMetricDistribution.init)
        thinkingTokens = CachedMetricRatio(metrics.thinkingTokens)
        parallelToolCallResponses = CachedMetricRatio(metrics.parallelToolCallResponses)
        shellCommandCount = metrics.shellCommandCount
        shellCommandSuccess = CachedMetricRatio(metrics.shellCommandSuccess)
        grepSearches = CachedMetricRatio(metrics.grepSearches)
        headOrTailPipes = CachedMetricRatio(metrics.headOrTailPipes)
        gitStatusPerCommit = CachedMetricRatio(metrics.gitStatusPerCommit)
        commandLength = metrics.commandLength.map(CachedMetricDistribution.init)
        inlinePython = CachedMetricRatio(metrics.inlinePython)
        inlineJavaScript = CachedMetricRatio(metrics.inlineJavaScript)
        savedScriptRuns = CachedMetricRatio(metrics.savedScriptRuns)
        inlineOutsideBusiestProject = CachedMetricRatio(metrics.inlineOutsideBusiestProject)
        inlinePythonPurposes = metrics.inlinePythonPurposes
        inlineScriptLines = metrics.inlineScriptLines.map(CachedMetricDistribution.init)
    }

    var metrics: ModelMetrics {
        ModelMetrics(
            provider: provider, model: model, responseCount: responseCount,
            outputSpeed: outputSpeed?.distribution, stepsPerTurn: stepsPerTurn?.distribution,
            thinkingTokens: thinkingTokens.ratio, parallelToolCallResponses: parallelToolCallResponses.ratio,
            shellCommandCount: shellCommandCount, shellCommandSuccess: shellCommandSuccess.ratio,
            grepSearches: grepSearches.ratio,
            headOrTailPipes: headOrTailPipes.ratio, gitStatusPerCommit: gitStatusPerCommit.ratio,
            commandLength: commandLength?.distribution, inlinePython: inlinePython.ratio,
            inlineJavaScript: inlineJavaScript.ratio, savedScriptRuns: savedScriptRuns.ratio,
            inlineOutsideBusiestProject: inlineOutsideBusiestProject.ratio,
            inlinePythonPurposes: inlinePythonPurposes, inlineScriptLines: inlineScriptLines?.distribution)
    }
}

private struct CachedModelMetricsReport: Codable {
    let models: [CachedModelMetrics]
    let firstResponseAt: Date?
    let lastResponseAt: Date?

    init(_ report: ModelMetricsReport) {
        models = report.models.map(CachedModelMetrics.init)
        firstResponseAt = report.firstResponseAt
        lastResponseAt = report.lastResponseAt
    }

    var report: ModelMetricsReport {
        ModelMetricsReport(models: models.map(\.metrics), firstResponseAt: firstResponseAt, lastResponseAt: lastResponseAt)
    }
}

extension HistoryDatabase {
    public func cachedModelMetrics() throws -> ModelMetricsReport? {
        try pool.read(ModelMetricsQuery.fetchCached)
    }

    public func modelMetrics(since: Date? = nil) async throws -> ModelMetricsReport {
        if let since {
            return try await pool.read { db in
                try ModelMetricsQuery.compute(db, since: since)
            }
        }
        let result = try await pool.read(ModelMetricsQuery.fetchWithGeneration)
        if result.needsCacheWrite, let generation = result.generation,
           let encoded = try? ModelMetricsQuery.encodeCache(result.report) {
            try? await pool.write { db in
                try ModelMetricsQuery.storeCache(encoded, generation: generation, in: db)
            }
        }
        return result.report
    }

    public func modelMetricsUpdates(since: Date? = nil) -> AsyncValueObservation<ModelMetricsReport> {
        let pool = self.pool
        return ValueObservation
            .tracking(region: Table(ModelResponse.databaseTableName), Table(ShellCommandRecord.databaseTableName)) { db in
                if let since {
                    return try ModelMetricsQuery.compute(db, since: since)
                }
                let result = try ModelMetricsQuery.fetchWithGeneration(db)
                if result.needsCacheWrite, let generation = result.generation,
                   let encoded = try? ModelMetricsQuery.encodeCache(result.report) {
                    pool.asyncWrite({ writeDB in
                        try ModelMetricsQuery.storeCache(encoded, generation: generation, in: writeDB)
                    }, completion: { _, _ in })
                }
                return result.report
            }
            .removeDuplicates()
            .values(in: pool, bufferingPolicy: .bufferingNewest(1))
    }
}
