import AppKit
import SwiftUI
import UsageHistory
import UsageHistoryStore

struct ModelsDisplayReport: Sendable, Equatable {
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

    struct ProviderSectionData: Sendable, Equatable, Identifiable {
        let provider: HistoryProvider
        let title: String
        let metrics: [MetricBlockData]
        let purposeRows: [PurposeRow]
        var id: HistoryProvider { provider }
    }

    let isEmpty: Bool
    let sections: [ProviderSectionData]
    let dateRangeText: String?

    init(_ report: ModelMetricsReport) {
        isEmpty = report.isEmpty
        let reliableText = ModelMetrics.reliableResponseCount.formatted()
        if let first = report.firstResponseAt, let last = report.lastResponseAt {
            dateRangeText = "\(first.formatted(date: .abbreviated, time: .omitted)) to \(last.formatted(date: .abbreviated, time: .omitted))"
        } else {
            dateRangeText = nil
        }

        sections = HistoryProvider.allCases.compactMap { provider in
            let models = report.models.filter { $0.provider == provider }
            guard !models.isEmpty else { return nil }
            let formattedNames = models.map { model -> (short: String, full: String) in
                let short = InterfaceFormatting.modelDisplayName(model.model)
                let full = model.isSmallSample ? "\(short) (under \(reliableText))" : short
                return (short, full)
            }
            let metrics = MetricDefinition.all(for: provider).map { metric in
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
            return ProviderSectionData(
                provider: provider,
                title: MetricDefinition.providerName(provider),
                metrics: metrics,
                purposeRows: purposeRows)
        }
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
            message("No model history yet. Models appear here after Claude Code or Codex logs are read.")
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

private struct ModelsReportView: View {
    let report: ModelsDisplayReport

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                ForEach(report.sections) { section in
                    ProviderSection(section: section)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct ProviderSection: View {
    let section: ModelsDisplayReport.ProviderSectionData

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(section.title)
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 32, alignment: .top)],
                      alignment: .leading, spacing: 22) {
                ForEach(section.metrics) { block in
                    MetricBlock(block: block)
                }
            }
            PurposeBlock(rows: section.purposeRows)
        }
    }
}

private struct MetricBlock: View {
    let block: ModelsDisplayReport.MetricBlockData

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(block.title).font(.headline).accessibilityAddTraits(.isHeader)
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 5) {
                ForEach(block.rows) { row in
                    GridRow {
                        Text(row.displayName).fixedSize()
                        MetricBar(fraction: row.fraction)
                        Text(row.valueText).monospacedDigit().fixedSize().gridColumnAlignment(.trailing)
                        Text(row.detailText).monospacedDigit().foregroundStyle(Color.brandSecondaryLabel).fixedSize()
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(row.accessibilityLabel)
                    .accessibilityValue(row.accessibilityValue)
                    .help(row.helpText)
                }
            }
            .font(.callout)
            if let footnote = block.footnote {
                Text(footnote).font(.footnote).foregroundStyle(Color.brandSecondaryLabel).fixedSize(horizontal: false, vertical: true)
            }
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
        .frame(minWidth: 40, maxWidth: .infinity, minHeight: 8, maxHeight: 8)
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
                        Text(row.displayName).fixedSize()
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

    static func all(for provider: HistoryProvider) -> [MetricDefinition] {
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
                  unit: "responses") { $0.parallelToolCallResponses },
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
            },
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

    private static func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(1)))
    }
}

private extension Color {
    static let brandLabel = Color(nsColor: BrandPalette.label)
    static let brandSecondaryLabel = Color(nsColor: BrandPalette.secondaryLabel)
}
