import Foundation
import GRDB
import UsageHistory

public final class HistoryDatabase: Sendable {
    public let pool: DatabasePool
    public let projectKeySalt: [UInt8]

    public init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var configuration = Configuration()
        configuration.prepareDatabase { db in
            try db.execute(sql: "PRAGMA temp_store = MEMORY")
            try db.execute(sql: "PRAGMA cache_size = -32000")
            try db.execute(sql: "PRAGMA mmap_size = 268435456")
        }
        pool = try DatabasePool(path: url.path, configuration: configuration)
        try Self.migrator.migrate(pool)
        let salt = try pool.read { db in try Data.fetchOne(db, sql: "SELECT value FROM projectKeySalt") }
        guard let salt else { throw DatabaseError(message: "The usage history database has no project key salt.") }
        projectKeySalt = Array(salt)
    }

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: QuotaReading.databaseTableName) { table in
                table.column("provider", .text).notNull()
                table.column("accountID", .blob).notNull()
                table.column("windowID", .text).notNull()
                table.column("usedPercent", .double).notNull()
                table.column("resetsAt", .datetime)
                table.column("windowDurationMinutes", .integer)
                table.column("observedAt", .datetime).notNull()
                table.column("source", .text).notNull()
                table.primaryKey(["accountID", "windowID", "source", "observedAt"])
            }
            try db.create(table: ModelResponse.databaseTableName) { table in
                table.column("provider", .text).notNull()
                table.column("responseID", .text).notNull()
                table.column("sessionID", .text).notNull()
                table.column("turnID", .text).notNull()
                table.column("model", .text).notNull()
                table.column("projectKey", .text)
                table.column("requestedAt", .datetime)
                table.column("completedAt", .datetime).notNull()
                table.column("outputTokens", .integer)
                table.column("thinkingTokens", .integer)
                table.column("toolCallCount", .integer).notNull()
                table.column("hasParallelToolCalls", .boolean).notNull()
                table.primaryKey(["provider", "responseID"])
            }
            try db.create(table: ShellCommandRecord.databaseTableName) { table in
                table.column("provider", .text).notNull()
                table.column("commandID", .text).notNull()
                table.column("responseID", .text).notNull()
                table.column("sessionID", .text).notNull()
                table.column("model", .text).notNull()
                table.column("projectKey", .text)
                table.column("executedAt", .datetime).notNull()
                table.column("succeeded", .boolean)
                table.column("characterCount", .integer).notNull()
                table.column("lineCount", .integer).notNull()
                table.column("searchProgram", .text).notNull()
                table.column("pipesIntoHeadOrTail", .boolean).notNull()
                table.column("runsGitStatus", .boolean).notNull()
                table.column("runsGitCommit", .boolean).notNull()
                table.column("inlineInterpreter", .text).notNull()
                table.column("runsSavedScript", .boolean).notNull()
                table.column("inlineScriptPurpose", .text)
                table.column("inlineScriptLineCount", .integer)
                table.column("programSequence", .text).notNull()
                table.column("classifierVersion", .integer).notNull()
                table.primaryKey(["provider", "commandID"])
            }
            try db.create(table: "projectKeySalt") { table in
                table.column("value", .blob).notNull()
            }
            let salt = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
            try db.execute(sql: "INSERT INTO projectKeySalt (value) VALUES (?)", arguments: [salt])
            try db.create(table: SourceFilePosition.databaseTableName) { table in
                table.column("path", .text).notNull().primaryKey()
                table.column("byteOffset", .integer).notNull()
                table.column("fileSize", .integer).notNull()
                table.column("modifiedAt", .datetime).notNull()
            }
        }
        migrator.registerMigration("v2") { db in
            try db.create(table: "codexBackfillAccount") { table in
                table.column("accountID", .blob).notNull()
                table.column("providerAccountID", .text).notNull()
                table.primaryKey(["accountID", "providerAccountID"])
            }
        }
        migrator.registerMigration("v3-quota-reading-index") { db in
            try db.create(index: "quotaReadingObservedAt", on: QuotaReading.databaseTableName, columns: ["observedAt"])
        }
        migrator.registerMigration("v3-reread-logs-for-command-attribution") { db in
            try SourceFilePosition.deleteAll(db)
        }
        migrator.registerMigration("v4-completed-classifier-version") { db in
            try db.create(table: "completedClassifierVersion") { table in
                table.column("version", .integer).notNull()
            }
        }
        migrator.registerMigration("v5-model-metrics-cache") { db in
            try db.execute(sql: """
                CREATE TABLE modelMetricsCache (
                    id INTEGER PRIMARY KEY CHECK (id = 1),
                    generation INTEGER NOT NULL DEFAULT 0,
                    cachedGeneration INTEGER,
                    formatVersion INTEGER,
                    report BLOB
                )
                """)
            try db.execute(sql: "INSERT INTO modelMetricsCache (id, generation) VALUES (1, 0)")
            for table in [ModelResponse.databaseTableName, ShellCommandRecord.databaseTableName] {
                for event in ["INSERT", "UPDATE", "DELETE"] {
                    let name = "\(table)\(event.capitalized)InvalidateModelMetricsCache"
                    try db.execute(sql: """
                        CREATE TRIGGER \(name) AFTER \(event) ON \(table)
                        BEGIN
                            UPDATE modelMetricsCache
                            SET generation = generation + 1, cachedGeneration = NULL, report = NULL
                            WHERE id = 1;
                        END
                        """)
                }
            }
        }
        migrator.registerMigration("v6-trend-indexes") { db in
            try db.create(
                index: "quotaReadingAccountWindowObserved",
                on: QuotaReading.databaseTableName,
                columns: ["accountID", "windowID", "observedAt"],
                ifNotExists: true)
            try db.create(
                index: "modelResponseCompletedAt",
                on: ModelResponse.databaseTableName,
                columns: ["completedAt"],
                ifNotExists: true)
            try db.create(
                index: "shellCommandExecutedAt",
                on: ShellCommandRecord.databaseTableName,
                columns: ["executedAt"],
                ifNotExists: true)
        }
        migrator.registerMigration("v7-query-indexes") { db in
            try db.create(
                index: "quotaReadingAccountObserved",
                on: QuotaReading.databaseTableName,
                columns: ["accountID", "observedAt"],
                ifNotExists: true)
            try db.create(
                index: "quotaReadingAccountSourceObserved",
                on: QuotaReading.databaseTableName,
                columns: ["accountID", "source", "observedAt"],
                ifNotExists: true)
            try db.create(
                index: "modelResponseProviderCompletedAt",
                on: ModelResponse.databaseTableName,
                columns: ["provider", "completedAt"],
                ifNotExists: true)
            try db.create(
                index: "shellCommandProviderExecutedAt",
                on: ShellCommandRecord.databaseTableName,
                columns: ["provider", "executedAt"],
                ifNotExists: true)
        }
        return migrator
    }
}

extension QuotaReading: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "quotaReading"
    public static let persistenceConflictPolicy = PersistenceConflictPolicy(insert: .ignore, update: .abort)
}

extension ModelResponse: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "modelResponse"
    public static let persistenceConflictPolicy = PersistenceConflictPolicy(insert: .replace, update: .replace)
}

extension ShellCommandRecord: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "shellCommand"
    public static let persistenceConflictPolicy = PersistenceConflictPolicy(insert: .replace, update: .replace)
}

extension SourceFilePosition: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "sourceFilePosition"
    public static let persistenceConflictPolicy = PersistenceConflictPolicy(insert: .replace, update: .replace)
}
