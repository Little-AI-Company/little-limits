import Foundation

public struct CodexLogParser: Sendable {
    private enum UsageSource: Sendable {
        case tokenCount
        case tokenUsageRecord
    }

    private struct CommandDraft: Sendable {
        let itemID: String
        let executedAt: Date
        let succeeded: Bool?
        let command: String
    }

    private struct ResponseDraft: Sendable {
        let responseID: String
        let resumeOffset: Int64
        let turnID: String
        let model: String?
        let projectKey: String?
        let requestedAt: Date?
        let startedAt: Date
        var completedAt: Date
        var outputTokens: Int?
        var thinkingTokens: Int?
        var usageSource: UsageSource?
        var toolCallCount = 0
        var commands: [CommandDraft] = []
    }

    private let sessionID: String
    private let projectKeySalt: [UInt8]
    private var projectKeys: [String: String] = [:]
    private var lastCwdBytes: [UInt8] = []
    private var lastProjectKey: String?

    private var hasReadSessionMeta = false
    private var providerAccountID: String?
    private var projectKey: String?
    private var model: String?
    private var turnID: String?
    private var turnResumeOffset: Int64?
    private var isInTask = false
    private var isTurnStartedByContext = false

    private var responses: [ResponseDraft] = []
    private var quotaReadings: [LogQuotaReading] = []
    private var acceptsOutput = false
    private var acceptsUsage = false
    private var lastInput: (offset: Int64, timestamp: Date)?
    private var endOffset: Int64 = 0

    public init(filePath: String, projectKeySalt: [UInt8]) {
        sessionID = Self.sessionID(filePath: filePath)
        self.projectKeySalt = projectKeySalt
    }

    public mutating func consume(line: Data, at byteOffset: Int64) {
        line.withUnsafeBytes { raw in
            consume(line: raw.bindMemory(to: UInt8.self), at: byteOffset)
        }
    }

    public mutating func consume(line: UnsafeBufferPointer<UInt8>, at byteOffset: Int64) {
        let count = line.count
        endOffset = max(endOffset, byteOffset + Int64(count) + 1)
        guard count >= 2 else { return }

        var scanner = UTF8JSONScanner(buffer: line)
        var topType: TopType = .none
        var timestamp: Date?
        var payloadRange: (Int, Int)?
        var parsedPayload = ParsedPayload()
        var parsedInline = false

        let hasSessionMetaAlready = hasReadSessionMeta
        let ok = scanner.scanObject { key, s in
            if key.equals("timestamp") {
                let (valid, slice) = s.readOptionalStringSlice()
                guard valid else { return false }
                if let slice {
                    if !slice.hasEscape {
                        timestamp = FastISO8601.parse(slice.rawBuffer)
                    } else if let str = slice.decodeString() {
                        timestamp = str.utf8.withContiguousStorageIfAvailable { FastISO8601.parse($0) }
                            ?? Self.date(str)
                    }
                }
                return true
            }
            if key.equals("type") {
                let (valid, slice) = s.readOptionalStringSlice()
                guard valid else { return false }
                if let slice {
                    topType = TopType.classify(slice)
                }
                return true
            }
            if key.equals("payload") {
                s.skipWhitespace()
                guard s.pos < s.count else { return false }
                guard s.base[s.pos] == 0x7B else { return s.skipValue() }
                if topType != .none {
                    parsedInline = true
                    return Self.parsePayload(for: topType, skipSessionMeta: hasSessionMetaAlready,
                                             scanner: &s, into: &parsedPayload)
                } else {
                    let start = s.pos
                    guard s.skipValue() else { return false }
                    payloadRange = (start, s.pos)
                    return true
                }
            }
            return s.skipValue()
        }

        guard ok, scanner.isAtEnd(), let timestamp, topType != .none else { return }

        if !parsedInline, let (pStart, pEnd) = payloadRange {
            var sub = UTF8JSONScanner(base: scanner.base, start: pStart, end: pEnd)
            guard Self.parsePayload(for: topType, skipSessionMeta: hasSessionMetaAlready,
                                    scanner: &sub, into: &parsedPayload) else { return }
        }

        switch topType {
        case .sessionMeta:
            guard !hasReadSessionMeta else { return }
            hasReadSessionMeta = true
            providerAccountID = parsedPayload.creatorAccountID
            if let cwd = parsedPayload.cwdSlice { setWorkingDirectory(cwd) }
        case .turnContext:
            if !isInTask && !isTurnStartedByContext {
                turnResumeOffset = byteOffset
                isTurnStartedByContext = true
            }
            model = parsedPayload.model
            if let cwd = parsedPayload.cwdSlice { setWorkingDirectory(cwd) }
            endResponse()
        case .responseItem:
            applyResponseItem(parsedPayload, at: byteOffset, timestamp: timestamp)
        case .eventMsg:
            applyEvent(parsedPayload.eventKind, parsedPayload, at: byteOffset, timestamp: timestamp)
        case .directEvent(let kind):
            applyEvent(kind, parsedPayload, at: byteOffset, timestamp: timestamp)
        case .other, .none:
            break
        }
    }

    public func finish() -> LogParseOutput {
        let isTurnOpen = isInTask || isTurnStartedByContext
        let pendingTurnOffset = isTurnOpen ? [turnResumeOffset, lastInput?.offset].compactMap { $0 }.min() : nil
        let resumeOffset = responses.last?.resumeOffset ?? pendingTurnOffset ?? endOffset
        var output = LogParseOutput(quotaReadings: quotaReadings, resumeByteOffset: resumeOffset)
        for draft in responses {
            guard let model = draft.model else { continue }
            output.responses.append(ModelResponse(
                provider: .codex, responseID: draft.responseID, sessionID: sessionID, turnID: draft.turnID,
                model: model, projectKey: draft.projectKey, requestedAt: draft.requestedAt,
                completedAt: draft.completedAt, outputTokens: draft.outputTokens, thinkingTokens: draft.thinkingTokens,
                toolCallCount: draft.toolCallCount,
                hasParallelToolCalls: draft.toolCallCount >= 2 || draft.commands.count >= 2))
            output.commands += draft.commands.map { command in
                ShellCommandEvent(provider: .codex, commandID: "\(sessionID):\(command.itemID)",
                                  responseID: draft.responseID, sessionID: sessionID, model: model,
                                  projectKey: draft.projectKey, executedAt: command.executedAt,
                                  succeeded: command.succeeded, command: command.command)
            }
        }
        return output
    }

    private static func parsePayload(for topType: TopType, skipSessionMeta: Bool,
                                     scanner: inout UTF8JSONScanner, into out: inout ParsedPayload) -> Bool {
        switch topType {
        case .sessionMeta:
            if skipSessionMeta { return scanner.skipValue() }
            return scanner.scanObject { key, s in
                if key.equals("creator_account_id") {
                    let (valid, val) = s.readOptionalString()
                    guard valid else { return false }
                    out.creatorAccountID = val
                    return true
                }
                if key.equals("cwd") {
                    let (valid, slice) = s.readOptionalStringSlice()
                    guard valid else { return false }
                    out.cwdSlice = slice
                    return true
                }
                return s.skipValue()
            }
        case .turnContext:
            return scanner.scanObject { key, s in
                if key.equals("model") {
                    let (valid, val) = s.readOptionalString()
                    guard valid else { return false }
                    out.model = val
                    return true
                }
                if key.equals("cwd") {
                    let (valid, slice) = s.readOptionalStringSlice()
                    guard valid else { return false }
                    out.cwdSlice = slice
                    return true
                }
                return s.skipValue()
            }
        case .responseItem:
            return scanner.scanObject { key, s in
                if key.equals("type") {
                    let (valid, slice) = s.readOptionalStringSlice()
                    guard valid else { return false }
                    if let slice { out.responseItemKind = ResponseItemKind.classify(slice) }
                    return true
                }
                if key.equals("role") {
                    guard out.responseItemKind == .none || out.responseItemKind == .message else {
                        return s.skipValue()
                    }
                    let (valid, slice) = s.readOptionalStringSlice()
                    guard valid else { return false }
                    if let slice {
                        if slice.equals("assistant") { out.messageRole = .assistant }
                        else if slice.equals("user") { out.messageRole = .user }
                    }
                    return true
                }
                return s.skipValue()
            }
        case .eventMsg:
            return parseEventPayload(knownKind: nil, scanner: &scanner, into: &out)
        case .directEvent(let kind):
            return parseEventPayload(knownKind: kind, scanner: &scanner, into: &out)
        case .other, .none:
            return scanner.skipValue()
        }
    }

    private static func parseEventPayload(knownKind: EventKind?, scanner: inout UTF8JSONScanner,
                                          into out: inout ParsedPayload) -> Bool {
        var kind = knownKind ?? .none
        let ok = scanner.scanObject { key, s in
            if knownKind == nil, key.equals("type") {
                let (valid, slice) = s.readOptionalStringSlice()
                guard valid else { return false }
                if let slice { kind = EventKind.classify(slice) }
                return true
            }
            switch kind {
            case .taskComplete, .turnAborted, .userMessage, .other:
                return s.skipValue()
            default:
                break
            }
            if key.equals("turn_id"), kind == .none || kind == .taskStarted {
                let (valid, val) = s.readOptionalString()
                guard valid else { return false }
                out.turnID = val
                return true
            }
            if key.equals("usage"), kind == .none || kind == .tokenUsageRecord {
                return parseUsageObject(&s, into: &out.usageRecord)
            }
            if key.equals("info"), kind == .none || kind == .tokenCount {
                s.skipWhitespace()
                guard s.pos < s.count else { return false }
                guard s.base[s.pos] == 0x7B else { return s.skipValue() }
                return s.scanObject { iKey, ins in
                    if iKey.equals("last_token_usage") {
                        return parseUsageObject(&ins, into: &out.tokenCountUsage)
                    }
                    return ins.skipValue()
                }
            }
            if key.equals("rate_limits"), kind == .none || kind == .tokenCount {
                return parseRateLimits(&s, into: &out.rateLimits)
            }
            if key.equals("item"), kind == .none || kind == .itemCompleted {
                return parseCompletedItem(&s, into: &out.completedItem)
            }
            return s.skipValue()
        }
        out.eventKind = kind
        return ok
    }

    private static func parseUsageObject(_ s: inout UTF8JSONScanner, into target: inout ParsedUsage?) -> Bool {
        s.skipWhitespace()
        guard s.pos < s.count else { return false }
        guard s.base[s.pos] == 0x7B else { return s.skipValue() }
        var usage = ParsedUsage()
        let ok = s.scanObject { key, us in
            if key.equals("output_tokens") {
                let (valid, val) = us.readOptionalInt()
                guard valid else { return false }
                usage.outputTokens = val
                return true
            }
            if key.equals("reasoning_output_tokens") {
                let (valid, val) = us.readOptionalInt()
                guard valid else { return false }
                usage.reasoningTokens = val
                return true
            }
            return us.skipValue()
        }
        if ok { target = usage }
        return ok
    }

    private static func parseRateLimits(_ s: inout UTF8JSONScanner, into target: inout ParsedRateLimits?) -> Bool {
        s.skipWhitespace()
        guard s.pos < s.count else { return false }
        guard s.base[s.pos] == 0x7B else { return s.skipValue() }
        var limits = ParsedRateLimits()
        let ok = s.scanObject { key, ls in
            if key.equals("limit_id") {
                let (valid, val) = ls.readOptionalString()
                guard valid else { return false }
                limits.limitID = val
                return true
            }
            if key.equals("primary") {
                return parseRateLimitWindow(&ls, into: &limits.primary)
            }
            if key.equals("secondary") {
                return parseRateLimitWindow(&ls, into: &limits.secondary)
            }
            return ls.skipValue()
        }
        if ok { target = limits }
        return ok
    }

    private static func parseRateLimitWindow(_ s: inout UTF8JSONScanner, into target: inout ParsedRateLimitWindow?) -> Bool {
        s.skipWhitespace()
        guard s.pos < s.count else { return false }
        guard s.base[s.pos] == 0x7B else { return s.skipValue() }
        var window = ParsedRateLimitWindow()
        let ok = s.scanObject { key, ws in
            if key.equals("used_percent") {
                let (valid, val) = ws.readOptionalDouble()
                guard valid else { return false }
                window.usedPercent = val
                return true
            }
            if key.equals("resets_at") {
                let (valid, val) = ws.readOptionalDouble()
                guard valid else { return false }
                window.resetsAt = val
                return true
            }
            if key.equals("window_minutes") {
                let (valid, val) = ws.readOptionalInt()
                guard valid else { return false }
                window.windowMinutes = val
                return true
            }
            return ws.skipValue()
        }
        if ok { target = window }
        return ok
    }

    private static func parseCompletedItem(_ s: inout UTF8JSONScanner, into target: inout ParsedCompletedItem?) -> Bool {
        s.skipWhitespace()
        guard s.pos < s.count else { return false }
        guard s.base[s.pos] == 0x7B else { return s.skipValue() }
        var item = ParsedCompletedItem()
        let ok = s.scanObject { key, its in
            if key.equals("type") {
                let (valid, slice) = its.readOptionalStringSlice()
                guard valid else { return false }
                if let slice {
                    item.isAgentOutput = slice.equals("AgentMessage") || slice.equals("Reasoning")
                }
                return true
            }
            if key.equals("source") {
                let (valid, slice) = its.readOptionalStringSlice()
                guard valid else { return false }
                if let slice, slice.equals("user_shell") {
                    item.isUserShell = true
                }
                return true
            }
            if key.equals("id") {
                let (valid, val) = its.readOptionalString()
                guard valid else { return false }
                item.id = val
                return true
            }
            if key.equals("exit_code") {
                let (valid, val) = its.readOptionalInt()
                guard valid else { return false }
                item.exitCode = val
                return true
            }
            if key.equals("command") {
                its.skipWhitespace()
                guard its.pos < its.count else { return false }
                let first = its.base[its.pos]
                if first == 0x22 {
                    guard let text = its.readString() else { return false }
                    item.command = text
                    return true
                }
                if first == 0x5B {
                    var args: [String] = []
                    var allStrings = true
                    let arrOk = its.scanArray { arrS in
                        arrS.skipWhitespace()
                        guard arrS.pos < arrS.count else { return false }
                        if arrS.base[arrS.pos] == 0x22 {
                            guard let str = arrS.readString() else { return false }
                            if allStrings { args.append(str) }
                            return true
                        }
                        allStrings = false
                        return arrS.skipValue()
                    }
                    guard arrOk else { return false }
                    if allStrings { item.command = Self.commandText(arguments: args) }
                    return true
                }
                return its.skipValue()
            }
            if key.equals("duration") {
                its.skipWhitespace()
                guard its.pos < its.count else { return false }
                guard its.base[its.pos] == 0x7B else { return its.skipValue() }
                return its.scanObject { dKey, ds in
                    if dKey.equals("secs") {
                        let (valid, val) = ds.readOptionalDouble()
                        guard valid else { return false }
                        item.durationSecs = val
                        return true
                    }
                    if dKey.equals("nanos") {
                        let (valid, val) = ds.readOptionalDouble()
                        guard valid else { return false }
                        item.durationNanos = val
                        return true
                    }
                    return ds.skipValue()
                }
            }
            return its.skipValue()
        }
        if ok { target = item }
        return ok
    }

    private mutating func applyResponseItem(_ payload: ParsedPayload, at byteOffset: Int64, timestamp: Date) {
        switch payload.responseItemKind {
        case .message:
            switch payload.messageRole {
            case .assistant: addOutput(at: byteOffset, timestamp: timestamp, isToolCall: false)
            case .user: receiveInput(at: byteOffset, timestamp: timestamp)
            case .none: break
            }
        case .reasoning:
            addOutput(at: byteOffset, timestamp: timestamp, isToolCall: false)
        case .toolCall:
            addOutput(at: byteOffset, timestamp: timestamp, isToolCall: true)
        case .toolOutput:
            receiveInput(at: byteOffset, timestamp: timestamp)
        case .agentMessage:
            lastInput = (byteOffset, timestamp)
        case .none:
            break
        }
    }

    private mutating func applyEvent(_ event: EventKind, _ payload: ParsedPayload, at byteOffset: Int64,
                                     timestamp: Date) {
        switch event {
        case .taskStarted:
            if isInTask || !isTurnStartedByContext {
                turnResumeOffset = byteOffset
            }
            isTurnStartedByContext = false
            isInTask = true
            turnID = payload.turnID ?? "\(sessionID):\(byteOffset)"
            endResponse()
        case .taskComplete, .turnAborted:
            isInTask = false
            isTurnStartedByContext = false
            turnID = nil
            endResponse()
        case .userMessage:
            receiveInput(at: byteOffset, timestamp: timestamp)
        case .tokenUsageRecord:
            readUsage(payload.usageRecord, source: .tokenUsageRecord, timestamp: timestamp)
        case .tokenCount:
            readUsage(payload.tokenCountUsage, source: .tokenCount, timestamp: timestamp)
            readRateLimits(payload.rateLimits, observedAt: timestamp)
        case .itemCompleted:
            readCompletedItem(payload.completedItem, at: byteOffset, timestamp: timestamp)
        case .other, .none:
            break
        }
    }

    private mutating func addOutput(at byteOffset: Int64, timestamp: Date, isToolCall: Bool) {
        if !acceptsOutput {
            let responseID = "\(sessionID):\(byteOffset)"
            let resumeOffset = min(turnResumeOffset ?? byteOffset, lastInput?.offset ?? byteOffset)
            if turnResumeOffset != nil { turnResumeOffset = resumeOffset }
            responses.append(ResponseDraft(responseID: responseID, resumeOffset: resumeOffset,
                                           turnID: turnID ?? responseID, model: model, projectKey: projectKey,
                                           requestedAt: lastInput?.timestamp, startedAt: timestamp,
                                           completedAt: timestamp))
            lastInput = nil
            acceptsOutput = true
        }
        acceptsUsage = true
        isTurnStartedByContext = false
        responses[responses.count - 1].completedAt = timestamp
        if isToolCall { responses[responses.count - 1].toolCallCount += 1 }
    }

    private mutating func readUsage(_ usage: ParsedUsage?, source: UsageSource, timestamp: Date) {
        guard let usage, acceptsUsage, let index = responses.indices.last else { return }
        switch (responses[index].usageSource, source) {
        case (nil, _), (.tokenCount, .tokenUsageRecord): break
        default: return
        }
        responses[index].outputTokens = usage.outputTokens
        responses[index].thinkingTokens = usage.reasoningTokens
        responses[index].usageSource = source
        responses[index].completedAt = timestamp
        acceptsOutput = false
    }

    private mutating func readCompletedItem(_ item: ParsedCompletedItem?, at byteOffset: Int64, timestamp: Date) {
        if item?.isAgentOutput == true {
            addOutput(at: byteOffset, timestamp: timestamp, isToolCall: false)
        }
        guard let item, !item.isUserShell, let command = item.command,
              let itemID = item.id, let index = commandOwnerIndex(item, completedAt: timestamp)
        else { return }
        responses[index].commands.append(CommandDraft(itemID: itemID, executedAt: timestamp,
                                                      succeeded: item.exitCode.map { $0 == 0 },
                                                      command: command))
    }

    private func commandOwnerIndex(_ item: ParsedCompletedItem, completedAt: Date) -> Int? {
        guard let seconds = item.durationSecs else { return responses.indices.last }
        let startedAt = completedAt.addingTimeInterval(-(seconds + (item.durationNanos ?? 0) / 1e9))
        let threshold = startedAt.addingTimeInterval(Self.commandStartTolerance)
        return responses.lastIndex { $0.startedAt <= threshold }
    }

    private static let commandStartTolerance: TimeInterval = 1

    private static func commandText(arguments: [String]) -> String? {
        guard !arguments.isEmpty else { return nil }
        let shell = arguments[0].split(separator: "/").last
        if arguments.count == 3, let shell,
           (shell == "bash" || shell == "sh" || shell == "zsh"),
           (arguments[1] == "-c" || arguments[1] == "-lc") {
            return arguments[2]
        }
        return arguments.joined(separator: " ")
    }

    private mutating func readRateLimits(_ rateLimits: ParsedRateLimits?, observedAt: Date) {
        guard let rateLimits, let providerAccountID else { return }
        let limitID = rateLimits.limitID ?? "codex"
        if let primary = rateLimits.primary, let usedPercent = primary.usedPercent {
            quotaReadings.append(LogQuotaReading(
                providerAccountID: providerAccountID, windowID: limitID + "_primary", usedPercent: usedPercent,
                resetsAt: primary.resetsAt.map(Date.init(timeIntervalSince1970:)),
                windowDurationMinutes: primary.windowMinutes, observedAt: observedAt))
        }
        if let secondary = rateLimits.secondary, let usedPercent = secondary.usedPercent {
            quotaReadings.append(LogQuotaReading(
                providerAccountID: providerAccountID, windowID: limitID + "_secondary", usedPercent: usedPercent,
                resetsAt: secondary.resetsAt.map(Date.init(timeIntervalSince1970:)),
                windowDurationMinutes: secondary.windowMinutes, observedAt: observedAt))
        }
    }

    private mutating func receiveInput(at byteOffset: Int64, timestamp: Date) {
        lastInput = (byteOffset, timestamp)
        acceptsOutput = false
    }

    private mutating func endResponse() {
        acceptsOutput = false
        acceptsUsage = false
    }

    private mutating func setWorkingDirectory(_ slice: UTF8Slice) {
        if !slice.hasEscape {
            if let lastProjectKey, slice.equalsBytes(lastCwdBytes) {
                projectKey = lastProjectKey
                return
            }
            guard let path = slice.decodeString() else { return }
            let key: String
            if let existing = projectKeys[path] {
                key = existing
            } else {
                key = ProjectKey.make(workingDirectoryUTF8: slice.rawBuffer, salt: projectKeySalt)
                projectKeys[path] = key
            }
            lastCwdBytes.removeAll(keepingCapacity: true)
            lastCwdBytes.append(contentsOf: slice.rawBuffer)
            lastProjectKey = key
            projectKey = key
            return
        }
        guard let path = slice.decodeString() else { return }
        if let existing = projectKeys[path] {
            projectKey = existing
        } else {
            let key = ProjectKey.make(workingDirectory: path, salt: projectKeySalt)
            projectKeys[path] = key
            projectKey = key
        }
    }

    private static func sessionID(filePath: String) -> String {
        var name = filePath.split(separator: "/").last ?? Substring(filePath)
        for suffix in [".zst", ".jsonl"] where name.hasSuffix(suffix) { name = name.dropLast(suffix.count) }
        if let separator = name.lastIndex(of: "_"),
           UUID(uuidString: String(name[name.index(after: separator)...])) != nil {
            name = name[..<separator]
        }
        let identifier = String(name.suffix(36))
        return UUID(uuidString: identifier) == nil ? String(name) : identifier
    }

    private static func date(_ text: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
            ?? (try? Date.ISO8601FormatStyle().parse(text))
    }
}

private enum TopType: Equatable {
    case none
    case sessionMeta
    case turnContext
    case responseItem
    case eventMsg
    case directEvent(EventKind)
    case other

    static func classify(_ slice: UTF8Slice) -> TopType {
        if slice.equals("response_item") { return .responseItem }
        if slice.equals("event_msg") { return .eventMsg }
        if slice.equals("turn_context") { return .turnContext }
        if slice.equals("session_meta") { return .sessionMeta }
        let direct = EventKind.classify(slice)
        if direct != .other { return .directEvent(direct) }
        return .other
    }
}

private enum ResponseItemKind {
    case none
    case message
    case reasoning
    case toolCall
    case toolOutput
    case agentMessage

    static func classify(_ slice: UTF8Slice) -> ResponseItemKind {
        if slice.equals("message") { return .message }
        if slice.equals("reasoning") { return .reasoning }
        if slice.equals("function_call") || slice.equals("custom_tool_call") || slice.equals("local_shell_call")
            || slice.equals("web_search_call") || slice.equals("tool_search_call")
            || slice.equals("image_generation_call") {
            return .toolCall
        }
        if slice.equals("function_call_output") || slice.equals("custom_tool_call_output")
            || slice.equals("tool_search_output") {
            return .toolOutput
        }
        if slice.equals("agent_message") { return .agentMessage }
        return .none
    }
}

private enum MessageRole {
    case none
    case assistant
    case user
}

private enum EventKind: Equatable {
    case none
    case taskStarted
    case taskComplete
    case turnAborted
    case userMessage
    case tokenUsageRecord
    case tokenCount
    case itemCompleted
    case other

    static func classify(_ slice: UTF8Slice) -> EventKind {
        if slice.equals("item_completed") { return .itemCompleted }
        if slice.equals("token_count") { return .tokenCount }
        if slice.equals("token_usage_record") { return .tokenUsageRecord }
        if slice.equals("task_started") { return .taskStarted }
        if slice.equals("task_complete") { return .taskComplete }
        if slice.equals("turn_aborted") { return .turnAborted }
        if slice.equals("user_message") { return .userMessage }
        return .other
    }
}

private struct ParsedUsage {
    var outputTokens: Int?
    var reasoningTokens: Int?
}

private struct ParsedRateLimitWindow {
    var usedPercent: Double?
    var resetsAt: Double?
    var windowMinutes: Int?
}

private struct ParsedRateLimits {
    var limitID: String?
    var primary: ParsedRateLimitWindow?
    var secondary: ParsedRateLimitWindow?
}

private struct ParsedCompletedItem {
    var isAgentOutput = false
    var isUserShell = false
    var id: String?
    var exitCode: Int?
    var command: String?
    var durationSecs: Double?
    var durationNanos: Double?
}

private struct ParsedPayload {
    var creatorAccountID: String?
    var cwdSlice: UTF8Slice?
    var model: String?
    var responseItemKind: ResponseItemKind = .none
    var messageRole: MessageRole = .none
    var eventKind: EventKind = .none
    var turnID: String?
    var usageRecord: ParsedUsage?
    var tokenCountUsage: ParsedUsage?
    var rateLimits: ParsedRateLimits?
    var completedItem: ParsedCompletedItem?
}
