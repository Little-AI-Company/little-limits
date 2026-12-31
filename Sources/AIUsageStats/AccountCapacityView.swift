import AppKit

@MainActor
final class AccountCapacityView: NSView {
    struct Capacity: Equatable {
        let title: String
        let value: String
        let status: String
        let statusSymbolName: String?
        let statusColor: NSColor
        let timing: String
        let detail: String
        let remainingFraction: Double?
        let tone: HomeReadingTone
        let isStale: Bool
    }

    private static let spacing: CGFloat = 14
    private var capacities: [Capacity] = []
    private var content: NSStackView?

    func render(_ capacities: [Capacity]) {
        guard self.capacities != capacities else { return }
        self.capacities = capacities
        content?.removeFromSuperview()
        let columns = capacities.count == 4 ? 2 : min(3, max(1, capacities.count))
        let rows = stride(from: 0, to: capacities.count, by: columns).map { start -> NSStackView in
            let shown = capacities[start..<min(start + columns, capacities.count)].map(Self.card)
            let fillers = (shown.count..<columns).map { _ in NSView() }
            let row = NSStackView(views: shown + fillers)
            row.orientation = .horizontal
            row.alignment = .top
            row.distribution = .fillEqually
            row.spacing = Self.spacing
            for card in shown { card.heightAnchor.constraint(equalTo: row.heightAnchor).isActive = true }
            return row
        }
        let content = InterfaceControls.stack(rows, spacing: Self.spacing)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        for row in rows { row.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true }
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        self.content = content
    }

    private static func card(_ capacity: Capacity) -> NSView {
        let title = InterfaceControls.label(capacity.title, size: 13, weight: .semibold)
        let value = InterfaceControls.label(capacity.value)
        value.font = BrandTypography.rounded(size: capacity.remainingFraction == nil ? 17 : 26, weight: .bold)
        value.textColor = capacity.isStale || capacity.remainingFraction == nil ? BrandPalette.secondaryLabel : BrandPalette.label

        let bar = QuotaBarView()
        bar.update(fraction: capacity.remainingFraction ?? 0,
                   fillColor: BrandPalette.quotaFillColor(for: capacity.tone, isStale: capacity.isStale),
                   paceFraction: nil,
                   barHeight: 12)

        let status = InterfaceControls.label(capacity.status, size: 13, weight: .medium)
        status.textColor = capacity.statusColor
        let statusRow = NSStackView(views: [status])
        statusRow.orientation = .horizontal
        statusRow.alignment = .firstBaseline
        statusRow.spacing = 6
        if let name = capacity.statusSymbolName, let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) {
            let symbol = NSImageView(image: image)
            symbol.symbolConfiguration = .init(pointSize: 12, weight: .semibold)
            symbol.contentTintColor = status.textColor
            symbol.setAccessibilityElement(false)
            symbol.setContentHuggingPriority(.required, for: .horizontal)
            statusRow.insertArrangedSubview(symbol, at: 0)
        }

        let timing = InterfaceControls.label(capacity.timing, size: 12)
        timing.textColor = BrandPalette.secondaryLabel
        var views: [NSView] = [title, value]
        if capacity.remainingFraction != nil { views.append(bar) }
        if !capacity.status.isEmpty { views.append(statusRow) }
        if !capacity.timing.isEmpty { views.append(timing) }
        let stack = InterfaceControls.stack(views, spacing: 4)
        stack.setCustomSpacing(8, after: value)
        stack.setCustomSpacing(10, after: bar)
        for view in views { view.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true }
        if capacity.remainingFraction != nil { bar.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }

        let holder = NSView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
            stack.topAnchor.constraint(equalTo: holder.topAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: holder.bottomAnchor)
        ])
        let hugging = stack.bottomAnchor.constraint(equalTo: holder.bottomAnchor)
        hugging.priority = .init(60)
        hugging.isActive = true
        let card = CardSurfaceView(content: holder, padding: 18)
        card.toolTip = capacity.detail
        card.setAccessibilityElement(true)
        card.setAccessibilityRole(.staticText)
        card.setAccessibilityLabel(capacity.detail)
        return card
    }
}
