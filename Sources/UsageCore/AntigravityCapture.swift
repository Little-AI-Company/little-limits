import Foundation

public struct AntigravityQuotaCapture: Codable, Sendable, Equatable {
    public let profileID: UUID
    public let observedAt: Date
    public let windows: [UsageWindow]
    public let email: String?
    public let planName: String?

    public init(profileID: UUID, observedAt: Date, windows: [UsageWindow], email: String? = nil,
                planName: String? = nil) {
        self.profileID = profileID
        self.observedAt = observedAt
        self.windows = windows
        self.email = Self.normalizedEmail(email)
        self.planName = Self.displayPlanName(planName)
    }

    public static func decodeStatusLine(_ data: Data, profileID: UUID, observedAt: Date = Date()) throws -> Self {
        struct Bucket: Decodable {
            let remaining_fraction: Double?
            let used_percentage: Double?
            let remaining_percentage: Double?
            let reset_time: String?
            let reset_in_seconds: Double?
            let disabled: Bool?
        }
        struct Input: Decodable {
            let quota: [String: Bucket]?
            let email: String?
            let plan_tier: String?
        }
        let input = try JSONDecoder().decode(Input.self, from: data)
        let entries = (input.quota ?? [:]).map { key, bucket -> (rank: Int, key: String, window: UsageWindow) in
            let metadata = windowMetadata(for: key)
            let used: Double?
            if let fraction = bucket.remaining_fraction, fraction.isFinite {
                used = (1 - min(1, max(0, fraction))) * 100
            } else if let direct = bucket.used_percentage, direct.isFinite {
                used = direct
            } else if let remaining = bucket.remaining_percentage, remaining.isFinite {
                used = 100 - remaining
            } else {
                used = nil
            }
            let resetsAt: Date?
            if let text = bucket.reset_time, let parsed = parseTimestamp(text) {
                resetsAt = parsed
            } else if let seconds = bucket.reset_in_seconds, seconds.isFinite, seconds >= 0 {
                resetsAt = observedAt.addingTimeInterval(seconds)
            } else {
                resetsAt = nil
            }
            let window = UsageWindow(id: key, title: metadata.title, utilizationPercent: used, resetsAt: resetsAt,
                                     isActive: bucket.disabled.map { !$0 },
                                     windowDurationMinutes: metadata.durationMinutes)
            return (metadata.sortRank, key, window)
        }.sorted { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            return lhs.key < rhs.key
        }
        return Self(profileID: profileID, observedAt: observedAt, windows: entries.map(\.window),
                    email: input.email, planName: input.plan_tier)
    }

    public func save(directory: URL = UsagePaths.applicationSupport) throws {
        let url = UsagePaths.captureURL(profileID: profileID, directory: directory)
        if let data = try? Data(contentsOf: url),
           let existing = try? JSONDecoder().decode(Self.self, from: data),
           existing.profileID == profileID,
           existing.windows == windows,
           existing.email == email,
           existing.planName == planName {
            return
        }
        try UsagePaths.writePrivate(JSONEncoder().encode(self), to: url)
    }

    private static func windowMetadata(for rawKey: String) -> (sortRank: Int, title: String, durationMinutes: Int?) {
        let normalized = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        if ["gemini-5h", "gemini-five-hour", "gemini-short-term", "5h", "five-hour", "short-term"].contains(normalized) {
            return (0, "5 hours", 300)
        }
        if ["gemini-weekly", "gemini-7d", "gemini-seven-day", "weekly", "seven-day", "7d"].contains(normalized) {
            return (1, "7 days", 10_080)
        }
        if normalized.hasSuffix("-weekly") {
            let scope = humanizeScope(String(normalized.dropLast("-weekly".count)))
            if !scope.isEmpty { return (2, "7 days (\(scope))", 10_080) }
        }
        for suffix in ["-5h", "-five-hour", "-short-term"] where normalized.hasSuffix(suffix) {
            let scope = humanizeScope(String(normalized.dropLast(suffix.count)))
            if !scope.isEmpty { return (3, "5 hours (\(scope))", 300) }
        }
        let fallback = humanizeScope(normalized)
        return (4, fallback.isEmpty ? rawKey : fallback, nil)
    }

    private static func humanizeScope(_ raw: String) -> String {
        raw.split(separator: "-").map { part -> String in
            switch part.lowercased() {
            case "gpt": "GPT"
            case "ai": "AI"
            case "api": "API"
            default: part.capitalized
            }
        }.joined(separator: " ")
    }

    private static func parseTimestamp(_ text: String) -> Date? {
        if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) {
            return date
        }
        return try? Date(text, strategy: Date.ISO8601FormatStyle())
    }

    private static func normalizedEmail(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty, trimmed.contains("@") else { return nil }
        return trimmed
    }

    private static func displayPlanName(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        switch trimmed.lowercased() {
        case "unknown": return nil
        case "free": return "Free"
        case "starter": return "Starter"
        case "pro": return "Pro"
        case "ultra": return "Ultra"
        case "google ai pro": return "Google AI Pro"
        case "google ai ultra": return "Google AI Ultra"
        case "team": return "Team"
        case "business": return "Business"
        case "enterprise": return "Enterprise"
        default: return trimmed
        }
    }
}

public enum AntigravityCaptureInstallation {
    public static var defaultConfigurationURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)
    }

    static func install(profileID: UUID, configurationURL: URL, helperURL: URL,
                        storageDirectory: URL) throws -> CaptureInstallation {
        guard FileManager.default.isExecutableFile(atPath: helperURL.path) else {
            throw UsageError.invalidConfiguration("Usage capture helper is missing. Open the packaged Little Limits app.")
        }
        let settingsURL = configurationURL.appendingPathComponent("settings.json").resolvingSymlinksInPath()
        var settings: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: settingsURL.path) {
            guard let object = try JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any] else {
                throw UsageError.invalidConfiguration("Antigravity settings.json must contain a JSON object.")
            }
            settings = object
        }
        let original = settings["statusLine"]
        var originalCommand: String?
        if let original {
            guard let statusLine = original as? [String: Any],
                  (statusLine["type"] as? String ?? "command") == "command",
                  let command = statusLine["command"] as? String, !command.isEmpty else {
                throw UsageError.invalidConfiguration("The existing Antigravity status line cannot be preserved automatically.")
            }
            guard !command.contains("UsageCapture") else {
                throw UsageError.invalidConfiguration("This Antigravity directory already has a usage capture command. Restore its original status line before importing again.")
            }
            originalCommand = command
        }
        let quote = ClaudeCaptureInstallation.shellQuote
        var command = "\(quote(helperURL.path)) --provider google --profile \(quote(profileID.uuidString)) --storage-directory \(quote(storageDirectory.path))"
        if let originalCommand { command += " --original-command \(quote(originalCommand))" }
        var statusLine = (original as? [String: Any]) ?? [:]
        statusLine["type"] = "command"
        statusLine["command"] = command
        if original == nil {
            statusLine["enabled"] = true
            statusLine["stack_with_default"] = true
        }
        settings["statusLine"] = statusLine
        let originalData = try original.map { try JSONSerialization.data(withJSONObject: $0) }
        try UsagePaths.writePrivate(JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys]), to: settingsURL)
        return CaptureInstallation(configurationPath: configurationURL.path, settingsPath: settingsURL.path,
                                   installedCommand: command,
                                   installedStatusLine: try JSONSerialization.data(withJSONObject: statusLine, options: [.sortedKeys]),
                                   originalStatusLine: originalData)
    }

    static func remove(_ installation: CaptureInstallation) throws {
        try ClaudeCaptureInstallation.remove(installation)
    }

    static func retire(_ installation: CaptureInstallation) throws -> Bool {
        try remove(installation)
        let url = URL(fileURLWithPath: installation.configurationPath).appendingPathComponent("settings.json").resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: url.path) else { return true }
        guard let settings = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else {
            throw UsageError.invalidConfiguration("Antigravity settings could not be checked after removing the old connection.")
        }
        return (settings["statusLine"] as? [String: Any])?["command"] as? String != installation.installedCommand
    }
}
