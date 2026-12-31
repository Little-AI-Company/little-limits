import Foundation
import GRDB
import SQLite3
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

        var calendarCache = LocalCalendarCache(calendar: calendar)
        var providers = SmallStringInterner()
        var models = ProviderModelInterner()
        var sessions = SessionByteSet()
        var programs = ByteStringTable()

        var dayBuckets: [UInt64: DayTotals] = [:]
        var hourBuckets = Array(repeating: HourTotals(), count: 24)
        var programCounts: [Int] = []
        var programCountsByProvider: [[Int: Int]] = []

        var totalResponses = 0
        var totalOutputTokens = 0
        var totalThinkingTokens = 0
        var totalShellCommands = 0
        var succeededShellCommands = 0
        var knownSuccessShellCommands = 0
        var earliestTS: SQLiteFastDate.ParsedTimestamp?
        var latestTS: SQLiteFastDate.ParsedTimestamp?

        @inline(__always)
        func recordTimestamp(_ ts: SQLiteFastDate.ParsedTimestamp) {
            if let earliest = earliestTS {
                if ts.isEarlierThan(earliest) { earliestTS = ts }
            } else {
                earliestTS = ts
            }
            if let latest = latestTS {
                if ts.isLaterThan(latest) { latestTS = ts }
            } else {
                latestTS = ts
            }
        }

        do {
            var clauses: [String] = []
            var args: [any DatabaseValueConvertible] = []
            if let provider {
                clauses.append("provider = ?")
                args.append(provider)
            }
            if let since {
                clauses.append("completedAt >= ?")
                args.append(since)
            }
            let whereClause = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
            let statement = try db.makeStatement(sql: """
                SELECT provider, model, sessionID, completedAt, outputTokens, thinkingTokens
                FROM modelResponse
                \(whereClause)
                """)
            if !args.isEmpty { try statement.setArguments(StatementArguments(args)) }
            try withExtendedLifetime(statement) {
                let sqlite = statement.sqliteStatement
                defer { sqlite3_reset(sqlite) }

                while true {
                    let rc = sqlite3_step(sqlite)
                    if rc == SQLITE_DONE { break }
                    guard rc == SQLITE_ROW else {
                        throw DatabaseError(resultCode: ResultCode(rawValue: rc), message: db.lastErrorMessage)
                    }

                    guard let ts = SQLiteFastDate.parseTimestamp(sqlite, column: 3) else { continue }
                    let providerIdx = providers.index(sqlite: sqlite, column: 0)
                    let modelIdx = models.index(providerIdx: providerIdx, sqlite: sqlite, column: 1)

                    if let sessionPtr = sqlite3_column_text(sqlite, 2) {
                        let sessionLen = Int(sqlite3_column_bytes(sqlite, 2))
                        sessions.insert(providerIdx: providerIdx, ptr: sessionPtr, length: sessionLen)
                    } else {
                        sessions.insertEmpty(providerIdx: providerIdx)
                    }

                    let output = sqlite3_column_type(sqlite, 4) != SQLITE_NULL
                        ? max(0, Int(sqlite3_column_int64(sqlite, 4))) : 0
                    let thinking = sqlite3_column_type(sqlite, 5) != SQLITE_NULL
                        ? max(0, Int(sqlite3_column_int64(sqlite, 5))) : 0

                    let (dayIdx, hour) = calendarCache.dayAndHour(for: ts)

                    totalResponses += 1
                    totalOutputTokens += output
                    totalThinkingTokens += thinking
                    recordTimestamp(ts)

                    let packedKey = (UInt64(UInt32(bitPattern: dayIdx)) << 32) | UInt64(UInt32(bitPattern: modelIdx))
                    var totals = dayBuckets[packedKey] ?? DayTotals()
                    totals.responses += 1
                    totals.outputTokens += output
                    totals.thinkingTokens += thinking
                    dayBuckets[packedKey] = totals

                    if hour >= 0 && hour < 24 {
                        hourBuckets[hour].responses += 1
                        hourBuckets[hour].outputTokens += output
                    }
                }
            }
        }

        do {
            var clauses: [String] = []
            var args: [any DatabaseValueConvertible] = []
            if let provider {
                clauses.append("provider = ?")
                args.append(provider)
            }
            if let since {
                clauses.append("executedAt >= ?")
                args.append(since)
            }
            let whereClause = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
            let statement = try db.makeStatement(sql: """
                SELECT provider, model, sessionID, executedAt, succeeded, programSequence
                FROM shellCommand
                \(whereClause)
                """)
            if !args.isEmpty { try statement.setArguments(StatementArguments(args)) }
            try withExtendedLifetime(statement) {
                let sqlite = statement.sqliteStatement
                defer { sqlite3_reset(sqlite) }

                while true {
                    let rc = sqlite3_step(sqlite)
                    if rc == SQLITE_DONE { break }
                    guard rc == SQLITE_ROW else {
                        throw DatabaseError(resultCode: ResultCode(rawValue: rc), message: db.lastErrorMessage)
                    }

                    guard let ts = SQLiteFastDate.parseTimestamp(sqlite, column: 3) else { continue }
                    let providerIdx = providers.index(sqlite: sqlite, column: 0)
                    let modelIdx = models.index(providerIdx: providerIdx, sqlite: sqlite, column: 1)

                    if let sessionPtr = sqlite3_column_text(sqlite, 2) {
                        let sessionLen = Int(sqlite3_column_bytes(sqlite, 2))
                        sessions.insert(providerIdx: providerIdx, ptr: sessionPtr, length: sessionLen)
                    } else {
                        sessions.insertEmpty(providerIdx: providerIdx)
                    }

                    totalShellCommands += 1
                    if sqlite3_column_type(sqlite, 4) != SQLITE_NULL {
                        knownSuccessShellCommands += 1
                        if sqlite3_column_int64(sqlite, 4) != 0 {
                            succeededShellCommands += 1
                        }
                    }

                    let (dayIdx, hour) = calendarCache.dayAndHour(for: ts)
                    recordTimestamp(ts)

                    let packedKey = (UInt64(UInt32(bitPattern: dayIdx)) << 32) | UInt64(UInt32(bitPattern: modelIdx))
                    var totals = dayBuckets[packedKey] ?? DayTotals()
                    totals.shellCommands += 1
                    dayBuckets[packedKey] = totals

                    if hour >= 0 && hour < 24 {
                        hourBuckets[hour].shellCommands += 1
                    }

                    if let seqPtr = sqlite3_column_text(sqlite, 5) {
                        let seqLen = Int(sqlite3_column_bytes(sqlite, 5))
                        if let (pStart, pLen) = primaryProgramBytes(seqPtr, seqLen) {
                            let progIdx = programs.index(ptr: seqPtr.advanced(by: pStart), length: pLen)
                            if progIdx == programCounts.count {
                                programCounts.append(0)
                            }
                            programCounts[progIdx] += 1
                            while programCountsByProvider.count <= Int(providerIdx) {
                                programCountsByProvider.append([:])
                            }
                            programCountsByProvider[Int(providerIdx)][progIdx, default: 0] += 1
                        }
                    }
                }
            }
        }

        let priorResponses: Int?
        if let since {
            let span = now.timeIntervalSince(since)
            if span > 0 {
                let priorStart = since.addingTimeInterval(-span)
                var priorArgs: [any DatabaseValueConvertible] = []
                var priorSQL: String
                if let provider {
                    priorSQL = "SELECT COUNT(*) FROM modelResponse WHERE provider = ? AND completedAt >= ? AND completedAt < ?"
                    priorArgs = [provider, priorStart, since]
                } else {
                    priorSQL = "SELECT COUNT(*) FROM modelResponse WHERE completedAt >= ? AND completedAt < ?"
                    priorArgs = [priorStart, since]
                }
                priorResponses = try Int.fetchOne(db, sql: priorSQL, arguments: StatementArguments(priorArgs)) ?? 0
            } else {
                priorResponses = nil
            }
        } else {
            priorResponses = nil
        }

        let dayDates = calendarCache.dayDates
        let providerStrings = providers.strings
        let modelEntries = models.entries
        let sortedDaily = dayBuckets.map { packedKey, totals in
            let dayIdx = Int(Int32(bitPattern: UInt32(packedKey >> 32)))
            let modelIdx = Int(Int32(bitPattern: UInt32(truncatingIfNeeded: packedKey)))
            let entry = modelEntries[modelIdx]
            return ActivityDayBucket(
                date: dayDates[dayIdx],
                provider: providerStrings[Int(entry.providerIdx)],
                model: entry.model,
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

        let programStrings = programs.strings
        let topPrograms = programCounts.enumerated().map { idx, count in
            TopShellProgram(program: programStrings[idx], count: count)
        }.sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            return lhs.program < rhs.program
        }.prefix(8)

        var topByProvider: [String: [TopShellProgram]] = [:]
        for (pIdx, counts) in programCountsByProvider.enumerated() where !counts.isEmpty {
            let provName = providerStrings[pIdx]
            topByProvider[provName] = Array(counts.map { progIdx, count in
                TopShellProgram(program: programStrings[progIdx], count: count)
            }.sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.program < rhs.program
            }.prefix(8))
        }

        let summary = ActivitySummary(
            responses: totalResponses,
            priorResponses: priorResponses,
            outputTokens: totalOutputTokens,
            thinkingTokens: totalThinkingTokens,
            activeDays: dayDates.count,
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
            earliestDate: earliestTS.map { Date(timeIntervalSince1970: $0.timeIntervalSince1970) },
            latestDate: latestTS.map { Date(timeIntervalSince1970: $0.timeIntervalSince1970) })
    }

    @inline(__always)
    private static func isASCIIWhitespace(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x0B || b == 0x0C
    }

    private static func primaryProgramBytes(_ ptr: UnsafePointer<UInt8>, _ length: Int) -> (Int, Int)? {
        var start = 0
        var end = length
        while start < end && isASCIIWhitespace(ptr[start]) { start += 1 }
        while end > start && isASCIIWhitespace(ptr[end - 1]) { end -= 1 }
        guard start < end else { return nil }

        var pos = start
        while pos < end {
            var segEnd = end
            var nextPos = end
            var i = pos
            while i < end {
                let b = ptr[i]
                if b == 0x3B && i + 1 < end && ptr[i + 1] == 0x20 {
                    segEnd = i
                    nextPos = i + 2
                    break
                }
                if b == 0x20 && i + 2 < end {
                    let b1 = ptr[i + 1]
                    if b1 == 0x7C {
                        if ptr[i + 2] == 0x20 {
                            segEnd = i
                            nextPos = i + 3
                            break
                        }
                        if b1 == 0x7C && ptr[i + 2] == 0x7C && i + 3 < end && ptr[i + 3] == 0x20 {
                            segEnd = i
                            nextPos = i + 4
                            break
                        }
                    } else if b1 == 0x26 {
                        if ptr[i + 2] == 0x20 {
                            segEnd = i
                            nextPos = i + 3
                            break
                        }
                        if ptr[i + 2] == 0x26 && i + 3 < end && ptr[i + 3] == 0x20 {
                            segEnd = i
                            nextPos = i + 4
                            break
                        }
                    }
                }
                i += 1
            }

            var s = pos
            var e = segEnd
            while s < e && isASCIIWhitespace(ptr[s]) { s += 1 }
            while e > s && isASCIIWhitespace(ptr[e - 1]) { e -= 1 }

            var changed = true
            while changed {
                changed = false
                if e - s >= 10 && memcmp(ptr.advanced(by: e - 10), " <<heredoc", 10) == 0 {
                    e -= 10
                    while e > s && isASCIIWhitespace(ptr[e - 1]) { e -= 1 }
                    changed = true
                } else if e - s >= 10 && memcmp(ptr.advanced(by: e - 10), " <<<string", 10) == 0 {
                    e -= 10
                    while e > s && isASCIIWhitespace(ptr[e - 1]) { e -= 1 }
                    changed = true
                }
            }

            let len = e - s
            if len > 0 && !(len == 7 && memcmp(ptr.advanced(by: s), "<other>", 7) == 0) {
                return (s, len)
            }
            pos = nextPos
        }
        return nil
    }
}

private struct LocalCalendarCache {
    private struct SlotEntry {
        let hourStart: Int64
        let hourEnd: Int64
        let dayIndex: Int32
        let hour: Int
    }

    private let calendar: Calendar
    private var slots: [Int64: SlotEntry] = [:]
    private var dayIndexByEpoch: [Int64: Int32] = [:]
    var dayDates: [Date] = []
    private var lastHourStart: Int64 = Int64.max
    private var lastHourEnd: Int64 = Int64.min
    private var lastDayIndex: Int32 = 0
    private var lastHour: Int = 0

    init(calendar: Calendar) {
        self.calendar = calendar
    }

    @inline(__always)
    mutating func dayAndHour(for ts: SQLiteFastDate.ParsedTimestamp) -> (Int32, Int) {
        let sec = ts.fraction < 0 ? ts.wholeSeconds - 1 : ts.wholeSeconds
        if sec >= lastHourStart && sec < lastHourEnd {
            return (lastDayIndex, lastHour)
        }
        let slot = sec >= 0 ? sec / 900 : (sec - 899) / 900
        if let entry = slots[slot] {
            lastHourStart = entry.hourStart
            lastHourEnd = entry.hourEnd
            lastDayIndex = entry.dayIndex
            lastHour = entry.hour
            return (entry.dayIndex, entry.hour)
        }
        return resolveSlow(sec: sec, slot: slot)
    }

    private mutating func resolveSlow(sec: Int64, slot: Int64) -> (Int32, Int) {
        let date = Date(timeIntervalSince1970: Double(sec))
        let dayStart = calendar.startOfDay(for: date)
        let hour = calendar.component(.hour, from: date)
        let dayEpoch = Int64(dayStart.timeIntervalSince1970.rounded())
        let dayIndex: Int32
        if let existing = dayIndexByEpoch[dayEpoch] {
            dayIndex = existing
        } else {
            dayIndex = Int32(dayDates.count)
            dayIndexByEpoch[dayEpoch] = dayIndex
            dayDates.append(dayStart)
        }
        let slotStart = slot * 900
        let slotEnd = slotStart + 900
        let startDate = Date(timeIntervalSince1970: Double(slotStart))
        let endDate = Date(timeIntervalSince1970: Double(slotEnd - 1))
        if calendar.component(.hour, from: startDate) == hour,
           calendar.component(.hour, from: endDate) == hour,
           Int64(calendar.startOfDay(for: startDate).timeIntervalSince1970.rounded()) == dayEpoch,
           Int64(calendar.startOfDay(for: endDate).timeIntervalSince1970.rounded()) == dayEpoch {
            slots[slot] = SlotEntry(hourStart: slotStart, hourEnd: slotEnd, dayIndex: dayIndex, hour: hour)
            lastHourStart = slotStart
            lastHourEnd = slotEnd
            lastDayIndex = dayIndex
            lastHour = hour
        }
        return (dayIndex, hour)
    }
}

private struct SmallStringInterner {
    var strings: [String] = []
    private var bytesList: [[UInt8]] = []
    private var lastIndex: Int32 = -1

    mutating func index(sqlite: SQLiteStatement, column: Int32) -> Int32 {
        guard let ptr = sqlite3_column_text(sqlite, column) else {
            return emptyIndex()
        }
        let len = Int(sqlite3_column_bytes(sqlite, column))
        if lastIndex >= 0, equalsBytes(ptr, len, bytesList[Int(lastIndex)]) {
            return lastIndex
        }
        for i in bytesList.indices where equalsBytes(ptr, len, bytesList[i]) {
            lastIndex = Int32(i)
            return Int32(i)
        }
        let bytes = Array(UnsafeBufferPointer(start: ptr, count: len))
        let idx = Int32(strings.count)
        bytesList.append(bytes)
        strings.append(String(decoding: bytes, as: UTF8.self))
        lastIndex = idx
        return idx
    }

    private mutating func emptyIndex() -> Int32 {
        for i in bytesList.indices where bytesList[i].isEmpty {
            lastIndex = Int32(i)
            return Int32(i)
        }
        let idx = Int32(strings.count)
        bytesList.append([])
        strings.append("")
        lastIndex = idx
        return idx
    }

    @inline(__always)
    private func equalsBytes(_ ptr: UnsafePointer<UInt8>, _ len: Int, _ buf: [UInt8]) -> Bool {
        guard len == buf.count else { return false }
        if len == 0 { return true }
        return buf.withUnsafeBufferPointer { memcmp(ptr, $0.baseAddress!, len) == 0 }
    }
}

private struct ProviderModelInterner {
    struct Entry {
        let providerIdx: Int32
        let model: String
        let modelBytes: [UInt8]
    }

    var entries: [Entry] = []
    private var lastIndex: Int32 = -1

    mutating func index(providerIdx: Int32, sqlite: SQLiteStatement, column: Int32) -> Int32 {
        guard let ptr = sqlite3_column_text(sqlite, column) else {
            for i in entries.indices where entries[i].providerIdx == providerIdx && entries[i].modelBytes.isEmpty {
                lastIndex = Int32(i)
                return Int32(i)
            }
            let idx = Int32(entries.count)
            entries.append(Entry(providerIdx: providerIdx, model: "", modelBytes: []))
            lastIndex = idx
            return idx
        }
        let len = Int(sqlite3_column_bytes(sqlite, column))
        if lastIndex >= 0 {
            let last = entries[Int(lastIndex)]
            if last.providerIdx == providerIdx && equalsBytes(ptr, len, last.modelBytes) {
                return lastIndex
            }
        }
        for i in entries.indices where entries[i].providerIdx == providerIdx && equalsBytes(ptr, len, entries[i].modelBytes) {
            lastIndex = Int32(i)
            return Int32(i)
        }
        let bytes = Array(UnsafeBufferPointer(start: ptr, count: len))
        let idx = Int32(entries.count)
        entries.append(Entry(providerIdx: providerIdx, model: String(decoding: bytes, as: UTF8.self), modelBytes: bytes))
        lastIndex = idx
        return idx
    }

    @inline(__always)
    private func equalsBytes(_ ptr: UnsafePointer<UInt8>, _ len: Int, _ buf: [UInt8]) -> Bool {
        guard len == buf.count else { return false }
        if len == 0 { return true }
        return buf.withUnsafeBufferPointer { memcmp(ptr, $0.baseAddress!, len) == 0 }
    }
}

private struct SessionByteSet {
    private struct Slot {
        var hash: UInt64 = 0
        var providerIdx: Int32 = -1
        var offset: Int32 = 0
        var length: Int32 = 0
    }

    private var arena: [UInt8] = []
    private var slots: [Slot] = Array(repeating: Slot(), count: 1024)
    private var mask: Int = 1023
    private(set) var count: Int = 0
    private var lastProvider: Int32 = -1
    private var lastBytes: [UInt8] = []
    private var hasLast = false

    mutating func insert(providerIdx: Int32, ptr: UnsafePointer<UInt8>, length: Int) {
        if hasLast && lastProvider == providerIdx && lastBytes.count == length {
            if length == 0 || lastBytes.withUnsafeBufferPointer({ memcmp(ptr, $0.baseAddress!, length) == 0 }) {
                return
            }
        }
        lastProvider = providerIdx
        lastBytes.removeAll(keepingCapacity: true)
        lastBytes.append(contentsOf: UnsafeBufferPointer(start: ptr, count: length))
        hasLast = true

        var hash: UInt64 = 0xcbf2_9ce4_8422_2325 ^ UInt64(bitPattern: Int64(providerIdx))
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
            if slot.providerIdx < 0 {
                let offset = Int32(arena.count)
                arena.append(contentsOf: UnsafeBufferPointer(start: ptr, count: length))
                slots[idx] = Slot(hash: hash, providerIdx: providerIdx, offset: offset, length: Int32(length))
                count += 1
                return
            }
            if slot.hash == hash && slot.providerIdx == providerIdx && Int(slot.length) == length {
                let matches = length == 0 || arena.withUnsafeBufferPointer { buf in
                    memcmp(ptr, buf.baseAddress!.advanced(by: Int(slot.offset)), length) == 0
                }
                if matches { return }
            }
            idx = (idx + 1) & mask
        }
    }

    mutating func insertEmpty(providerIdx: Int32) {
        var dummy: UInt8 = 0
        withUnsafePointer(to: &dummy) { ptr in
            insert(providerIdx: providerIdx, ptr: ptr, length: 0)
        }
    }

    private mutating func rehash() {
        let newCap = slots.count * 2
        let newMask = newCap - 1
        var newSlots = Array(repeating: Slot(), count: newCap)
        for slot in slots where slot.providerIdx >= 0 {
            var idx = Int(truncatingIfNeeded: slot.hash) & newMask
            while newSlots[idx].providerIdx >= 0 { idx = (idx + 1) & newMask }
            newSlots[idx] = slot
        }
        slots = newSlots
        mask = newMask
    }
}

private struct ByteStringTable {
    private struct Slot {
        var hash: UInt64 = 0
        var valueIndex: Int32 = -1
        var offset: Int32 = 0
        var length: Int32 = 0
    }

    var strings: [String] = []
    private var arena: [UInt8] = []
    private var slots: [Slot] = Array(repeating: Slot(), count: 256)
    private var mask: Int = 255
    private var count: Int = 0

    mutating func index(ptr: UnsafePointer<UInt8>, length: Int) -> Int {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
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
                let offset = Int32(arena.count)
                let buf = UnsafeBufferPointer(start: ptr, count: length)
                arena.append(contentsOf: buf)
                let valueIndex = Int32(strings.count)
                strings.append(String(decoding: buf, as: UTF8.self))
                slots[idx] = Slot(hash: hash, valueIndex: valueIndex, offset: offset, length: Int32(length))
                count += 1
                return Int(valueIndex)
            }
            if slot.hash == hash && Int(slot.length) == length {
                let matches = length == 0 || arena.withUnsafeBufferPointer { buf in
                    memcmp(ptr, buf.baseAddress!.advanced(by: Int(slot.offset)), length) == 0
                }
                if matches { return Int(slot.valueIndex) }
            }
            idx = (idx + 1) & mask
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
