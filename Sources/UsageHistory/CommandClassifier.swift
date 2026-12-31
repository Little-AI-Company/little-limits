import Foundation

public enum CommandClassifier {
    public static let version = 2

    public static func classify(_ command: String) -> CommandClassification {
        var copy = command
        let elements = copy.withUTF8 { bytes in
            var parser = ShellParser(bytes)
            return parser.parse()
        }

        var searchProgram = SearchProgram.none
        var pipesIntoHeadOrTail = false
        var runsGitStatus = false
        var runsGitCommit = false
        var runsSavedScript = false
        var inlineScript: (interpreter: InlineInterpreter, body: String)?
        var programSequence = ""
        var pendingSeparator: Separator?
        var pipelineCommands: [ParsedCommand] = []

        for element in elements {
            switch element {
            case .separator(let separator):
                switch separator {
                case .group:
                    break
                case .newline:
                    if pendingSeparator == nil { pendingSeparator = .newline }
                default:
                    pendingSeparator = separator
                }
            case .command(let command):
                guard let invocation = Invocation(command) else { continue }
                var readsPipe = false
                if programSequence.isEmpty {
                    pipelineCommands.removeAll(keepingCapacity: true)
                } else {
                    let separator = pendingSeparator ?? .sequence
                    readsPipe = separator == .pipe
                    if separator != .pipe { pipelineCommands.removeAll(keepingCapacity: true) }
                    programSequence += separator.rendered
                    if separator == .pipe, invocation.program == "head" || invocation.program == "tail" {
                        pipesIntoHeadOrTail = true
                    }
                }
                programSequence += invocation.display
                pendingSeparator = nil

                let readsStandardInput = readsPipe || invocation.command.standardInputBody != nil
                if searchProgram == .none, invocation.searchesFiles(readsStandardInput: readsStandardInput) {
                    searchProgram = invocation.searchProgram
                }
                if invocation.program == "git" {
                    let subcommand = invocation.gitSubcommandCache
                    if subcommand == "status" { runsGitStatus = true }
                    else if subcommand == "commit" { runsGitCommit = true }
                }
                if let interpreter = invocation.interpreter {
                    var pipedBody: String?
                    for prior in pipelineCommands.reversed() {
                        if let body = prior.standardInputBody {
                            pipedBody = body
                            break
                        }
                    }
                    switch interpreterInput(interpreter, invocation: invocation, pipedBody: pipedBody) {
                    case .inline(let body):
                        if inlineScript == nil { inlineScript = (interpreter, body) }
                    case .savedScript:
                        runsSavedScript = true
                    case .none:
                        break
                    }
                }
                pipelineCommands.append(command)
            }
        }

        let isInlinePython = inlineScript?.interpreter == .python
        return CommandClassification(
            searchProgram: searchProgram,
            pipesIntoHeadOrTail: pipesIntoHeadOrTail,
            runsGitStatus: runsGitStatus,
            runsGitCommit: runsGitCommit,
            inlineInterpreter: inlineScript?.interpreter ?? .none,
            runsSavedScript: runsSavedScript,
            inlineScriptPurpose: isInlinePython ? inlineScript.map { PythonSource($0.body).purpose } : nil,
            inlineScriptLineCount: inlineScript.map { lineCount(of: $0.body) },
            programSequence: programSequence)
    }
}

// MARK: - Program resolution

private struct Invocation {
    let program: String?
    let display: String
    let arguments: ArraySlice<ShellWord>
    let command: ParsedCommand
    let gitSubcommandCache: String?

    init?(_ command: ParsedCommand) {
        var words = command.words[...]
        stripping: while let first = words.first {
            if first.isAssignment {
                words.removeFirst()
                continue
            }
            if first.isUnquoted {
                if shellKeywords.contains(first.text) {
                    words.removeFirst()
                    continue
                }
                if compoundHeaderKeywords.contains(first.text) { return nil }
            }
            switch Self.identity(of: first).program {
            case "sudo":
                words.removeFirst()
                skipOptions(&words, takingArguments: sudoOptionsTakingArguments)
            case "env":
                words.removeFirst()
                skipOptions(&words, takingArguments: envOptionsTakingArguments)
            case "time":
                words.removeFirst()
                skipOptions(&words, takingArguments: timeOptionsTakingArguments)
            case "command":
                var hasV = false
                for w in words.dropFirst() {
                    guard w.text.hasPrefix("-") else { break }
                    if w.text.contains("v") || w.text.contains("V") { hasV = true; break }
                }
                if hasV { break stripping }
                words.removeFirst()
                skipOptions(&words, takingArguments: emptyOptionsSet)
            default:
                break stripping
            }
        }
        guard let programWord = words.popFirst() else { return nil }

        let identity = Self.identity(of: programWord)
        let gitSub = identity.program == "git" ? gitSubcommand(words) : nil
        var display = identity.display
        if let subcommand = Self.allowListedSubcommand(program: identity.program, arguments: words,
                                                       gitSubcommand: gitSub) {
            display += " " + subcommand
        }
        for redirection in command.redirections {
            switch redirection.kind {
            case .hereDocument: display += " <<heredoc"
            case .hereString: display += " <<<string"
            case .input, .other: break
            }
        }
        program = identity.program
        self.display = display
        arguments = words
        self.command = command
        gitSubcommandCache = gitSub
    }

    var searchProgram: SearchProgram {
        switch program {
        case "grep", "egrep", "fgrep": .grep
        case "rg": .ripgrep
        default: .none
        }
    }

    func searchesFiles(readsStandardInput: Bool) -> Bool {
        let optionsTakingArguments: Set<String>
        switch searchProgram {
        case .grep: optionsTakingArguments = grepOptionsTakingArguments
        case .ripgrep: optionsTakingArguments = ripgrepOptionsTakingArguments
        case .none: return false
        }
        var remaining = arguments
        var patternIsOption = false
        var isRecursiveGrep = false
        var operands: [String] = []
        while let argument = remaining.popFirst() {
            let text = argument.text
            if text == "--" {
                operands += remaining.map(\.text)
                break
            }
            guard text.hasPrefix("-"), text != "-" else {
                operands.append(text)
                continue
            }
            if text.hasPrefix("--") {
                let name = text.split(separator: "=", maxSplits: 1).first.map(String.init) ?? text
                if patternOptions.contains(name) { patternIsOption = true }
                if searchProgram == .grep, recursiveGrepOptions.contains(name) { isRecursiveGrep = true }
                if optionsTakingArguments.contains(text) { _ = remaining.popFirst() }
                continue
            }
            var group = text.dropFirst()
            while let letter = group.popFirst() {
                let option = "-" + String(letter)
                if searchProgram == .grep, recursiveGrepOptions.contains(option) { isRecursiveGrep = true }
                guard optionsTakingArguments.contains(option) else { continue }
                if patternOptions.contains(option) { patternIsOption = true }
                if group.isEmpty { _ = remaining.popFirst() }
                break
            }
        }
        let paths = operands.dropFirst(patternIsOption ? 0 : 1)
        if paths.contains(where: { $0 != "-" }) { return true }
        if !paths.isEmpty { return false }
        return isRecursiveGrep || !readsStandardInput
    }

    var interpreter: InlineInterpreter? {
        guard let program else { return nil }
        if isPythonName(program) { return .python }
        if program == "node" { return .javascript }
        return nil
    }

    private static func identity(of word: ShellWord) -> (program: String?, display: String) {
        guard word.isLiteral, !word.text.isEmpty else { return (nil, "<other>") }
        let name: String
        let utf8 = word.text.utf8
        if let lastSlash = utf8.lastIndex(of: 0x2F) {
            let after = utf8.index(after: lastSlash)
            if after < utf8.endIndex {
                name = String(decoding: utf8[after...], as: UTF8.self)
            } else {
                let trimmed = word.text.split(separator: "/").last.map(String.init)
                guard let trimmed, isAllowListedProgram(trimmed) else { return (nil, "<other>") }
                return (trimmed, trimmed)
            }
        } else {
            name = word.text
        }
        guard isAllowListedProgram(name) else { return (nil, "<other>") }
        return (name, name)
    }

    private static func allowListedSubcommand(program: String?, arguments: ArraySlice<ShellWord>,
                                              gitSubcommand: String?) -> String? {
        switch program {
        case "git":
            guard let gitSubcommand, allowedGitSubcommands.contains(gitSubcommand) else { return nil }
            return gitSubcommand
        case "npm":
            guard let sub = firstOperand(arguments, optionsTakingArguments: npmOptionsTakingArguments),
                  allowedNpmSubcommands.contains(sub) else { return nil }
            return sub
        case "swift":
            guard let sub = firstOperand(arguments, optionsTakingArguments: emptyOptionsSet),
                  allowedBuildTestSubcommands.contains(sub) else { return nil }
            return sub
        case "cargo":
            guard let sub = firstOperand(arguments.drop { $0.text.hasPrefix("+") },
                                         optionsTakingArguments: cargoOptionsTakingArguments),
                  allowedBuildTestSubcommands.contains(sub) else { return nil }
            return sub
        default:
            return nil
        }
    }
}

private let emptyOptionsSet: Set<String> = []

private let sudoOptionsTakingArguments: Set<String> = [
    "-u", "--user", "-g", "--group", "-h", "--host", "-p", "--prompt", "-C", "--close-from",
    "-D", "--chdir", "-R", "--chroot", "-r", "--role", "-t", "--type", "-T", "--command-timeout",
    "-U", "--other-user"
]

private let envOptionsTakingArguments: Set<String> = ["-u", "--unset", "-C", "--chdir", "-S", "--split-string"]

private let timeOptionsTakingArguments: Set<String> = ["-f", "--format", "-o", "--output"]

private let gitOptionsTakingArguments: Set<String> = [
    "-C", "-c", "--git-dir", "--work-tree", "--namespace", "--super-prefix", "--config-env"
]

private let npmOptionsTakingArguments: Set<String> = ["--prefix", "-w", "--workspace"]

private let cargoOptionsTakingArguments: Set<String> = ["--config", "-Z", "--color", "-C"]

private let allowedGitSubcommands: Set<String> = [
    "status", "commit", "diff", "log", "add", "push", "pull", "checkout", "switch", "rebase", "grep"
]

private let allowedNpmSubcommands: Set<String> = ["run", "test"]

private let allowedBuildTestSubcommands: Set<String> = ["build", "test"]

private let nodeCodeOptions: Set<String> = ["-e", "--eval", "-p", "--print"]

private let nodeOptionsTakingArguments: Set<String> = [
    "-r", "--require", "--import", "--loader", "--experimental-loader", "-C", "--conditions", "--input-type",
    "--env-file", "--title", "--inspect-port", "--debug-port"
]

private let shellKeywords: Set<String> = [
    "!", "{", "}", "if", "then", "else", "elif", "fi", "do", "done", "while", "until", "esac"
]

private let compoundHeaderKeywords: Set<String> = ["for", "select", "function"]

private let patternOptions: Set<String> = ["-e", "-f", "--regexp", "--file"]

private let recursiveGrepOptions: Set<String> = ["-r", "-R", "--recursive", "--dereference-recursive"]

private let grepOptionsTakingArguments: Set<String> = [
    "-e", "-f", "-A", "-B", "-C", "-m", "-d", "-D", "--regexp", "--file", "--after-context", "--before-context",
    "--context", "--max-count", "--directories", "--devices", "--label", "--include", "--exclude", "--exclude-dir",
    "--binary-files"
]

private let ripgrepOptionsTakingArguments: Set<String> = [
    "-e", "-f", "-g", "-t", "-T", "-A", "-B", "-C", "-m", "-M", "-j", "-r", "-E", "-d", "--regexp", "--file",
    "--glob", "--iglob", "--type", "--type-not", "--type-add", "--after-context", "--before-context", "--context",
    "--max-count", "--max-columns", "--threads", "--replace", "--encoding", "--max-depth", "--max-filesize",
    "--sort", "--sortr", "--color", "--colors", "--path-separator", "--pre", "--pre-glob", "--context-separator",
    "--field-match-separator", "--field-context-separator", "--ignore-file", "--engine", "--dfa-size-limit",
    "--regex-size-limit"
]

private func skipOptions(_ words: inout ArraySlice<ShellWord>, takingArguments: Set<String>) {
    while let option = words.first, option.text.hasPrefix("-") {
        words.removeFirst()
        if option.text == "--" { return }
        if takingArguments.contains(option.text) { _ = words.popFirst() }
    }
}

private func gitSubcommand(_ arguments: ArraySlice<ShellWord>) -> String? {
    firstOperand(arguments, optionsTakingArguments: gitOptionsTakingArguments)
}

private func firstOperand(_ arguments: ArraySlice<ShellWord>, optionsTakingArguments: Set<String>) -> String? {
    var remaining = arguments
    while let argument = remaining.popFirst() {
        if !takingArgumentsIsEmpty(optionsTakingArguments) && optionsTakingArguments.contains(argument.text) {
            _ = remaining.popFirst()
        } else if !argument.text.hasPrefix("-") {
            return argument.text
        }
    }
    return nil
}

@inline(__always)
private func takingArgumentsIsEmpty(_ set: Set<String>) -> Bool { set.isEmpty }

private func isPythonName(_ name: String) -> Bool {
    guard name.hasPrefix("python") else { return false }
    let version = name.dropFirst("python".count)
    let parts = version.split(separator: ".", omittingEmptySubsequences: false)
    return parts.count <= 2 && parts.enumerated().allSatisfy { index, part in
        (index == 0 || !part.isEmpty) && part.allSatisfy(\.isASCIIDigit)
    }
}

private let allowListedPrograms: Set<String> = [
    "sh", "bash", "zsh", "fish", "dash", "cd", "pwd", "echo", "printf", "test", "[", "true", "false", "export",
    "source", ".", "exec", "exit", "read", "set", "unset", "type", "command", "wait", "trap", "pushd", "popd",
    "which",
    "sudo", "env", "time", "timeout", "nohup", "xargs", "watch", "kill", "killall", "pkill", "pgrep", "ps",
    "top", "lsof", "sleep",
    "ls", "cat", "head", "tail", "wc", "sort", "uniq", "cut", "tr", "tee", "diff", "cmp", "comm", "paste",
    "column", "basename", "dirname", "realpath", "readlink", "stat", "file", "du", "df", "find", "fd", "tree",
    "mkdir", "rmdir", "rm", "cp", "mv", "touch", "chmod", "chown", "ln", "date", "seq", "mktemp", "shasum",
    "base64", "xxd", "od", "hexdump", "strings", "less", "patch", "ditto",
    "grep", "egrep", "fgrep", "rg", "ag", "sed", "awk", "gawk", "jq", "yq", "perl",
    "tar", "zip", "unzip", "gzip", "gunzip", "zstd", "xz",
    "curl", "wget", "ssh", "scp", "rsync",
    "git", "gh", "make", "cmake", "ninja",
    "pip", "pip3", "uv", "uvx", "pytest", "node", "npm", "npx", "pnpm", "yarn", "bun", "deno", "tsc", "ruby",
    "gem", "bundle", "swift", "swiftc", "xcodebuild", "xcrun", "cargo", "rustc", "rustup", "go", "java",
    "clang", "gcc", "docker", "brew",
    "open", "osascript", "defaults", "plutil", "sqlite3", "pbcopy", "pbpaste", "launchctl", "log", "mdfind",
    "sw_vers", "uname", "codesign", "lipo", "otool", "hdiutil",
    "claude", "codex",
]

private func isAllowListedProgram(_ name: String) -> Bool {
    allowListedPrograms.contains(name) || isPythonName(name)
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isWholeNumber }
}

// MARK: - Interpreter input

private enum InterpreterInput {
    case inline(String)
    case savedScript
    case none
}

private func interpreterInput(_ interpreter: InlineInterpreter, invocation: Invocation,
                              pipedBody: String?) -> InterpreterInput {
    let operand: InterpreterOperand
    switch interpreter {
    case .python: operand = pythonOperand(invocation.arguments)
    case .javascript: operand = nodeOperand(invocation.arguments)
    case .none: return .none
    }
    switch operand {
    case .code(let code):
        return .inline(code)
    case .module:
        return .none
    case .script:
        return .savedScript
    case .standardInput:
        if let body = invocation.command.standardInputBody ?? pipedBody { return .inline(body) }
        if invocation.command.redirections.contains(where: { $0.kind == .input }) { return .savedScript }
        return .none
    }
}

private enum InterpreterOperand {
    case code(String)
    case module
    case script
    case standardInput
}

private func pythonOperand(_ arguments: ArraySlice<ShellWord>) -> InterpreterOperand {
    var remaining = arguments
    while let argument = remaining.popFirst() {
        let text = argument.text
        if text == "-" { return .standardInput }
        if text == "--" { return remaining.isEmpty ? .standardInput : .script }
        if text == "--check-hash-based-pycs" {
            _ = remaining.popFirst()
            continue
        }
        if text.hasPrefix("--") { continue }
        guard text.hasPrefix("-") else { return .script }
        var options = text.dropFirst()
        while let option = options.popFirst() {
            switch option {
            case "c":
                return .code(options.isEmpty ? remaining.first?.text ?? "" : String(options))
            case "m":
                return .module
            case "W", "X":
                if options.isEmpty { _ = remaining.popFirst() }
                options = ""
            default:
                break
            }
        }
    }
    return .standardInput
}

private func nodeOperand(_ arguments: ArraySlice<ShellWord>) -> InterpreterOperand {
    var remaining = arguments
    while let argument = remaining.popFirst() {
        let text = argument.text
        if nodeCodeOptions.contains(text) { return .code(remaining.first?.text ?? "") }
        if let equals = text.firstIndex(of: "="), nodeCodeOptions.contains(String(text[..<equals])) {
            return .code(String(text[text.index(after: equals)...]))
        }
        if text == "-" { return .standardInput }
        if text == "--" { return remaining.isEmpty ? .standardInput : .script }
        if nodeOptionsTakingArguments.contains(text) {
            _ = remaining.popFirst()
        } else if !text.hasPrefix("-") {
            return .script
        }
    }
    return .standardInput
}

private func lineCount(of body: String) -> Int {
    let lines = body.split(separator: "\n", omittingEmptySubsequences: false)
    let isBlank: (Substring) -> Bool = { $0.allSatisfy(\.isWhitespace) }
    guard let first = lines.firstIndex(where: { !isBlank($0) }),
          let last = lines.lastIndex(where: { !isBlank($0) }) else { return 0 }
    return last - first + 1
}

// MARK: - Inline Python purpose

private struct PythonSource {
    private static let openBuiltins: Set<String> = ["io", "os", "codecs", "builtins"]

    private let scalars: [Unicode.Scalar]
    private let isCode: [Bool]

    init(_ text: String) {
        let scalars = Array(text.unicodeScalars)
        let count = scalars.count
        var isCode = Array(repeating: true, count: count)
        var index = 0
        while index < count {
            let scalar = scalars[index]
            if scalar == "#" {
                while index < count, scalars[index] != "\n" {
                    isCode[index] = false
                    index += 1
                }
            } else if scalar == "'" || scalar == "\"" {
                let start = index
                let isTriple = index + 2 < count && scalars[index + 1] == scalar && scalars[index + 2] == scalar
                index += isTriple ? 3 : 1
                while index < count {
                    if scalars[index] == "\\" {
                        index += 2
                    } else if isTriple {
                        if index + 2 < count, scalars[index] == scalar, scalars[index + 1] == scalar,
                           scalars[index + 2] == scalar {
                            index += 3
                            break
                        }
                        index += 1
                    } else if scalars[index] == scalar {
                        index += 1
                        break
                    } else if scalars[index] == "\n" {
                        break
                    } else {
                        index += 1
                    }
                }
                let upper = min(index, count)
                var masked = start
                while masked < upper {
                    isCode[masked] = false
                    masked += 1
                }
            } else {
                index += 1
            }
        }
        self.scalars = scalars
        self.isCode = isCode
    }

    var purpose: InlineScriptPurpose {
        var readTargets: Set<String> = []
        var writeTargets: Set<String> = []
        var hasJsonDump = false
        var hasJsonLoad = false

        let count = scalars.count
        var index = 0
        while index < count {
            guard isCode[index], Self.isIdentifierScalar(scalars[index]) else {
                index += 1
                continue
            }
            let start = index
            index += 1
            while index < count, isCode[index], Self.isIdentifierScalar(scalars[index]) {
                index += 1
            }
            let len = index - start
            guard len >= 4 && len <= 11 else { continue }
            let kind: CallKind
            switch len {
            case 4:
                if matches(start, "open") { kind = .open }
                else if matches(start, "dump") { kind = .dump }
                else if matches(start, "load") { kind = .load }
                else { continue }
            case 5:
                if matches(start, "loads") { kind = .loads }
                else { continue }
            case 9:
                if matches(start, "read_text") { kind = .readText }
                else { continue }
            case 10:
                if matches(start, "read_bytes") { kind = .readBytes }
                else if matches(start, "write_text") { kind = .writeText }
                else { continue }
            case 11:
                if matches(start, "write_bytes") { kind = .writeBytes }
                else { continue }
            default:
                continue
            }

            var open = index
            while open < count, scalars[open] == " " { open += 1 }
            guard open < count, scalars[open] == "(", isCode[open] else { continue }

            var dot = start - 1
            while dot >= 0, scalars[dot] == " " { dot -= 1 }
            let receiver = dot >= 0 && scalars[dot] == "." && isCode[dot] ? receiverExpression(before: dot) : nil

            switch kind {
            case .open:
                let args = arguments(openingAt: open)
                let target: String?
                let mode: String?
                if let receiver, !Self.openBuiltins.contains(receiver) {
                    target = receiver
                    mode = Self.mode(of: args, positionalIndex: 0)
                } else {
                    target = Self.argument(args, keyword: "file", position: 0)
                    mode = Self.mode(of: args, positionalIndex: 1)
                }
                if let target, let mode {
                    let key = Self.normalizedTarget(target)
                    if mode.contains("r") || mode.contains("+") { readTargets.insert(key) }
                    if mode.contains(where: { "wax+".contains($0) }) { writeTargets.insert(key) }
                }
            case .readText, .readBytes:
                if let receiver { readTargets.insert(Self.normalizedTarget(receiver)) }
            case .writeText, .writeBytes:
                if let receiver { writeTargets.insert(Self.normalizedTarget(receiver)) }
            case .dump:
                if receiver == "json" { hasJsonDump = true }
            case .load, .loads:
                if receiver == "json" { hasJsonLoad = true }
            }
        }

        if !readTargets.isDisjoint(with: writeTargets) { return .editsFileInPlace }
        if !writeTargets.isEmpty || hasJsonDump { return .writesFile }
        if hasJsonLoad { return .readsJSON }
        return .other
    }

    private enum CallKind {
        case open, readText, readBytes, writeText, writeBytes, dump, load, loads
    }

    @inline(__always)
    private func matches(_ start: Int, _ literal: StaticString) -> Bool {
        let len = literal.utf8CodeUnitCount
        let utf8 = literal.utf8Start
        for offset in 0..<len {
            if scalars[start + offset].value != UInt32(utf8[offset]) { return false }
        }
        return true
    }

    private func arguments(openingAt open: Int) -> [String] {
        var arguments: [String] = []
        var depth = 0
        var start = open + 1
        for index in open..<scalars.count where isCode[index] {
            switch scalars[index] {
            case "(", "[", "{":
                depth += 1
            case ")", "]", "}":
                depth -= 1
                if depth == 0 {
                    let part = text(start..<index)
                    if !part.isEmpty { arguments.append(part) }
                    return arguments
                }
            case "," where depth == 1:
                let part = text(start..<index)
                if !part.isEmpty { arguments.append(part) }
                start = index + 1
            default:
                break
            }
        }
        let part = text(start..<scalars.count)
        if !part.isEmpty { arguments.append(part) }
        return arguments
    }

    private func receiverExpression(before dot: Int) -> String? {
        var index = dot - 1
        while index >= 0, scalars[index] == " " { index -= 1 }
        let end = index + 1
        while index >= 0, isCode[index] {
            let scalar = scalars[index]
            if scalar == ")" || scalar == "]" {
                var depth = 0
                while index >= 0 {
                    if isCode[index] {
                        if scalars[index] == ")" || scalars[index] == "]" { depth += 1 }
                        if scalars[index] == "(" || scalars[index] == "[" { depth -= 1 }
                    }
                    index -= 1
                    if depth == 0 { break }
                }
            } else if Self.isIdentifierScalar(scalar) || scalar == "." {
                index -= 1
            } else {
                break
            }
        }
        let receiver = text(index + 1..<end)
        return receiver.isEmpty ? nil : receiver
    }

    private func text(_ range: Range<Int>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars[range])
        return String(view).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func argument(_ arguments: [String], keyword: String, position: Int) -> String? {
        var positional: [String] = []
        for argument in arguments {
            if let (name, value) = keywordArgument(argument) {
                if name == keyword { return value }
            } else {
                positional.append(argument)
            }
        }
        return position < positional.count ? positional[position] : nil
    }

    private static func mode(of arguments: [String], positionalIndex: Int) -> String? {
        guard let mode = argument(arguments, keyword: "mode", position: positionalIndex) else { return "r" }
        return literalValue(mode)
    }

    private static func keywordArgument(_ argument: String) -> (String, String)? {
        guard let equals = argument.firstIndex(of: "=") else { return nil }
        let name = argument[..<equals].trimmingCharacters(in: .whitespaces)
        let value = argument[argument.index(after: equals)...]
        guard !name.isEmpty, !value.hasPrefix("="),
              name.unicodeScalars.allSatisfy(isIdentifierScalar),
              !(name.first?.isNumber ?? true) else { return nil }
        return (name, value.trimmingCharacters(in: .whitespaces))
    }

    private static func normalizedTarget(_ expression: String) -> String {
        var target = expression.filter { !$0.isWhitespace }
        unwrapping: while true {
            if target.hasPrefix("pathlib.Path(") && target.hasSuffix(")") {
                target = String(target.dropFirst(13).dropLast())
                continue unwrapping
            }
            if target.hasPrefix("Path(") && target.hasSuffix(")") {
                target = String(target.dropFirst(5).dropLast())
                continue unwrapping
            }
            break
        }
        if let literal = literalValue(target) { return "literal:" + literal }
        return target
    }

    private static func literalValue(_ expression: String) -> String? {
        let body = expression.drop { "rRbBuU".contains($0) }
        for quote in ["\"\"\"", "'''", "\"", "'"] where body.count >= 2 * quote.count
            && body.hasPrefix(quote) && body.hasSuffix(quote) {
            return String(body.dropFirst(quote.count).dropLast(quote.count))
        }
        return nil
    }

    @inline(__always)
    private static func isIdentifierScalar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        if v < 0x80 {
            return (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A) || (v >= 0x30 && v <= 0x39) || v == 0x5F
        }
        return scalar.properties.isAlphabetic
    }
}

// MARK: - Shell parsing

private struct ShellWord {
    var text = ""
    var isLiteral = true
    var isUnquoted = true
    var unquotedPrefix = ""

    var isAssignment: Bool {
        let utf8 = unquotedPrefix.utf8
        guard let equals = utf8.firstIndex(of: 0x3D), equals > utf8.startIndex else { return false }
        var end = equals
        let beforeEquals = utf8.index(before: end)
        if utf8[beforeEquals] == 0x2B { end = beforeEquals }
        guard end > utf8.startIndex else { return false }
        let first = utf8[utf8.startIndex]
        if first < 0x80 {
            guard first == 0x5F || (first >= 0x41 && first <= 0x5A) || (first >= 0x61 && first <= 0x7A) else {
                return false
            }
        } else {
            guard let scalar = unquotedPrefix.unicodeScalars.first, scalar.properties.isAlphabetic else {
                return false
            }
        }
        var idx = utf8.index(after: utf8.startIndex)
        while idx < end {
            let b = utf8[idx]
            guard b == 0x5F || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
                    || (b >= 0x30 && b <= 0x39) else { return false }
            idx = utf8.index(after: idx)
        }
        return true
    }
}

private enum RedirectionKind: Equatable {
    case input
    case hereDocument(stripsTabs: Bool)
    case hereString
    case other
}

private final class Redirection {
    let kind: RedirectionKind
    var body: String?

    init(kind: RedirectionKind) {
        self.kind = kind
    }
}

private struct ParsedCommand {
    var words: [ShellWord] = []
    var redirections: [Redirection] = []

    var isEmpty: Bool { words.isEmpty && redirections.isEmpty }

    var standardInputBody: String? {
        redirections.last { $0.kind != .other }?.body
    }
}

private enum Separator: Equatable {
    case pipe
    case and
    case or
    case sequence
    case background
    case newline
    case group

    var rendered: String {
        switch self {
        case .pipe: " | "
        case .and: " && "
        case .or: " || "
        case .sequence, .newline, .group: "; "
        case .background: " & "
        }
    }
}

private enum ShellElement {
    case command(ParsedCommand)
    case separator(Separator)
}

private struct ShellParser {
    private let base: UnsafePointer<UInt8>
    private let count: Int
    private var index = 0
    private var pendingHereDocuments: [(delimiter: String, stripsTabs: Bool, redirection: Redirection)] = []

    init(_ bytes: UnsafeBufferPointer<UInt8>) {
        self.base = bytes.baseAddress ?? UnsafePointer<UInt8>(bitPattern: 1)!
        self.count = bytes.count
    }

    mutating func parse() -> [ShellElement] {
        let elements = parseList(isNested: false)
        for pending in pendingHereDocuments { pending.redirection.body = "" }
        pendingHereDocuments.removeAll(keepingCapacity: true)
        return elements
    }

    @inline(__always)
    private var current: UInt8? { index < count ? base[index] : nil }

    @inline(__always)
    private func byte(at offset: Int) -> UInt8? {
        index + offset < count ? base[index + offset] : nil
    }

    @inline(__always)
    private func sliceString(_ start: Int, _ end: Int) -> String {
        String(decoding: UnsafeBufferPointer(start: base.advanced(by: start), count: end - start), as: UTF8.self)
    }

    private mutating func parseList(isNested: Bool) -> [ShellElement] {
        var elements: [ShellElement] = []
        var command = ParsedCommand()
        var redirectionAwaitingTarget: Redirection?
        var depth = 0
        var openCaseCount = 0

        func separate(_ separator: Separator) {
            if !command.isEmpty { elements.append(.command(command)) }
            command = ParsedCommand()
            redirectionAwaitingTarget = nil
            elements.append(.separator(separator))
        }

        while index < count {
            let b = base[index]
            switch b {
            case 0x20, 0x09, 0x0D:
                index += 1
            case 0x0A:
                index += 1
                separate(.newline)
                readHereDocumentBodies()
            case 0x23:
                while index < count, base[index] != 0x0A { index += 1 }
            case 0x3B:
                index += 1
                let endsCaseArm = current == 0x3B || current == 0x26
                if endsCaseArm { index += 1 }
                if endsCaseArm, current == 0x26 { index += 1 }
                separate(.sequence)
                if endsCaseArm, openCaseCount > 0, !skipCasePattern() { openCaseCount -= 1 }
            case 0x7C:
                index += 1
                if current == 0x7C {
                    index += 1
                    separate(.or)
                } else {
                    if current == 0x26 { index += 1 }
                    separate(.pipe)
                }
            case 0x26:
                index += 1
                if current == 0x26 {
                    index += 1
                    separate(.and)
                } else if current == 0x3E {
                    index += 1
                    if current == 0x3E { index += 1 }
                    redirectionAwaitingTarget = addRedirection(.other, to: &command)
                } else {
                    separate(.background)
                }
            case 0x28:
                index += 1
                depth += 1
                separate(.group)
            case 0x29:
                index += 1
                if depth > 0 {
                    depth -= 1
                    separate(.group)
                } else if isNested {
                    if !command.isEmpty { elements.append(.command(command)) }
                    return elements
                } else {
                    command = ParsedCommand()
                    redirectionAwaitingTarget = nil
                }
            case 0x3C, 0x3E:
                if self.byte(at: 1) == 0x28 {
                    index += 2
                    _ = parseList(isNested: true)
                    command.words.append(ShellWord(text: "", isLiteral: false, isUnquoted: false))
                } else {
                    redirectionAwaitingTarget = readRedirectionOperator(into: &command)
                }
            default:
                let word = readWord()
                if let redirection = redirectionAwaitingTarget {
                    redirectionAwaitingTarget = nil
                    switch redirection.kind {
                    case .hereDocument(let stripsTabs):
                        pendingHereDocuments.append((word.text, stripsTabs, redirection))
                    case .hereString:
                        redirection.body = word.text
                    case .input, .other:
                        break
                    }
                } else if word.isUnquoted, word.text == "case", isInCommandPosition(command) {
                    skipCaseSubject()
                    separate(.group)
                    if skipCasePattern() { openCaseCount += 1 }
                } else if !isRedirectionFileDescriptor(word) {
                    if word.isUnquoted, word.text == "esac", openCaseCount > 0, isInCommandPosition(command) {
                        openCaseCount -= 1
                    }
                    command.words.append(word)
                }
            }
        }
        if !command.isEmpty { elements.append(.command(command)) }
        return elements
    }

    private func isRedirectionFileDescriptor(_ word: ShellWord) -> Bool {
        guard word.isUnquoted, (current == 0x3C || current == 0x3E) else { return false }
        return word.text.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
    }

    private func isInCommandPosition(_ command: ParsedCommand) -> Bool {
        command.redirections.isEmpty && command.words.allSatisfy { $0.isUnquoted && shellKeywords.contains($0.text) }
    }

    private mutating func skipCaseSubject() {
        var hasSubject = false
        while index < count {
            switch base[index] {
            case 0x20, 0x09, 0x0D, 0x0A:
                index += 1
            default:
                let start = index
                let word = readWord()
                if index == start { index += 1 }
                if hasSubject, word.isUnquoted, word.text == "in" { return }
                hasSubject = true
            }
        }
    }

    private mutating func skipCasePattern() -> Bool {
        var isAtPatternStart = true
        while index < count {
            switch base[index] {
            case 0x20, 0x09, 0x0D:
                index += 1
            case 0x0A:
                index += 1
                readHereDocumentBodies()
            case 0x23 where isAtPatternStart:
                while index < count, base[index] != 0x0A { index += 1 }
            case 0x28, 0x7C:
                index += 1
                isAtPatternStart = false
            case 0x29:
                index += 1
                return true
            default:
                let start = index
                let word = readWord()
                if index == start { index += 1 }
                if isAtPatternStart, word.isUnquoted, word.text == "esac" { return false }
                isAtPatternStart = false
            }
        }
        return false
    }

    private func addRedirection(_ kind: RedirectionKind, to command: inout ParsedCommand) -> Redirection {
        let redirection = Redirection(kind: kind)
        command.redirections.append(redirection)
        return redirection
    }

    private mutating func readRedirectionOperator(into command: inout ParsedCommand) -> Redirection {
        let isInput = base[index] == 0x3C
        index += 1
        guard isInput else {
            if current == 0x3E || current == 0x7C || current == 0x26 { index += 1 }
            return addRedirection(.other, to: &command)
        }
        switch current {
        case 0x3C:
            index += 1
            if current == 0x3C {
                index += 1
                return addRedirection(.hereString, to: &command)
            }
            let stripsTabs = current == 0x2D
            if stripsTabs { index += 1 }
            return addRedirection(.hereDocument(stripsTabs: stripsTabs), to: &command)
        case 0x26, 0x3E:
            index += 1
            return addRedirection(.other, to: &command)
        default:
            return addRedirection(.input, to: &command)
        }
    }

    private mutating func readHereDocumentBodies() {
        guard !pendingHereDocuments.isEmpty else { return }
        let pending = pendingHereDocuments
        pendingHereDocuments.removeAll(keepingCapacity: true)
        for hereDocument in pending {
            var lines: [String] = []
            while index < count {
                var start = index
                while index < count, base[index] != 0x0A { index += 1 }
                var end = index
                if index < count { index += 1 }
                if hereDocument.stripsTabs {
                    while start < end, base[start] == 0x09 { start += 1 }
                }
                if end > start, base[end - 1] == 0x0D { end -= 1 }
                let text = sliceString(start, end)
                if text == hereDocument.delimiter { break }
                lines.append(text)
            }
            hereDocument.redirection.body = lines.joined(separator: "\n")
        }
    }

    @inline(__always)
    private static func isPlainWordByte(_ b: UInt8) -> Bool {
        switch b {
        case 0x20, 0x09, 0x0D, 0x0A, 0x3B, 0x26, 0x7C, 0x3C, 0x3E, 0x28, 0x29, 0x5C, 0x27, 0x22, 0x24, 0x60:
            return false
        default:
            return true
        }
    }

    private mutating func readWord() -> ShellWord {
        let plainStart = index
        while index < count, Self.isPlainWordByte(base[index]) {
            index += 1
        }
        if index == count || isWordTerminator(base[index]) {
            if index < count, base[index] == 0x28 {
                let prefix = sliceString(plainStart, index)
                var word = ShellWord(text: prefix, isLiteral: true, isUnquoted: true, unquotedPrefix: prefix)
                if word.isAssignment && word.unquotedPrefix.hasSuffix("=") {
                    let start = index
                    index += 1
                    _ = parseList(isNested: true)
                    appendSource(from: start, to: &word)
                    word.isLiteral = false
                    return continueReadWord(word, isPrefixOpen: false)
                }
                return word
            }
            let text = sliceString(plainStart, index)
            return ShellWord(text: text, isLiteral: true, isUnquoted: true, unquotedPrefix: text)
        }
        let initial = plainStart < index ? sliceString(plainStart, index) : ""
        let word = ShellWord(text: initial, isLiteral: true, isUnquoted: true, unquotedPrefix: initial)
        return continueReadWord(word, isPrefixOpen: true)
    }

    @inline(__always)
    private func isWordTerminator(_ b: UInt8) -> Bool {
        switch b {
        case 0x20, 0x09, 0x0D, 0x0A, 0x3B, 0x26, 0x7C, 0x3C, 0x3E, 0x28, 0x29:
            return true
        default:
            return false
        }
    }

    private mutating func continueReadWord(_ initial: ShellWord, isPrefixOpen initialPrefixOpen: Bool) -> ShellWord {
        var word = initial
        var isPrefixOpen = initialPrefixOpen

        func closePrefix(quoted: Bool) {
            isPrefixOpen = false
            if quoted { word.isUnquoted = false }
        }

        while index < count {
            let b = base[index]
            switch b {
            case 0x28 where isPrefixOpen && word.isAssignment && word.unquotedPrefix.hasSuffix("="):
                let start = index
                index += 1
                _ = parseList(isNested: true)
                appendSource(from: start, to: &word)
                closePrefix(quoted: false)
                word.isLiteral = false
            case 0x20, 0x09, 0x0D, 0x0A, 0x3B, 0x26, 0x7C, 0x3C, 0x3E, 0x28, 0x29:
                return word
            case 0x5C:
                closePrefix(quoted: true)
                index += 1
                if index < count {
                    let start = index
                    advanceOneScalar()
                    if !(index - start == 1 && base[start] == 0x0A) {
                        word.text += sliceString(start, index)
                    }
                }
            case 0x27:
                closePrefix(quoted: true)
                index += 1
                let start = index
                while index < count, base[index] != 0x27 { index += 1 }
                if index > start { word.text += sliceString(start, index) }
                if index < count { index += 1 }
            case 0x22:
                closePrefix(quoted: true)
                index += 1
                readDoubleQuoted(into: &word)
            case 0x24:
                closePrefix(quoted: false)
                readDollar(into: &word, isInDoubleQuotes: false)
            case 0x60:
                closePrefix(quoted: false)
                readBackquote(into: &word)
            default:
                let start = index
                while index < count, Self.isPlainWordByte(base[index]) { index += 1 }
                let run = sliceString(start, index)
                word.text += run
                if isPrefixOpen { word.unquotedPrefix += run }
            }
        }
        return word
    }

    private mutating func readDoubleQuoted(into word: inout ShellWord) {
        while index < count {
            let start = index
            while index < count {
                let b = base[index]
                if b == 0x22 || b == 0x5C || b == 0x24 || b == 0x60 { break }
                index += 1
            }
            if index > start { word.text += sliceString(start, index) }
            guard index < count else { return }
            switch base[index] {
            case 0x22:
                index += 1
                return
            case 0x5C:
                if let escaped = self.byte(at: 1),
                   escaped == 0x24 || escaped == 0x60 || escaped == 0x22 || escaped == 0x5C || escaped == 0x0A {
                    index += 2
                    if escaped != 0x0A { word.text.append(Character(UnicodeScalar(escaped))) }
                } else {
                    word.text.append("\\")
                    index += 1
                }
            case 0x24:
                readDollar(into: &word, isInDoubleQuotes: true)
            case 0x60:
                readBackquote(into: &word)
            default:
                break
            }
        }
    }

    private mutating func readDollar(into word: inout ShellWord, isInDoubleQuotes: Bool) {
        let start = index
        index += 1
        guard index < count else {
            word.text.append("$")
            return
        }
        let next = base[index]
        switch next {
        case 0x28:
            index += 1
            _ = parseList(isNested: true)
            word.isLiteral = false
            appendSource(from: start, to: &word)
        case 0x7B:
            var depth = 0
            while index < count {
                let b = base[index]
                index += 1
                if b == 0x7B { depth += 1 }
                else if b == 0x7D {
                    depth -= 1
                    if depth == 0 { break }
                }
            }
            word.isLiteral = false
            appendSource(from: start, to: &word)
        case 0x27 where !isInDoubleQuotes:
            word.isUnquoted = false
            index += 1
            while index < count, base[index] != 0x27 {
                if base[index] == 0x5C {
                    if index + 1 < count {
                        let esc = base[index + 1]
                        if esc == 0x6E {
                            word.text.append("\n")
                            index += 2
                        } else if esc == 0x74 {
                            word.text.append("\t")
                            index += 2
                        } else {
                            index += 1
                            let s = index
                            advanceOneScalar()
                            word.text += sliceString(s, index)
                        }
                    } else {
                        word.text.append("\\")
                        index += 1
                    }
                } else {
                    let s = index
                    while index < count, base[index] != 0x27, base[index] != 0x5C { index += 1 }
                    word.text += sliceString(s, index)
                }
            }
            if index < count { index += 1 }
        case _ where isVarStart(at: index):
            advanceOneScalar()
            while index < count, isVarContinue(at: index) { advanceOneScalar() }
            word.isLiteral = false
            appendSource(from: start, to: &word)
        case 0x30...0x39, 0x3F, 0x23, 0x40, 0x2A, 0x21, 0x24, 0x2D:
            index += 1
            word.isLiteral = false
            appendSource(from: start, to: &word)
        default:
            word.text.append("$")
        }
    }

    private mutating func readBackquote(into word: inout ShellWord) {
        let start = index
        index += 1
        while index < count, base[index] != 0x60 {
            if base[index] == 0x5C {
                index += 1
                if index < count { advanceOneScalar() }
            } else {
                index += 1
            }
        }
        if index < count { index += 1 }
        word.isLiteral = false
        appendSource(from: start, to: &word)
    }

    private func appendSource(from start: Int, to word: inout ShellWord) {
        let end = min(index, count)
        if end > start { word.text += sliceString(start, end) }
    }

    @inline(__always)
    private mutating func advanceOneScalar() {
        let b = base[index]
        if b < 0x80 { index += 1 }
        else if b < 0xE0 { index = min(index + 2, count) }
        else if b < 0xF0 { index = min(index + 3, count) }
        else { index = min(index + 4, count) }
    }

    private func decodeScalar(at pos: Int) -> Unicode.Scalar? {
        guard pos < count else { return nil }
        let b0 = base[pos]
        if b0 < 0x80 { return Unicode.Scalar(b0) }
        let end = min(pos + 4, count)
        var iter = UnsafeBufferPointer(start: base.advanced(by: pos), count: end - pos).makeIterator()
        var codec = UTF8()
        if case .scalarValue(let scalar) = codec.decode(&iter) { return scalar }
        return nil
    }

    @inline(__always)
    private func isVarStart(at pos: Int) -> Bool {
        let b = base[pos]
        if b < 0x80 {
            return b == 0x5F || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
        }
        return decodeScalar(at: pos)?.properties.isAlphabetic ?? false
    }

    @inline(__always)
    private func isVarContinue(at pos: Int) -> Bool {
        let b = base[pos]
        if b < 0x80 {
            return b == 0x5F || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || (b >= 0x30 && b <= 0x39)
        }
        return decodeScalar(at: pos)?.properties.isAlphabetic ?? false
    }
}
