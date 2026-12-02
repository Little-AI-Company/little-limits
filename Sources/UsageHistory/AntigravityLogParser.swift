import Foundation

public struct AntigravityLogParser: Sendable {
    private let sessionID: String
    private let projectKeySalt: [UInt8]
    private var projectKeys: [String: String] = [:]
    private var sessionProjectKey: String?

    private var responses: [ResponseDraft] = []
    private var responseIndexByStep: [Int: Int] = [:]
    private var commands: [CommandDraft] = []
    private var commandIndexByResultStep: [Int: Int] = [:]
    private var commandIndexByTaskID: [String: Int] = [:]

    private var turn: Turn?
    private var endOfInput: Int64 = 0

    public init(filePath: String, projectKeySalt: [UInt8]) {
        self.sessionID = Self.extractSessionID(from: filePath)
        self.projectKeySalt = projectKeySalt
    }

    public mutating func consume(line: Data, at byteOffset: Int64) {
        endOfInput = max(endOfInput, byteOffset + Int64(line.count) + (line.last == 0x0A ? 0 : 1))
        guard let entry = try? JSONDecoder().decode(TranscriptLine.self, from: line),
              let timestampText = entry.createdAt,
              let timestamp = Self.parseTimestamp(timestampText) else { return }

        if let cwd = entry.cwd, !cwd.isEmpty {
            sessionProjectKey = projectKey(for: cwd)
        }

        switch entry.type {
        case "USER_INPUT":
            turn = Turn(id: "\(sessionID):\(entry.stepIndex.map(String.init) ?? "offset-\(byteOffset)")",
                        startOffset: byteOffset)
            if let content = entry.content {
                resolveBackgroundTasks(in: content)
            }
        case "PLANNER_RESPONSE":
            consumePlannerResponse(entry, at: byteOffset, timestamp: timestamp)
        case "GENERIC":
            consumeToolResult(entry, timestamp: timestamp)
        default:
            if let content = entry.content {
                resolveBackgroundTasks(in: content)
            }
        }
    }

    public func finish() -> LogParseOutput {
        let outputResponses = responses.map { draft in
            ModelResponse(
                provider: .google,
                responseID: draft.responseID,
                sessionID: sessionID,
                turnID: draft.turnID,
                model: draft.model,
                projectKey: draft.projectKey ?? sessionProjectKey,
                requestedAt: draft.completedAt != nil ? draft.startedAt : nil,
                completedAt: draft.completedAt ?? draft.startedAt,
                outputTokens: draft.outputTokens,
                thinkingTokens: draft.thinkingTokens,
                toolCallCount: draft.toolCallCount,
                hasParallelToolCalls: draft.toolCallCount >= 2)
        }
        let outputCommands = commands.map { draft in
            ShellCommandEvent(
                provider: .google,
                commandID: draft.commandID,
                responseID: draft.responseID,
                sessionID: sessionID,
                model: draft.model,
                projectKey: draft.projectKey ?? sessionProjectKey,
                executedAt: draft.executedAt,
                succeeded: draft.succeeded,
                command: draft.command)
        }
        return LogParseOutput(responses: outputResponses, commands: outputCommands,
                              resumeByteOffset: turn?.startOffset ?? endOfInput)
    }

    private mutating func consumePlannerResponse(_ entry: TranscriptLine, at byteOffset: Int64, timestamp: Date) {
        guard let rawModel = entry.model?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawModel.isEmpty, rawModel != "<synthetic>" else { return }
        if turn == nil {
            turn = Turn(id: "\(sessionID):offset-\(byteOffset)", startOffset: byteOffset)
        }
        let turnID = turn?.id ?? "\(sessionID):offset-\(byteOffset)"
        let responseID = "\(sessionID):\(entry.stepIndex.map(String.init) ?? "offset-\(byteOffset)")"
        let calls = entry.toolCalls ?? []
        var callProjectKey: String?
        for call in calls {
            if let cwd = call.cwd, !cwd.isEmpty {
                let key = projectKey(for: cwd)
                callProjectKey = key
                if sessionProjectKey == nil { sessionProjectKey = key }
            }
        }
        let responseSlot: Int
        if let step = entry.stepIndex, let existing = responseIndexByStep[step] {
            responseSlot = existing
            responses[existing] = ResponseDraft(
                responseID: responseID, turnID: turnID, model: rawModel,
                projectKey: callProjectKey ?? sessionProjectKey,
                startedAt: timestamp, completedAt: responses[existing].completedAt,
                outputTokens: entry.outputTokens, thinkingTokens: entry.thinkingTokens,
                toolCallCount: calls.count)
        } else {
            responseSlot = responses.count
            responses.append(ResponseDraft(
                responseID: responseID, turnID: turnID, model: rawModel,
                projectKey: callProjectKey ?? sessionProjectKey,
                startedAt: timestamp, completedAt: nil,
                outputTokens: entry.outputTokens, thinkingTokens: entry.thinkingTokens,
                toolCallCount: calls.count))
            if let step = entry.stepIndex {
                responseIndexByStep[step] = responseSlot
            }
        }

        for (offset, call) in calls.enumerated() {
            guard call.name == "run_command", let command = call.commandLine, !command.isEmpty else { continue }
            let commandID = "\(responseID):\(offset)"
            let resultStep = entry.stepIndex.map { $0 + 1 + offset }
            if let resultStep, let existing = commandIndexByResultStep[resultStep] {
                commands[existing] = CommandDraft(
                    commandID: commandID, responseID: responseID, model: rawModel,
                    projectKey: call.cwd.map { projectKey(for: $0) } ?? callProjectKey ?? sessionProjectKey,
                    executedAt: commands[existing].executedAt, succeeded: commands[existing].succeeded,
                    command: command)
            } else {
                let index = commands.count
                commands.append(CommandDraft(
                    commandID: commandID, responseID: responseID, model: rawModel,
                    projectKey: call.cwd.map { projectKey(for: $0) } ?? callProjectKey ?? sessionProjectKey,
                    executedAt: timestamp, succeeded: nil, command: command))
                if let resultStep {
                    commandIndexByResultStep[resultStep] = index
                }
            }
        }
        _ = responseSlot
    }

    private mutating func consumeToolResult(_ entry: TranscriptLine, timestamp: Date) {
        if let step = entry.stepIndex {
            if let parentIndex = responseIndexByStep[step - 1],
               responses[parentIndex].completedAt == nil,
               timestamp >= responses[parentIndex].startedAt {
                responses[parentIndex].completedAt = timestamp
            }
            if let commandIndex = commandIndexByResultStep[step] {
                commands[commandIndex].executedAt = timestamp
                if let content = entry.content {
                    if let code = Self.parseExitCode(in: content) {
                        commands[commandIndex].succeeded = (code == 0)
                    } else if let taskID = Self.parseBackgroundTaskID(in: content) {
                        commandIndexByTaskID[taskID] = commandIndex
                    }
                }
            }
        }
        if let content = entry.content {
            resolveBackgroundTasks(in: content)
        }
    }

    private mutating func resolveBackgroundTasks(in content: String) {
        guard !commandIndexByTaskID.isEmpty, content.contains("Task id \"") else { return }
        var remainder = content[...]
        let marker = "Task id \""
        while let range = remainder.range(of: marker) {
            let afterMarker = remainder[range.upperBound...]
            guard let endQuote = afterMarker.firstIndex(of: "\"") else { break }
            let taskID = String(afterMarker[..<endQuote])
            let tail = afterMarker[afterMarker.index(after: endQuote)...]
            let nextMarker = tail.range(of: marker)?.lowerBound ?? tail.endIndex
            let section = String(tail[..<nextMarker])
            if let commandIndex = commandIndexByTaskID[taskID],
               let code = Self.parseExitCode(in: section) {
                commands[commandIndex].succeeded = (code == 0)
                commandIndexByTaskID.removeValue(forKey: taskID)
            }
            remainder = tail
        }
    }

    private mutating func projectKey(for workingDirectory: String) -> String {
        if let key = projectKeys[workingDirectory] { return key }
        let key = ProjectKey.make(workingDirectory: workingDirectory, salt: projectKeySalt)
        projectKeys[workingDirectory] = key
        return key
    }

    private static func extractSessionID(from filePath: String) -> String {
        let components = URL(fileURLWithPath: filePath).pathComponents
        if let systemIndex = components.lastIndex(of: ".system_generated"), systemIndex > 0 {
            let candidate = components[systemIndex - 1]
            if !candidate.isEmpty, candidate != "/" { return candidate }
        }
        let name = URL(fileURLWithPath: filePath).deletingPathExtension().lastPathComponent
        return name.isEmpty ? filePath : name
    }

    private static func parseExitCode(in text: String) -> Int? {
        let marker = "Command exited with code "
        guard let range = text.range(of: marker) else { return nil }
        let digits = text[range.upperBound...].prefix { $0.isNumber || $0 == "-" }
        return Int(digits)
    }

    private static func parseBackgroundTaskID(in text: String) -> String? {
        let marker = "Tool is running as a background task with task id: "
        guard let range = text.range(of: marker) else { return nil }
        let id = text[range.upperBound...].prefix { !$0.isWhitespace && !$0.isNewline }
        return id.isEmpty ? nil : String(id)
    }

    private static func parseTimestamp(_ text: String) -> Date? {
        if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) {
            return date
        }
        return try? Date(text, strategy: Date.ISO8601FormatStyle())
    }
}

private struct Turn: Sendable {
    let id: String
    let startOffset: Int64
}

private struct ResponseDraft: Sendable {
    let responseID: String
    let turnID: String
    let model: String
    let projectKey: String?
    let startedAt: Date
    var completedAt: Date?
    let outputTokens: Int?
    let thinkingTokens: Int?
    let toolCallCount: Int
}

private struct CommandDraft: Sendable {
    let commandID: String
    let responseID: String
    let model: String
    let projectKey: String?
    var executedAt: Date
    var succeeded: Bool?
    let command: String
}

// MARK: - Log line shape

private struct TranscriptLine: Decodable {
    let stepIndex: Int?
    let source: String?
    let type: String?
    let createdAt: String?
    let model: String?
    let outputTokens: Int?
    let thinkingTokens: Int?
    let content: String?
    let cwd: String?
    let toolCalls: [TranscriptToolCall]?

    private enum CodingKeys: String, CodingKey {
        case source, type, model, content, cwd
        case stepIndex = "step_index"
        case createdAt = "created_at"
        case outputTokens = "output_tokens"
        case thinkingTokens = "thinking_tokens"
        case toolCalls = "tool_calls"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        stepIndex = container.lenient(Int.self, .stepIndex)
        source = container.lenient(String.self, .source)
        type = container.lenient(String.self, .type)
        createdAt = container.lenient(String.self, .createdAt)
        model = container.lenient(String.self, .model)
        outputTokens = container.lenient(Int.self, .outputTokens)
        thinkingTokens = container.lenient(Int.self, .thinkingTokens)
        content = container.lenient(String.self, .content)
        cwd = container.lenient(String.self, .cwd)
        toolCalls = container.lenient([TranscriptToolCall].self, .toolCalls)
    }
}

private struct TranscriptToolCall: Decodable {
    let name: String?
    let commandLine: String?
    let cwd: String?

    private enum CodingKeys: String, CodingKey {
        case name, args
    }

    private enum ArgKeys: String, CodingKey {
        case commandLine = "CommandLine"
        case lowerCommandLine = "command_line"
        case command
        case cwd = "Cwd"
        case lowerCwd = "cwd"
    }

    init(from decoder: any Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        name = container?.lenient(String.self, .name)
        let args = try? container?.nestedContainer(keyedBy: ArgKeys.self, forKey: .args)
        let primaryCommand = args?.lenient(String.self, .commandLine)
        let secondaryCommand = args?.lenient(String.self, .lowerCommandLine)
        let fallbackCommand = args?.lenient(String.self, .command)
        let rawCommand = primaryCommand ?? secondaryCommand ?? fallbackCommand
        commandLine = rawCommand.map(Self.unwrapCompactJSONString)
        let primaryCwd = args?.lenient(String.self, .cwd)
        let secondaryCwd = args?.lenient(String.self, .lowerCwd)
        let rawCwd = primaryCwd ?? secondaryCwd
        cwd = rawCwd.map(Self.unwrapCompactJSONString)
    }

    private static func unwrapCompactJSONString(_ value: String) -> String {
        guard value.count >= 2, value.first == "\"", value.last == "\"",
              let decoded = try? JSONDecoder().decode(String.self, from: Data(value.utf8)) else {
            return value
        }
        return decoded
    }
}

private extension KeyedDecodingContainer {
    func lenient<Value: Decodable>(_ type: Value.Type, _ key: Key) -> Value? {
        (try? decodeIfPresent(type, forKey: key)) ?? nil
    }
}
