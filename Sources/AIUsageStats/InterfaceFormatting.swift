import AppKit
import UsageCore

enum InterfaceFormatting {
    static func accountEmail(_ profile: AccountProfile) -> String {
        guard let email = profile.providerEmail?.trimmingCharacters(in: .whitespacesAndNewlines),
              !email.isEmpty else { return "Email unavailable" }
        return email
    }

    static func accountIdentity(_ profile: AccountProfile) -> String {
        let email = accountEmail(profile)
        if email != "Email unavailable" { return email }
        let fallback = profile.label.trimmingCharacters(in: .whitespacesAndNewlines)
        return fallback.isEmpty ? "\(provider(profile.provider)) Account" : fallback
    }

    static func accountNames(_ profiles: [AccountProfile]) -> [UUID: String] {
        Dictionary(uniqueKeysWithValues: UsageOverview(profiles: profiles, snapshots: [:]).accounts.map { account in
            let providerTitle = account.profile.provider.title
            let short = account.shortIdentity
            let hasCustom = account.profile.customLabel?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            let alreadyPrefixed = hasCustom && (
                short.caseInsensitiveCompare(providerTitle) == .orderedSame
                    || short.lowercased().hasPrefix(providerTitle.lowercased() + " ")
            )
            return (account.id, alreadyPrefixed ? short : "\(providerTitle) \(short)")
        })
    }

    static func accountSourceLabel(_ source: AccountSource) -> String {
        switch source {
        case .claudeOAuth: "Claude sign-in"
        case .claudeCLI: "Claude Code"
        case .codexCLI: "Codex"
        case .codexDefaultLogin: "Codex sign-in on this Mac"
        case .antigravityCLI: "Antigravity"
        case .manual: "Entered by hand"
        case .demo: "Example"
        }
    }

    static func usageTitle(_ window: UsageWindow) -> String { usageTitle(window.title) }

    static func usageTitle(_ title: String) -> String {
        if title == "5 hours" { return "5-hour" }
        if title == "7 days" { return "Weekly" }
        for (raw, name) in [("5 hours", "5-hour"), ("7 days", "Weekly")] where title.hasPrefix(raw + " (") && title.hasSuffix(")") {
            let scope = title.dropFirst(raw.count + 2).dropLast()
            return "\(name) · \(scope)"
        }
        return title
    }

    static func remaining(_ window: UsageWindow) -> String {
        if window.isActive == false { return "Not in use" }
        guard let used = window.utilizationPercent, used.isFinite else { return "No reading right now" }
        return "\(RemainingPercentText.format(max(0, 100 - used))) left"
    }

    static func remainingWithStatus(_ window: UsageWindow, now: Date) -> String {
        let value = remaining(window)
        guard window.isActive != false, let used = window.utilizationPercent, used.isFinite else { return value }
        return HomeInterfaceFormatting.tone(for: window, now: now).word.map { "\(value), \($0)" } ?? value
    }

    static func lastKnownRemaining(_ window: UsageWindow) -> String {
        let value = remaining(window)
        return value == "No reading right now" || value == "Not in use" ? value : "Last known \(value)"
    }

    static func isOutdated(_ snapshot: AccountSnapshot, now: Date) -> Bool {
        switch snapshot.state {
        case .authenticationRequired, .stale: return true
        case .unavailable: return false
        case .available:
            return snapshot.fetchedAt.map { !AccountSnapshot.isObservationCurrent($0, now: now) } == true
                || snapshot.currentWindows.contains { $0.resetsAt.map { $0 <= now } == true }
        }
    }

    static func reading(_ window: UsageWindow, snapshot: AccountSnapshot, now: Date) -> (value: String, timing: String) {
        let value = isOutdated(snapshot, now: now) ? lastKnownRemaining(window) : remainingWithStatus(window, now: now)
        let timing = snapshot.state == .authenticationRequired ? ""
            : window.isActive == false ? ""
            : window.hasNoPendingReset && snapshot.isCurrent(at: now) ? HomeInterfaceFormatting.noPendingResetText
            : compactReset(window.resetsAt, now: now)
        return (value, timing)
    }

    static func reset(_ window: UsageWindow, snapshot: AccountSnapshot?, now: Date = Date()) -> String {
        if window.isActive == false {
            return window.resetsAt.map { "Resets \(exactDate($0))" } ?? "Reset time unknown"
        }
        if window.hasNoPendingReset, snapshot?.isCurrent(at: now) == true { return HomeInterfaceFormatting.noPendingResetText }
        return reset(window.resetsAt, now: now)
    }

    static func reset(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "Reset time unknown" }
        let duration = UsageFormatting.countdown(to: date, now: now)
        let countdown = date <= now ? "Reset time passed" : "Resets in \(duration)"
        return "\(countdown) · \(exactDate(date))"
    }

    static func exactDate(_ date: Date) -> String {
        date.formatted(.dateTime.year().month(.abbreviated).day().hour().minute().timeZone(.specificName(.short)))
    }

    static func compactReset(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "Reset time unknown" }
        guard date > now else { return "Reset time passed" }
        return "Resets in \(UsageFormatting.countdown(to: date, now: now))"
    }

    static func compactExpiry(_ date: Date, now: Date = Date()) -> String {
        guard date > now else { return "Expired" }
        return "Expires in \(UsageFormatting.countdown(to: date, now: now))"
    }

    static func creditExpiry(_ balance: CreditBalance, date: Date, now: Date = Date()) -> String {
        guard balance.id.hasPrefix("monthly_grant"), date > now else { return compactExpiry(date, now: now) }
        return "Current grant expires in \(UsageFormatting.countdown(to: date, now: now))"
    }

    static func compactCreditTitle(_ balance: CreditBalance) -> String {
        switch balance.id {
        case "monthly_grant": return "Monthly grant"
        case "api_balance": return balance.title == "Purchased API credits" ? "Purchased credits" : balance.title
        case "provider_credits": return "Codex credits"
        default:
            if balance.id.hasPrefix("monthly_grant_") { return "Monthly grant" }
            if balance.id.hasPrefix("api_balance_") { return "Purchased credits" }
            return balance.title
        }
    }

    static func credit(_ balance: CreditBalance) -> String {
        if balance.isUnlimited { return "Unlimited" }
        guard let amount = balance.amount else {
            if balance.status == "available" { return "Unknown" }
            return balance.status ?? "No reading"
        }
        return formatAmount(amount, unit: balance.unit, currencyCode: balance.currencyCode)
    }

    static func formatAmount(_ amount: Decimal, unit: CreditUnit, currencyCode: String?) -> String {
        switch unit {
        case .usd:
            return NSDecimalNumber(decimal: amount).doubleValue.formatted(.currency(code: "USD"))
        case .currency:
            guard let code = currencyCode else { return "\(NSDecimalNumber(decimal: amount).stringValue) (currency unknown)" }
            return NSDecimalNumber(decimal: amount).doubleValue.formatted(.currency(code: code))
        case .credits:
            return "\(amount.formatted(.number.precision(LimitsDigestText.creditPrecision(amount)))) credits"
        case .resets:
            return "\(NSDecimalNumber(decimal: amount).stringValue) resets"
        }
    }

    static func creditDetail(_ balance: CreditBalance, now: Date = Date()) -> String {
        var lines = ["\(balance.title): \(credit(balance))"]
        if balance.source == .manual { lines.append("Entered by hand.") }
        if let original = balance.originalAmount {
            lines.append("Original grant: \(formatAmount(original, unit: balance.unit, currencyCode: balance.currencyCode)).")
        }
        if let date = balance.asOf { lines.append("Read \(exactDate(date)).") }
        else { lines.append("Observation time unknown.") }
        if let date = balance.expiresAt { lines.append("\(creditExpiry(balance, date: date, now: now)) · \(exactDate(date)).") }
        else { lines.append(balance.doesNotExpire ? "Does not expire." : "Expiry date unknown.") }
        if let status = balance.status { lines.append("Status: \(status)") }
        if let detail = balance.detail { lines.append(detail) }
        return lines.joined(separator: "\n")
    }

    static func compactCreditTiming(_ balance: CreditBalance, now: Date = Date()) -> String {
        var parts: [String] = []
        if balance.source == .manual { parts.append("Entered by hand") }
        if let date = balance.expiresAt { parts.append(creditExpiry(balance, date: date, now: now)) }
        else if balance.doesNotExpire { parts.append("Never expires") }
        else if balance.amount != nil { parts.append("Expiry unknown") }
        if balance.source != .manual,
           balance.status == "Stale" || balance.asOf.map({ !AccountSnapshot.isObservationCurrent($0, now: now) }) == true {
            parts.append("Out of date")
        }
        return parts.joined(separator: " · ")
    }

    struct EarnedResetsSummary: Equatable {
        let value: String
        let timing: String
        let detail: String
    }

    static func earnedResets(_ credits: [CreditBalance], isCurrentReading: Bool = true, now: Date = Date()) -> EarnedResetsSummary? {
        let summary = credits.first { $0.id == "quota_reset_credits" }
        let grants = credits.filter {
            $0.id.hasPrefix("quota_reset_") && $0.id != "quota_reset_credits" && $0.status?.lowercased() == "available"
                && $0.asOf.map { $0 <= now } == true
        }
        guard summary != nil || !grants.isEmpty else { return nil }
        let count = summary?.amount.map { NSDecimalNumber(decimal: $0).intValue } ?? grants.count
        let nextExpiry = grants.compactMap(\.expiresAt).filter { $0 > now }.min()
        let timing = nextExpiry.map { "Next expires in \(UsageFormatting.countdown(to: $0, now: now))" } ?? ""
        let observed = summary?.asOf ?? now
        let grantExpired = grants.contains { $0.expiresAt.map { $0 > observed && $0 <= now } == true }
        let oldObservation = summary?.asOf.map { !AccountSnapshot.isObservationCurrent($0, now: now) } == true
        let value = grantExpired || oldObservation || !isCurrentReading ? "Last known \(count) available" : "\(count) available"
        var lines = ["Earned resets: \(value)"]
        for grant in grants.sorted(by: { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }) {
            lines.append(grant.expiresAt.map { "\(compactExpiry($0, now: now)) · \(exactDate($0))" }
                ?? (grant.doesNotExpire ? "Does not expire" : "Expiry date unknown"))
        }
        return EarnedResetsSummary(value: value, timing: timing, detail: lines.joined(separator: "\n"))
    }

    static func modelDisplayName(_ identifier: String) -> String {
        let parts = identifier.lowercased().split(separator: "-").map(String.init)
        func isDigits(_ part: String) -> Bool { !part.isEmpty && part.allSatisfy(\.isNumber) }
        func isVersion(_ part: String) -> Bool {
            part.first?.isNumber == true && part.allSatisfy { $0.isNumber || $0 == "." }
        }
        if parts.count == 3 || parts.count == 4, parts[0] == "claude", parts[1].allSatisfy(\.isLetter),
           parts.dropFirst(2).allSatisfy(isDigits) {
            return "\(parts[1].capitalized) \(parts.dropFirst(2).joined(separator: "."))"
        }
        if parts.count >= 2, parts[0] == "gpt", isVersion(parts[1]),
           parts.dropFirst(2).allSatisfy({ $0.allSatisfy(\.isLetter) }) {
            return (["GPT-\(parts[1])"] + parts.dropFirst(2).map(\.capitalized)).joined(separator: " ")
        }
        if parts.count >= 2, parts[0] == "gemini", isVersion(parts[1]),
           parts.dropFirst(2).allSatisfy({ $0.allSatisfy(\.isLetter) }) {
            return (["Gemini \(parts[1])"] + parts.dropFirst(2).map(\.capitalized)).joined(separator: " ")
        }
        return identifier
    }

    static func providerChoiceTitle(_ provider: Provider) -> String {
        provider == .google ? "Antigravity (Google)" : self.provider(provider)
    }

    static func providerChoiceDescription(_ provider: Provider) -> String {
        switch provider {
        case .claude: "Sign in once in your browser. That is all."
        case .codex: "Use the sign-in already on this Mac, or add another."
        case .google: "Uses the Antigravity sign-in on this Mac."
        }
    }

    static func provider(_ provider: Provider) -> String {
        switch provider {
        case .claude: "Claude"
        case .codex: "Codex"
        case .google: "Google"
        }
    }
}

@MainActor
enum InterfaceControls {
    static func label(_ text: String, size: CGFloat = 12, weight: NSFont.Weight = .regular) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = BrandTypography.text(size: size, weight: weight)
        label.textColor = BrandPalette.label
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        return label
    }

    static func stack(_ views: [NSView], spacing: CGFloat = 6) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        return stack
    }

    static func separator() -> NSBox {
        let box = NSBox()
        box.boxType = .custom
        box.borderWidth = 0
        box.titlePosition = .noTitle
        box.fillColor = BrandPalette.separator
        box.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return box
    }
}
