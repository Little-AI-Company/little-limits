import AppKit

@MainActor
final class AccountReadingView: NSView {
    struct Reading: Equatable {
        let label: String
        let value: String
        let timing: String
        let detail: String
        var remainingFraction: Double? = nil
        var paceFraction: Double? = nil
        var tone: HomeReadingTone = .neutral
        var isStale: Bool = false
    }

    private var readings: [Reading] = []
    private var grid: NSGridView?

    func render(_ readings: [Reading]) {
        guard self.readings != readings else { return }
        self.readings = readings
        grid?.removeFromSuperview()
        guard !readings.isEmpty else {
            self.grid = nil
            return
        }

        let showsBars = readings.contains { $0.remainingFraction != nil }
        let rows = readings.map { reading -> [NSView] in
            let label = NSTextField(labelWithString: reading.label)
            label.font = .systemFont(ofSize: 13)
            label.textColor = BrandPalette.label
            label.lineBreakMode = .byTruncatingTail
            label.setContentHuggingPriority(.required, for: .horizontal)
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
            label.widthAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true

            let value = NSTextField(labelWithString: reading.value)
            value.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
            value.textColor = BrandPalette.label
            value.lineBreakMode = .byTruncatingTail
            value.setContentHuggingPriority(.required, for: .horizontal)
            value.setContentCompressionResistancePriority(.required, for: .horizontal)

            let valueView: NSView
            if !reading.isStale, let symbol = HomeText.stateSymbol(reading.tone, size: 13) {
                let stack = NSStackView(views: [symbol, value])
                stack.orientation = .horizontal
                stack.alignment = .centerY
                stack.spacing = 5
                stack.setContentHuggingPriority(.required, for: .horizontal)
                stack.setContentCompressionResistancePriority(.required, for: .horizontal)
                valueView = stack
            } else {
                valueView = value
            }

            let timing = NSTextField(labelWithString: reading.timing)
            timing.font = .systemFont(ofSize: 12)
            timing.textColor = BrandPalette.secondaryLabel
            timing.lineBreakMode = .byTruncatingTail
            timing.alignment = .right
            timing.setContentHuggingPriority(.defaultLow, for: .horizontal)
            timing.setContentCompressionResistancePriority(.required, for: .horizontal)

            label.toolTip = reading.detail
            value.toolTip = reading.detail
            valueView.toolTip = reading.detail
            timing.toolTip = reading.detail

            if showsBars {
                let barView: NSView
                if let fraction = reading.remainingFraction {
                    let bar = QuotaBarView()
                    bar.update(
                        fraction: fraction,
                        fillColor: BrandPalette.quotaFillColor(for: reading.tone, isStale: reading.isStale),
                        paceFraction: reading.paceFraction,
                        barHeight: 6)
                    bar.widthAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
                    let preferredWidth = bar.widthAnchor.constraint(equalToConstant: 176)
                    preferredWidth.priority = .defaultLow
                    preferredWidth.isActive = true
                    bar.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true
                    bar.toolTip = reading.detail
                    barView = bar
                } else {
                    barView = NSGridCell.emptyContentView
                }
                return [label, barView, valueView, timing]
            }
            return [label, valueView, timing]
        }

        let grid = NSGridView(views: rows)
        grid.columnSpacing = 14
        grid.rowSpacing = 10
        grid.rowAlignment = showsBars ? .none : .firstBaseline
        grid.yPlacement = showsBars ? .center : .fill
        grid.xPlacement = .fill
        grid.column(at: 0).xPlacement = .leading
        if showsBars {
            grid.column(at: 1).xPlacement = .fill
            grid.column(at: 2).xPlacement = .leading
            grid.column(at: 3).xPlacement = .fill
        } else {
            grid.column(at: 1).xPlacement = .leading
            grid.column(at: 2).xPlacement = .fill
        }
        grid.translatesAutoresizingMaskIntoConstraints = false
        addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: trailingAnchor),
            grid.topAnchor.constraint(equalTo: topAnchor),
            grid.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        self.grid = grid
    }
}
