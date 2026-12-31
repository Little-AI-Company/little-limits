import Foundation
import GRDB
import SQLite3
import UsageHistory

public struct CodexAccountLink: Sendable, Hashable {
    public let accountID: UUID
    public let providerAccountID: String

    public init(accountID: UUID, providerAccountID: String) {
        self.accountID = accountID
        self.providerAccountID = providerAccountID
    }
}

public struct LogIngestionSummary: Sendable, Equatable {
    public var filesRead = 0
    public var filesUnchanged = 0
    public var filesFailed = 0
    public var responses = 0
    public var commands = 0
    public var quotaReadingsMatched = 0
    public var quotaReadingsUnmatched = 0
    public var quotaReadingsAdded = 0
    public var lastFailure: String?

    public init() {}
}

public actor LogIngestor {
    private let database: HistoryDatabase
    private let claudeProjects: URL
    private let codexDirectories: [URL]
    private let antigravityBrainDirectories: [URL]

    public init(database: HistoryDatabase, homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.database = database
        claudeProjects = homeDirectory.appendingPathComponent(".claude/projects", isDirectory: true)
        codexDirectories = ["sessions", "archived_sessions"].map {
            homeDirectory.appendingPathComponent(".codex", isDirectory: true).appendingPathComponent($0, isDirectory: true)
        }
        antigravityBrainDirectories = [".gemini/antigravity-cli/brain", ".gemini/antigravity/brain"].map {
            homeDirectory.appendingPathComponent($0, isDirectory: true)
        }
    }

    public func ingest(codexAccounts: [CodexAccountLink], includeGoogle: Bool = false,
                       googleAppDataDirectories: [URL] = []) async -> LogIngestionSummary {
        var summary = LogIngestionSummary()
        let accountsByProviderID = Dictionary(grouping: codexAccounts, by: \.providerAccountID)
            .compactMapValues { $0.count == 1 ? $0[0].accountID : nil }
        let positions: [String: SourceFilePosition]
        let newLinks: [CodexAccountLink]
        let completedClassifierVersion: Int?
        let hasCommands: Bool
        do {
            newLinks = try readCodexLinksToApply(codexAccounts.filter { accountsByProviderID[$0.providerAccountID] != nil })
            (positions, completedClassifierVersion, hasCommands) = try await database.pool.read { db in
                (Dictionary(uniqueKeysWithValues: try SourceFilePosition.fetchAll(db).map { ($0.path, $0) }),
                 try Int.fetchOne(db, sql: "SELECT version FROM completedClassifierVersion"),
                 try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM shellCommand)") ?? false)
            }
        } catch {
            summary.filesFailed += 1
            summary.lastFailure = error.localizedDescription
            return summary
        }

        let salt = database.projectKeySalt
        let (claudeFiles, unreadableClaude) = Self.logFiles(in: [claudeProjects], suffixes: [".jsonl"], salt: salt)
        let (unsortedCodexFiles, unreadableCodex) = Self.logFiles(in: codexDirectories,
                                                                   suffixes: [".jsonl", ".jsonl.zst"], salt: salt)
        let codexFiles = unsortedCodexFiles.sorted { $0.url.lastPathComponent < $1.url.lastPathComponent }
        let (antigravityFiles, unreadableAntigravity): ([LogFile], Int)
        if includeGoogle {
            var seen = Set<String>()
            var brainDirectories: [URL] = []
            for directory in antigravityBrainDirectories + googleAppDataDirectories.map({
                $0.appendingPathComponent("brain", isDirectory: true)
            }) {
                let standardized = directory.standardizedFileURL.resolvingSymlinksInPath()
                if seen.insert(standardized.path).inserted {
                    brainDirectories.append(standardized)
                }
            }
            (antigravityFiles, unreadableAntigravity) = Self.antigravityTranscriptFiles(in: brainDirectories, salt: salt)
        } else {
            antigravityFiles = []
            unreadableAntigravity = 0
        }
        summary.filesFailed += unreadableClaude + unreadableCodex + unreadableAntigravity
        let appliedVersion = completedClassifierVersion ?? (hasCommands ? 0 : CommandClassifier.version)
        let reclassifies = appliedVersion < CommandClassifier.version
        let codexRereads = reclassifies || !newLinks.isEmpty

        var jobs: [ParseJob] = []
        jobs.reserveCapacity(claudeFiles.count + codexFiles.count + antigravityFiles.count)

        func enqueue(_ files: [LogFile], kind: ParserKind, forceReread: Bool) {
            for file in files {
                let position = forceReread ? nil : positions[file.positionKey]
                let start: Int64
                if let position {
                    if file.isUnchanged(since: position) {
                        summary.filesUnchanged += 1
                        continue
                    }
                    start = file.isDifferentFile(from: position) ? 0 : position.byteOffset
                } else {
                    start = 0
                }
                jobs.append(ParseJob(kind: kind, file: file, startOffset: start))
            }
        }

        enqueue(claudeFiles, kind: .claude, forceReread: reclassifies)
        enqueue(codexFiles, kind: .codex, forceReread: codexRereads)
        enqueue(antigravityFiles, kind: .antigravity, forceReread: reclassifies)

        var everyCodexLogRead = unreadableCodex == 0
        let maxWorkers = max(2, min(ProcessInfo.processInfo.activeProcessorCount, 8))
        let batchFileLimit = 32
        let batchByteLimit: Int64 = 128 * 1024 * 1024

        var cursor = 0
        while cursor < jobs.count {
            var batchEnd = cursor
            var batchBytes: Int64 = 0
            while batchEnd < jobs.count && (batchEnd - cursor) < batchFileLimit {
                let nextSize = jobs[batchEnd].file.size
                if batchEnd > cursor && batchBytes + nextSize > batchByteLimit { break }
                batchBytes += nextSize
                batchEnd += 1
            }
            let batch = Array(jobs[cursor..<batchEnd])
            cursor = batchEnd

            let outcomes = await Self.parseBatch(batch, salt: salt, accounts: accountsByProviderID,
                                                 maxWorkers: maxWorkers)
            await commitBatch(outcomes, everyCodexLogRead: &everyCodexLogRead, summary: &summary)
        }

        let discovered = Set((claudeFiles + codexFiles + antigravityFiles).map(\.positionKey))
        let missing = positions.keys.filter { !discovered.contains($0) }
        if summary.filesFailed == 0, completedClassifierVersion != CommandClassifier.version {
            do {
                try await database.pool.write { db in
                    _ = try SourceFilePosition.deleteAll(db, keys: missing)
                    try db.execute(sql: "DELETE FROM completedClassifierVersion")
                    try db.execute(sql: "INSERT INTO completedClassifierVersion (version) VALUES (?)",
                                   arguments: [CommandClassifier.version])
                }
            } catch {
                summary.lastFailure = error.localizedDescription
            }
        }
        if !newLinks.isEmpty, everyCodexLogRead {
            do {
                try await database.pool.write { db in
                    _ = try SourceFilePosition.deleteAll(db, keys: missing)
                    for link in newLinks {
                        try db.execute(sql: "INSERT OR IGNORE INTO codexBackfillAccount VALUES (?, ?)",
                                       arguments: [link.accountID, link.providerAccountID])
                    }
                }
            } catch {
                summary.lastFailure = error.localizedDescription
            }
        }
        return summary
    }

    private func readCodexLinksToApply(_ links: [CodexAccountLink]) throws -> [CodexAccountLink] {
        let applied = try database.pool.read { db in
            try Row.fetchAll(db, sql: "SELECT accountID, providerAccountID FROM codexBackfillAccount").map {
                CodexAccountLink(accountID: $0["accountID"], providerAccountID: $0["providerAccountID"])
            }
        }
        return links.filter { !applied.contains($0) }
    }

    private static func parseBatch(_ batch: [ParseJob], salt: [UInt8], accounts: [String: UUID],
                                   maxWorkers: Int) async -> [ParseOutcome] {
        if batch.count == 1 {
            return [parseJob(batch[0], salt: salt, accounts: accounts)]
        }
        var results = Array<ParseOutcome?>(repeating: nil, count: batch.count)
        let workerCount = min(maxWorkers, batch.count)
        await withTaskGroup(of: (Int, ParseOutcome).self) { group in
            var nextIndex = 0
            for _ in 0..<workerCount {
                let idx = nextIndex
                nextIndex += 1
                let job = batch[idx]
                group.addTask {
                    (idx, parseJob(job, salt: salt, accounts: accounts))
                }
            }
            for await (idx, outcome) in group {
                results[idx] = outcome
                if nextIndex < batch.count {
                    let next = nextIndex
                    nextIndex += 1
                    let job = batch[next]
                    group.addTask {
                        (next, parseJob(job, salt: salt, accounts: accounts))
                    }
                }
            }
        }
        return results.compactMap { $0 }
    }

    private static func parseJob(_ job: ParseJob, salt: [UInt8], accounts: [String: UUID]) -> ParseOutcome {
        do {
            let output: LogParseOutput
            switch job.kind {
            case .claude:
                output = try parseFile(job.file, startOffset: job.startOffset, salt: salt, as: ClaudeLogParser.self)
            case .codex:
                output = try parseFile(job.file, startOffset: job.startOffset, salt: salt, as: CodexLogParser.self)
            case .antigravity:
                output = try parseFile(job.file, startOffset: job.startOffset, salt: salt, as: AntigravityLogParser.self)
            }
            let commands = output.commands.map {
                ShellCommandRecord(event: $0, classification: CommandClassifier.classify($0.command),
                                   classifierVersion: CommandClassifier.version)
            }
            var readings: [QuotaReading] = []
            readings.reserveCapacity(output.quotaReadings.count)
            var matched = 0
            var unmatched = 0
            for reading in output.quotaReadings {
                guard let accountID = accounts[reading.providerAccountID] else {
                    unmatched += 1
                    continue
                }
                matched += 1
                readings.append(QuotaReading(provider: .codex, accountID: accountID, windowID: reading.windowID,
                                             usedPercent: reading.usedPercent, resetsAt: reading.resetsAt,
                                             windowDurationMinutes: reading.windowDurationMinutes,
                                             observedAt: reading.observedAt, source: .codexLogBackfill))
            }
            let newPosition = SourceFilePosition(path: job.file.positionKey,
                                                 byteOffset: max(output.resumeByteOffset, job.startOffset),
                                                 fileSize: job.file.size, modifiedAt: job.file.modifiedAt)
            return .success(ParsedFileBatch(
                kind: job.kind, responses: output.responses, commands: commands, readings: readings,
                matchedReadings: matched, unmatchedReadings: unmatched, position: newPosition))
        } catch {
            return .failure(kind: job.kind, message: error.localizedDescription)
        }
    }

    private static func parseFile<Parser: HistoryLogParser>(_ file: LogFile, startOffset: Int64, salt: [UInt8],
                                                            as parserType: Parser.Type) throws -> LogParseOutput {
        var parser = Parser(filePath: file.url.path, projectKeySalt: salt)
        if Parser.needsFirstLine, startOffset > 0, let first = try LogLineReader(path: file.url.path).nextLine() {
            parser.consume(line: first.data, at: first.byteOffset)
        }
        let reader = try LogLineReader(path: file.url.path, startOffset: startOffset)
        try reader.forEachLine { bytes, offset in
            parser.consume(line: bytes, at: offset)
        }
        return parser.finish()
    }

    private func commitBatch(_ outcomes: [ParseOutcome], everyCodexLogRead: inout Bool,
                             summary: inout LogIngestionSummary) async {
        var successes: [ParsedFileBatch] = []
        successes.reserveCapacity(outcomes.count)
        for outcome in outcomes {
            switch outcome {
            case .success(let batch):
                successes.append(batch)
            case .failure(let kind, let message):
                summary.filesFailed += 1
                summary.lastFailure = message
                if kind == .codex { everyCodexLogRead = false }
            }
        }
        guard !successes.isEmpty else { return }
        let batchesToWrite = successes

        do {
            let added = try await database.pool.write { db -> Int in
                try Self.writeBatches(batchesToWrite, db)
            }
            for batch in batchesToWrite {
                summary.filesRead += 1
                summary.responses += batch.responses.count
                summary.commands += batch.commands.count
                summary.quotaReadingsMatched += batch.matchedReadings
                summary.quotaReadingsUnmatched += batch.unmatchedReadings
            }
            summary.quotaReadingsAdded += added
        } catch {
            for batch in batchesToWrite {
                do {
                    let added = try await database.pool.write { db -> Int in
                        try Self.writeBatches([batch], db)
                    }
                    summary.filesRead += 1
                    summary.responses += batch.responses.count
                    summary.commands += batch.commands.count
                    summary.quotaReadingsMatched += batch.matchedReadings
                    summary.quotaReadingsUnmatched += batch.unmatchedReadings
                    summary.quotaReadingsAdded += added
                } catch {
                    summary.filesFailed += 1
                    summary.lastFailure = error.localizedDescription
                    if batch.kind == .codex { everyCodexLogRead = false }
                }
            }
        }
    }

    private static func writeBatches(_ batches: [ParsedFileBatch], _ db: Database) throws -> Int {
        let responseStatement = try db.makeStatement(sql: """
            INSERT OR REPLACE INTO modelResponse (
                provider, responseID, sessionID, turnID, model, projectKey,
                requestedAt, completedAt, outputTokens, thinkingTokens,
                toolCallCount, hasParallelToolCalls
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """)
        let commandStatement = try db.makeStatement(sql: """
            INSERT OR REPLACE INTO shellCommand (
                provider, commandID, responseID, sessionID, model, projectKey,
                executedAt, succeeded, characterCount, lineCount, searchProgram,
                pipesIntoHeadOrTail, runsGitStatus, runsGitCommit, inlineInterpreter,
                runsSavedScript, inlineScriptPurpose, inlineScriptLineCount,
                programSequence, classifierVersion
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """)
        let positionStatement = try db.makeStatement(sql: """
            INSERT OR REPLACE INTO sourceFilePosition (path, byteOffset, fileSize, modifiedAt)
            VALUES (?, ?, ?, ?)
            """)

        var allReadings: [QuotaReading] = []

        try withExtendedLifetime((responseStatement, commandStatement, positionStatement)) {
            let responseSQLite = responseStatement.sqliteStatement
            let commandSQLite = commandStatement.sqliteStatement
            let positionSQLite = positionStatement.sqliteStatement

            for batch in batches {
                for response in batch.responses {
                    SQLiteFastDate.bindText(response.provider.rawValue, to: responseSQLite, column: 1)
                    SQLiteFastDate.bindText(response.responseID, to: responseSQLite, column: 2)
                    SQLiteFastDate.bindText(response.sessionID, to: responseSQLite, column: 3)
                    SQLiteFastDate.bindText(response.turnID, to: responseSQLite, column: 4)
                    SQLiteFastDate.bindText(response.model, to: responseSQLite, column: 5)
                    SQLiteFastDate.bindOptionalText(response.projectKey, to: responseSQLite, column: 6)
                    SQLiteFastDate.bindOptionalDate(response.requestedAt, to: responseSQLite, column: 7)
                    SQLiteFastDate.bindDate(response.completedAt, to: responseSQLite, column: 8)
                    SQLiteFastDate.bindOptionalInt(response.outputTokens, to: responseSQLite, column: 9)
                    SQLiteFastDate.bindOptionalInt(response.thinkingTokens, to: responseSQLite, column: 10)
                    sqlite3_bind_int64(responseSQLite, 11, Int64(response.toolCallCount))
                    sqlite3_bind_int64(responseSQLite, 12, response.hasParallelToolCalls ? 1 : 0)
                    let rc = sqlite3_step(responseSQLite)
                    sqlite3_reset(responseSQLite)
                    guard rc == SQLITE_DONE else {
                        throw DatabaseError(resultCode: ResultCode(rawValue: rc), message: db.lastErrorMessage)
                    }
                }
                for command in batch.commands {
                    SQLiteFastDate.bindText(command.provider.rawValue, to: commandSQLite, column: 1)
                    SQLiteFastDate.bindText(command.commandID, to: commandSQLite, column: 2)
                    SQLiteFastDate.bindText(command.responseID, to: commandSQLite, column: 3)
                    SQLiteFastDate.bindText(command.sessionID, to: commandSQLite, column: 4)
                    SQLiteFastDate.bindText(command.model, to: commandSQLite, column: 5)
                    SQLiteFastDate.bindOptionalText(command.projectKey, to: commandSQLite, column: 6)
                    SQLiteFastDate.bindDate(command.executedAt, to: commandSQLite, column: 7)
                    SQLiteFastDate.bindOptionalBool(command.succeeded, to: commandSQLite, column: 8)
                    sqlite3_bind_int64(commandSQLite, 9, Int64(command.characterCount))
                    sqlite3_bind_int64(commandSQLite, 10, Int64(command.lineCount))
                    SQLiteFastDate.bindText(command.searchProgram.rawValue, to: commandSQLite, column: 11)
                    sqlite3_bind_int64(commandSQLite, 12, command.pipesIntoHeadOrTail ? 1 : 0)
                    sqlite3_bind_int64(commandSQLite, 13, command.runsGitStatus ? 1 : 0)
                    sqlite3_bind_int64(commandSQLite, 14, command.runsGitCommit ? 1 : 0)
                    SQLiteFastDate.bindText(command.inlineInterpreter.rawValue, to: commandSQLite, column: 15)
                    sqlite3_bind_int64(commandSQLite, 16, command.runsSavedScript ? 1 : 0)
                    SQLiteFastDate.bindOptionalText(command.inlineScriptPurpose?.rawValue, to: commandSQLite, column: 17)
                    SQLiteFastDate.bindOptionalInt(command.inlineScriptLineCount, to: commandSQLite, column: 18)
                    SQLiteFastDate.bindText(command.programSequence, to: commandSQLite, column: 19)
                    sqlite3_bind_int64(commandSQLite, 20, Int64(command.classifierVersion))
                    let rc = sqlite3_step(commandSQLite)
                    sqlite3_reset(commandSQLite)
                    guard rc == SQLITE_DONE else {
                        throw DatabaseError(resultCode: ResultCode(rawValue: rc), message: db.lastErrorMessage)
                    }
                }
                if !batch.readings.isEmpty {
                    allReadings.append(contentsOf: batch.readings)
                }
                SQLiteFastDate.bindText(batch.position.path, to: positionSQLite, column: 1)
                sqlite3_bind_int64(positionSQLite, 2, batch.position.byteOffset)
                sqlite3_bind_int64(positionSQLite, 3, batch.position.fileSize)
                SQLiteFastDate.bindDate(batch.position.modifiedAt, to: positionSQLite, column: 4)
                let rc = sqlite3_step(positionSQLite)
                sqlite3_reset(positionSQLite)
                guard rc == SQLITE_DONE else {
                    throw DatabaseError(resultCode: ResultCode(rawValue: rc), message: db.lastErrorMessage)
                }
            }
        }

        return try insertChangedReadings(allReadings, db)
    }

    private static func insertChangedReadings(_ readings: [QuotaReading], _ db: Database) throws -> Int {
        guard !readings.isEmpty else { return 0 }
        struct WindowKey: Hashable {
            let accountID: UUID
            let windowID: String
        }
        var grouped: [WindowKey: [QuotaReading]] = [:]
        var keyOrder: [WindowKey] = []
        for reading in readings {
            let key = WindowKey(accountID: reading.accountID, windowID: reading.windowID)
            if grouped[key] == nil { keyOrder.append(key) }
            grouped[key, default: []].append(reading)
        }

        let insertStatement = try db.makeStatement(sql: """
            INSERT OR IGNORE INTO quotaReading (
                provider, accountID, windowID, usedPercent, resetsAt,
                windowDurationMinutes, observedAt, source
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """)
        return try withExtendedLifetime(insertStatement) {
            let insertSQLite = insertStatement.sqliteStatement

            func insertReading(_ reading: QuotaReading) throws -> Int {
                SQLiteFastDate.bindText(reading.provider.rawValue, to: insertSQLite, column: 1)
                SQLiteFastDate.bindUUID(reading.accountID, to: insertSQLite, column: 2)
                SQLiteFastDate.bindText(reading.windowID, to: insertSQLite, column: 3)
                sqlite3_bind_double(insertSQLite, 4, reading.usedPercent)
                SQLiteFastDate.bindOptionalDate(reading.resetsAt, to: insertSQLite, column: 5)
                SQLiteFastDate.bindOptionalInt(reading.windowDurationMinutes, to: insertSQLite, column: 6)
                SQLiteFastDate.bindDate(reading.observedAt, to: insertSQLite, column: 7)
                SQLiteFastDate.bindText(reading.source.rawValue, to: insertSQLite, column: 8)
                let rc = sqlite3_step(insertSQLite)
                sqlite3_reset(insertSQLite)
                guard rc == SQLITE_DONE else {
                    throw DatabaseError(resultCode: ResultCode(rawValue: rc), message: db.lastErrorMessage)
                }
                return db.changesCount
            }

            var added = 0
            for key in keyOrder {
                guard let group = grouped[key], !group.isEmpty else { continue }
                let window = QuotaReading.filter(Column("accountID") == key.accountID
                                                 && Column("windowID") == key.windowID
                                                 && Column("source") == QuotaReadingSource.codexLogBackfill.rawValue)
                let latestExisting = try window.order(Column("observedAt").desc).fetchOne(db)
                let minBatchDate = group.map(\.observedAt).min()!

                if latestExisting == nil || minBatchDate > latestExisting!.observedAt {
                    let sorted = group.sorted { $0.observedAt < $1.observedAt }
                    var previous = latestExisting
                    for reading in sorted {
                        if let previous, hasSameQuota(previous, reading) { continue }
                        let inserted = try insertReading(reading)
                        added += inserted
                        if inserted > 0 || previous == nil {
                            previous = reading
                        }
                    }
                } else {
                    for reading in group {
                        let earlier = try window.filter(Column("observedAt") < reading.observedAt)
                            .order(Column("observedAt").desc).fetchOne(db)
                        if let earlier, hasSameQuota(earlier, reading) { continue }
                        added += try insertReading(reading)
                        let later = try window.filter(Column("observedAt") > reading.observedAt)
                            .order(Column("observedAt")).fetchOne(db)
                        if let later, hasSameQuota(later, reading) {
                            try later.delete(db)
                            added -= 1
                        }
                    }
                }
            }
            return added
        }
    }

    private static func hasSameQuota(_ first: QuotaReading, _ second: QuotaReading) -> Bool {
        guard first.usedPercent == second.usedPercent else { return false }
        switch (first.resetsAt, second.resetsAt) {
        case (nil, nil): return true
        case let (firstReset?, secondReset?): return abs(firstReset.timeIntervalSince(secondReset)) < 60
        default: return false
        }
    }

    private static func logFiles(in directories: [URL], suffixes: [String],
                                 salt: [UInt8]) -> (files: [LogFile], unreadable: Int) {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let keySet = Set(keys)
        var files: [LogFile] = []
        var unreadable = 0
        for directory in directories where FileManager.default.fileExists(atPath: directory.path) {
            guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys,
                                                                  errorHandler: { _, _ in unreadable += 1; return true })
            else { unreadable += 1; continue }
            for case let url as URL in enumerator where suffixes.contains(where: url.lastPathComponent.hasSuffix) {
                guard let values = try? url.resourceValues(forKeys: keySet) else { unreadable += 1; continue }
                guard values.isRegularFile == true, let size = values.fileSize,
                      let modifiedAt = values.contentModificationDate else { continue }
                files.append(LogFile(url: url, positionKey: ProjectKey.make(workingDirectory: url.path, salt: salt),
                                     size: Int64(size), modifiedAt: modifiedAt))
            }
        }
        return (files, unreadable)
    }

    private static func antigravityTranscriptFiles(in brainDirectories: [URL],
                                                   salt: [UInt8]) -> (files: [LogFile], unreadable: Int) {
        let fileKeys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let fileKeySet = Set(fileKeys)
        let dirKeySet: Set<URLResourceKey> = [.isDirectoryKey]
        var files: [LogFile] = []
        var unreadable = 0
        for brain in brainDirectories where FileManager.default.fileExists(atPath: brain.path) {
            guard let conversations = try? FileManager.default.contentsOfDirectory(
                at: brain, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
                unreadable += 1
                continue
            }
            for conversation in conversations {
                guard (try? conversation.resourceValues(forKeys: dirKeySet).isDirectory) == true else { continue }
                let logs = conversation.appendingPathComponent(".system_generated/logs", isDirectory: true)
                let full = logs.appendingPathComponent("transcript_full.jsonl")
                let compact = logs.appendingPathComponent("transcript.jsonl")
                let chosen: URL
                if FileManager.default.fileExists(atPath: full.path) {
                    chosen = full
                } else if FileManager.default.fileExists(atPath: compact.path) {
                    chosen = compact
                } else {
                    continue
                }
                guard let values = try? chosen.resourceValues(forKeys: fileKeySet) else {
                    unreadable += 1
                    continue
                }
                guard values.isRegularFile == true, let size = values.fileSize,
                      let modifiedAt = values.contentModificationDate else { continue }
                files.append(LogFile(url: chosen,
                                     positionKey: ProjectKey.make(workingDirectory: chosen.path, salt: salt),
                                     size: Int64(size), modifiedAt: modifiedAt))
            }
        }
        return (files, unreadable)
    }
}

private enum ParserKind: Sendable {
    case claude
    case codex
    case antigravity
}

private struct ParseJob: Sendable {
    let kind: ParserKind
    let file: LogFile
    let startOffset: Int64
}

private struct ParsedFileBatch: Sendable {
    let kind: ParserKind
    let responses: [ModelResponse]
    let commands: [ShellCommandRecord]
    let readings: [QuotaReading]
    let matchedReadings: Int
    let unmatchedReadings: Int
    let position: SourceFilePosition
}

private enum ParseOutcome: Sendable {
    case success(ParsedFileBatch)
    case failure(kind: ParserKind, message: String)
}

private struct LogFile: Sendable {
    let url: URL
    let positionKey: String
    let size: Int64
    let modifiedAt: Date

    func isUnchanged(since position: SourceFilePosition) -> Bool {
        size == position.fileSize
            && abs(modificationChange(since: position)) < SourceFilePosition.modificationTimePrecision
    }

    func isDifferentFile(from position: SourceFilePosition) -> Bool {
        size < position.fileSize || modificationChange(since: position) < -SourceFilePosition.modificationTimePrecision
    }

    private func modificationChange(since position: SourceFilePosition) -> TimeInterval {
        modifiedAt.timeIntervalSince(position.modifiedAt)
    }
}

extension SourceFilePosition {
    static let modificationTimePrecision: TimeInterval = 0.001
}

protocol HistoryLogParser {
    static var needsFirstLine: Bool { get }
    init(filePath: String, projectKeySalt: [UInt8])
    mutating func consume(line: Data, at byteOffset: Int64)
    mutating func consume(line: UnsafeBufferPointer<UInt8>, at byteOffset: Int64)
    func finish() -> LogParseOutput
}

extension ClaudeLogParser: HistoryLogParser {
    static var needsFirstLine: Bool { false }
}

extension CodexLogParser: HistoryLogParser {
    static var needsFirstLine: Bool { true }
}

extension AntigravityLogParser: HistoryLogParser {
    static var needsFirstLine: Bool { false }
}
