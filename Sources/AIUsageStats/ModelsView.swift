import AppKit
import Charts
import SwiftUI
import UsageCore
import UsageHistory
import UsageHistoryStore

struct ModelsDisplayReport: Sendable, Equatable {
    enum ActivityMetric: Int, CaseIterable, Identifiable, Sendable {
        case responses
        case outputTokens
        case shellCommands

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .responses: "Responses"
            case .outputTokens: "Output tokens"
            case .shellCommands: "Shell commands"
            }
        }

        var unitLabel: String {
            switch self {
            case .responses: "responses"
            case .outputTokens: "tokens"
            case .shellCommands: "commands"
            }
        }
    }

    struct ActivityKPI: Sendable, Equatable, Identifiable {
        let id: String
        let title: String
        let primary: String
        let secondary: String?
        let accessibilityText: String
    }

    struct SeriesLegendEntry: Sendable, Equatable, Identifiable {
        let id: Int
        let name: String
        let colorIndex: Int
    }

    struct DailyModelSlice: Sendable, Equatable, Identifiable {
        let id: String
        let date: Date
        let seriesName: String
        let seriesIndex: Int
        let responses: Int
        let outputTokens: Int
        let shellCommands: Int

        func value(for metric: ActivityMetric) -> Int {
            switch metric {
            case .responses: responses
            case .outputTokens: outputTokens
            case .shellCommands: shellCommands
            }
        }
    }

    struct ModelDayValue: Sendable, Equatable {
        let name: String
        let responses: Int
        let outputTokens: Int
        let shellCommands: Int

        func value(for metric: ActivityMetric) -> Int {
            switch metric {
            case .responses: responses
            case .outputTokens: outputTokens
            case .shellCommands: shellCommands
            }
        }
    }

    struct DailyHoverSummary: Sendable, Equatable {
        let date: Date
        let responses: Int
        let outputTokens: Int
        let shellCommands: Int
        let models: [ModelDayValue]

        func total(for metric: ActivityMetric) -> Int {
            switch metric {
            case .responses: responses
            case .outputTokens: outputTokens
            case .shellCommands: shellCommands
            }
        }
    }

    struct HourlyBar: Sendable, Equatable, Identifiable {
        let hour: Int
        let label: String
        let responses: Int
        let outputTokens: Int
        let shellCommands: Int
        var id: Int { hour }

        func value(for metric: ActivityMetric) -> Int {
            switch metric {
            case .responses: responses
            case .outputTokens: outputTokens
            case .shellCommands: shellCommands
            }
        }
    }

    struct ActivitySectionData: Sendable, Equatable {
        let kpis: [ActivityKPI]
        let legend: [SeriesLegendEntry]
        let dailySlices: [DailyModelSlice]
        let dailySummaries: [DailyHoverSummary]
        let hourlyBars: [HourlyBar]
        let hasDailyData: Bool
        let hasHourlyData: Bool
    }

    struct SummaryTableRow: Sendable, Equatable, Identifiable {
        let id: ModelMetrics.ID
        let displayName: String
        let requestsText: String
        let speedText: String
        let stepsText: String
        let thinkingText: String
        let parallelText: String
        let cmdSuccessText: String
        let helpText: String
        let accessibilityLabel: String
        let accessibilityValue: String
    }

    struct MetricRow: Sendable, Equatable, Identifiable {
        let id: ModelMetrics.ID
        let displayName: String
        let fraction: Double?
        let valueText: String
        let detailText: String
        let accessibilityLabel: String
        let accessibilityValue: String
        let helpText: String
    }

    struct MetricBlockData: Sendable, Equatable, Identifiable {
        let id: String
        let title: String
        let footnote: String?
        let rows: [MetricRow]
    }

    struct TopProgramRow: Sendable, Equatable, Identifiable {
        let id: String
        let program: String
        let fraction: Double
        let countText: String
        let shareText: String
        let accessibilityLabel: String
        let accessibilityValue: String
    }

    struct PurposeSegment: Sendable, Equatable, Identifiable {
        let purpose: InlineScriptPurpose
        let start: Double
        let share: Double
        var id: InlineScriptPurpose { purpose }
    }

    struct PurposeRow: Sendable, Equatable, Identifiable {
        let id: ModelMetrics.ID
        let displayName: String
        let segments: [PurposeSegment]
        let shares: [String]
        let totalText: String
        let helpText: String
        let accessibilityLabel: String
        let accessibilityValue: String
    }

    struct MetricSubsectionData: Sendable, Equatable, Identifiable {
        let id: String
        let title: String
        let blocks: [MetricBlockData]
        let topPrograms: [TopProgramRow]
        let purposeRows: [PurposeRow]
    }

    struct ProviderSectionData: Sendable, Equatable, Identifiable {
        let provider: HistoryProvider
        let title: String
        let summaryRows: [SummaryTableRow]
        let subsections: [MetricSubsectionData]
        var id: HistoryProvider { provider }
    }

    let isEmpty: Bool
    let activity: ActivitySectionData?
    let sections: [ProviderSectionData]
    let dateRangeText: String?
    let responseCountText: String?

    init(metrics report: ModelMetricsReport, trends: ActivityTrendReport?,
         topProgramsByProvider: [HistoryProvider: [TopShellProgram]],
         range: ModelsTimeRange, selectedProvider: HistoryProvider?, calendar: Calendar) {
        let filteredModels = report.models.filter { selectedProvider == nil || $0.provider == selectedProvider }
        let reliableText = ModelMetrics.reliableResponseCount.formatted()
        let firstDate = trends?.earliestDate ?? report.firstResponseAt
        let lastDate = trends?.latestDate ?? report.lastResponseAt
        if let first = firstDate, let last = lastDate {
            dateRangeText = "\(first.formatted(date: .abbreviated, time: .omitted)) to \(last.formatted(date: .abbreviated, time: .omitted))"
        } else {
            dateRangeText = nil
        }

        let totalResponses = trends?.summary.responses ?? filteredModels.reduce(0) { $0 + $1.responseCount }
        responseCountText = totalResponses > 0
            ? "\(totalResponses.formatted()) response\(totalResponses == 1 ? "" : "s")"
            : nil

        if let trends, trends.summary.responses > 0 || trends.summary.shellCommands > 0 {
            activity = Self.buildActivitySection(trends: trends, range: range, calendar: calendar)
        } else {
            activity = nil
        }

        sections = HistoryProvider.allCases.compactMap { provider in
            let models = filteredModels.filter { $0.provider == provider }
            guard !models.isEmpty else { return nil }
            let formattedNames = models.map { model -> (short: String, full: String) in
                let short = InterfaceFormatting.modelDisplayName(model.model)
                let full = model.isSmallSample ? "\(short) (under \(reliableText))" : short
                return (short, full)
            }

            let summaryRows = models.indices.map { index -> SummaryTableRow in
                let model = models[index]
                let names = formattedNames[index]
                let requests = model.responseCount.formatted()
                let speed = model.outputSpeed.map { $0.median.formatted(.number.precision(.fractionLength(0))) } ?? "No data"
                let steps = model.stepsPerTurn.map { $0.mean.formatted(.number.precision(.fractionLength(1))) } ?? "No data"
                let thinking = model.thinkingTokens.value.map { MetricDefinition.percent($0) } ?? "No data"
                let parallel = model.parallelToolCallResponses.value.map { MetricDefinition.percent($0) } ?? "No data"
                let cmdSuccess = model.shellCommandSuccess.value.map { MetricDefinition.percent($0) } ?? "No data"
                let spoken = "\(requests) requests, speed \(speed) tok/s, \(steps) steps per turn, thinking \(thinking), parallel tools \(parallel), command success \(cmdSuccess)"
                return SummaryTableRow(
                    id: model.id,
                    displayName: names.full,
                    requestsText: requests,
                    speedText: speed,
                    stepsText: steps,
                    thinkingText: thinking,
                    parallelText: parallel,
                    cmdSuccessText: cmdSuccess,
                    helpText: "\(model.model). \(spoken)",
                    accessibilityLabel: names.short,
                    accessibilityValue: spoken)
            }

            func buildBlocks(_ definitions: [MetricDefinition]) -> [MetricBlockData] {
                definitions.map { metric in
                    let readings = models.map { metric.reading($0) }
                    let largest = readings.compactMap { $0?.value }.max() ?? 0
                    let rows = zip(models.indices, readings).map { index, reading in
                        let model = models[index]
                        let names = formattedNames[index]
                        let fraction = reading.map { metric.isShare ? $0.value : largest > 0 ? $0.value / largest : 0 }
                        var parts = [reading.map { [$0.text, $0.spokenDetail].filter { !$0.isEmpty }.joined(separator: ", ") } ?? metric.emptyText]
                        if model.isSmallSample {
                            parts.append("Fewer than \(reliableText) requests, noisy")
                        }
                        let summary = parts.joined(separator: ". ")
                        return MetricRow(
                            id: model.id,
                            displayName: names.full,
                            fraction: fraction,
                            valueText: reading?.text ?? metric.emptyText,
                            detailText: reading?.detail ?? "",
                            accessibilityLabel: names.short,
                            accessibilityValue: summary + ". Model identifier \(model.model)",
                            helpText: "\(model.model). \(summary)")
                    }
                    return MetricBlockData(id: metric.id, title: metric.title, footnote: metric.footnote, rows: rows)
                }
            }

            let topProgramsRaw = topProgramsByProvider[provider] ?? []
            let topMax = topProgramsRaw.map(\.count).max() ?? 0
            let totalShellForProvider = models.reduce(0) { $0 + $1.shellCommandCount }
            let topDenominator = max(totalShellForProvider, topProgramsRaw.reduce(0) { $0 + $1.count })
            let topProgramRows = topProgramsRaw.map { entry -> TopProgramRow in
                let fraction = topMax > 0 ? Double(entry.count) / Double(topMax) : 0
                let share = topDenominator > 0 ? Double(entry.count) / Double(topDenominator) : 0
                let shareText = share.formatted(.percent.precision(.fractionLength(1)))
                return TopProgramRow(
                    id: "\(provider.rawValue)-\(entry.program)",
                    program: entry.program,
                    fraction: fraction,
                    countText: entry.count.formatted(),
                    shareText: "\(shareText) of commands",
                    accessibilityLabel: entry.program,
                    accessibilityValue: "\(entry.count.formatted()) commands, \(shareText)")
            }

            let purposeRows = models.indices.map { index in
                let model = models[index]
                let names = formattedNames[index]
                let total = model.inlinePythonPurposes.values.reduce(0, +)
                var start = 0.0
                var segments: [PurposeSegment] = []
                let shares = PurposeStyle.all.map { entry -> String in
                    let count = model.inlinePythonPurposes[entry.purpose] ?? 0
                    if total > 0, count > 0 {
                        let share = Double(count) / Double(total)
                        segments.append(PurposeSegment(purpose: entry.purpose, start: start, share: share))
                        start += share
                    }
                    return total > 0 ? (Double(count) / Double(total)).formatted(.percent.precision(.fractionLength(0))) : "No data"
                }
                let summary: String
                if total > 0 {
                    var parts = zip(PurposeStyle.all, shares).map { entry, share in "\(entry.title) \(share)" }
                    parts.append("\(total.formatted()) scripts")
                    if model.isSmallSample {
                        parts.append("Fewer than \(reliableText) requests, noisy")
                    }
                    summary = parts.joined(separator: ", ")
                } else {
                    summary = "No inline Python"
                }
                return PurposeRow(
                    id: model.id,
                    displayName: names.full,
                    segments: segments,
                    shares: shares,
                    totalText: total.formatted(),
                    helpText: model.model,
                    accessibilityLabel: names.short,
                    accessibilityValue: summary + ". Model identifier \(model.model)")
            }

            let subsections = [
                MetricSubsectionData(
                    id: "\(provider.rawValue)-speed",
                    title: "Speed & Reasoning",
                    blocks: buildBlocks(MetricDefinition.speedAndReasoning(for: provider)),
                    topPrograms: [],
                    purposeRows: []),
                MetricSubsectionData(
                    id: "\(provider.rawValue)-shell",
                    title: "Shell & Git Habits",
                    blocks: buildBlocks(MetricDefinition.shellAndGit(for: provider)),
                    topPrograms: topProgramRows,
                    purposeRows: []),
                MetricSubsectionData(
                    id: "\(provider.rawValue)-inline",
                    title: "Inline Scripts",
                    blocks: buildBlocks(MetricDefinition.inlineScripts(for: provider)),
                    topPrograms: [],
                    purposeRows: purposeRows)
            ]

            return ProviderSectionData(
                provider: provider,
                title: MetricDefinition.providerName(provider),
                summaryRows: summaryRows,
                subsections: subsections)
        }

        isEmpty = sections.isEmpty && activity == nil
    }

    private static func buildActivitySection(trends: ActivityTrendReport, range: ModelsTimeRange,
                                             calendar: Calendar) -> ActivitySectionData {
        let summary = trends.summary
        var responsesSecondary: String?
        if let prior = summary.priorResponses, let label = range.shortPeriodLabel {
            if prior > 0 {
                let delta = Double(summary.responses - prior) / Double(prior)
                let rounded = Int((delta * 100).rounded())
                let sign = rounded > 0 ? "+" : ""
                responsesSecondary = "\(sign)\(rounded)% vs prior \(label)"
            } else if summary.responses > 0 {
                responsesSecondary = "New vs prior \(label)"
            }
        }

        let outputFormatted = summary.outputTokens > 0
            ? summary.outputTokens.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
            : "0"
        let thinkingSecondary: String? = if summary.outputTokens > 0 {
            "\((Double(summary.thinkingTokens) / Double(summary.outputTokens)).formatted(.percent.precision(.fractionLength(0)))) thinking"
        } else {
            nil
        }

        let activeDaysPrimary = "\(summary.activeDays.formatted()) day\(summary.activeDays == 1 ? "" : "s")"
        let sessionsSecondary = "\(summary.sessions.formatted()) session\(summary.sessions == 1 ? "" : "s")"

        let shellPrimary = summary.shellCommands.formatted()
        let shellSecondary: String? = if summary.knownSuccessShellCommands > 0 {
            "\((Double(summary.succeededShellCommands) / Double(summary.knownSuccessShellCommands)).formatted(.percent.precision(.fractionLength(1)))) succeeded"
        } else {
            nil
        }

        let kpis = [
            ActivityKPI(
                id: "responses",
                title: "Responses",
                primary: summary.responses.formatted(),
                secondary: responsesSecondary,
                accessibilityText: "Responses \(summary.responses.formatted())\(responsesSecondary.map { ", \($0)" } ?? "")"),
            ActivityKPI(
                id: "output",
                title: "Output tokens",
                primary: outputFormatted,
                secondary: thinkingSecondary,
                accessibilityText: "Output tokens \(outputFormatted)\(thinkingSecondary.map { ", \($0)" } ?? "")"),
            ActivityKPI(
                id: "active",
                title: "Active days & Sessions",
                primary: activeDaysPrimary,
                secondary: sessionsSecondary,
                accessibilityText: "\(activeDaysPrimary), \(sessionsSecondary)"),
            ActivityKPI(
                id: "shell",
                title: "Shell commands",
                primary: shellPrimary,
                secondary: shellSecondary,
                accessibilityText: "Shell commands \(shellPrimary)\(shellSecondary.map { ", \($0)" } ?? "")")
        ]

        var totalsByModel: [String: Int] = [:]
        for bucket in trends.dailyBuckets {
            let name = InterfaceFormatting.modelDisplayName(bucket.model)
            totalsByModel[name, default: 0] += bucket.responses + bucket.shellCommands
        }
        let rankedModels = totalsByModel.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            return lhs.key < rhs.key
        }.map(\.key)

        let maxNamedModels = 5
        let topModelNames = Array(rankedModels.prefix(maxNamedModels))
        let hasOtherModels = rankedModels.count > maxNamedModels
        var legend = topModelNames.enumerated().map { index, name in
            SeriesLegendEntry(id: index, name: name, colorIndex: index)
        }
        if hasOtherModels {
            legend.append(SeriesLegendEntry(id: maxNamedModels, name: "Other", colorIndex: maxNamedModels))
        }
        let indexByName = Dictionary(uniqueKeysWithValues: legend.map { ($0.name, $0.id) })

        struct SliceKey: Hashable {
            let date: Date
            let seriesName: String
        }
        struct SliceTotals {
            var responses = 0
            var outputTokens = 0
            var shellCommands = 0
        }
        var groupedSlices: [SliceKey: SliceTotals] = [:]
        var dates = Set<Date>()
        for bucket in trends.dailyBuckets {
            dates.insert(bucket.date)
            let formatted = InterfaceFormatting.modelDisplayName(bucket.model)
            let seriesName = indexByName[formatted] != nil ? formatted : "Other"
            let key = SliceKey(date: bucket.date, seriesName: seriesName)
            var totals = groupedSlices[key] ?? SliceTotals()
            totals.responses += bucket.responses
            totals.outputTokens += bucket.outputTokens
            totals.shellCommands += bucket.shellCommands
            groupedSlices[key] = totals
        }

        let sortedDates = dates.sorted()
        var dailySlices: [DailyModelSlice] = []
        var dailySummaries: [DailyHoverSummary] = []
        for date in sortedDates {
            var dayResponses = 0
            var dayTokens = 0
            var dayShell = 0
            var modelValues: [ModelDayValue] = []
            for entry in legend {
                let key = SliceKey(date: date, seriesName: entry.name)
                guard let totals = groupedSlices[key] else { continue }
                dayResponses += totals.responses
                dayTokens += totals.outputTokens
                dayShell += totals.shellCommands
                dailySlices.append(DailyModelSlice(
                    id: "\(Int(date.timeIntervalSince1970))-\(entry.id)",
                    date: date,
                    seriesName: entry.name,
                    seriesIndex: entry.id,
                    responses: totals.responses,
                    outputTokens: totals.outputTokens,
                    shellCommands: totals.shellCommands))
                modelValues.append(ModelDayValue(
                    name: entry.name,
                    responses: totals.responses,
                    outputTokens: totals.outputTokens,
                    shellCommands: totals.shellCommands))
            }
            dailySummaries.append(DailyHoverSummary(
                date: date,
                responses: dayResponses,
                outputTokens: dayTokens,
                shellCommands: dayShell,
                models: modelValues))
        }

        let hourlyBars = trends.hourlyBuckets.map { bucket -> HourlyBar in
            HourlyBar(
                hour: bucket.hour,
                label: formatHourLabel(bucket.hour, calendar: calendar),
                responses: bucket.responses,
                outputTokens: bucket.outputTokens,
                shellCommands: bucket.shellCommands)
        }

        let hasDailyData = !dailySlices.isEmpty
        let hasHourlyData = hourlyBars.contains { $0.responses > 0 || $0.outputTokens > 0 || $0.shellCommands > 0 }
        return ActivitySectionData(
            kpis: kpis,
            legend: legend,
            dailySlices: dailySlices,
            dailySummaries: dailySummaries,
            hourlyBars: hourlyBars,
            hasDailyData: hasDailyData,
            hasHourlyData: hasHourlyData)
    }

    private static func formatHourLabel(_ hour: Int, calendar: Calendar) -> String {
        var components = DateComponents()
        components.year = 2026
        components.month = 1
        components.day = 1
        components.hour = hour
        components.minute = 0
        guard let date = calendar.date(from: components) else { return "\(hour):00" }
        return date.formatted(date: .omitted, time: .shortened)
    }
}

struct ModelsView: View {
    let state: ModelsPageState

    var body: some View {
        content
            .foregroundStyle(Color.brandLabel)
            .background(Color(nsColor: BrandPalette.contentBackground))
    }

    @ViewBuilder private var content: some View {
        switch state.content {
        case .loading:
            VStack(spacing: 16) {
                GaugeCharacterLoadingView().frame(width: 128, height: 128)
                Text("Reading model history…")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .unavailable(text):
            message(text)
        case let .loaded(report) where report.isEmpty:
            message("No model history in this range. Try a wider time range, or wait for Claude Code or Codex logs to be read.")
        case let .loaded(report):
            ModelsReportView(report: report)
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .multilineTextAlignment(.center)
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SoftTopScrollEdgeModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            content
        }
    }
}

private struct ModelsReportView: View {
    let report: ModelsDisplayReport

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                if let activity = report.activity {
                    ActivityAndRhythmSection(activity: activity)
                }
                ForEach(Array(report.sections.enumerated()), id: \.element.id) { index, section in
                    if index > 0 || report.activity != nil {
                        HairlineDivider()
                    }
                    ProviderSection(section: section)
                }
            }
            .padding(.horizontal, BrandPalette.pageHorizontalMargin)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .modifier(SoftTopScrollEdgeModifier())
    }
}

private struct HairlineDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color(nsColor: BrandPalette.separator))
            .frame(height: 1)
    }
}

private struct ActivityAndRhythmSection: View {
    let activity: ModelsDisplayReport.ActivitySectionData
    @State private var selectedMetric: ModelsDisplayReport.ActivityMetric = .responses
    @State private var hoveredDay: ModelsDisplayReport.DailyHoverSummary?
    @State private var hoveredHour: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Activity & Rhythm")
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)

            kpiStrip

            if activity.hasDailyData {
                dailyMixBlock
            }

            if activity.hasHourlyData {
                hourlyRhythmBlock
            }
        }
        .onChange(of: activity) { _, _ in
            hoveredDay = nil
            hoveredHour = nil
        }
    }

    private var kpiStrip: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(activity.kpis.enumerated()), id: \.element.id) { index, kpi in
                if index > 0 {
                    Rectangle()
                        .fill(Color(nsColor: BrandPalette.separator))
                        .frame(width: 1)
                        .padding(.vertical, 2)
                        .padding(.trailing, 20)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(kpi.title)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.brandSecondaryLabel)
                    Text(kpi.primary)
                        .font(.system(size: 20, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Color.brandLabel)
                    if let secondary = kpi.secondary {
                        Text(secondary)
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(Color.brandSecondaryLabel)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, index < activity.kpis.count - 1 ? 12 : 0)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(kpi.accessibilityText)
            }
        }
    }

    private var dailyMixBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                Text("Daily Activity & Model Mix")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Picker("Metric", selection: $selectedMetric) {
                    ForEach(ModelsDisplayReport.ActivityMetric.allCases) { metric in
                        Text(metric.title).tag(metric)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .fixedSize()
                .accessibilityLabel("Activity chart metric")
            }

            dailyReadoutOrLegend

            Chart {
                ForEach(activity.dailySlices) { slice in
                    BarMark(
                        x: .value("Day", slice.date, unit: .day),
                        y: .value(selectedMetric.title, slice.value(for: selectedMetric)))
                    .foregroundStyle(by: .value("Model", slice.seriesName))
                    .cornerRadius(1.5)
                }
                if let hovered = hoveredDay {
                    RuleMark(x: .value("Hovered day", hovered.date, unit: .day))
                        .foregroundStyle(Color.brandSecondaryLabel.opacity(0.45))
                        .lineStyle(StrokeStyle(lineWidth: 1))
                }
            }
            .chartForegroundStyleScale(
                domain: activity.legend.map(\.name),
                range: activity.legend.map { Self.seriesColor(for: $0.colorIndex) })
            .chartLegend(.hidden)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine().foregroundStyle(Color(nsColor: BrandPalette.separator))
                    AxisValueLabel {
                        if let count = value.as(Int.self) {
                            Text(Self.compactNumber(count))
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundStyle(Color.brandSecondaryLabel)
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 6)) { value in
                    AxisGridLine().foregroundStyle(Color(nsColor: BrandPalette.separator))
                    AxisTick()
                    AxisValueLabel {
                        if let date = value.as(Date.self) {
                            Text(date.formatted(.dateTime.month(.abbreviated).day()))
                                .font(.system(size: 10))
                                .foregroundStyle(Color.brandSecondaryLabel)
                        }
                    }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Rectangle()
                        .fill(.clear)
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location):
                                guard let plotFrame = proxy.plotFrame else {
                                    hoveredDay = nil
                                    return
                                }
                                let rect = geometry[plotFrame]
                                let plotX = location.x - rect.origin.x
                                guard plotX >= 0, plotX <= rect.width,
                                      let date = proxy.value(atX: plotX, as: Date.self) else {
                                    hoveredDay = nil
                                    return
                                }
                                hoveredDay = nearestDaySummary(to: date)
                            case .ended:
                                hoveredDay = nil
                            }
                        }
                }
            }
            .frame(height: 180)
            .transaction { $0.animation = nil }
        }
    }

    private var dailyReadoutOrLegend: some View {
        HStack(spacing: 10) {
            if let hovered = hoveredDay {
                let total = hovered.total(for: selectedMetric)
                let topBreakdown = hovered.models
                    .filter { $0.value(for: selectedMetric) > 0 }
                    .sorted { $0.value(for: selectedMetric) > $1.value(for: selectedMetric) }
                    .prefix(3)
                    .map { "\($0.name) \(Self.formattedMetricValue($0.value(for: selectedMetric), metric: selectedMetric))" }
                    .joined(separator: ", ")
                Text(hovered.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color.brandLabel)
                Text("·")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(nsColor: BrandPalette.tertiaryLabel))
                Text("\(Self.formattedMetricValue(total, metric: selectedMetric)) \(selectedMetric.unitLabel)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color.brandLabel)
                if !topBreakdown.isEmpty {
                    Text("·")
                        .font(.system(size: 11))
                        .foregroundStyle(Color(nsColor: BrandPalette.tertiaryLabel))
                    Text(topBreakdown)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Color.brandSecondaryLabel)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            } else {
                ForEach(activity.legend) { entry in
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(Self.seriesColor(for: entry.colorIndex))
                            .frame(width: 8, height: 8)
                            .accessibilityHidden(true)
                        Text(entry.name)
                            .font(.system(size: 11))
                            .foregroundStyle(Color.brandSecondaryLabel)
                            .lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(height: 18, alignment: .leading)
    }

    private var hourlyRhythmBlock: some View {
        let totalForMetric = activity.hourlyBars.reduce(0) { $0 + $1.value(for: selectedMetric) }
        let peakBar = activity.hourlyBars.max { $0.value(for: selectedMetric) < $1.value(for: selectedMetric) }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Usage by Hour of Day")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                hourlyReadout(total: totalForMetric, peak: peakBar)
            }

            Chart {
                ForEach(activity.hourlyBars) { bar in
                    let start = Double(bar.hour) - 0.34
                    let end = Double(bar.hour) + 0.34
                    let count = bar.value(for: selectedMetric)
                    let fill = hoveredHour == bar.hour
                        ? Color(nsColor: BrandPalette.markBlue)
                        : Color(nsColor: BrandPalette.accentFill)
                    RectangleMark(
                        xStart: .value("Hour start", start),
                        xEnd: .value("Hour end", end),
                        yStart: .value("Zero", 0),
                        yEnd: .value(selectedMetric.title, count))
                    .foregroundStyle(fill)
                    .cornerRadius(2)
                }
            }
            .chartXScale(domain: -0.5...23.5)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine().foregroundStyle(Color(nsColor: BrandPalette.separator))
                    AxisValueLabel {
                        if let count = value.as(Int.self) {
                            Text(Self.compactNumber(count))
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundStyle(Color.brandSecondaryLabel)
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: [0, 6, 12, 18, 23]) { value in
                    AxisGridLine().foregroundStyle(Color(nsColor: BrandPalette.separator))
                    AxisTick()
                    AxisValueLabel {
                        if let hour = value.as(Int.self), activity.hourlyBars.indices.contains(hour) {
                            Text(activity.hourlyBars[hour].label)
                                .font(.system(size: 10))
                                .foregroundStyle(Color.brandSecondaryLabel)
                        }
                    }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Rectangle()
                        .fill(.clear)
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location):
                                guard let plotFrame = proxy.plotFrame else {
                                    hoveredHour = nil
                                    return
                                }
                                let rect = geometry[plotFrame]
                                let plotX = location.x - rect.origin.x
                                guard plotX >= 0, plotX <= rect.width,
                                      let rawHour = proxy.value(atX: plotX, as: Double.self) else {
                                    hoveredHour = nil
                                    return
                                }
                                let clamped = min(23, max(0, Int(rawHour.rounded())))
                                hoveredHour = clamped
                            case .ended:
                                hoveredHour = nil
                            }
                        }
                }
            }
            .frame(height: 130)
            .transaction { $0.animation = nil }
        }
    }

    @ViewBuilder
    private func hourlyReadout(total: Int, peak: ModelsDisplayReport.HourlyBar?) -> some View {
        if let hour = hoveredHour, activity.hourlyBars.indices.contains(hour) {
            let bar = activity.hourlyBars[hour]
            let count = bar.value(for: selectedMetric)
            let share = total > 0 ? Double(count) / Double(total) : 0
            Text("\(bar.label) · \(Self.formattedMetricValue(count, metric: selectedMetric)) \(selectedMetric.unitLabel) · \(share.formatted(.percent.precision(.fractionLength(1))))")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Color.brandLabel)
                .lineLimit(1)
        } else if let peak, peak.value(for: selectedMetric) > 0 {
            Text("Local time · Peak \(peak.label)")
                .font(.system(size: 11))
                .foregroundStyle(Color.brandSecondaryLabel)
                .lineLimit(1)
        } else {
            Text("Local time")
                .font(.system(size: 11))
                .foregroundStyle(Color.brandSecondaryLabel)
                .lineLimit(1)
        }
    }

    private func nearestDaySummary(to date: Date) -> ModelsDisplayReport.DailyHoverSummary? {
        activity.dailySummaries.min { lhs, rhs in
            abs(lhs.date.timeIntervalSince(date)) < abs(rhs.date.timeIntervalSince(date))
        }
    }

    private static func seriesColor(for index: Int) -> Color {
        switch index {
        case 0: Color(nsColor: BrandPalette.accentFill)
        case 1: Color(nsColor: BrandPalette.markBlue)
        case 2: Color(nsColor: BrandPalette.honey)
        case 3: Color(nsColor: BrandPalette.success)
        case 4: Color(nsColor: BrandPalette.secondaryLabel)
        default: Color(nsColor: BrandPalette.tertiaryLabel)
        }
    }

    private static func compactNumber(_ value: Int) -> String {
        if value >= 1_000 {
            return value.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
        }
        return value.formatted()
    }

    private static func formattedMetricValue(_ value: Int, metric: ModelsDisplayReport.ActivityMetric) -> String {
        if metric == .outputTokens, value >= 10_000 {
            return value.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
        }
        return value.formatted()
    }
}

private struct ProviderSection: View {
    let section: ModelsDisplayReport.ProviderSectionData

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 8) {
                if let icon = providerIcon(for: section.provider) {
                    Image(nsImage: icon)
                        .renderingMode(.template)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 16, height: 16)
                        .foregroundStyle(Color.brandLabel)
                        .accessibilityHidden(true)
                }
                Text(section.title)
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
            }

            ModelSummaryTable(rows: section.summaryRows)

            ForEach(section.subsections) { subsection in
                VStack(alignment: .leading, spacing: 12) {
                    HairlineDivider()
                    Text(subsection.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.brandLabel)
                        .accessibilityAddTraits(.isHeader)
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 448), spacing: 28, alignment: .top)],
                        alignment: .leading,
                        spacing: 20) {
                        ForEach(subsection.blocks) { block in
                            MetricBlock(block: block)
                        }
                        if !subsection.topPrograms.isEmpty {
                            TopProgramsBlock(rows: subsection.topPrograms)
                        }
                    }
                    if !subsection.purposeRows.isEmpty {
                        PurposeBlock(rows: subsection.purposeRows)
                            .padding(.top, 4)
                    }
                }
            }
        }
    }

    private func providerIcon(for provider: HistoryProvider) -> NSImage? {
        let coreProvider: Provider = switch provider {
        case .claude: .claude
        case .codex: .codex
        case .google: .google
        }
        return ProviderIcons.images[coreProvider]
    }
}

private struct ModelSummaryTable: View {
    let rows: [ModelsDisplayReport.SummaryTableRow]

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            GridRow {
                Text("Model")
                Text("Requests").gridColumnAlignment(.trailing)
                Text("Median tok/s").gridColumnAlignment(.trailing)
                Text("Steps/turn").gridColumnAlignment(.trailing)
                Text("Thinking").gridColumnAlignment(.trailing)
                Text("Parallel tools").gridColumnAlignment(.trailing)
                Text("Cmd success").gridColumnAlignment(.trailing)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Color.brandSecondaryLabel)
            .accessibilityHidden(true)

            HairlineDivider()
                .gridCellColumns(7)
                .gridCellUnsizedAxes(.horizontal)

            ForEach(rows) { row in
                GridRow {
                    Text(row.displayName)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(row.requestsText).monospacedDigit()
                    summaryValue(row.speedText)
                    summaryValue(row.stepsText)
                    summaryValue(row.thinkingText)
                    summaryValue(row.parallelText)
                    summaryValue(row.cmdSuccessText)
                }
                .font(.callout)
                .help(row.helpText)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.accessibilityLabel)
                .accessibilityValue(row.accessibilityValue)
            }
        }
    }

    private func summaryValue(_ text: String) -> some View {
        Text(text)
            .monospacedDigit()
            .foregroundStyle(text == "No data" ? Color.brandSecondaryLabel : Color.brandLabel)
    }
}

private enum MetricColumnLayout {
    static let nameWidth: CGFloat = 168
    static let valueWidth: CGFloat = 56
    static let detailWidth: CGFloat = 145
}

private struct MetricBlock: View {
    let block: ModelsDisplayReport.MetricBlockData

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(block.title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 5) {
                ForEach(block.rows) { row in
                    HStack(alignment: .center, spacing: 8) {
                        Text(row.displayName)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(width: MetricColumnLayout.nameWidth, alignment: .leading)
                        MetricBar(fraction: row.fraction)
                        Text(row.valueText)
                            .monospacedDigit()
                            .lineLimit(1)
                            .frame(width: MetricColumnLayout.valueWidth, alignment: .trailing)
                        Text(row.detailText)
                            .monospacedDigit()
                            .foregroundStyle(Color.brandSecondaryLabel)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(width: MetricColumnLayout.detailWidth, alignment: .leading)
                    }
                    .font(.callout)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(row.accessibilityLabel)
                    .accessibilityValue(row.accessibilityValue)
                    .help(row.helpText)
                }
            }
            if let footnote = block.footnote {
                Text(footnote)
                    .font(.footnote)
                    .foregroundStyle(Color.brandSecondaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct TopProgramsBlock: View {
    let rows: [ModelsDisplayReport.TopProgramRow]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Top shell programs")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 5) {
                ForEach(rows) { row in
                    HStack(alignment: .center, spacing: 8) {
                        Text(row.program)
                            .font(.system(size: 12, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(width: MetricColumnLayout.nameWidth, alignment: .leading)
                        MetricBar(fraction: row.fraction)
                        Text(row.countText)
                            .monospacedDigit()
                            .lineLimit(1)
                            .frame(width: MetricColumnLayout.valueWidth, alignment: .trailing)
                        Text(row.shareText)
                            .monospacedDigit()
                            .foregroundStyle(Color.brandSecondaryLabel)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(width: MetricColumnLayout.detailWidth, alignment: .leading)
                    }
                    .font(.callout)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(row.accessibilityLabel)
                    .accessibilityValue(row.accessibilityValue)
                    .help("\(row.program): \(row.countText) commands (\(row.shareText))")
                }
            }
            Text("Allowlisted primary program names only. Arguments, paths, and command text are never stored.")
                .font(.footnote)
                .foregroundStyle(Color.brandSecondaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct BarFill: Shape {
    let fraction: Double

    func path(in rect: CGRect) -> Path {
        let clamped = min(max(fraction, 0), 1)
        let width = rect.width * clamped
        guard width > 0 else { return Path() }
        return Path(CGRect(x: rect.minX, y: rect.minY, width: width, height: rect.height))
    }
}

private struct MetricBar: View {
    let fraction: Double?

    var body: some View {
        ZStack(alignment: .leading) {
            Rectangle().fill(Color(nsColor: BrandPalette.fill))
            if let fraction {
                BarFill(fraction: fraction).fill(Color(nsColor: BrandPalette.accentFill))
            }
        }
        .frame(minWidth: 56, maxWidth: .infinity, minHeight: 8, maxHeight: 8)
        .clipShape(RoundedRectangle(cornerRadius: 2))
    }
}

private struct StackedBarSegment: Shape {
    let start: Double
    let share: Double

    func path(in rect: CGRect) -> Path {
        let width = max(0, rect.width * share - 1)
        guard width > 0 else { return Path() }
        return Path(CGRect(x: rect.minX + rect.width * start, y: rect.minY, width: width, height: rect.height))
    }
}

private enum PurposeStyle {
    struct Entry: Sendable {
        let purpose: InlineScriptPurpose
        let title: String
    }

    static let all: [Entry] = [
        Entry(purpose: .editsFileInPlace, title: "Edits a file in place"),
        Entry(purpose: .writesFile, title: "Writes a new file"),
        Entry(purpose: .readsJSON, title: "Reads JSON"),
        Entry(purpose: .other, title: "Other")
    ]

    static func color(for purpose: InlineScriptPurpose) -> Color {
        switch purpose {
        case .editsFileInPlace: Color(nsColor: BrandPalette.accentFill)
        case .writesFile: Color(nsColor: BrandPalette.honey)
        case .readsJSON: Color(nsColor: BrandPalette.secondaryLabel)
        case .other: Color(nsColor: BrandPalette.tertiaryLabel)
        }
    }
}

private struct PurposeBlock: View {
    let rows: [ModelsDisplayReport.PurposeRow]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What the inline Python does").font(.headline).accessibilityAddTraits(.isHeader)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                GridRow {
                    Text("Model")
                        .frame(width: MetricColumnLayout.nameWidth, alignment: .leading)
                    Color.clear.frame(height: 1).gridCellUnsizedAxes(.vertical)
                    ForEach(PurposeStyle.all, id: \.purpose) { entry in
                        HStack(spacing: 4) {
                            Rectangle().fill(PurposeStyle.color(for: entry.purpose)).frame(width: 8, height: 8).accessibilityHidden(true)
                            Text(entry.title)
                        }
                        .gridColumnAlignment(.trailing)
                    }
                    Text("Scripts").gridColumnAlignment(.trailing)
                }
                .foregroundStyle(Color.brandSecondaryLabel)
                .accessibilityHidden(true)
                ForEach(rows) { row in
                    GridRow {
                        Text(row.displayName)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(width: MetricColumnLayout.nameWidth, alignment: .leading)
                        stackedBar(row.segments)
                        ForEach(row.shares.indices, id: \.self) { index in
                            Text(row.shares[index]).monospacedDigit()
                        }
                        Text(row.totalText).monospacedDigit()
                    }
                    .help(row.helpText)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(row.accessibilityLabel)
                    .accessibilityValue(row.accessibilityValue)
                }
            }
            .font(.callout)
            Text("Groups come from ordered keyword rules on the script. Shares of inline Python scripts with a known purpose.")
                .font(.footnote).foregroundStyle(Color.brandSecondaryLabel).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func stackedBar(_ segments: [ModelsDisplayReport.PurposeSegment]) -> some View {
        ZStack(alignment: .leading) {
            Rectangle().fill(Color(nsColor: BrandPalette.fill))
            ForEach(segments) { segment in
                StackedBarSegment(start: segment.start, share: segment.share)
                    .fill(PurposeStyle.color(for: segment.purpose))
            }
        }
        .frame(minWidth: 80, maxWidth: .infinity, minHeight: 8, maxHeight: 8)
        .clipShape(RoundedRectangle(cornerRadius: 2))
    }
}

private struct MetricReading {
    let value: Double
    let text: String
    let detail: String
    var spokenDetail: String { unit.isEmpty ? detail : "\(detail) \(unit)" }
    var unit = ""
}

private struct MetricDefinition: Identifiable {
    let title: String
    let footnote: String?
    let isShare: Bool
    let emptyText: String
    let reading: (ModelMetrics) -> MetricReading?
    var id: String { title }

    static func providerName(_ provider: HistoryProvider) -> String {
        switch provider {
        case .claude: "Claude"
        case .codex: "Codex"
        case .google: "Google"
        }
    }

    static func speedAndReasoning(for provider: HistoryProvider) -> [MetricDefinition] {
        [
            MetricDefinition(title: "Requests", footnote: nil, isShare: false, emptyText: "0") { model in
                MetricReading(value: Double(model.responseCount), text: model.responseCount.formatted(), detail: "")
            },
            MetricDefinition(
                title: "Output speed, tok/s (approximate)",
                footnote: "Median output tokens, thinking included, per second from the prompt or tool result to the response's last log line. Includes the wait before the first token, so compare within one provider.",
                isShare: false, emptyText: "No data") { model in
                model.outputSpeed.map {
                    MetricReading(value: $0.median, text: $0.median.formatted(.number.precision(.fractionLength(0))),
                                  detail: "\($0.sampleCount.formatted()) responses")
                }
            },
            MetricDefinition(
                title: "Steps per turn",
                footnote: "Mean model calls before the agent stops and replies, in sessions with tool use.",
                isShare: false, emptyText: "No data") { model in
                model.stepsPerTurn.map {
                    MetricReading(value: $0.mean, text: $0.mean.formatted(.number.precision(.fractionLength(1))),
                                  detail: "\($0.sampleCount.formatted()) turns")
                }
            },
            share(title: "Thinking share of output tokens", footnote: "Responses with a known final token count only.",
                  unit: "tokens", compact: true) { $0.thinkingTokens },
            share(title: "Responses with parallel tool calls",
                  footnote: provider == .codex ? "Also counts one exec call that runs two or more commands."
                      : "Two or more tool calls in one response.",
                  unit: "responses") { $0.parallelToolCallResponses }
        ]
    }

    static func shellAndGit(for provider: HistoryProvider) -> [MetricDefinition] {
        [
            share(title: "Shell command success rate",
                  footnote: "Commands with a recorded exit status.",
                  unit: "commands") { $0.shellCommandSuccess },
            share(title: "Uses grep instead of rg",
                  footnote: provider == .claude ? "Shell searches only. The Grep tool is not counted." : "Shell searches only.",
                  unit: "searches") { $0.grepSearches },
            share(title: "Commands piped into head or tail", footnote: nil, unit: "commands") { $0.headOrTailPipes },
            MetricDefinition(title: "git status runs per commit", footnote: "Successful commits only.", isShare: false,
                             emptyText: "No commits") { model in
                model.gitStatusPerCommit.value.map {
                    MetricReading(value: $0, text: $0.formatted(.number.precision(.fractionLength(1))),
                                  detail: "\(model.gitStatusPerCommit.count.formatted()) runs, \(model.gitStatusPerCommit.total.formatted()) commits")
                }
            },
            MetricDefinition(title: "Mean shell command length, chars", footnote: "Heredocs raise the mean.",
                             isShare: false, emptyText: "No data") { model in
                model.commandLength.map {
                    MetricReading(value: $0.mean, text: $0.mean.formatted(.number.precision(.fractionLength(0))),
                                  detail: "median \($0.median.formatted(.number.precision(.fractionLength(0))))")
                }
            }
        ]
    }

    static func inlineScripts(for provider: HistoryProvider) -> [MetricDefinition] {
        [
            MetricDefinition(
                title: "Commands running inline code",
                footnote: provider == .codex
                    ? "Inline Python or JavaScript. Each command inside a code-mode script counts as one shell command."
                    : "Inline Python or JavaScript, such as a heredoc into python3 or node -e.",
                isShare: true, emptyText: "No data") { model in
                model.inlineCode.value.map {
                    MetricReading(value: $0, text: percent($0),
                                  detail: "Python \(percent(model.inlinePython.value ?? 0)), JS \(percent(model.inlineJavaScript.value ?? 0))")
                }
            },
            share(title: "Saved script runs", footnote: "Running a saved script file. Not counted as inline code.",
                  unit: "commands") { $0.savedScriptRuns },
            share(title: "Inline code outside the busiest project",
                  footnote: "Inline code share of commands outside the project where this model runs the most commands. Project names are not stored.",
                  unit: "commands") { $0.inlineOutsideBusiestProject },
            MetricDefinition(title: "Inline script length, lines", footnote: "Median, with the 90th percentile beside it.",
                             isShare: false, emptyText: "No data") { model in
                model.inlineScriptLines.map {
                    MetricReading(value: $0.median, text: $0.median.formatted(.number.precision(.fractionLength(0))),
                                  detail: "p90 \($0.percentile90.formatted(.number.precision(.fractionLength(0))))")
                }
            }
        ]
    }

    private static func share(title: String, footnote: String?, unit: String, compact: Bool = false,
                              ratio: @escaping (ModelMetrics) -> MetricRatio) -> MetricDefinition {
        MetricDefinition(title: title, footnote: footnote, isShare: true, emptyText: "No data") { model in
            let ratio = ratio(model)
            func number(_ value: Int) -> String {
                compact ? value.formatted(.number.notation(.compactName)) : value.formatted()
            }
            return ratio.value.map {
                MetricReading(value: $0, text: percent($0), detail: "\(number(ratio.count)) of \(number(ratio.total))", unit: unit)
            }
        }
    }

    static func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(1)))
    }
}

private extension Color {
    static let brandLabel = Color(nsColor: BrandPalette.label)
    static let brandSecondaryLabel = Color(nsColor: BrandPalette.secondaryLabel)
}
