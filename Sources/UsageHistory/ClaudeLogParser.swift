import Foundation

public struct ClaudeLogParser: Sendable {
    private let projectKeySalt: [UInt8]
    private var projectKeys: [String: String] = [:]
    private var lastCwdBytes: [UInt8] = []
    private var lastProjectKey: String?

    private var responses: [String: ResponseState] = [:]
    private var responseOrder: [String] = []
    private var commands: [CommandState] = []
    private var commandIDs: Set<String> = []
    private var toolResultErrors: [String: Bool] = [:]

    private var lastRequest: (offset: Int64, timestamp: Date)?
    private var turn: Turn?
    private var endOfInput: Int64 = 0

    public init(filePath: String, projectKeySalt: [UInt8]) {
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
        var entryType: EntryType = .unknown
        var ignoreLine = false
        var uuidSlice: UTF8Slice?
        var timestamp: Date?
        var sessionIDSlice: UTF8Slice?
        var cwdSlice: UTF8Slice?
        var isMeta = false
        var isCompactSummary = false

        var hasMessage = false
        var messageIDSlice: UTF8Slice?
        var modelSlice: UTF8Slice?
        var stopReasonSlice: UTF8Slice?
        var hasOutputTokens = false
        var outputTokens = 0
        var hasThinkingTokens = false
        var thinkingTokens = 0
        var hasContent = false
        var hasToolResult = false
        var toolResults: [(id: String, isError: Bool)] = []
        var toolUses: [(id: String, isBash: Bool, command: String?)] = []

        let parsed = scanner.scanObject { key, s in
            if key.equals("type") {
                let (valid, slice) = s.readOptionalStringSlice()
                guard valid else { return false }
                if let slice {
                    if slice.equals("user") {
                        entryType = .user
                        if isMeta || isCompactSummary {
                            ignoreLine = true
                            return false
                        }
                    } else if slice.equals("assistant") {
                        entryType = .assistant
                    } else {
                        ignoreLine = true
                        return false
                    }
                }
                return true
            }
            if key.equals("timestamp") {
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
            if key.equals("uuid") {
                let (valid, slice) = s.readOptionalStringSlice()
                guard valid else { return false }
                uuidSlice = slice
                return true
            }
            if key.equals("sessionId") {
                let (valid, slice) = s.readOptionalStringSlice()
                guard valid else { return false }
                sessionIDSlice = slice
                return true
            }
            if key.equals("cwd") {
                let (valid, slice) = s.readOptionalStringSlice()
                guard valid else { return false }
                cwdSlice = slice
                return true
            }
            if key.equals("isMeta") {
                let (valid, value) = s.readOptionalBool()
                guard valid else { return false }
                if value == true {
                    isMeta = true
                    if entryType == .user {
                        ignoreLine = true
                        return false
                    }
                }
                return true
            }
            if key.equals("isCompactSummary") {
                let (valid, value) = s.readOptionalBool()
                guard valid else { return false }
                if value == true {
                    isCompactSummary = true
                    if entryType == .user {
                        ignoreLine = true
                        return false
                    }
                }
                return true
            }
            if key.equals("message") {
                s.skipWhitespace()
                guard s.pos < s.count else { return false }
                guard s.base[s.pos] == 0x7B else { return s.skipValue() }
                hasMessage = true
                return s.scanObject { mKey, ms in
                    if mKey.equals("id") {
                        let (valid, slice) = ms.readOptionalStringSlice()
                        guard valid else { return false }
                        messageIDSlice = slice
                        return true
                    }
                    if mKey.equals("model") {
                        let (valid, slice) = ms.readOptionalStringSlice()
                        guard valid else { return false }
                        modelSlice = slice
                        if entryType == .assistant, let slice, slice.equals("<synthetic>") {
                            ignoreLine = true
                            return false
                        }
                        return true
                    }
                    if mKey.equals("stop_reason") {
                        let (valid, slice) = ms.readOptionalStringSlice()
                        guard valid else { return false }
                        stopReasonSlice = slice
                        return true
                    }
                    if mKey.equals("usage") {
                        ms.skipWhitespace()
                        guard ms.pos < ms.count else { return false }
                        guard ms.base[ms.pos] == 0x7B else { return ms.skipValue() }
                        return ms.scanObject { uKey, us in
                            if uKey.equals("output_tokens") {
                                let (valid, value) = us.readOptionalInt()
                                guard valid else { return false }
                                if let value {
                                    hasOutputTokens = true
                                    outputTokens = value
                                }
                                return true
                            }
                            if uKey.equals("output_tokens_details") {
                                us.skipWhitespace()
                                guard us.pos < us.count else { return false }
                                guard us.base[us.pos] == 0x7B else { return us.skipValue() }
                                return us.scanObject { dKey, ds in
                                    if dKey.equals("thinking_tokens") {
                                        let (valid, value) = ds.readOptionalInt()
                                        guard valid else { return false }
                                        if let value {
                                            hasThinkingTokens = true
                                            thinkingTokens = value
                                        }
                                        return true
                                    }
                                    return ds.skipValue()
                                }
                            }
                            return us.skipValue()
                        }
                    }
                    if mKey.equals("content") {
                        ms.skipWhitespace()
                        guard ms.pos < ms.count else { return false }
                        let first = ms.base[ms.pos]
                        if first == 0x6E {
                            return ms.skipValue()
                        }
                        hasContent = true
                        guard first == 0x5B else {
                            return ms.skipValue()
                        }
                        return ms.scanArray { arrScanner in
                            arrScanner.skipWhitespace()
                            guard arrScanner.pos < arrScanner.count else { return false }
                            guard arrScanner.base[arrScanner.pos] == 0x7B else {
                                return arrScanner.skipValue()
                            }
                            var blockKind: BlockKind = .unknown
                            var blockID: String?
                            var isBash: Bool?
                            var bashCommand: String?
                            var toolUseID: String?
                            var isError = false
                            var deferredInputRange: (Int, Int)?

                            let ok = arrScanner.scanObject { bKey, bs in
                                if bKey.equals("type") {
                                    let (valid, slice) = bs.readOptionalStringSlice()
                                    guard valid else { return false }
                                    if let slice {
                                        if slice.equals("tool_use") {
                                            blockKind = .toolUse
                                        } else if slice.equals("tool_result") {
                                            blockKind = .toolResult
                                        } else {
                                            blockKind = .other
                                        }
                                    }
                                    return true
                                }
                                if blockKind == .other {
                                    return bs.skipValue()
                                }
                                if bKey.equals("id") {
                                    guard entryType != .user && blockKind != .toolResult else { return bs.skipValue() }
                                    let (valid, value) = bs.readOptionalString()
                                    guard valid else { return false }
                                    blockID = value
                                    return true
                                }
                                if bKey.equals("name") {
                                    guard entryType != .user && blockKind != .toolResult else { return bs.skipValue() }
                                    let (valid, slice) = bs.readOptionalStringSlice()
                                    guard valid else { return false }
                                    if let slice {
                                        isBash = slice.equals("Bash")
                                    }
                                    return true
                                }
                                if bKey.equals("tool_use_id") {
                                    guard entryType != .assistant && blockKind != .toolUse else { return bs.skipValue() }
                                    let (valid, value) = bs.readOptionalString()
                                    guard valid else { return false }
                                    toolUseID = value
                                    return true
                                }
                                if bKey.equals("is_error") {
                                    guard entryType != .assistant && blockKind != .toolUse else { return bs.skipValue() }
                                    let (valid, value) = bs.readOptionalBool()
                                    guard valid else { return false }
                                    if let value { isError = value }
                                    return true
                                }
                                if bKey.equals("input") {
                                    guard entryType != .user && blockKind != .toolResult && isBash != false else {
                                        return bs.skipValue()
                                    }
                                    bs.skipWhitespace()
                                    guard bs.pos < bs.count else { return false }
                                    guard bs.base[bs.pos] == 0x7B else { return bs.skipValue() }
                                    if isBash == true {
                                        return bs.scanObject { iKey, ins in
                                            if iKey.equals("command") {
                                                let (valid, value) = ins.readOptionalString()
                                                guard valid else { return false }
                                                bashCommand = value
                                                return true
                                            }
                                            return ins.skipValue()
                                        }
                                    } else {
                                        let start = bs.pos
                                        guard bs.skipValue() else { return false }
                                        deferredInputRange = (start, bs.pos)
                                        return true
                                    }
                                }
                                return bs.skipValue()
                            }
                            guard ok else { return false }
                            if blockKind == .toolResult {
                                hasToolResult = true
                                if let toolUseID {
                                    toolResults.append((toolUseID, isError))
                                }
                            } else if blockKind == .toolUse, let blockID {
                                if isBash == true && bashCommand == nil, let (inStart, inEnd) = deferredInputRange {
                                    var sub = UTF8JSONScanner(base: arrScanner.base, start: inStart, end: inEnd)
                                    _ = sub.scanObject { iKey, ins in
                                        if iKey.equals("command") {
                                            let (valid, value) = ins.readOptionalString()
                                            guard valid else { return false }
                                            bashCommand = value
                                            return true
                                        }
                                        return ins.skipValue()
                                    }
                                }
                                toolUses.append((blockID, isBash == true, bashCommand))
                            }
                            return true
                        }
                    }
                    return ms.skipValue()
                }
            }
            return s.skipValue()
        }

        if ignoreLine || !parsed || !scanner.isAtEnd() { return }
        guard let timestamp else { return }

        switch entryType {
        case .user:
            guard !isMeta, !isCompactSummary, hasMessage, hasContent else { return }
            if !hasToolResult {
                let id: String
                if let uuid = uuidSlice?.decodeString() {
                    id = uuid
                } else {
                    let sid = sessionIDSlice?.decodeString() ?? ""
                    id = "\(sid):\(byteOffset)"
                }
                turn = Turn(id: id, startOffset: byteOffset)
            } else {
                for result in toolResults {
                    toolResultErrors[result.id] = result.isError
                }
            }
            lastRequest = (byteOffset, timestamp)
        case .assistant:
            guard hasMessage,
                  let responseID = messageIDSlice?.decodeString(),
                  let model = modelSlice?.decodeString(),
                  model != Self.syntheticModel,
                  let sessionID = sessionIDSlice?.decodeString() else { return }
            let projectKey = cwdSlice.flatMap { projectKey(for: $0) }

            var state: ResponseState
            if let existing = responses[responseID] {
                state = existing
            } else {
                let turnID = openTurn(responseID: responseID, at: byteOffset)
                let turnStart = turn?.startOffset ?? byteOffset
                let requestedAt = lastRequest.flatMap { $0.offset >= turnStart ? $0.timestamp : nil }
                state = ResponseState(sessionID: sessionID, turnID: turnID, model: model, projectKey: projectKey,
                                      requestedAt: requestedAt, completedAt: timestamp)
                responseOrder.append(responseID)
            }
            state.completedAt = timestamp
            if hasOutputTokens { state.maxOutputTokens = max(state.maxOutputTokens ?? 0, outputTokens) }
            if hasThinkingTokens { state.maxThinkingTokens = max(state.maxThinkingTokens ?? 0, thinkingTokens) }
            for toolUse in toolUses {
                guard state.toolUseIDs.insert(toolUse.id).inserted else { continue }
                if toolUse.isBash, let command = toolUse.command, commandIDs.insert(toolUse.id).inserted {
                    commands.append(CommandState(id: toolUse.id, responseID: responseID, sessionID: sessionID,
                                                 model: model, projectKey: projectKey, executedAt: timestamp,
                                                 command: command))
                }
            }
            if let stopReasonSlice {
                if hasOutputTokens { state.hasFinalUsage = true }
                if stopReasonSlice.equals("end_turn"), turn?.id == state.turnID { turn?.closedAtOffset = byteOffset }
            }
            responses[responseID] = state
        case .unknown:
            return
        }
    }

    public func finish() -> LogParseOutput {
        let outputResponses = responseOrder.compactMap { id -> ModelResponse? in
            guard let state = responses[id] else { return nil }
            return ModelResponse(
                provider: .claude, responseID: id, sessionID: state.sessionID, turnID: state.turnID,
                model: state.model, projectKey: state.projectKey, requestedAt: state.requestedAt,
                completedAt: state.completedAt, outputTokens: state.hasFinalUsage ? state.maxOutputTokens : nil,
                thinkingTokens: state.hasFinalUsage ? state.maxThinkingTokens : nil,
                toolCallCount: state.toolUseIDs.count, hasParallelToolCalls: state.toolUseIDs.count >= 2)
        }
        let outputCommands = commands.map { command in
            ShellCommandEvent(
                provider: .claude, commandID: command.id, responseID: command.responseID,
                sessionID: command.sessionID, model: command.model, projectKey: command.projectKey,
                executedAt: command.executedAt, succeeded: toolResultErrors[command.id].map { !$0 },
                command: command.command)
        }
        return LogParseOutput(responses: outputResponses, commands: outputCommands,
                              resumeByteOffset: turn?.startOffset ?? endOfInput)
    }

    private mutating func openTurn(responseID: String, at byteOffset: Int64) -> String {
        if let turn, turn.closedAtOffset == nil { return turn.id }
        var startOffset = byteOffset
        if let request = lastRequest, request.offset > (turn?.closedAtOffset ?? -1) { startOffset = request.offset }
        turn = Turn(id: responseID, startOffset: startOffset)
        return responseID
    }

    private mutating func projectKey(for slice: UTF8Slice) -> String? {
        if !slice.hasEscape {
            if let lastProjectKey, slice.equalsBytes(lastCwdBytes) {
                return lastProjectKey
            }
            guard let workingDirectory = slice.decodeString() else { return nil }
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
        guard let workingDirectory = slice.decodeString() else { return nil }
        if let key = projectKeys[workingDirectory] { return key }
        let key = ProjectKey.make(workingDirectory: workingDirectory, salt: projectKeySalt)
        projectKeys[workingDirectory] = key
        return key
    }

    private static let syntheticModel = "<synthetic>"

    private static func parseTimestamp(_ text: String) -> Date? {
        if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) {
            return date
        }
        return try? Date(text, strategy: Date.ISO8601FormatStyle())
    }
}

private enum EntryType {
    case unknown
    case user
    case assistant
}

private enum BlockKind {
    case unknown
    case toolUse
    case toolResult
    case other
}

private struct Turn: Sendable {
    let id: String
    let startOffset: Int64
    var closedAtOffset: Int64?
}

private struct ResponseState: Sendable {
    let sessionID: String
    let turnID: String
    let model: String
    let projectKey: String?
    let requestedAt: Date?
    var completedAt: Date
    var maxOutputTokens: Int?
    var maxThinkingTokens: Int?
    var hasFinalUsage = false
    var toolUseIDs: Set<String> = []
}

private struct CommandState: Sendable {
    let id: String
    let responseID: String
    let sessionID: String
    let model: String
    let projectKey: String?
    let executedAt: Date
    let command: String
}
