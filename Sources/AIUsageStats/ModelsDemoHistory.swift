import Foundation
import UsageHistory
import UsageHistoryStore

enum ModelsDemoHistory {
    private struct Profile {
        let provider: HistoryProvider
        let model: String
        let responses: Int
        let tokensPerSecond: Double
        let stepsPerTurn: Int
        let thinkingShare: Double
        let parallelShare: Double
        let unknownUsageShare: Double
        let commandSuccessShare: Double
        let grepShare: Double
        let headOrTailShare: Double
        let gitStatusPerCommit: Double
        let commandLength: Int
        let inlinePythonShare: Double
        let inlineJavaScriptShare: Double
        let savedScriptShare: Double
        let scriptLines: Int
        let startDaysAgo: Int
        let endDaysAgo: Int
        let recentBias: Double
    }

    private static let profiles: [Profile] = [
        Profile(provider: .claude, model: "claude-opus-5-5", responses: 9_400, tokensPerSecond: 62, stepsPerTurn: 9,
                thinkingShare: 0.34, parallelShare: 0.21, unknownUsageShare: 0.25, commandSuccessShare: 0.948,
                grepShare: 0.92, headOrTailShare: 0.31, gitStatusPerCommit: 2.6, commandLength: 140,
                inlinePythonShare: 0.07, inlineJavaScriptShare: 0.012, savedScriptShare: 0.02, scriptLines: 16,
                startDaysAgo: 56, endDaysAgo: 0, recentBias: 1.45),
        Profile(provider: .claude, model: "claude-fable-5-1", responses: 6_400, tokensPerSecond: 88, stepsPerTurn: 7,
                thinkingShare: 0.22, parallelShare: 0.27, unknownUsageShare: 0.20, commandSuccessShare: 0.934,
                grepShare: 0.97, headOrTailShare: 0.38, gitStatusPerCommit: 3.1, commandLength: 110,
                inlinePythonShare: 0.05, inlineJavaScriptShare: 0.020, savedScriptShare: 0.015, scriptLines: 12,
                startDaysAgo: 96, endDaysAgo: 0, recentBias: 0.92),
        Profile(provider: .claude, model: "claude-opus-5", responses: 1_900, tokensPerSecond: 48, stepsPerTurn: 6,
                thinkingShare: 0.41, parallelShare: 0.12, unknownUsageShare: 0.30, commandSuccessShare: 0.916,
                grepShare: 0.99, headOrTailShare: 0.44, gitStatusPerCommit: 4.0, commandLength: 95,
                inlinePythonShare: 0.09, inlineJavaScriptShare: 0.005, savedScriptShare: 0.03, scriptLines: 21,
                startDaysAgo: 120, endDaysAgo: 46, recentBias: 0.75),
        Profile(provider: .codex, model: "gpt-6.1-sol", responses: 7_800, tokensPerSecond: 71, stepsPerTurn: 14,
                thinkingShare: 0.58, parallelShare: 0.17, unknownUsageShare: 0.02, commandSuccessShare: 0.956,
                grepShare: 0.015, headOrTailShare: 0.52, gitStatusPerCommit: 1.8, commandLength: 210,
                inlinePythonShare: 0.11, inlineJavaScriptShare: 0.006, savedScriptShare: 0.01, scriptLines: 24,
                startDaysAgo: 52, endDaysAgo: 0, recentBias: 1.50),
        Profile(provider: .codex, model: "gpt-6-astra", responses: 5_400, tokensPerSecond: 105, stepsPerTurn: 10,
                thinkingShare: 0.46, parallelShare: 0.03, unknownUsageShare: 0.02, commandSuccessShare: 0.941,
                grepShare: 0.02, headOrTailShare: 0.47, gitStatusPerCommit: 2.2, commandLength: 160,
                inlinePythonShare: 0.08, inlineJavaScriptShare: 0.010, savedScriptShare: 0.012, scriptLines: 18,
                startDaysAgo: 92, endDaysAgo: 0, recentBias: 0.88),
        Profile(provider: .codex, model: "gpt-5.6-sol", responses: 1_400, tokensPerSecond: 64, stepsPerTurn: 8,
                thinkingShare: 0.51, parallelShare: 0.02, unknownUsageShare: 0.05, commandSuccessShare: 0.912,
                grepShare: 0.06, headOrTailShare: 0.40, gitStatusPerCommit: 2.9, commandLength: 130,
                inlinePythonShare: 0.06, inlineJavaScriptShare: 0.004, savedScriptShare: 0.02, scriptLines: 14,
                startDaysAgo: 120, endDaysAgo: 44, recentBias: 0.70)
    ]

    private static let googleProfiles: [Profile] = [
        Profile(provider: .google, model: "gemini-4-carbon-high", responses: 6_800, tokensPerSecond: 78, stepsPerTurn: 8,
                thinkingShare: 0.44, parallelShare: 0.36, unknownUsageShare: 0.12, commandSuccessShare: 0.945,
                grepShare: 0.04, headOrTailShare: 0.24, gitStatusPerCommit: 1.9, commandLength: 135,
                inlinePythonShare: 0.05, inlineJavaScriptShare: 0.008, savedScriptShare: 0.015, scriptLines: 17,
                startDaysAgo: 58, endDaysAgo: 0, recentBias: 1.35),
        Profile(provider: .google, model: "gemini-4-argon", responses: 5_200, tokensPerSecond: 124, stepsPerTurn: 6,
                thinkingShare: 0.28, parallelShare: 0.29, unknownUsageShare: 0.10, commandSuccessShare: 0.932,
                grepShare: 0.07, headOrTailShare: 0.29, gitStatusPerCommit: 2.3, commandLength: 112,
                inlinePythonShare: 0.04, inlineJavaScriptShare: 0.006, savedScriptShare: 0.012, scriptLines: 13,
                startDaysAgo: 96, endDaysAgo: 0, recentBias: 0.95),
        Profile(provider: .google, model: "gemini-3.5-flash", responses: 1_600, tokensPerSecond: 142, stepsPerTurn: 5,
                thinkingShare: 0.19, parallelShare: 0.18, unknownUsageShare: 0.15, commandSuccessShare: 0.908,
                grepShare: 0.11, headOrTailShare: 0.33, gitStatusPerCommit: 2.7, commandLength: 98,
                inlinePythonShare: 0.03, inlineJavaScriptShare: 0.004, savedScriptShare: 0.01, scriptLines: 11,
                startDaysAgo: 120, endDaysAgo: 48, recentBias: 0.72)
    ]

    private static let purposes: [(InlineScriptPurpose, Double)] = [
        (.editsFileInPlace, 0.38), (.writesFile, 0.17), (.readsJSON, 0.27), (.other, 0.18)
    ]
    private static let projects: [(String, Double)] = [
        ("0000000000000001", 0.5), ("0000000000000002", 0.2), ("0000000000000003", 0.15),
        ("0000000000000004", 0.1), ("0000000000000005", 0.05)
    ]
    private static let hourWeights: [(Int, Double)] = [
        (0, 0.008), (1, 0.004), (2, 0.002), (3, 0.001), (4, 0.001), (5, 0.003),
        (6, 0.008), (7, 0.018), (8, 0.038), (9, 0.072), (10, 0.092), (11, 0.098),
        (12, 0.070), (13, 0.088), (14, 0.104), (15, 0.102), (16, 0.094), (17, 0.072),
        (18, 0.042), (19, 0.028), (20, 0.022), (21, 0.016), (22, 0.011), (23, 0.006)
    ]
    private static let generalPrograms: [(String, Double)] = [
        ("swift test", 0.24),
        ("git diff", 0.22),
        ("ls", 0.16),
        ("sed", 0.14),
        ("cat", 0.10),
        ("swift build", 0.08),
        ("find", 0.06)
    ]
    private static let savedScriptPrograms: [(String, Double)] = [
        ("sh", 0.45),
        ("python3", 0.35),
        ("node", 0.20)
    ]

    static func makeDatabase(includeGoogle: Bool = false) throws -> HistoryDatabase {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AIUsageStatsDemoHistory")
        try? FileManager.default.removeItem(at: directory)
        let database = try HistoryDatabase(url: directory.appendingPathComponent("history.sqlite"))
        var generator = SeededGenerator(seed: 0x5EED)
        var responses: [ModelResponse] = []
        var commands: [ShellCommandRecord] = []
        let end = Date()
        let calendar = Calendar.current
        for profile in profiles + (includeGoogle ? googleProfiles : []) {
            generate(profile, end: end, calendar: calendar, generator: &generator, responses: &responses, commands: &commands)
        }
        try database.pool.write { db in
            let responseStmt = try db.makeStatement(sql: """
                INSERT INTO modelResponse (
                    provider, responseID, sessionID, turnID, model, projectKey,
                    requestedAt, completedAt, outputTokens, thinkingTokens,
                    toolCallCount, hasParallelToolCalls
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """)
            for response in responses {
                try responseStmt.execute(arguments: [
                    response.provider.rawValue,
                    response.responseID,
                    response.sessionID,
                    response.turnID,
                    response.model,
                    response.projectKey,
                    response.requestedAt,
                    response.completedAt,
                    response.outputTokens,
                    response.thinkingTokens,
                    response.toolCallCount,
                    response.hasParallelToolCalls
                ])
            }
            let commandStmt = try db.makeStatement(sql: """
                INSERT INTO shellCommand (
                    provider, commandID, responseID, sessionID, model, projectKey,
                    executedAt, succeeded, characterCount, lineCount, searchProgram,
                    pipesIntoHeadOrTail, runsGitStatus, runsGitCommit, inlineInterpreter,
                    runsSavedScript, inlineScriptPurpose, inlineScriptLineCount,
                    programSequence, classifierVersion
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """)
            for command in commands {
                try commandStmt.execute(arguments: [
                    command.provider.rawValue,
                    command.commandID,
                    command.responseID,
                    command.sessionID,
                    command.model,
                    command.projectKey,
                    command.executedAt,
                    command.succeeded,
                    command.characterCount,
                    command.lineCount,
                    command.searchProgram.rawValue,
                    command.pipesIntoHeadOrTail,
                    command.runsGitStatus,
                    command.runsGitCommit,
                    command.inlineInterpreter.rawValue,
                    command.runsSavedScript,
                    command.inlineScriptPurpose?.rawValue,
                    command.inlineScriptLineCount,
                    command.programSequence,
                    command.classifierVersion
                ])
            }
        }
        return database
    }

    private static func generate(_ profile: Profile, end: Date, calendar: Calendar, generator: inout SeededGenerator,
                                 responses: inout [ModelResponse], commands: inout [ShellCommandRecord]) {
        let dayWeights = buildDayWeights(profile: profile, end: end, calendar: calendar)
        var remaining = profile.responses
        var session = 0
        while remaining > 0 {
            session += 1
            let sessionID = "\(profile.model)-session-\(session)"
            let project = weighted(projects, &generator)
            var time = sampleSessionStart(dayWeights: dayWeights, end: end, calendar: calendar, generator: &generator)
            for turn in 0..<Int.random(in: 2...8, using: &generator) where remaining > 0 {
                let steps = min(remaining, max(1, profile.stepsPerTurn + Int.random(in: -4...4, using: &generator)))
                for step in 0..<steps {
                    remaining -= 1
                    let responseID = "\(sessionID)-\(turn)-\(step)"
                    let isFinal = step == steps - 1
                    let isParallel = !isFinal && Double.random(in: 0..<1, using: &generator) < profile.parallelShare
                    let toolCalls = isFinal ? 0 : isParallel ? Int.random(in: 2...3, using: &generator) : 1
                    let output = Int.random(in: 40...1_600, using: &generator)
                    let speed = profile.tokensPerSecond * Double.random(in: 0.6...1.4, using: &generator)
                    let duration = Double(output) / speed
                    let isUnknown = Double.random(in: 0..<1, using: &generator) < profile.unknownUsageShare
                    let thinking = Int(Double(output) * min(0.95, profile.thinkingShare
                                                                * Double.random(in: 0.5...1.5, using: &generator)))
                    let completedAt = min(end, time.addingTimeInterval(duration))
                    responses.append(ModelResponse(provider: profile.provider, responseID: responseID, sessionID: sessionID,
                                      turnID: "\(sessionID)-\(turn)", model: profile.model, projectKey: project,
                                      requestedAt: min(time, completedAt), completedAt: completedAt,
                                      outputTokens: isUnknown ? nil : output, thinkingTokens: isUnknown ? nil : thinking,
                                      toolCallCount: toolCalls, hasParallelToolCalls: isParallel))
                    for call in 0..<toolCalls where Double.random(in: 0..<1, using: &generator) < 0.7 {
                        commands.append(command(profile, id: "\(responseID)-\(call)", responseID: responseID,
                                                sessionID: sessionID, project: project, at: completedAt,
                                                generator: &generator))
                    }
                    time = min(end, completedAt.addingTimeInterval(Double.random(in: 1...20, using: &generator)))
                }
            }
        }
    }

    private static func buildDayWeights(profile: Profile, end: Date, calendar: Calendar) -> [(Int, Double)] {
        let low = max(0, profile.endDaysAgo)
        let high = max(low, profile.startDaysAgo)
        let span = max(1.0, Double(high - low))
        var raw: [(Int, Double)] = []
        var total = 0.0
        for daysAgo in low...high {
            let dayDate = calendar.date(byAdding: .day, value: -daysAgo, to: end) ?? end
            let weekday = calendar.component(.weekday, from: dayDate)
            let isWeekend = weekday == 1 || weekday == 7
            let weekdayFactor = isWeekend ? 0.30 : 1.0
            let progress = Double(high - daysAgo) / span
            let trendFactor = max(0.25, 1.0 + (profile.recentBias - 1.0) * (progress - 0.5) * 1.4)
            let wave = 0.85 + 0.15 * sin(Double(daysAgo) * 0.45)
            let weight = weekdayFactor * trendFactor * wave
            raw.append((daysAgo, weight))
            total += weight
        }
        guard total > 0 else { return [(low, 1.0)] }
        return raw.map { ($0.0, $0.1 / total) }
    }

    private static func sampleSessionStart(dayWeights: [(Int, Double)], end: Date, calendar: Calendar,
                                           generator: inout SeededGenerator) -> Date {
        let daysAgo = weighted(dayWeights, &generator)
        let hour = weighted(hourWeights, &generator)
        let minute = Int.random(in: 0..<60, using: &generator)
        let second = Int.random(in: 0..<60, using: &generator)
        let baseDay = calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: end))
            ?? calendar.startOfDay(for: end)
        var components = calendar.dateComponents([.year, .month, .day], from: baseDay)
        components.hour = hour
        components.minute = minute
        components.second = second
        let candidate = calendar.date(from: components) ?? end.addingTimeInterval(-3_600)
        if candidate > end {
            return end.addingTimeInterval(-Double.random(in: 600...7_200, using: &generator))
        }
        return candidate
    }

    private static func command(_ profile: Profile, id: String, responseID: String, sessionID: String, project: String,
                                at date: Date, generator: inout SeededGenerator) -> ShellCommandRecord {
        func chance(_ share: Double) -> Bool { Double.random(in: 0..<1, using: &generator) < share }
        let interpreterRoll = Double.random(in: 0..<1, using: &generator)
        let interpreter: InlineInterpreter = interpreterRoll < profile.inlinePythonShare ? .python
            : interpreterRoll < profile.inlinePythonShare + profile.inlineJavaScriptShare ? .javascript : .none
        let isSearch = interpreter == .none && chance(0.24)
        let gitRoll = Double.random(in: 0..<1, using: &generator)
        let commitShare = 0.06 / (1 + profile.gitStatusPerCommit)
        let runsGitCommit = interpreter == .none && !isSearch && gitRoll < commitShare
        let runsGitStatus = interpreter == .none && !isSearch && !runsGitCommit
            && gitRoll < commitShare * (1 + profile.gitStatusPerCommit)
        let runsSavedScript = interpreter == .none && !isSearch && !runsGitCommit && !runsGitStatus
            && chance(profile.savedScriptShare)
        let searchProgram: SearchProgram = isSearch ? (chance(profile.grepShare) ? .grep : .ripgrep) : .none
        let pipesHeadOrTail = chance(profile.headOrTailShare)
        let scriptLines = interpreter == .none ? nil
            : max(2, Int(Double(profile.scriptLines) * Double.random(in: 0.3...2.6, using: &generator)))
        let length = scriptLines.map { $0 * 38 }
            ?? max(4, Int(Double(profile.commandLength) * Double.random(in: 0.2...1.8, using: &generator)))
        let lines = (scriptLines ?? 0) + 1
        let text = String(repeating: String(repeating: "x", count: max(1, length / lines)) + "\n", count: lines - 1)
            + String(repeating: "x", count: max(1, length / lines))
        let sequence = programSequence(
            interpreter: interpreter,
            searchProgram: searchProgram,
            runsGitCommit: runsGitCommit,
            runsGitStatus: runsGitStatus,
            runsSavedScript: runsSavedScript,
            pipesHeadOrTail: pipesHeadOrTail,
            generator: &generator)
        let classification = CommandClassification(
            searchProgram: searchProgram,
            pipesIntoHeadOrTail: pipesHeadOrTail,
            runsGitStatus: runsGitStatus,
            runsGitCommit: runsGitCommit,
            inlineInterpreter: interpreter,
            runsSavedScript: runsSavedScript,
            inlineScriptPurpose: interpreter == .python ? weighted(purposes, &generator) : nil,
            inlineScriptLineCount: scriptLines,
            programSequence: sequence)
        let event = ShellCommandEvent(
            provider: profile.provider,
            commandID: id,
            responseID: responseID,
            sessionID: sessionID,
            model: profile.model,
            projectKey: project,
            executedAt: date,
            succeeded: chance(profile.commandSuccessShare),
            command: text)
        return ShellCommandRecord(event: event, classification: classification, classifierVersion: 1)
    }

    private static func programSequence(interpreter: InlineInterpreter, searchProgram: SearchProgram,
                                        runsGitCommit: Bool, runsGitStatus: Bool, runsSavedScript: Bool,
                                        pipesHeadOrTail: Bool, generator: inout SeededGenerator) -> String {
        switch interpreter {
        case .python:
            return "python3 <<heredoc"
        case .javascript:
            return "node -e"
        case .none:
            break
        }
        if searchProgram == .ripgrep {
            return pipesHeadOrTail ? "rg | head" : "rg"
        }
        if searchProgram == .grep {
            return pipesHeadOrTail ? "grep | head" : "grep"
        }
        if runsGitCommit {
            return "git commit"
        }
        if runsGitStatus {
            return "git status"
        }
        if runsSavedScript {
            return weighted(savedScriptPrograms, &generator)
        }
        let base = weighted(generalPrograms, &generator)
        return pipesHeadOrTail ? "\(base) | head" : base
    }

    private static func weighted<Value>(_ choices: [(Value, Double)], _ generator: inout SeededGenerator) -> Value {
        var roll = Double.random(in: 0..<1, using: &generator)
        for (value, weight) in choices {
            if roll < weight { return value }
            roll -= weight
        }
        return choices[choices.count - 1].0
    }
}

private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
