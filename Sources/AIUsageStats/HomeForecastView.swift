import AppKit
import Charts
import SwiftUI
import UsageCore
import UsageHistory

@MainActor
final class HomeForecastView: NSView {
    var onRangeChange: ((HomeForecastRange) -> Void)?
    var onModeChange: ((HomeForecastMode) -> Void)?

    private let modeControl = NSSegmentedControl(labels: HomeForecastMode.allCases.map(\.title),
                                                 trackingMode: .selectOne, target: nil, action: nil)
    private let rangeControl = NSSegmentedControl(labels: HomeForecastRange.allCases.map(\.title),
                                                  trackingMode: .selectOne, target: nil, action: nil)
    private let blocks = NSStackView()
    private var forecasts: [HomeProviderForecast] = []
    private var notice: String?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let title = NSTextField(labelWithString: "Will It Last?")
        title.font = BrandTypography.sectionTitle
        title.textColor = BrandPalette.label
        title.setAccessibilityRole(.staticText)

        modeControl.controlSize = .small
        modeControl.segmentStyle = .automatic
        modeControl.target = self
        modeControl.action = #selector(chooseMode(_:))
        modeControl.selectedSegment = HomeForecastMode.pooled.rawValue
        modeControl.setAccessibilityLabel("Forecast chart mode")
        modeControl.toolTip = "See all your accounts added together, or each one on its own."

        rangeControl.controlSize = .small
        rangeControl.segmentStyle = .automatic
        rangeControl.target = self
        rangeControl.action = #selector(chooseRange(_:))
        rangeControl.selectedSegment = HomeForecastRange.nextWeek.rawValue
        rangeControl.setAccessibilityLabel("Forecast time range")
        rangeControl.toolTip = "Choose how far back and ahead to look."

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let controls = NSStackView(views: [modeControl, rangeControl])
        controls.orientation = .horizontal
        controls.alignment = .centerY
        controls.spacing = 8

        let header = NSStackView(views: [title, spacer, controls])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 12

        blocks.orientation = .vertical
        blocks.alignment = .leading
        blocks.spacing = 22
        blocks.detachesHiddenViews = true

        let column = NSStackView(views: [header, blocks])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 16
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: leadingAnchor),
            column.trailingAnchor.constraint(equalTo: trailingAnchor),
            column.topAnchor.constraint(equalTo: topAnchor),
            column.bottomAnchor.constraint(equalTo: bottomAnchor),
            header.widthAnchor.constraint(equalTo: column.widthAnchor),
            blocks.widthAnchor.constraint(equalTo: column.widthAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    var selectedRange: HomeForecastRange {
        HomeForecastRange(rawValue: rangeControl.selectedSegment) ?? .nextWeek
    }

    var selectedMode: HomeForecastMode {
        HomeForecastMode(rawValue: modeControl.selectedSegment) ?? .pooled
    }

    func apply(_ forecasts: [HomeProviderForecast], notice: String?, range: HomeForecastRange,
               mode: HomeForecastMode, lockToByAccount: Bool) {
        if rangeControl.selectedSegment != range.rawValue {
            rangeControl.selectedSegment = range.rawValue
        }
        let displayedMode: HomeForecastMode = lockToByAccount ? .byAccount : mode
        if modeControl.selectedSegment != displayedMode.rawValue {
            modeControl.selectedSegment = displayedMode.rawValue
        }
        let hasAnyChart = notice == nil && forecasts.contains { $0.chart != nil }
        rangeControl.isHidden = !hasAnyChart
        modeControl.isHidden = !hasAnyChart
        modeControl.isEnabled = !lockToByAccount
        modeControl.toolTip = lockToByAccount
            ? "You are looking at one account."
            : "See all your accounts added together, or each one on its own."

        guard forecasts != self.forecasts || notice != self.notice else { return }
        let previous = self.forecasts
        self.forecasts = forecasts
        self.notice = notice
        if let notice {
            replaceBlocks(with: [plainLine(notice)])
            return
        }
        let existing = blocks.arrangedSubviews.compactMap { $0 as? HomeForecastBlockView }
        if existing.count == forecasts.count,
           zip(previous, forecasts).allSatisfy({ $0.provider == $1.provider && ($0.notice == nil) == ($1.notice == nil) }) {
            for (view, forecast) in zip(existing, forecasts) { view.apply(forecast) }
            return
        }
        var views: [NSView] = []
        for (index, forecast) in forecasts.enumerated() {
            if index > 0 {
                views.append(InterfaceControls.separator())
            }
            let view = HomeForecastBlockView()
            view.apply(forecast)
            views.append(view)
        }
        replaceBlocks(with: views)
    }

    private func replaceBlocks(with views: [NSView]) {
        for view in blocks.arrangedSubviews {
            blocks.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for view in views {
            blocks.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: blocks.widthAnchor).isActive = true
        }
    }

    private func plainLine(_ text: String) -> NSTextField {
        let line = NSTextField(wrappingLabelWithString: text)
        line.font = .systemFont(ofSize: 13)
        line.textColor = BrandPalette.secondaryLabel
        return line
    }

    @objc private func chooseRange(_ sender: NSSegmentedControl) {
        onRangeChange?(selectedRange)
    }

    @objc private func chooseMode(_ sender: NSSegmentedControl) {
        onModeChange?(selectedMode)
    }
}

@MainActor
private final class HomeForecastBlockView: NSView {
    private let headerRow = NSStackView()
    private let providerIcon = HomePassImageView()
    private let providerTitle = HomeText.label("", size: 15, weight: .semibold)
    private let updatedCaption = HomeText.label("", size: 12, color: BrandPalette.secondaryLabel)
    private let metricsRow = NSStackView()
    private let legendRow = NSStackView()
    private let notice = NSTextField(wrappingLabelWithString: "")
    private let chart = NSHostingView(rootView: HomeForecastChart(model: nil))
    private var model: HomeForecastChartModel?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        providerIcon.translatesAutoresizingMaskIntoConstraints = false
        providerIcon.widthAnchor.constraint(equalToConstant: 16).isActive = true
        providerIcon.heightAnchor.constraint(equalToConstant: 16).isActive = true
        providerIcon.setAccessibilityElement(false)
        providerTitle.setContentHuggingPriority(.required, for: .horizontal)

        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 6
        headerRow.addArrangedSubview(providerIcon)
        headerRow.addArrangedSubview(providerTitle)
        headerRow.addArrangedSubview(updatedCaption)
        headerRow.setCustomSpacing(10, after: providerTitle)

        metricsRow.orientation = .horizontal
        metricsRow.alignment = .top
        metricsRow.spacing = 36
        metricsRow.detachesHiddenViews = true
        metricsRow.setHuggingPriority(.required, for: .horizontal)
        metricsRow.setContentHuggingPriority(.required, for: .horizontal)

        legendRow.orientation = .horizontal
        legendRow.alignment = .centerY
        legendRow.spacing = 14
        legendRow.detachesHiddenViews = true
        legendRow.setHuggingPriority(.required, for: .horizontal)
        legendRow.setContentHuggingPriority(.required, for: .horizontal)

        notice.font = .systemFont(ofSize: 13)
        notice.textColor = BrandPalette.secondaryLabel
        chart.sizingOptions = []

        let stack = NSStackView(views: [notice, headerRow, metricsRow, legendRow, chart])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            headerRow.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            metricsRow.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            legendRow.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            chart.widthAnchor.constraint(equalTo: stack.widthAnchor),
            chart.heightAnchor.constraint(equalToConstant: 196)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func apply(_ forecast: HomeProviderForecast) {
        notice.stringValue = forecast.notice ?? ""
        notice.isHidden = forecast.notice == nil
        let hasNotice = forecast.notice != nil
        headerRow.isHidden = hasNotice
        metricsRow.isHidden = hasNotice

        let iconImage = ProviderIcons.images[forecast.provider]
        if providerIcon.image !== iconImage { providerIcon.image = iconImage }
        providerIcon.contentTintColor = BrandPalette.label
        providerIcon.isHidden = iconImage == nil
        providerTitle.stringValue = forecast.provider.title
        updatedCaption.stringValue = forecast.updatedCaption
        updatedCaption.isHidden = forecast.updatedCaption.isEmpty
        updatedCaption.toolTip = forecast.updatedToolTip

        rebuildMetrics(forecast)
        rebuildLegend(forecast.chart)

        chart.isHidden = forecast.chart == nil
        if forecast.chart != model {
            model = forecast.chart
            chart.rootView = HomeForecastChart(model: forecast.chart)
        }
    }

    private func rebuildMetrics(_ forecast: HomeProviderForecast) {
        for view in metricsRow.arrangedSubviews {
            metricsRow.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        guard forecast.notice == nil else { return }

        metricsRow.addArrangedSubview(metricPair(
            label: "Lately",
            value: forecast.drain24hText,
            detail: forecast.drain24hDetail,
            isAlert: false,
            toolTip: forecast.drainToolTip))

        if let drain7d = forecast.drain7dText {
            metricsRow.addArrangedSubview(metricPair(
                label: "Usually",
                value: drain7d,
                detail: "Over the last 7 days",
                isAlert: false,
                toolTip: "How much of your week you usually use each hour."))
        }

        metricsRow.addArrangedSubview(metricPair(
            label: "Runs out",
            value: forecast.zeroText,
            detail: forecast.zeroDetail,
            isAlert: forecast.zeroIsAlert,
            toolTip: forecast.zeroToolTip))
    }

    private func metricPair(label: String, value: String, detail: String, isAlert: Bool, toolTip: String) -> NSView {
        let keyField = HomeText.label(label, size: 12, color: BrandPalette.secondaryLabel)
        keyField.setContentHuggingPriority(.required, for: .horizontal)
        keyField.setContentCompressionResistancePriority(.required, for: .horizontal)

        let valueField = HomeText.label(value, size: 15, weight: .semibold, digits: true,
                                        color: isAlert ? BrandPalette.warning : BrandPalette.label)
        valueField.setContentHuggingPriority(.required, for: .horizontal)
        valueField.setContentCompressionResistancePriority(.required, for: .horizontal)

        var items: [NSView] = [keyField, valueField]
        if !detail.isEmpty {
            let detailField = HomeText.label(detail, size: 12, digits: true, color: BrandPalette.secondaryLabel)
            items.append(detailField)
        }
        let stack = NSStackView(views: items)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.setContentHuggingPriority(.required, for: .horizontal)
        stack.toolTip = toolTip
        return stack
    }

    private func rebuildLegend(_ chartModel: HomeForecastChartModel?) {
        for view in legendRow.arrangedSubviews {
            legendRow.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        guard let chartModel, chartModel.mode == .byAccount, chartModel.accountSeries.count > 1 else {
            legendRow.isHidden = true
            return
        }
        legendRow.isHidden = false
        for series in chartModel.accountSeries {
            let swatch = ForecastLegendSwatch(color: ForecastChartPalette.nsColor(for: series.seriesIndex))
            let name = HomeText.label(series.name, size: 12, weight: .medium)
            name.setContentHuggingPriority(.required, for: .horizontal)
            var views: [NSView] = [swatch, name]
            if let current = series.currentRemaining {
                let pct = HomeText.label(RemainingPercentText.format(current), size: 12, digits: true,
                                         color: BrandPalette.secondaryLabel)
                pct.setContentHuggingPriority(.required, for: .horizontal)
                views.append(pct)
            }
            let item = NSStackView(views: views)
            item.orientation = .horizontal
            item.alignment = .centerY
            item.spacing = 5
            item.setContentHuggingPriority(.required, for: .horizontal)
            legendRow.addArrangedSubview(item)
        }
    }
}

@MainActor
private final class ForecastLegendSwatch: NSView {
    private let color: NSColor

    init(color: NSColor) {
        self.color = color
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 12).isActive = true
        heightAnchor.constraint(equalToConstant: 3).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            color.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

private enum ForecastChartPalette {
    static func nsColor(for index: Int) -> NSColor {
        switch index % 5 {
        case 0: BrandPalette.lavender
        case 1: BrandPalette.sky
        case 2: BrandPalette.mint
        case 3: BrandPalette.honey
        default: BrandPalette.coral
        }
    }

    static func color(for index: Int) -> Color {
        Color(nsColor: nsColor(for: index))
    }

    static func historyDash(for index: Int) -> [CGFloat] {
        switch index % 5 {
        case 0, 1, 2, 3: []
        default: [6, 2]
        }
    }
}

struct HomeForecastChart: View {
    let model: HomeForecastChartModel?

    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredDate: Date?

    var body: some View {
        if let model {
            let inspect = hoveredDate.flatMap { inspection(for: $0, in: model) }
            VStack(alignment: .leading, spacing: 4) {
                readoutStrip(inspect: inspect, model: model)
                    .frame(height: 18, alignment: .leading)
                chartCanvas(model: model, inspect: inspect)
                    .frame(height: 170)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(model.accessibilityLabel)
            .transaction { $0.animation = nil }
        } else {
            Color.clear
        }
    }

    @ViewBuilder
    private func readoutStrip(inspect: ChartInspection?, model: HomeForecastChartModel) -> some View {
        if let inspect {
            HStack(spacing: 8) {
                Text(dateText(inspect.date, model: model))
                    .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Color(nsColor: BrandPalette.label))
                Text(inspect.isProjected ? "Forecast" : "Past")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(nsColor: BrandPalette.secondaryLabel))
                ForEach(inspect.values, id: \.id) { entry in
                    HStack(spacing: 4) {
                        if model.mode == .byAccount, model.accountSeries.count > 1 {
                            Circle()
                                .fill(entry.color)
                                .frame(width: 6, height: 6)
                            Text(entry.label)
                                .font(.system(size: 11))
                                .foregroundStyle(Color(nsColor: BrandPalette.secondaryLabel))
                        }
                        Text(entry.valueText)
                            .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(Color(nsColor: BrandPalette.label))
                    }
                }
                if let resetNote = inspect.resetNote {
                    Text(resetNote)
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(Color(nsColor: BrandPalette.markBlue))
                }
                Spacer(minLength: 0)
            }
            .lineLimit(1)
        } else {
            HStack(spacing: 8) {
                Text("Solid line is the past. Dashed line is the forecast. Point at the chart to see more.")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(nsColor: BrandPalette.secondaryLabel))
                Spacer(minLength: 0)
            }
            .lineLimit(1)
        }
    }

    private func chartCanvas(model: HomeForecastChartModel, inspect: ChartInspection?) -> some View {
        let yMax = max(100, model.capacityPercent)
        let yStep = yMax / 2
        let areaTopAlpha: Double = colorScheme == .dark ? 0.30 : 0.20
        let totalSpan = model.end.timeIntervalSince(model.start)

        return Chart {
            if model.mode == .pooled {
                pooledMarks(model: model, areaTopAlpha: areaTopAlpha)
            } else {
                accountMarks(model: model, areaTopAlpha: areaTopAlpha)
            }
            referenceMarks(model: model, inspect: inspect)
        }
        .chartXScale(domain: model.start...model.end)
        .chartYScale(domain: 0...yMax)
        .chartYAxis {
            AxisMarks(position: .leading, values: Array(stride(from: 0, through: yMax, by: yStep))) { value in
                AxisGridLine().foregroundStyle(Color(nsColor: BrandPalette.separator))
                AxisValueLabel {
                    if let percent = value.as(Double.self) {
                        Text("\(Int((percent / yMax * 100).rounded()))%")
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(Color(nsColor: BrandPalette.secondaryLabel))
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 8)) { value in
                AxisGridLine().foregroundStyle(Color(nsColor: BrandPalette.separator))
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        Text(xAxisLabel(date, totalSpan: totalSpan))
                            .font(.system(size: 10))
                            .foregroundStyle(Color(nsColor: BrandPalette.secondaryLabel))
                    }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Color.clear
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            guard let plotFrame = proxy.plotFrame else {
                                hoveredDate = nil
                                return
                            }
                            let frame = geometry[plotFrame]
                            let relativeX = location.x - frame.origin.x
                            guard relativeX >= 0, relativeX <= frame.width,
                                  let date = proxy.value(atX: relativeX, as: Date.self) else {
                                hoveredDate = nil
                                return
                            }
                            hoveredDate = min(model.end, max(model.start, date))
                        case .ended:
                            hoveredDate = nil
                        }
                    }
            }
        }
        .padding(.top, 14)
        .transaction { $0.animation = nil }
    }

    @ChartContentBuilder
    private func pooledMarks(model: HomeForecastChartModel, areaTopAlpha: Double) -> some ChartContent {
        ForEach(Array(model.history.enumerated()), id: \.offset) { index, run in
            if run.count >= 2 {
                ForEach(run, id: \.date) { point in
                    AreaMark(x: .value("Time", point.date), yStart: .value("Floor", 0.0),
                             yEnd: .value("Remaining", point.remainingPercent),
                             series: .value("Area", "HistoryArea \(index)"))
                        .foregroundStyle(LinearGradient(
                            colors: [
                                Color(nsColor: BrandPalette.lavender).opacity(areaTopAlpha),
                                Color(nsColor: BrandPalette.lavender).opacity(0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom))
                }
            }
            ForEach(run, id: \.date) { point in
                LineMark(x: .value("Time", point.date), y: .value("Remaining", point.remainingPercent),
                         series: .value("Line", "History \(index)"))
                    .foregroundStyle(Color(nsColor: BrandPalette.lavender))
                    .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                    .accessibilityLabel("History, \(dateText(point.date, model: model))")
                    .accessibilityValue(valueText(point.remainingPercent, capacity: model.capacityPercent))
            }
        }
        ForEach(model.projection, id: \.date) { point in
            LineMark(x: .value("Time", point.date), y: .value("Remaining", point.remainingPercent),
                     series: .value("Line", "Projection"))
                .foregroundStyle(Color(nsColor: BrandPalette.lavender).opacity(0.75))
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, dash: [4, 5]))
                .accessibilityLabel("Projection, \(dateText(point.date, model: model))")
                .accessibilityValue(valueText(point.remainingPercent, capacity: model.capacityPercent))
        }
        if let current = model.currentRemaining {
            PointMark(x: .value("Now", model.now), y: .value("Remaining", current))
                .foregroundStyle(Color(nsColor: BrandPalette.lavender))
                .symbolSize(46)
        }
        ForEach(Array(model.resets.enumerated()), id: \.offset) { _, reset in
            if let projectedY = interpolatedValue(in: model.projection, at: reset.date) {
                PointMark(x: .value("Reset", reset.date), y: .value("Remaining", projectedY))
                    .symbol {
                        Circle()
                            .fill(Color(nsColor: BrandPalette.raisedBackground))
                            .overlay(Circle().stroke(Color(nsColor: BrandPalette.lavender), lineWidth: 2))
                            .frame(width: 8, height: 8)
                    }
            }
        }
        if let zeroDate = model.reachesZeroAt, zeroDate >= model.start, zeroDate <= model.end {
            PointMark(x: .value("Zero", zeroDate), y: .value("Remaining", 0.0))
                .foregroundStyle(Color(nsColor: BrandPalette.coral))
                .symbolSize(38)
        }
    }

    @ChartContentBuilder
    private func accountMarks(model: HomeForecastChartModel, areaTopAlpha: Double) -> some ChartContent {
        ForEach(model.accountSeries) { series in
            let strokeColor = ForecastChartPalette.color(for: series.seriesIndex)
            let dash = ForecastChartPalette.historyDash(for: series.seriesIndex)
            ForEach(Array(series.history.enumerated()), id: \.offset) { index, run in
                if model.accountSeries.count == 1, run.count >= 2 {
                    ForEach(run, id: \.date) { point in
                        AreaMark(x: .value("Time", point.date), yStart: .value("Floor", 0.0),
                                 yEnd: .value("Remaining", point.remainingPercent),
                                 series: .value("Area", "AccountArea \(series.id) \(index)"))
                            .foregroundStyle(LinearGradient(
                                colors: [strokeColor.opacity(areaTopAlpha), strokeColor.opacity(0)],
                                startPoint: .top,
                                endPoint: .bottom))
                    }
                }
                ForEach(run, id: \.date) { point in
                    LineMark(x: .value("Time", point.date), y: .value("Remaining", point.remainingPercent),
                             series: .value("Line", "AccountHistory \(series.id) \(index)"))
                        .foregroundStyle(strokeColor)
                        .lineStyle(StrokeStyle(lineWidth: 2.25, lineCap: .round, lineJoin: .round, dash: dash))
                        .accessibilityLabel("\(series.name) history, \(dateText(point.date, model: model))")
                        .accessibilityValue("\(RemainingPercentText.format(point.remainingPercent)) left")
                }
            }
            ForEach(series.projection, id: \.date) { point in
                LineMark(x: .value("Time", point.date), y: .value("Remaining", point.remainingPercent),
                         series: .value("Line", "AccountProjection \(series.id)"))
                    .foregroundStyle(strokeColor.opacity(0.75))
                    .lineStyle(StrokeStyle(lineWidth: 1.75, lineCap: .round, dash: [4, 5]))
            }
            if let current = series.currentRemaining {
                PointMark(x: .value("Now", model.now), y: .value("Remaining", current))
                    .foregroundStyle(strokeColor)
                    .symbolSize(24)
            }
            ForEach(Array(series.resets.enumerated()), id: \.offset) { _, reset in
                if let projectedY = interpolatedValue(in: series.projection, at: reset.date) {
                    PointMark(x: .value("Reset", reset.date), y: .value("Remaining", projectedY))
                        .symbol {
                            Circle()
                                .fill(Color(nsColor: BrandPalette.raisedBackground))
                                .overlay(Circle().stroke(strokeColor, lineWidth: 1.5))
                                .frame(width: 6, height: 6)
                        }
                }
            }
            if let zeroDate = series.reachesZeroAt, zeroDate >= model.start, zeroDate <= model.end {
                PointMark(x: .value("Zero", zeroDate), y: .value("Remaining", 0.0))
                    .foregroundStyle(Color(nsColor: BrandPalette.coral))
                    .symbolSize(34)
            }
        }
    }

    @ChartContentBuilder
    private func referenceMarks(model: HomeForecastChartModel, inspect: ChartInspection?) -> some ChartContent {
        RuleMark(x: .value("Now", model.now))
            .foregroundStyle(Color(nsColor: BrandPalette.secondaryLabel))
            .lineStyle(StrokeStyle(lineWidth: 1))
            .annotation(position: .top, alignment: .center, spacing: 2) {
                Text("Now")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color(nsColor: BrandPalette.secondaryLabel))
            }

        if let inspect {
            RuleMark(x: .value("Inspect", inspect.date))
                .foregroundStyle(Color(nsColor: BrandPalette.secondaryLabel).opacity(0.6))
                .lineStyle(StrokeStyle(lineWidth: 1))
            ForEach(inspect.values, id: \.id) { entry in
                PointMark(x: .value("Inspect", inspect.date), y: .value("Remaining", entry.remaining))
                    .foregroundStyle(entry.color)
                    .symbolSize(34)
            }
        }
    }

    private func xAxisLabel(_ date: Date, totalSpan: TimeInterval) -> String {
        if totalSpan <= 2.5 * 86_400 {
            return date.formatted(.dateTime.hour())
        }
        if totalSpan <= 16 * 86_400 {
            return date.formatted(.dateTime.weekday(.abbreviated).day())
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    private func dateText(_ date: Date, model: HomeForecastChartModel) -> String {
        HomeInterfaceFormatting.scheduleText(date, now: model.now, calendar: .current)
    }

    private func valueText(_ remaining: Double, capacity: Double) -> String {
        "\(RemainingPercentText.format(remaining / capacity * 100)) left"
    }

    private func interpolatedValue(in points: [QuotaProjectionPoint], at date: Date) -> Double? {
        guard let first = points.first, let last = points.last else { return nil }
        if date <= first.date { return first.remainingPercent }
        if date >= last.date { return last.remainingPercent }
        for (earlier, later) in zip(points, points.dropFirst()) {
            if earlier.date <= date && date <= later.date {
                let span = later.date.timeIntervalSince(earlier.date)
                guard span > 0 else { return later.remainingPercent }
                let share = date.timeIntervalSince(earlier.date) / span
                return earlier.remainingPercent + (later.remainingPercent - earlier.remainingPercent) * share
            }
        }
        return last.remainingPercent
    }

    private func nearestPoint(in runs: [[QuotaHistoryPoint]], at date: Date, maxDistance: TimeInterval) -> QuotaHistoryPoint? {
        var best: QuotaHistoryPoint?
        var bestDistance = maxDistance
        for run in runs {
            for point in run {
                let distance = abs(point.date.timeIntervalSince(date))
                if distance < bestDistance {
                    bestDistance = distance
                    best = point
                }
            }
        }
        return best
    }

    private func nearestProjectionPoint(in points: [QuotaProjectionPoint], at date: Date) -> QuotaProjectionPoint? {
        points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
    }

    private func inspection(for targetDate: Date, in model: HomeForecastChartModel) -> ChartInspection? {
        let isProjected = targetDate > model.now
        let snapLimit = max(3_600, model.end.timeIntervalSince(model.start) * 0.03)

        if model.mode == .pooled {
            let snappedDate: Date
            let remaining: Double
            if isProjected {
                guard let point = nearestProjectionPoint(in: model.projection, at: targetDate) else { return nil }
                snappedDate = point.date
                remaining = point.remainingPercent
            } else {
                guard let point = nearestPoint(in: model.history, at: targetDate, maxDistance: snapLimit) else { return nil }
                snappedDate = point.date
                remaining = point.remainingPercent
            }
            let nearReset = model.resets.first { abs($0.date.timeIntervalSince(snappedDate)) <= snapLimit }
            let resetNote = nearReset.map { reset -> String in
                let who = model.accountNames[reset.accountID].map { " (\($0))" } ?? ""
                return "Reset adds \(RemainingPercentText.format(reset.gainPercent / model.capacityPercent * 100))\(who)"
            }
            return ChartInspection(
                date: snappedDate,
                isProjected: isProjected,
                values: [
                    ChartInspection.Entry(
                        id: "pooled",
                        label: "",
                        remaining: remaining,
                        valueText: valueText(remaining, capacity: model.capacityPercent),
                        color: Color(nsColor: BrandPalette.lavender))
                ],
                resetNote: resetNote)
        } else {
            var entries: [ChartInspection.Entry] = []
            var snappedDate = targetDate
            var resetNote: String?
            for series in model.accountSeries {
                let color = ForecastChartPalette.color(for: series.seriesIndex)
                if isProjected {
                    if let point = nearestProjectionPoint(in: series.projection, at: targetDate) {
                        if entries.isEmpty { snappedDate = point.date }
                        entries.append(ChartInspection.Entry(
                            id: series.id.uuidString,
                            label: series.name,
                            remaining: point.remainingPercent,
                            valueText: "\(RemainingPercentText.format(point.remainingPercent)) left",
                            color: color))
                    }
                    if resetNote == nil, let reset = series.resets.first(where: { abs($0.date.timeIntervalSince(snappedDate)) <= snapLimit }) {
                        resetNote = "Reset adds \(RemainingPercentText.format(reset.gainPercent)) (\(series.name))"
                    }
                } else if let point = nearestPoint(in: series.history, at: targetDate, maxDistance: snapLimit) {
                    if entries.isEmpty { snappedDate = point.date }
                    entries.append(ChartInspection.Entry(
                        id: series.id.uuidString,
                        label: series.name,
                        remaining: point.remainingPercent,
                        valueText: "\(RemainingPercentText.format(point.remainingPercent)) left",
                        color: color))
                }
            }
            guard !entries.isEmpty else { return nil }
            return ChartInspection(date: snappedDate, isProjected: isProjected, values: entries, resetNote: resetNote)
        }
    }
}

private struct ChartInspection {
    struct Entry {
        let id: String
        let label: String
        let remaining: Double
        let valueText: String
        let color: Color
    }

    let date: Date
    let isProjected: Bool
    let values: [Entry]
    let resetNote: String?
}
