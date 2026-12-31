import AppKit
import Charts
import SwiftUI
import UsageCore

struct AccountHistoryView: View {
    @Bindable var model: AccountHistoryModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredPoint: AccountHistoryModel.ChartPoint?

    var body: some View {
        let display = model.display
        VStack(alignment: .leading, spacing: 14) {
            header(display: display)
            if display.hasData {
                kpiStrip(display: display)
                hoverStrip(display: display)
                chart(display: display)
            } else {
                Text(display.emptyMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(Color(nsColor: BrandPalette.secondaryLabel))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .foregroundStyle(Color(nsColor: BrandPalette.label))
        .onChange(of: display.selectedWindow) { _, _ in hoveredPoint = nil }
        .onChange(of: display.range) { _, _ in hoveredPoint = nil }
    }

    private func header(display: AccountHistoryModel.DisplayState) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Text("Usage History")
                .font(.system(size: 17, weight: .bold, design: .rounded))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if display.windowOptions.count > 1 {
                Picker("Window", selection: Binding(
                    get: { display.selectedWindow?.kind ?? display.windowOptions[0].kind },
                    set: { model.selectedWindowKind = $0 }
                )) {
                    ForEach(display.windowOptions) { option in
                        Text(option.title).tag(option.kind)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .fixedSize()
                .accessibilityLabel("Limit to show")
            }
            if !display.windowOptions.isEmpty {
                Picker("Range", selection: $model.selectedRange) {
                    ForEach(AccountHistoryModel.RangeOption.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .fixedSize()
                .accessibilityLabel("History range")
            }
        }
    }

    private func kpiStrip(display: AccountHistoryModel.DisplayState) -> some View {
        HStack(alignment: .top, spacing: 28) {
            kpiItem(
                title: "Lately",
                primary: display.burnRatePrimary,
                secondary: display.burnRateSecondary,
                isDestructive: false)
            kpiItem(
                title: display.showsProjection ? "If you keep going" : "Right now",
                primary: display.pacePrimary,
                secondary: display.paceSecondary,
                isDestructive: display.paceIsDestructive)
            kpiItem(
                title: "Ran out",
                primary: display.limitHitsPrimary,
                secondary: display.limitHitsSecondary,
                isDestructive: false)
            Spacer(minLength: 0)
        }
        .padding(.top, 2)
    }

    private func kpiItem(title: String, primary: String, secondary: String?, isDestructive: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(Color(nsColor: BrandPalette.secondaryLabel))
            Text(primary)
                .font(.system(size: 16, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(isDestructive ? Color(nsColor: BrandPalette.destructive) : Color(nsColor: BrandPalette.label))
                .lineLimit(1)
            if let secondary, !secondary.isEmpty {
                Text(secondary)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Color(nsColor: BrandPalette.secondaryLabel))
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func hoverStrip(display: AccountHistoryModel.DisplayState) -> some View {
        HStack(spacing: 6) {
            if let hovered = hoveredPoint {
                Text(formatHoverDate(hovered.date, now: display.now))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Color(nsColor: BrandPalette.secondaryLabel))
                Text("·")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(nsColor: BrandPalette.tertiaryLabel))
                Text("\(RemainingPercentText.format(hovered.remainingPercent)) left")
                    .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(hovered.remainingPercent <= 0
                        ? Color(nsColor: BrandPalette.destructive)
                        : Color(nsColor: BrandPalette.label))
                Text("·")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(nsColor: BrandPalette.tertiaryLabel))
                Text(hovered.isProjected ? "Expected" : "Measured")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(nsColor: BrandPalette.secondaryLabel))
            } else {
                Text(defaultStripText(display: display))
                    .font(.system(size: 11))
                    .foregroundStyle(Color(nsColor: BrandPalette.secondaryLabel))
            }
            Spacer(minLength: 0)
        }
        .frame(height: 16, alignment: .leading)
    }

    private func chart(display: AccountHistoryModel.DisplayState) -> some View {
        let areaTopOpacity = colorScheme == .dark ? 0.30 : 0.18
        let areaGradient = LinearGradient(
            colors: [
                Color(nsColor: BrandPalette.lavender).opacity(areaTopOpacity),
                Color(nsColor: BrandPalette.lavender).opacity(0)
            ],
            startPoint: .top,
            endPoint: .bottom)

        return Chart {
            RuleMark(y: .value("Low threshold", 20))
                .foregroundStyle(Color(nsColor: BrandPalette.separator))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))

            ForEach(display.historySegments) { segment in
                ForEach(segment.points) { point in
                    AreaMark(
                        x: .value("Time", point.date),
                        yStart: .value("Base", 0.0),
                        yEnd: .value("Remaining", point.remainingPercent),
                        series: .value("Area", "Area \(segment.id)"))
                    .foregroundStyle(areaGradient)

                    LineMark(
                        x: .value("Time", point.date),
                        y: .value("Remaining", point.remainingPercent),
                        series: .value("Line", "History \(segment.id)"))
                    .foregroundStyle(Color(nsColor: BrandPalette.lavender))
                    .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                }
            }

            if display.showsProjection {
                ForEach(display.projectionPoints) { point in
                    LineMark(
                        x: .value("Time", point.date),
                        y: .value("Remaining", point.remainingPercent),
                        series: .value("Line", "Projection"))
                    .foregroundStyle(Color(nsColor: BrandPalette.lavender))
                    .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [2, 5]))
                }

                RuleMark(x: .value("Now", display.now))
                    .foregroundStyle(Color(nsColor: BrandPalette.secondaryLabel))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .annotation(position: .top, alignment: .center, spacing: 2) {
                        Text("Now")
                            .font(.system(size: 10))
                            .foregroundStyle(Color(nsColor: BrandPalette.secondaryLabel))
                    }
            }

            if let nowPoint = display.nowPoint {
                PointMark(x: .value("Time", nowPoint.date), y: .value("Remaining", nowPoint.remainingPercent))
                    .foregroundStyle(Color(nsColor: BrandPalette.lavender))
                    .symbolSize(50)
            }

            if let zeroPoint = display.reachesZeroPoint {
                PointMark(x: .value("Time", zeroPoint.date), y: .value("Remaining", zeroPoint.remainingPercent))
                    .foregroundStyle(Color(nsColor: BrandPalette.coral))
                    .symbolSize(50)
            }

            ForEach(display.exhaustionPoints) { hit in
                PointMark(x: .value("Time", hit.date), y: .value("Remaining", hit.remainingPercent))
                    .foregroundStyle(Color(nsColor: BrandPalette.coral))
                    .symbolSize(50)
            }

            if let hovered = hoveredPoint {
                RuleMark(x: .value("Hover", hovered.date))
                    .foregroundStyle(Color(nsColor: BrandPalette.secondaryLabel).opacity(0.65))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                PointMark(x: .value("Hover", hovered.date), y: .value("Remaining", hovered.remainingPercent))
                    .foregroundStyle(hovered.remainingPercent <= 0
                        ? Color(nsColor: BrandPalette.coral)
                        : Color(nsColor: BrandPalette.sky))
                    .symbolSize(40)
            }
        }
        .chartXScale(domain: display.startDate...display.endDate)
        .chartYScale(domain: 0...100)
        .chartYAxis {
            AxisMarks(position: .leading, values: [0, 20, 50, 100]) { value in
                AxisGridLine().foregroundStyle(Color(nsColor: BrandPalette.separator))
                AxisValueLabel {
                    if let percent = value.as(Double.self) {
                        Text("\(Int(percent))%")
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(Color(nsColor: BrandPalette.secondaryLabel))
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
                        Text(formatAxisDate(date, span: display.endDate.timeIntervalSince(display.startDate)))
                            .font(.system(size: 10))
                            .foregroundStyle(Color(nsColor: BrandPalette.secondaryLabel))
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
                                hoveredPoint = nil
                                return
                            }
                            let rect = geometry[plotFrame]
                            let plotX = location.x - rect.origin.x
                            guard plotX >= 0, plotX <= rect.width,
                                  let date = proxy.value(atX: plotX, as: Date.self) else {
                                hoveredPoint = nil
                                return
                            }
                            hoveredPoint = nearestPoint(to: date, in: display)
                        case .ended:
                            hoveredPoint = nil
                        }
                    }
            }
        }
        .frame(height: 165)
        .padding(.top, display.showsProjection ? 12 : 2)
        .transaction { $0.animation = nil }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(display.accessibilityLabel)
    }

    private func nearestPoint(to date: Date, in display: AccountHistoryModel.DisplayState) -> AccountHistoryModel.ChartPoint? {
        var best: AccountHistoryModel.ChartPoint?
        var bestDistance = TimeInterval.infinity
        for segment in display.historySegments {
            for point in segment.points {
                let distance = abs(point.date.timeIntervalSince(date))
                if distance < bestDistance {
                    bestDistance = distance
                    best = point
                }
            }
        }
        for point in display.projectionPoints {
            let distance = abs(point.date.timeIntervalSince(date))
            if distance < bestDistance {
                bestDistance = distance
                best = point
            }
        }
        return best
    }

    private func defaultStripText(display: AccountHistoryModel.DisplayState) -> String {
        let title = display.selectedWindow?.title ?? "Usage"
        let rangePart = "Past \(display.range.title.lowercased())"
        return display.showsProjection
            ? "\(title), \(rangePart.lowercased()) and what comes next. Point at the chart for details."
            : "\(title), \(rangePart.lowercased()). Point at the chart for details."
    }

    private func formatHoverDate(_ date: Date, now: Date) -> String {
        HomeInterfaceFormatting.scheduleText(date, now: now, calendar: .current)
    }

    private func formatAxisDate(_ date: Date, span: TimeInterval) -> String {
        if span <= 2 * 86_400 {
            return date.formatted(.dateTime.hour())
        }
        if span <= 14 * 86_400 {
            return date.formatted(.dateTime.weekday(.abbreviated))
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}
