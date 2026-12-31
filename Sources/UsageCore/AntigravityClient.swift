import CryptoKit
import Foundation

public struct DiscoveredAntigravityProfile: Sendable, Equatable {
    public let profileDirectory: URL
    public let tokenFileURL: URL
    public let email: String?

    public init(profileDirectory: URL, tokenFileURL: URL, email: String?) {
        self.profileDirectory = profileDirectory
        self.tokenFileURL = tokenFileURL
        self.email = email
    }
}

public enum AntigravityDiscovery {
    private static let tokenFileNames = ["acp_token.json", "antigravity-oauth-token"]

    public static func tokenFile(in directory: URL) -> URL? {
        let resolved = directory.standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory), !isDirectory.boolValue {
            return tokenFileNames.contains(resolved.lastPathComponent) ? resolved : nil
        }
        let candidates = [
            resolved.appendingPathComponent("antigravity-acp/acp_token.json"),
            resolved.appendingPathComponent("antigravity-acp/antigravity-oauth-token"),
            resolved.appendingPathComponent("acp_token.json"),
            resolved.appendingPathComponent("antigravity-oauth-token")
        ]
        return candidates.first { FileManager.default.isReadableFile(atPath: $0.path) }
    }

    public static func discoverLocalProfiles(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [DiscoveredAntigravityProfile] {
        var directories: [URL] = []
        let t3Root = home.appendingPathComponent(".t3/userdata/providers/antigravity", isDirectory: true)
        if let children = try? FileManager.default.contentsOfDirectory(at: t3Root, includingPropertiesForKeys: [.isDirectoryKey],
                                                                       options: [.skipsHiddenFiles]) {
            let sorted = children.sorted { $0.lastPathComponent < $1.lastPathComponent }
            directories.append(contentsOf: sorted)
        }
        directories.append(contentsOf: [
            home.appendingPathComponent(".gemini/antigravity-cli", isDirectory: true),
            home.appendingPathComponent(".gemini/antigravity", isDirectory: true),
            home.appendingPathComponent(".config/antigravity", isDirectory: true)
        ])
        var seen = Set<String>()
        var discovered: [DiscoveredAntigravityProfile] = []
        for directory in directories {
            guard let tokenURL = tokenFile(in: directory) else { continue }
            let canonicalToken = tokenURL.standardizedFileURL.resolvingSymlinksInPath()
            guard seen.insert(canonicalToken.path).inserted else { continue }
            let profileDir = directory.standardizedFileURL.resolvingSymlinksInPath()
            let email = readHintEmail(from: canonicalToken)
            discovered.append(DiscoveredAntigravityProfile(profileDirectory: profileDir, tokenFileURL: canonicalToken, email: email))
        }
        return discovered
    }

    private static func readHintEmail(from tokenURL: URL) -> String? {
        struct Hint: Decodable {
            let id_token_email: String?
            let email: String?
        }
        guard let data = try? Data(contentsOf: tokenURL),
              let hint = try? JSONDecoder().decode(Hint.self, from: data) else { return nil }
        let raw = (hint.id_token_email ?? hint.email)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw, !raw.isEmpty, raw.contains("@") else { return nil }
        return raw
    }
}

public struct AntigravityFetchResult: Sendable {
    public let snapshot: AccountSnapshot
    public let accountIdentity: String?
    public let accountEmail: String?
}

actor AntigravityClient {
    private static let endpoints = [
        "https://daily-cloudcode-pa.googleapis.com",
        "https://cloudcode-pa.googleapis.com"
    ]
    private static let tokenEndpoint = URL(string: "https://oauth2.googleapis.com/token")!
    private static let userInfoEndpoint = URL(string: "https://www.googleapis.com/oauth2/v2/userinfo")!

    private struct CachedSession {
        let fingerprint: String
        let accessToken: String
        let expiresAt: Date
        let accountID: String?
        let email: String?
    }

    private struct ACPTokenFile: Decodable {
        let client_id: String
        let client_secret: String
        let refresh_token: String
        let project_id: String?
    }

    private struct OAuthTokenFile: Decodable {
        struct InnerToken: Decodable {
            let access_token: String
            let refresh_token: String?
            let expiry: String?
            let expires_in: Double?
        }
        let token: InnerToken
        let auth_method: String?
        let id_token_email: String?
        let project_id: String?
    }

    private struct TokenRefreshResponse: Decodable {
        let access_token: String
        let expires_in: Double
    }

    private struct UserInfoResponse: Decodable {
        let id: String?
        let email: String?
    }

    private struct QuotaInfo: Decodable {
        let remainingFraction: Double?
        let resetTime: String?
    }

    private struct QuotaBucket: Decodable {
        let bucketId: String
        let window: String?
        let displayName: String?
        let remainingFraction: Double?
        let resetTime: String?
        let disabled: Bool?
    }

    private struct QuotaGroup: Decodable {
        let displayName: String?
        let buckets: [QuotaBucket]?
    }

    private struct QuotaSummaryResponse: Decodable {
        let groups: [QuotaGroup]?
        let buckets: [QuotaBucket]?
    }

    private struct AvailableModel: Decodable {
        let modelProvider: String?
        let quotaInfo: QuotaInfo?
        let weeklyQuotaInfo: QuotaInfo?
    }

    private struct AvailableModelsResponse: Decodable {
        let models: [String: AvailableModel]?
    }

    private final class ManualRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private let session: URLSession
    private var cachedSessions: [String: CachedSession] = [:]

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration, delegate: ManualRedirectDelegate(), delegateQueue: nil)
    }

    func fetch(profileID: UUID, tokenFileURL: URL, expectedIdentity: String?, now: Date = Date()) async throws -> AntigravityFetchResult {
        let data: Data
        do {
            data = try Data(contentsOf: tokenFileURL)
        } catch {
            throw UsageError.authenticationRequired("Antigravity sign-in credentials could not be read. Sign in to Antigravity or T3 Code, then refresh.")
        }
        let resolved = try await resolveAccessToken(tokenFileURL: tokenFileURL, data: data, now: now)
        let projectID = resolved.projectID
        var summaryResult = await fetchSummaryWindows(accessToken: resolved.accessToken, projectID: projectID)
        var activeSession = resolved
        if summaryResult.sawUnauthorized, let refreshed = try await retryRefreshAfterUnauthorized(tokenFileURL: tokenFileURL, data: data, now: now) {
            activeSession = refreshed
            summaryResult = await fetchSummaryWindows(accessToken: refreshed.accessToken, projectID: refreshed.projectID)
        }
        if summaryResult.sawUnauthorized {
            throw UsageError.authenticationRequired("Your Antigravity sign-in expired. Open Antigravity or T3 Code to refresh your Google sign-in, then try again.")
        }
        let completed = await completeWindows(summary: summaryResult.windows, accessToken: activeSession.accessToken, projectID: activeSession.projectID)
        if completed.windows.isEmpty && completed.sawUnauthorized {
            throw UsageError.authenticationRequired("Your Antigravity sign-in expired. Open Antigravity or T3 Code to refresh your Google sign-in, then try again.")
        }
        return try buildResult(profileID: profileID, windows: completed.windows, session: activeSession, expectedIdentity: expectedIdentity, now: now)
    }

    private func completeWindows(summary: [UsageWindow], accessToken: String, projectID: String?) async -> (windows: [UsageWindow], sawUnauthorized: Bool) {
        let hasGeminiSummary = summary.contains { $0.id.lowercased().hasPrefix("gemini-") }
        if !summary.isEmpty && hasGeminiSummary {
            return (sortWindows(summary), false)
        }
        let models = await fetchModelWindows(accessToken: accessToken, projectID: projectID)
        if summary.isEmpty {
            return (sortWindows(models.windows), models.sawUnauthorized)
        }
        var merged = summary
        let existingIDs = Set(summary.map(\.id))
        for window in models.windows where window.id.hasPrefix("gemini-") && !existingIDs.contains(window.id) {
            merged.append(window)
        }
        return (sortWindows(merged), models.sawUnauthorized)
    }

    private func buildResult(profileID: UUID, windows: [UsageWindow], session: ResolvedToken,
                             expectedIdentity: String?, now: Date) throws -> AntigravityFetchResult {
        guard let identity = session.email?.lowercased() ?? session.accountID.map({ "google:\($0)" }) else {
            throw UsageError.authenticationRequired("Could not verify which Google account this Antigravity sign-in belongs to. Refresh to try again.")
        }
        if let expected = expectedIdentity, expected.lowercased() != identity.lowercased() {
            let description = session.email ?? "another Google account"
            throw UsageError.authenticationRequired("This Antigravity connection now belongs to \(description). Add a separate profile for that account.")
        }
        guard !windows.isEmpty else {
            throw UsageError.providerFailure("Antigravity did not return any quota limits right now. Refresh to try again.")
        }
        let snapshot = AccountSnapshot(profileID: profileID, fetchedAt: now, windows: windows,
                                       state: .available,
                                       detail: "Live Antigravity subscription limits.")
        return AntigravityFetchResult(snapshot: snapshot, accountIdentity: identity, accountEmail: session.email)
    }

    private struct ResolvedToken {
        let accessToken: String
        let projectID: String?
        let accountID: String?
        let email: String?
    }

    private func resolveAccessToken(tokenFileURL: URL, data: Data, now: Date) async throws -> ResolvedToken {
        let decoder = JSONDecoder()
        if let acp = try? decoder.decode(ACPTokenFile.self, from: data),
           !acp.client_id.isEmpty, !acp.client_secret.isEmpty, !acp.refresh_token.isEmpty {
            let fingerprint = sha256("\(acp.client_id)\0\(acp.refresh_token)\0\(acp.project_id ?? "")")
            if let cached = cachedSessions[tokenFileURL.path],
               cached.fingerprint == fingerprint,
               cached.expiresAt > now.addingTimeInterval(60) {
                return ResolvedToken(accessToken: cached.accessToken, projectID: acp.project_id,
                                     accountID: cached.accountID, email: cached.email)
            }
            cachedSessions.removeValue(forKey: tokenFileURL.path)
            let refreshed = try await refreshOAuthToken(acp)
            let info = await fetchUserInfo(accessToken: refreshed.access_token)
            let session = CachedSession(fingerprint: fingerprint, accessToken: refreshed.access_token,
                                        expiresAt: now.addingTimeInterval(max(60, refreshed.expires_in)),
                                        accountID: info?.id, email: normalizedEmail(info?.email))
            cachedSessions[tokenFileURL.path] = session
            return ResolvedToken(accessToken: session.accessToken, projectID: acp.project_id,
                                 accountID: session.accountID, email: session.email)
        }
        if let oauth = try? decoder.decode(OAuthTokenFile.self, from: data), !oauth.token.access_token.isEmpty {
            let expiry = oauth.token.expiry.flatMap(Self.parseTimestamp)
            if let expiry, expiry <= now.addingTimeInterval(5) {
                let siblingACP = tokenFileURL.deletingLastPathComponent().appendingPathComponent("acp_token.json")
                if FileManager.default.isReadableFile(atPath: siblingACP.path),
                   let siblingData = try? Data(contentsOf: siblingACP) {
                    return try await resolveAccessToken(tokenFileURL: siblingACP, data: siblingData, now: now)
                }
                throw UsageError.authenticationRequired("Your Antigravity sign-in expired. Open Antigravity or T3 Code to refresh your Google sign-in, then try again.")
            }
            let fingerprint = sha256(oauth.token.access_token)
            if let cached = cachedSessions[tokenFileURL.path], cached.fingerprint == fingerprint {
                return ResolvedToken(accessToken: cached.accessToken, projectID: oauth.project_id,
                                     accountID: cached.accountID, email: cached.email ?? normalizedEmail(oauth.id_token_email))
            }
            let info = await fetchUserInfo(accessToken: oauth.token.access_token)
            let email = normalizedEmail(info?.email) ?? normalizedEmail(oauth.id_token_email)
            let session = CachedSession(fingerprint: fingerprint, accessToken: oauth.token.access_token,
                                        expiresAt: expiry ?? now.addingTimeInterval(300),
                                        accountID: info?.id, email: email)
            cachedSessions[tokenFileURL.path] = session
            return ResolvedToken(accessToken: session.accessToken, projectID: oauth.project_id,
                                 accountID: session.accountID, email: session.email)
        }
        throw UsageError.authenticationRequired("Antigravity sign-in credentials were not recognized. Sign in to Antigravity or T3 Code, then refresh.")
    }

    private func retryRefreshAfterUnauthorized(tokenFileURL: URL, data: Data, now: Date) async throws -> ResolvedToken? {
        cachedSessions.removeValue(forKey: tokenFileURL.path)
        let decoder = JSONDecoder()
        guard let acp = try? decoder.decode(ACPTokenFile.self, from: data),
              !acp.client_id.isEmpty, !acp.client_secret.isEmpty, !acp.refresh_token.isEmpty else {
            return nil
        }
        return try await resolveAccessToken(tokenFileURL: tokenFileURL, data: data, now: now)
    }

    private func refreshOAuthToken(_ token: ACPTokenFile) async throws -> TokenRefreshResponse {
        var components = URLComponents()
        components.queryItems = [
            URLQueryItem(name: "client_id", value: token.client_id),
            URLQueryItem(name: "client_secret", value: token.client_secret),
            URLQueryItem(name: "refresh_token", value: token.refresh_token),
            URLQueryItem(name: "grant_type", value: "refresh_token")
        ]
        var request = URLRequest(url: Self.tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data((components.percentEncodedQuery ?? "").utf8)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UsageError.providerFailure("Could not refresh Google sign-in for Antigravity.")
        }
        if http.statusCode == 400 || http.statusCode == 401 || http.statusCode == 403 {
            throw UsageError.authenticationRequired("Your Antigravity Google sign-in expired or was revoked. Sign in again in Antigravity or T3 Code.")
        }
        guard (200..<300).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(TokenRefreshResponse.self, from: data),
              !decoded.access_token.isEmpty else {
            throw UsageError.providerFailure("Could not refresh Google sign-in for Antigravity (HTTP \(http.statusCode)).")
        }
        return decoded
    }

    private func fetchUserInfo(accessToken: String) async -> UserInfoResponse? {
        var request = URLRequest(url: Self.userInfoEndpoint)
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else { return nil }
        return try? JSONDecoder().decode(UserInfoResponse.self, from: data)
    }

    private func fetchSummaryWindows(accessToken: String, projectID: String?) async -> (windows: [UsageWindow], sawUnauthorized: Bool) {
        await fetchAcrossEndpoints(operation: "retrieveUserQuotaSummary", accessToken: accessToken, projectID: projectID) { data in
            guard let summary = try? JSONDecoder().decode(QuotaSummaryResponse.self, from: data) else { return [] }
            return Self.parseSummaryWindows(summary)
        }
    }

    private func fetchModelWindows(accessToken: String, projectID: String?) async -> (windows: [UsageWindow], sawUnauthorized: Bool) {
        await fetchAcrossEndpoints(operation: "fetchAvailableModels", accessToken: accessToken, projectID: projectID) { data in
            guard let models = try? JSONDecoder().decode(AvailableModelsResponse.self, from: data) else { return [] }
            return Self.parseModelWindows(models)
        }
    }

    private func fetchAcrossEndpoints(operation: String, accessToken: String, projectID: String?,
                                      parse: @escaping @Sendable (Data) -> [UsageWindow]) async -> (windows: [UsageWindow], sawUnauthorized: Bool) {
        let body: Data
        if let projectID, !projectID.isEmpty,
           let encoded = try? JSONSerialization.data(withJSONObject: ["project": projectID]) {
            body = encoded
        } else {
            body = Data("{}".utf8)
        }
        let userAgent = Self.userAgent
        var merged: [String: UsageWindow] = [:]
        var unauthorizedCount = 0
        var successCount = 0
        await withTaskGroup(of: (windows: [UsageWindow], status: Int?).self) { group in
            for endpoint in Self.endpoints {
                guard let url = URL(string: "\(endpoint)/v1internal:\(operation)") else { continue }
                group.addTask { [session] in
                    var request = URLRequest(url: url)
                    request.httpMethod = "POST"
                    request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
                    request.httpBody = body
                    guard let (data, response) = try? await session.data(for: request),
                          let http = response as? HTTPURLResponse else {
                        return ([], nil)
                    }
                    guard (200..<300).contains(http.statusCode) else {
                        return ([], http.statusCode)
                    }
                    return (parse(data), http.statusCode)
                }
            }
            for await item in group {
                if let status = item.status {
                    if status == 401 || status == 403 {
                        unauthorizedCount += 1
                    } else if (200..<300).contains(status) {
                        successCount += 1
                    }
                }
                for window in item.windows {
                    if let previous = merged[window.id] {
                        let prevUsed = previous.utilizationPercent ?? -1
                        let newUsed = window.utilizationPercent ?? -1
                        if newUsed > prevUsed || (newUsed == prevUsed && previous.resetsAt == nil && window.resetsAt != nil) {
                            merged[window.id] = window
                        }
                    } else {
                        merged[window.id] = window
                    }
                }
            }
        }
        return (Array(merged.values), successCount == 0 && unauthorizedCount > 0)
    }

    private static func parseSummaryWindows(_ summary: QuotaSummaryResponse) -> [UsageWindow] {
        let groups: [QuotaGroup]
        if let listed = summary.groups, listed.contains(where: { !($0.buckets ?? []).isEmpty }) {
            groups = listed
        } else {
            groups = [QuotaGroup(displayName: nil, buckets: summary.buckets)]
        }
        var byID: [String: UsageWindow] = [:]
        for group in groups {
            for bucket in group.buckets ?? [] {
                guard bucket.disabled != true,
                      let remaining = bucket.remainingFraction, remaining.isFinite else { continue }
                let used = (1 - min(1, max(0, remaining))) * 100
                let resetsAt = bucket.resetTime.flatMap(parseTimestamp)
                let metadata = summaryMetadata(bucket: bucket, groupName: group.displayName)
                let window = UsageWindow(id: bucket.bucketId, title: metadata.title, utilizationPercent: used,
                                         resetsAt: resetsAt, isActive: true,
                                         windowDurationMinutes: metadata.durationMinutes)
                if let previous = byID[window.id] {
                    if (window.utilizationPercent ?? -1) > (previous.utilizationPercent ?? -1) {
                        byID[window.id] = window
                    }
                } else {
                    byID[window.id] = window
                }
            }
        }
        return Array(byID.values)
    }

    private static func parseModelWindows(_ response: AvailableModelsResponse) -> [UsageWindow] {
        var byID: [String: UsageWindow] = [:]
        for (modelID, model) in response.models ?? [:] {
            let family: String?
            if model.modelProvider == "MODEL_PROVIDER_GOOGLE" || modelID.hasPrefix("gemini-") {
                family = "Gemini"
            } else if model.modelProvider == "MODEL_PROVIDER_ANTHROPIC" || modelID.hasPrefix("claude-") {
                family = "Claude"
            } else if model.modelProvider == "MODEL_PROVIDER_OPENAI" || modelID.hasPrefix("gpt-") {
                family = "GPT"
            } else {
                family = nil
            }
            guard let family else { continue }
            let entries: [(suffix: String, quota: QuotaInfo?, duration: Int?)] = [
                ("quota", model.quotaInfo, nil),
                ("weekly", model.weeklyQuotaInfo, 10_080)
            ]
            for entry in entries {
                guard let quota = entry.quota,
                      let remaining = quota.remainingFraction, remaining.isFinite else { continue }
                let used = (1 - min(1, max(0, remaining))) * 100
                let id = "\(family.lowercased())-\(entry.suffix)"
                let title = entry.suffix == "weekly" ? "7 days (\(family))" : family
                let window = UsageWindow(id: id, title: title, utilizationPercent: used,
                                         resetsAt: quota.resetTime.flatMap(parseTimestamp),
                                         isActive: true, windowDurationMinutes: entry.duration)
                if let previous = byID[id] {
                    let prevUsed = previous.utilizationPercent ?? -1
                    let newUsed = window.utilizationPercent ?? -1
                    if newUsed > prevUsed || (newUsed == prevUsed && previous.resetsAt == nil && window.resetsAt != nil) {
                        byID[id] = window
                    }
                } else {
                    byID[id] = window
                }
            }
        }
        return Array(byID.values)
    }

    private static func summaryMetadata(bucket: QuotaBucket, groupName: String?) -> (title: String, durationMinutes: Int?) {
        let id = bucket.bucketId.lowercased()
        let isWeekly = bucket.window == "weekly" || id.hasSuffix("-weekly")
        let isFiveHour = bucket.window == "5h" || id.hasSuffix("-5h")
        if id.hasPrefix("gemini-") {
            if isFiveHour { return ("5 hours", 300) }
            if isWeekly { return ("7 days", 10_080) }
            let name = bucket.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (name?.isEmpty == false ? "Gemini: \(name!)" : "Gemini", nil)
        }
        let scope: String
        if id.hasPrefix("3p-") {
            scope = "Claude & GPT"
        } else if let group = groupName?.trimmingCharacters(in: .whitespacesAndNewlines), !group.isEmpty {
            scope = group
        } else if let display = bucket.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !display.isEmpty {
            scope = display
        } else {
            scope = bucket.bucketId
        }
        if isFiveHour { return ("5 hours (\(scope))", 300) }
        if isWeekly { return ("7 days (\(scope))", 10_080) }
        return (scope, nil)
    }

    private func sortWindows(_ windows: [UsageWindow]) -> [UsageWindow] {
        windows.sorted { lhs, rhs in
            let leftRank = Self.sortRank(lhs)
            let rightRank = Self.sortRank(rhs)
            if leftRank != rightRank { return leftRank < rightRank }
            return lhs.id < rhs.id
        }
    }

    private static func sortRank(_ window: UsageWindow) -> Int {
        switch window.id.lowercased() {
        case "gemini-5h": 0
        case "gemini-weekly": 1
        case "gemini-quota": 2
        case "3p-5h": 3
        case "3p-weekly": 4
        default: 5
        }
    }

    private static var userAgent: String {
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x64"
        #endif
        return "antigravity/hub/1.0.0 (aidev_client; os_type=darwin; arch=\(arch); cl=963137146)"
    }

    private func normalizedEmail(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty, trimmed.contains("@") else { return nil }
        return trimmed
    }

    private func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func parseTimestamp(_ text: String) -> Date? {
        if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) {
            return date
        }
        return try? Date(text, strategy: Date.ISO8601FormatStyle())
    }
}
