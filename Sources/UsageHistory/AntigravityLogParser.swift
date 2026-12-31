import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public struct AntigravityLogParser: Sendable {
    private let sessionID: String
    private let projectKeySalt: [UInt8]
    private var projectKeys: [String: String] = [:]
    private var lastCwdBytes: [UInt8] = []
    private var lastProjectKey: String?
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
        line.withUnsafeBytes { raw in
            consume(line: raw.bindMemory(to: UInt8.self), at: byteOffset)
        }
    }

    public mutating func consume(line: UnsafeBufferPointer<UInt8>, at byteOffset: Int64) {
        let count = line.count
        let trailingNewline = count > 0 && line[count - 1] == 0x0A
        endOfInput = max(endOfInput, byteOffset + Int64(count) + (trailingNewline ? 0 : 1))
        guard count >= 2 else { return }

        var scanner = UTF8JSONScanner(buffer: line)
        var stepIndex: Int?
        var entryType: AGEntryType = .unknown
        var timestamp: Date?
        var model: String?
        var outputTokens: Int?
        var thinkingTokens: Int?
        var cwdSlice: UTF8Slice?
        var contentSlice: UTF8Slice?
        var toolCalls: [ParsedToolCall]?
        var deferredToolCallsRange: (Int, Int)?
        let hasPendingTasks = !commandIndexByTaskID.isEmpty

        let ok = scanner.scanObject { key, s in
            if key.equals("step_index") {
                let (valid, val) = s.readOptionalInt()
                guard valid else { return false }
                stepIndex = val
                return true
            }
            if key.equals("type") {
                let (valid, slice) = s.readOptionalStringSlice()
                guard valid else { return false }
                if let slice {
                    if slice.equals("USER_INPUT") { entryType = .userInput }
                    else if slice.equals("PLANNER_RESPONSE") { entryType = .plannerResponse }
                    else if slice.equals("GENERIC") { entryType = .generic }
                    else { entryType = .other }
                }
                return true
            }
            if key.equals("created_at") {
                let (valid, slice) = s.readOptionalStringSlice()
                guard valid else { return false }
                if let slice {
                    if !slice.hasEscape {
                        timestamp = FastISO8601.parse(slice.rawBuffer)
                    } else if let str = slice.decodeString() {
                        timestamp = str.utf8.withContiguousStorageIfAvailable { FastISO8601.parse($0) }
                            ?? Self.parseTimestamp(str)
                    }
                }
                return true
            }
            if key.equals("model") {
                let (valid, val) = s.readOptionalString()
                guard valid else { return false }
                model = val
                return true
            }
            if key.equals("output_tokens") {
                let (valid, val) = s.readOptionalInt()
                guard valid else { return false }
                outputTokens = val
                return true
            }
            if key.equals("thinking_tokens") {
                let (valid, val) = s.readOptionalInt()
                guard valid else { return false }
                thinkingTokens = val
                return true
            }
            if key.equals("cwd") {
                let (valid, slice) = s.readOptionalStringSlice()
                guard valid else { return false }
                cwdSlice = slice
                return true
            }
            if key.equals("content") {
                if entryType == .plannerResponse || ((entryType == .userInput || entryType == .other) && !hasPendingTasks) {
                    return s.skipValue()
                }
                if entryType == .generic, !hasPendingTasks,
                   let stepIndex, commandIndexByResultStep[stepIndex] == nil {
                    return s.skipValue()
                }
                let (valid, slice) = s.readOptionalStringSlice()
                guard valid else { return false }
                contentSlice = slice
                return true
            }
            if key.equals("tool_calls") {
                if entryType == .userInput || entryType == .generic || entryType == .other {
                    return s.skipValue()
                }
                s.skipWhitespace()
                guard s.pos < s.count else { return false }
                guard s.base[s.pos] == 0x5B else { return s.skipValue() }
                if entryType == .plannerResponse {
                    return Self.parseToolCalls(&s, into: &toolCalls)
                } else {
                    let start = s.pos
                    guard s.skipValue() else { return false }
                    deferredToolCallsRange = (start, s.pos)
                    return true
                }
            }
            return s.skipValue()
        }

        guard ok, scanner.isAtEnd(), let timestamp else { return }

        if let cwdSlice, cwdSlice.count > 0, let key = projectKey(for: cwdSlice) {
            sessionProjectKey = key
        }

        switch entryType {
        case .userInput:
            turn = Turn(id: "\(sessionID):\(stepIndex.map(String.init) ?? "offset-\(byteOffset)")",
                        startOffset: byteOffset)
            if hasPendingTasks, let contentSlice, Self.mayContainBackgroundTask(contentSlice),
               let content = contentSlice.decodeString() {
                resolveBackgroundTasks(in: content)
            }
        case .plannerResponse:
            if toolCalls == nil, let (start, end) = deferredToolCallsRange {
                var sub = UTF8JSONScanner(base: scanner.base, start: start, end: end)
                _ = Self.parseToolCalls(&sub, into: &toolCalls)
            }
            consumePlannerResponse(stepIndex: stepIndex, model: model, outputTokens: outputTokens,
                                   thinkingTokens: thinkingTokens, toolCalls: toolCalls ?? [],
                                   at: byteOffset, timestamp: timestamp)
        case .generic:
            consumeToolResult(stepIndex: stepIndex, contentSlice: contentSlice, timestamp: timestamp)
        case .other, .unknown:
            if hasPendingTasks, let contentSlice, Self.mayContainBackgroundTask(contentSlice),
               let content = contentSlice.decodeString() {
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

    private static func parseToolCalls(_ s: inout UTF8JSONScanner, into target: inout [ParsedToolCall]?) -> Bool {
        var calls: [ParsedToolCall] = []
        let ok = s.scanArray { arrS in
            arrS.skipWhitespace()
            guard arrS.pos < arrS.count else { return false }
            guard arrS.base[arrS.pos] == 0x7B else {
                calls.append(ParsedToolCall())
                return arrS.skipValue()
            }
            var call = ParsedToolCall()
            let objOk = arrS.scanObject { key, cs in
                if key.equals("name") {
                    let (valid, val) = cs.readOptionalString()
                    guard valid else { return false }
                    call.name = val
                    return true
                }
                if key.equals("args") {
                    cs.skipWhitespace()
                    guard cs.pos < cs.count else { return false }
                    guard cs.base[cs.pos] == 0x7B else { return cs.skipValue() }
                    var primaryCommand: String?
                    var secondaryCommand: String?
                    var fallbackCommand: String?
                    var primaryCwd: String?
                    var secondaryCwd: String?
                    let argsOk = cs.scanObject { aKey, aS in
                        if aKey.equals("CommandLine") {
                            let (valid, val) = aS.readOptionalString()
                            guard valid else { return false }
                            primaryCommand = val
                            return true
                        }
                        if aKey.equals("command_line") {
                            let (valid, val) = aS.readOptionalString()
                            guard valid else { return false }
                            secondaryCommand = val
                            return true
                        }
                        if aKey.equals("command") {
                            let (valid, val) = aS.readOptionalString()
                            guard valid else { return false }
                            fallbackCommand = val
                            return true
                        }
                        if aKey.equals("Cwd") {
                            let (valid, val) = aS.readOptionalString()
                            guard valid else { return false }
                            primaryCwd = val
                            return true
                        }
                        if aKey.equals("cwd") {
                            let (valid, val) = aS.readOptionalString()
                            guard valid else { return false }
                            secondaryCwd = val
                            return true
                        }
                        return aS.skipValue()
                    }
                    guard argsOk else { return false }
                    if let rawCommand = primaryCommand ?? secondaryCommand ?? fallbackCommand {
                        call.commandLine = Self.unwrapCompactJSONString(rawCommand)
                    }
                    if let rawCwd = primaryCwd ?? secondaryCwd {
                        call.cwd = Self.unwrapCompactJSONString(rawCwd)
                    }
                    return true
                }
                return cs.skipValue()
            }
            guard objOk else { return false }
            calls.append(call)
            return true
        }
        if ok { target = calls }
        return ok
    }

    private mutating func consumePlannerResponse(stepIndex: Int?, model: String?, outputTokens: Int?,
                                                 thinkingTokens: Int?, toolCalls calls: [ParsedToolCall],
                                                 at byteOffset: Int64, timestamp: Date) {
        guard let rawModel = model?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawModel.isEmpty, rawModel != "<synthetic>" else { return }
        if turn == nil {
            turn = Turn(id: "\(sessionID):offset-\(byteOffset)", startOffset: byteOffset)
        }
        let turnID = turn?.id ?? "\(sessionID):offset-\(byteOffset)"
        let responseID = "\(sessionID):\(stepIndex.map(String.init) ?? "offset-\(byteOffset)")"
        var callProjectKey: String?
        for call in calls {
            if let cwd = call.cwd, !cwd.isEmpty {
                let key = projectKey(for: cwd)
                callProjectKey = key
                if sessionProjectKey == nil { sessionProjectKey = key }
            }
        }
        let responseSlot: Int
        if let step = stepIndex, let existing = responseIndexByStep[step] {
            responseSlot = existing
            responses[existing] = ResponseDraft(
                responseID: responseID, turnID: turnID, model: rawModel,
                projectKey: callProjectKey ?? sessionProjectKey,
                startedAt: timestamp, completedAt: responses[existing].completedAt,
                outputTokens: outputTokens, thinkingTokens: thinkingTokens,
                toolCallCount: calls.count)
        } else {
            responseSlot = responses.count
            responses.append(ResponseDraft(
                responseID: responseID, turnID: turnID, model: rawModel,
                projectKey: callProjectKey ?? sessionProjectKey,
                startedAt: timestamp, completedAt: nil,
                outputTokens: outputTokens, thinkingTokens: thinkingTokens,
                toolCallCount: calls.count))
            if let step = stepIndex {
                responseIndexByStep[step] = responseSlot
            }
        }

        for (offset, call) in calls.enumerated() {
            guard call.name == "run_command", let command = call.commandLine, !command.isEmpty else { continue }
            let commandID = "\(responseID):\(offset)"
            let resultStep = stepIndex.map { $0 + 1 + offset }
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

    private mutating func consumeToolResult(stepIndex: Int?, contentSlice: UTF8Slice?, timestamp: Date) {
        if let step = stepIndex {
            if let parentIndex = responseIndexByStep[step - 1],
               responses[parentIndex].completedAt == nil,
               timestamp >= responses[parentIndex].startedAt {
                responses[parentIndex].completedAt = timestamp
            }
            if let commandIndex = commandIndexByResultStep[step] {
                commands[commandIndex].executedAt = timestamp
                if let contentSlice {
                    if let code = Self.parseExitCodeRaw(in: contentSlice) {
                        commands[commandIndex].succeeded = (code == 0)
                    } else if let taskID = Self.parseBackgroundTaskIDRaw(in: contentSlice) {
                        commandIndexByTaskID[taskID] = commandIndex
                    } else if contentSlice.hasEscape, Self.containsUnicodeEscape(contentSlice),
                              let content = contentSlice.decodeString() {
                        if let code = Self.parseExitCode(in: content) {
                            commands[commandIndex].succeeded = (code == 0)
                        } else if let taskID = Self.parseBackgroundTaskID(in: content) {
                            commandIndexByTaskID[taskID] = commandIndex
                        }
                    }
                }
            }
        }
        if !commandIndexByTaskID.isEmpty, let contentSlice, Self.mayContainBackgroundTask(contentSlice),
           let content = contentSlice.decodeString() {
            resolveBackgroundTasks(in: content)
        }
    }

    private static func containsBytes(_ slice: UTF8Slice, _ needle: StaticString) -> UnsafePointer<UInt8>? {
        let len = slice.count
        let nLen = needle.utf8CodeUnitCount
        guard len >= nLen else { return nil }
        guard let found = memmem(slice.base.advanced(by: slice.start), len, needle.utf8Start, nLen) else { return nil }
        return UnsafePointer(found.assumingMemoryBound(to: UInt8.self))
    }

    private static func containsUnicodeEscape(_ slice: UTF8Slice) -> Bool {
        containsBytes(slice, "\\u") != nil
    }

    private static func mayContainBackgroundTask(_ slice: UTF8Slice) -> Bool {
        containsBytes(slice, "Task id ") != nil || (slice.hasEscape && containsUnicodeEscape(slice))
    }

    private static func parseExitCodeRaw(in slice: UTF8Slice) -> Int? {
        let marker: StaticString = "Command exited with code "
        guard let found = containsBytes(slice, marker) else { return nil }
        let start = slice.base.distance(to: found) + marker.utf8CodeUnitCount
        let end = slice.start + slice.count
        var pos = start
        var negative = false
        if pos < end, slice.base[pos] == 0x2D {
            negative = true
            pos += 1
        }
        let digitStart = pos
        while pos < end {
            let b = slice.base[pos]
            guard b >= 0x30 && b <= 0x39 else { break }
            pos += 1
        }
        guard pos > digitStart else { return nil }
        let numberStart = negative ? start : digitStart
        let text = String(decoding: UnsafeBufferPointer(start: slice.base.advanced(by: numberStart), count: pos - numberStart), as: UTF8.self)
        return Int(text)
    }

    private static func parseBackgroundTaskIDRaw(in slice: UTF8Slice) -> String? {
        let marker: StaticString = "Tool is running as a background task with task id: "
        guard let found = containsBytes(slice, marker) else { return nil }
        let start = slice.base.distance(to: found) + marker.utf8CodeUnitCount
        let end = slice.start + slice.count
        var pos = start
        while pos < end {
            let b = slice.base[pos]
            if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x5C { break }
            pos += 1
        }
        guard pos > start else { return nil }
        return String(decoding: UnsafeBufferPointer(start: slice.base.advanced(by: start), count: pos - start),
                      as: UTF8.self)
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

    private mutating func projectKey(for slice: UTF8Slice) -> String? {
        if !slice.hasEscape {
            if let lastProjectKey, slice.equalsBytes(lastCwdBytes) {
                return lastProjectKey
            }
            guard let workingDirectory = slice.decodeString(), !workingDirectory.isEmpty else { return nil }
            let key: String
            if let existing = projectKeys[workingDirectory] {
                key = existing
            } else {
                key = ProjectKey.make(workingDirectoryUTF8: slice.rawBuffer, salt: projectKeySalt)
                projectKeys[workingDirectory] = key
            }
            lastCwdBytes.removeAll(keepingCapacity: true)
            lastCwdBytes.append(contentsOf: slice.rawBuffer)
            lastProjectKey = key
            return key
        }
        guard let workingDirectory = slice.decodeString(), !workingDirectory.isEmpty else { return nil }
        return projectKey(for: workingDirectory)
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

    private static func unwrapCompactJSONString(_ value: String) -> String {
        var copy = value
        let decoded: String? = copy.withUTF8 { buffer in
            guard buffer.count >= 2, buffer[0] == 0x22, buffer[buffer.count - 1] == 0x22 else { return nil }
            var s = UTF8JSONScanner(buffer: buffer)
            guard let result = s.readString(), s.isAtEnd() else { return nil }
            return result
        }
        return decoded ?? value
    }

    private static func parseTimestamp(_ text: String) -> Date? {
        if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) {
            return date
        }
        return try? Date(text, strategy: Date.ISO8601FormatStyle())
    }
}

private enum AGEntryType {
    case unknown
    case userInput
    case plannerResponse
    case generic
    case other
}

private struct ParsedToolCall {
    var name: String?
    var commandLine: String?
    var cwd: String?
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
