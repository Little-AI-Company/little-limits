import AppKit

@MainActor
final class AccountReadingView: NSView {
    struct Reading: Equatable {
        let label: String
        let value: String
        let timing: String
        let detail: String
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

        let rows = readings.map { reading -> [NSView] in
            let label = NSTextField(labelWithString: reading.label)
            label.font = .systemFont(ofSize: 13)
            label.textColor = BrandPalette.label
            label.lineBreakMode = .byTruncatingTail
            label.setContentHuggingPriority(.required, for: .horizontal)
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
            label.widthAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true

            let value = NSTextField(labelWithString: reading.value)
            value.font = BrandTypography.rounded(size: 14)
            value.textColor = BrandPalette.label
            value.lineBreakMode = .byTruncatingTail
            value.setContentHuggingPriority(.required, for: .horizontal)
            value.setContentCompressionResistancePriority(.required, for: .horizontal)

            let timing = NSTextField(labelWithString: reading.timing)
            timing.font = .systemFont(ofSize: 12)
            timing.textColor = BrandPalette.secondaryLabel
            timing.lineBreakMode = .byTruncatingTail
            timing.alignment = .right
            timing.setContentHuggingPriority(.defaultLow, for: .horizontal)
            timing.setContentCompressionResistancePriority(.required, for: .horizontal)

            label.toolTip = reading.detail
            value.toolTip = reading.detail
            timing.toolTip = reading.detail

            return [label, value, timing]
        }

        let grid = NSGridView(views: rows)
        grid.columnSpacing = 14
        grid.rowSpacing = 12
        grid.rowAlignment = .firstBaseline
        grid.xPlacement = .fill
        grid.column(at: 0).xPlacement = .leading
        grid.column(at: 1).xPlacement = .leading
        grid.column(at: 2).xPlacement = .fill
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
