import Foundation
import UsageCore
import UsageHistory

enum HomeForecastDemonstration {
    private static let totalSpan: TimeInterval = 30 * 86_400
    private static let stepInterval: TimeInterval = 420

    static func readings(profiles: [AccountProfile], snapshots: [UUID: AccountSnapshot], now: Date,
                         calendar: Calendar = .current) -> [QuotaReading] {
        profiles.flatMap { profile in
            accountReadings(for: profile, snapshot: snapshots[profile.id], now: now, calendar: calendar)
        }
    }

    static func accountReadings(for profile: AccountProfile, snapshot: AccountSnapshot?, now: Date) -> [QuotaReading] {
        accountReadings(for: profile, snapshot: snapshot, now: now, calendar: .current)
    }

    private static func accountReadings(for profile: AccountProfile, snapshot: AccountSnapshot?, now: Date,
                                        calendar: Calendar) -> [QuotaReading] {
        guard let snapshot else { return [] }
        let activeWindows = snapshot.windows.filter { $0.isActive != false && $0.utilizationPercent?.isFinite == true }
        guard !activeWindows.isEmpty else { return [] }

        let (provider, source): (HistoryProvider, QuotaReadingSource) = switch profile.provider {
        case .claude: (.claude, .claudeOAuth)
        case .codex: (.codex, .codexAppServer)
        case .google: (.google, .antigravityStatusLine)
        }

        let defaultLatest = now.addingTimeInterval(-60)
        let latest: Date
        if let fetchedAt = snapshot.fetchedAt, fetchedAt <= now {
            latest = min(defaultLatest, fetchedAt)
        } else {
            latest = defaultLatest
        }

        let sleepGap = now.addingTimeInterval(-30 * 3_600)...now.addingTimeInterval(-22 * 3_600)
        let seed = stableSeed(profile.id.uuidString)
        let stepCount = Int(totalSpan / stepInterval)
        var dates: [Date] = []
        dates.reserveCapacity(stepCount + 1)
        for index in stride(from: stepCount, through: 0, by: -1) {
            dates.append(latest.addingTimeInterval(-Double(index) * stepInterval))
        }

        let cumulativeActivity = buildCumulativeActivity(dates: dates, seed: seed, calendar: calendar)
        var result: [QuotaReading] = []
        result.reserveCapacity(dates.count * activeWindows.count)

        for (windowOffset, window) in activeWindows.enumerated() {
            guard let currentUsed = window.utilizationPercent else { continue }
            let windowSeed = seed &+ UInt64(windowOffset + 1) &* 0x9E37_79B9_7F4A_7C15
            if window.role == .session {
                result.append(contentsOf: sessionReadings(
                    provider: provider,
                    source: source,
                    accountID: profile.id,
                    window: window,
                    currentUsed: currentUsed,
                    dates: dates,
                    latest: latest,
                    sleepGap: sleepGap,
                    seed: windowSeed,
                    calendar: calendar))
            } else {
                result.append(contentsOf: longWindowReadings(
                    provider: provider,
                    source: source,
                    accountID: profile.id,
                    window: window,
                    currentUsed: currentUsed,
                    dates: dates,
                    cumulativeActivity: cumulativeActivity,
                    latest: latest,
                    sleepGap: sleepGap,
                    seed: windowSeed))
            }
        }
        return result
    }

    private static func longWindowReadings(provider: HistoryProvider, source: QuotaReadingSource,
                                           accountID: UUID, window: UsageWindow, currentUsed: Double,
                                           dates: [Date], cumulativeActivity: [Double], latest: Date,
                                           sleepGap: ClosedRange<Date>, seed: UInt64) -> [QuotaReading] {
        let durationMinutes = window.durationMinutes ?? 10_080
        let period = TimeInterval(max(durationMinutes, 60)) * 60
        let currentReset = window.resetsAt ?? latest.addingTimeInterval(period * 0.5)
        let startOrigin = dates[0]

        func activity(at date: Date) -> Double {
            let exact = date.timeIntervalSince(startOrigin) / stepInterval
            if exact <= 0 { return cumulativeActivity[0] }
            let upper = Int(ceil(exact))
            if upper >= cumulativeActivity.count { return cumulativeActivity[cumulativeActivity.count - 1] }
            let lower = Int(floor(exact))
            if lower == upper { return cumulativeActivity[lower] }
            let fraction = exact - Double(lower)
            return cumulativeActivity[lower] + (cumulativeActivity[upper] - cumulativeActivity[lower]) * fraction
        }

        let currentStart = currentReset.addingTimeInterval(-period)
        let currentStartActivity = activity(at: currentStart)
        let latestActivity = activity(at: latest)
        let currentActivitySpan = max(0.001, latestActivity - currentStartActivity)
        let exhaustedEarly = currentUsed >= 99.9
        let exhaustionLead = TimeInterval(4 + Int(seed % 5)) * 3_600
        let exhaustionTarget = max(currentStart.addingTimeInterval(3_600), latest.addingTimeInterval(-exhaustionLead))
        let exhaustionSpan = max(0.001, activity(at: exhaustionTarget) - currentStartActivity)

        var output: [QuotaReading] = []
        output.reserveCapacity(dates.count)

        for (index, date) in dates.enumerated() where !sleepGap.contains(date) {
            let cyclesBack: Int
            if date >= currentStart {
                cyclesBack = 0
            } else {
                cyclesBack = Int(ceil(currentStart.timeIntervalSince(date) / period))
            }
            let cycleReset = currentReset.addingTimeInterval(-Double(cyclesBack) * period)
            let cycleStart = cycleReset.addingTimeInterval(-period)
            let used: Double
            if cyclesBack == 0 {
                if currentUsed <= 0.001 {
                    used = 0
                } else if exhaustedEarly {
                    let progress = max(0, (cumulativeActivity[index] - currentStartActivity) / exhaustionSpan)
                    used = min(100, progress * 100)
                } else {
                    let progress = min(1, max(0, (cumulativeActivity[index] - currentStartActivity) / currentActivitySpan))
                    used = currentUsed * progress
                }
            } else {
                let cycleSeed = seed ^ (UInt64(cyclesBack) &* 0xBF58_476D_1CE4_E5B9)
                let peakBase: Double = currentUsed <= 0.001 ? 34 : 66
                let peakRange: Double = currentUsed <= 0.001 ? 24 : 34
                let peak = min(100, peakBase + unitFloat(cycleSeed) * peakRange)
                let startAct = activity(at: cycleStart)
                let endAct = activity(at: cycleReset)
                let span = max(0.001, endAct - startAct)
                let progress = min(1, max(0, (cumulativeActivity[index] - startAct) / span))
                used = min(100, peak * progress)
            }
            output.append(QuotaReading(
                provider: provider,
                accountID: accountID,
                windowID: window.id,
                usedPercent: min(100, max(0, used)),
                resetsAt: cycleReset,
                windowDurationMinutes: window.windowDurationMinutes ?? durationMinutes,
                observedAt: date,
                source: source))
        }
        return output
    }

    private static func sessionReadings(provider: HistoryProvider, source: QuotaReadingSource,
                                        accountID: UUID, window: UsageWindow, currentUsed: Double,
                                        dates: [Date], latest: Date, sleepGap: ClosedRange<Date>,
                                        seed: UInt64, calendar: Calendar) -> [QuotaReading] {
        let period: TimeInterval = 5 * 3_600
        let currentReset = window.resetsAt ?? latest.addingTimeInterval(period)
        let currentStart = currentReset.addingTimeInterval(-period)

        var output: [QuotaReading] = []
        output.reserveCapacity(dates.count)

        for date in dates where !sleepGap.contains(date) {
            let cyclesBack: Int
            if date >= currentStart {
                cyclesBack = 0
            } else {
                cyclesBack = Int(ceil(currentStart.timeIntervalSince(date) / period))
            }
            let cycleReset = currentReset.addingTimeInterval(-Double(cyclesBack) * period)
            let cycleStart = cycleReset.addingTimeInterval(-period)
            let elapsed = max(0, date.timeIntervalSince(cycleStart))
            let used: Double

            if cyclesBack == 0 {
                let currentDuration = max(stepInterval, latest.timeIntervalSince(currentStart))
                let fraction = min(1, elapsed / currentDuration)
                if currentUsed >= 99.9 {
                    used = min(100, fraction * 135)
                } else {
                    used = currentUsed * pow(fraction, 0.85)
                }
            } else {
                let hour = calendar.component(.hour, from: cycleStart)
                let weekday = calendar.component(.weekday, from: cycleStart)
                let isWeekend = weekday == 1 || weekday == 7
                let cycleSeed = seed ^ (UInt64(cyclesBack) &* 0x94D0_49BB_1331_11EB)
                if hour >= 23 || hour < 7 {
                    used = 0
                } else {
                    let burstRoll = unitFloat(cycleSeed)
                    let hitsExhaustion = !isWeekend && (10...17).contains(hour) && burstRoll > 0.78
                    let progress = min(1, elapsed / period)
                    if hitsExhaustion {
                        let ramp = min(1, progress / 0.76)
                        used = min(100, ramp * 100)
                    } else {
                        let peak: Double = isWeekend
                            ? (12 + unitFloat(cycleSeed &+ 7) * 32)
                            : (22 + unitFloat(cycleSeed &+ 13) * 62)
                        used = min(100, peak * pow(progress, 0.8))
                    }
                }
            }

            output.append(QuotaReading(
                provider: provider,
                accountID: accountID,
                windowID: window.id,
                usedPercent: min(100, max(0, used)),
                resetsAt: cycleReset,
                windowDurationMinutes: window.windowDurationMinutes ?? 300,
                observedAt: date,
                source: source))
        }
        return output
    }

    private static func buildCumulativeActivity(dates: [Date], seed: UInt64, calendar: Calendar) -> [Double] {
        var cumulative: [Double] = []
        cumulative.reserveCapacity(dates.count)
        var total = 0.0
        let phase = Double(seed % 17) * 0.4
        for (index, date) in dates.enumerated() {
            if index > 0 {
                let hour = calendar.component(.hour, from: date)
                let weekday = calendar.component(.weekday, from: date)
                let isWeekend = weekday == 1 || weekday == 7
                let baseWeight: Double
                if isWeekend {
                    baseWeight = (10..<18).contains(hour) ? 0.45 : (18..<22).contains(hour) ? 0.2 : 0.02
                } else if (9..<12).contains(hour) || (13..<18).contains(hour) {
                    baseWeight = 1.65
                } else if (12..<13).contains(hour) || (18..<22).contains(hour) {
                    baseWeight = 0.75
                } else {
                    baseWeight = 0.03
                }
                let dayWave = 0.75 + 0.5 * abs(sin(Double(index) * 0.018 + phase))
                total += (stepInterval / 3_600) * baseWeight * dayWave
            }
            cumulative.append(total)
        }
        return cumulative
    }

    private static func stableSeed(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01b3
        }
        return hash
    }

    private static func unitFloat(_ value: UInt64) -> Double {
        var mixed = value
        mixed ^= mixed >> 30
        mixed &*= 0xbf58_476d_1ce4_e5b9
        mixed ^= mixed >> 27
        mixed &*= 0x94d0_49bb_1331_11eb
        mixed ^= mixed >> 31
        return Double(mixed & 0x00FF_FFFF) / Double(0x0100_0000)
    }
}
