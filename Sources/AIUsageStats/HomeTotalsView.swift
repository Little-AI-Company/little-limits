import AppKit
import UsageCore

@MainActor
final class HomeTotalsView: NSView {
    var onSelectAccount: ((UUID) -> Void)?

    private static let twoColumnThreshold: CGFloat = 820

    private var summaries: [HomeProviderSummary] = []
    private var rootStack: NSStackView?
    private var isTwoColumn = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Weekly totals")
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { nil }

    func apply(_ summaries: [HomeProviderSummary]) {
        let desiredTwoColumn = shouldUseTwoColumns(for: summaries, width: bounds.width)
        guard summaries != self.summaries || desiredTwoColumn != isTwoColumn || rootStack == nil else { return }
        self.summaries = summaries
        isTwoColumn = desiredTwoColumn
        rebuild()
    }

    override func layout() {
        super.layout()
        let desiredTwoColumn = shouldUseTwoColumns(for: summaries, width: bounds.width)
        if desiredTwoColumn != isTwoColumn {
            isTwoColumn = desiredTwoColumn
            rebuild()
        }
    }

    private func shouldUseTwoColumns(for summaries: [HomeProviderSummary], width: CGFloat) -> Bool {
        guard summaries.count >= 2 else { return false }
        return width <= 1 || width >= Self.twoColumnThreshold
    }

    private func rebuild() {
        rootStack?.removeFromSuperview()
        rootStack = nil
        guard !summaries.isEmpty else {
            invalidateIntrinsicContentSize()
            return
        }

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false

        if isTwoColumn {
            var index = 0
            while index < summaries.count {
                if index > 0 {
                    let divider = InterfaceControls.separator()
                    stack.addArrangedSubview(divider)
                    divider.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
                }
                let left = makeSectionView(summaries[index])
                if index + 1 < summaries.count {
                    let right = makeSectionView(summaries[index + 1])
                    let verticalDivider = makeVerticalSeparator()
                    let row = NSStackView(views: [left, verticalDivider, right])
                    row.orientation = .horizontal
                    row.alignment = .top
                    row.spacing = 24
                    row.translatesAutoresizingMaskIntoConstraints = false
                    stack.addArrangedSubview(row)
                    NSLayoutConstraint.activate([
                        row.widthAnchor.constraint(equalTo: stack.widthAnchor),
                        left.widthAnchor.constraint(equalTo: right.widthAnchor),
                        verticalDivider.heightAnchor.constraint(equalTo: row.heightAnchor)
                    ])
                } else {
                    stack.addArrangedSubview(left)
                    left.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
                }
                index += 2
            }
        } else {
            for (index, summary) in summaries.enumerated() {
                if index > 0 {
                    let divider = InterfaceControls.separator()
                    stack.addArrangedSubview(divider)
                    divider.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
                }
                let section = makeSectionView(summary)
                stack.addArrangedSubview(section)
                section.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
        }

        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        rootStack = stack
        invalidateIntrinsicContentSize()
    }

    private func makeSectionView(_ summary: HomeProviderSummary) -> NSView {
        let section = ProviderSummarySectionView(summary: summary) { [weak self] id in
            self?.onSelectAccount?(id)
        }
        return section
    }

    private func makeVerticalSeparator() -> NSBox {
        let box = NSBox()
        box.boxType = .custom
        box.borderWidth = 0
        box.titlePosition = .noTitle
        box.fillColor = BrandPalette.separator
        box.translatesAutoresizingMaskIntoConstraints = false
        box.widthAnchor.constraint(equalToConstant: 1).isActive = true
        return box
    }
}

@MainActor
private final class ProviderSummarySectionView: NSView {
    private let onSelectAccount: (UUID) -> Void

    init(summary: HomeProviderSummary, onSelectAccount: @escaping (UUID) -> Void) {
        self.onSelectAccount = onSelectAccount
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        build(summary)
    }

    required init?(coder: NSCoder) { nil }

    private func build(_ summary: HomeProviderSummary) {
        let column = NSStackView()
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 8
        column.translatesAutoresizingMaskIntoConstraints = false

        let header = makeHeader(summary)
        column.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true

        let headline = makeHeadline(summary)
        column.addArrangedSubview(headline)
        headline.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true

        let details = NSStackView()
        details.orientation = .vertical
        details.alignment = .leading
        details.spacing = 5
        details.translatesAutoresizingMaskIntoConstraints = false

        if let useFirst = summary.useFirst {
            let row = makeUseFirstRow(useFirst)
            details.addArrangedSubview(row)
            row.widthAnchor.constraint(lessThanOrEqualTo: details.widthAnchor).isActive = true
        }

        let resetRow = makeNextResetRow(summary)
        details.addArrangedSubview(resetRow)
        resetRow.widthAnchor.constraint(lessThanOrEqualTo: details.widthAnchor).isActive = true

        if let forecastSummary = summary.forecastSummary {
            let forecastRow = makeForecastRow(summary: forecastSummary, isAlert: summary.forecastIsAlert,
                                              toolTip: summary.forecastToolTip)
            details.addArrangedSubview(forecastRow)
            forecastRow.widthAnchor.constraint(lessThanOrEqualTo: details.widthAnchor).isActive = true
        }

        for scoped in summary.scopedLines {
            let scopedRow = makeScopedRow(scoped)
            details.addArrangedSubview(scopedRow)
            scopedRow.widthAnchor.constraint(equalTo: details.widthAnchor).isActive = true
        }

        column.addArrangedSubview(details)
        details.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true

        addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: leadingAnchor),
            column.trailingAnchor.constraint(equalTo: trailingAnchor),
            column.topAnchor.constraint(equalTo: topAnchor),
            column.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    private func makeHeader(_ summary: HomeProviderSummary) -> NSView {
        var leading: [NSView] = []
        if let image = ProviderIcons.images[summary.provider] {
            let icon = HomePassImageView(image: image)
            icon.contentTintColor = BrandPalette.label
            icon.setAccessibilityElement(false)
            icon.translatesAutoresizingMaskIntoConstraints = false
            icon.widthAnchor.constraint(equalToConstant: 16).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 16).isActive = true
            leading.append(icon)
        }
        let title = HomeText.label(summary.provider.title, size: 14, weight: .semibold)
        title.setContentHuggingPriority(.required, for: .horizontal)
        leading.append(title)

        let leftStack = NSStackView(views: leading)
        leftStack.orientation = .horizontal
        leftStack.alignment = .centerY
        leftStack.spacing = 6

        let count = HomeText.label(summary.accountCountText, size: 12, color: BrandPalette.secondaryLabel)
        count.setContentHuggingPriority(.required, for: .horizontal)
        count.setContentCompressionResistancePriority(.required, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [leftStack, spacer, count])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    private func makeHeadline(_ summary: HomeProviderSummary) -> NSView {
        let value = HomeText.label(summary.headlineValue, size: 22, weight: .semibold, digits: true)
        value.setContentHuggingPriority(.required, for: .horizontal)
        value.setContentCompressionResistancePriority(.required, for: .horizontal)
        value.setAccessibilityLabel(summary.headlineAccessibilityLabel)
        value.toolTip = summary.headlineToolTip

        let detail = HomeText.label(summary.headlineDetail, size: 12, digits: true, color: BrandPalette.secondaryLabel)
        detail.setAccessibilityElement(false)
        detail.toolTip = summary.headlineToolTip
        detail.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let textStack = NSStackView(views: summary.headlineDetail.isEmpty ? [value] : [value, detail])
        textStack.orientation = .horizontal
        textStack.alignment = .firstBaseline
        textStack.spacing = 6

        guard !summary.segments.isEmpty else { return textStack }

        let bar = SegmentedQuotaBarView()
        bar.update(segments: summary.segments.map { segment in
            SegmentedQuotaBarView.Segment(
                weight: 1,
                fillFraction: segment.remainingFraction,
                color: BrandPalette.quotaFillColor(for: segment.tone, isStale: segment.isStale),
                tooltip: segment.toolTip)
        }, barHeight: 7)
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.setContentHuggingPriority(.defaultLow, for: .horizontal)
        bar.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let minWidth = bar.widthAnchor.constraint(greaterThanOrEqualToConstant: 96)
        minWidth.priority = .defaultHigh
        minWidth.isActive = true

        let row = NSStackView(views: [textStack, bar])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        return row
    }

    private func makeUseFirstRow(_ useFirst: HomeProviderSummary.UseFirstSummary) -> NSView {
        var views: [NSView] = []
        let symbolName = useFirst.isNoneUsable ? "exclamationmark.octagon.fill" : "arrow.right.circle.fill"
        let symbolColor = useFirst.isNoneUsable ? BrandPalette.destructive : BrandPalette.markBlue
        if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)) {
            let icon = HomePassImageView(image: image)
            icon.contentTintColor = symbolColor
            icon.setAccessibilityElement(false)
            icon.setContentHuggingPriority(.required, for: .horizontal)
            icon.setContentCompressionResistancePriority(.required, for: .horizontal)
            views.append(icon)
        }

        let label = HomeText.label("Use first", size: 12, weight: .medium, color: BrandPalette.secondaryLabel)
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setAccessibilityElement(false)
        views.append(label)

        if !useFirst.isNoneUsable, let accountID = useFirst.accountID {
            let button = HomeAccountLinkButton(title: useFirst.accountName, size: 12, weight: .semibold, color: BrandPalette.markBlue)
            button.onClick = { [onSelectAccount] in onSelectAccount(accountID) }
            button.toolTip = useFirst.toolTip
            button.setAccessibilityLabel("Open \(useFirst.accountName)")
            button.setAccessibilityHelp(useFirst.toolTip)
            views.append(button)
        } else {
            let name = HomeText.label(useFirst.accountName, size: 12, weight: .semibold,
                                      color: useFirst.isNoneUsable ? BrandPalette.destructive : BrandPalette.label)
            name.setContentHuggingPriority(.required, for: .horizontal)
            name.setContentCompressionResistancePriority(.required, for: .horizontal)
            name.setAccessibilityElement(false)
            views.append(name)
        }

        if !useFirst.context.isEmpty {
            let context = HomeText.label(useFirst.context, size: 12, digits: true, color: BrandPalette.secondaryLabel)
            context.setAccessibilityElement(false)
            views.append(context)
        }

        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        if views.count >= 2 { row.setCustomSpacing(4, after: views[0]) }
        row.toolTip = useFirst.toolTip
        row.setAccessibilityElement(useFirst.accountID == nil)
        row.setAccessibilityLabel(useFirst.accessibilityLabel)
        return row
    }

    private func makeNextResetRow(_ summary: HomeProviderSummary) -> NSView {
        let label = HomeText.label("Next reset", size: 12, color: BrandPalette.secondaryLabel)
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setAccessibilityElement(false)

        let value = HomeText.label(summary.nextResetValue, size: 12, weight: .semibold, digits: true)
        value.setContentHuggingPriority(.required, for: .horizontal)
        value.setContentCompressionResistancePriority(.required, for: .horizontal)
        value.setAccessibilityLabel("\(summary.provider.title) next weekly reset, \(summary.nextResetValue), \(summary.nextResetHelp)")

        var views: [NSView] = [label, value]
        if !summary.nextResetDetail.isEmpty {
            let detail = HomeText.label(summary.nextResetDetail, size: 12, digits: true, color: BrandPalette.secondaryLabel)
            detail.setAccessibilityElement(false)
            views.append(detail)
        }

        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .firstBaseline
        row.spacing = 6
        row.toolTip = summary.nextResetHelp
        return row
    }

    private func makeForecastRow(summary: String, isAlert: Bool, toolTip: String?) -> NSView {
        let label = HomeText.label("Forecast", size: 12, color: BrandPalette.secondaryLabel)
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setAccessibilityElement(false)

        var views: [NSView] = [label]
        if isAlert, let symbol = HomeText.stateSymbol(.critical, size: 11) {
            views.append(symbol)
        }
        let text = HomeText.label(summary, size: 12, weight: isAlert ? .semibold : .regular, digits: true,
                                  color: isAlert ? BrandPalette.destructive : BrandPalette.label)
        views.append(text)

        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.toolTip = toolTip
        return row
    }

    private func makeScopedRow(_ line: HomeProviderSummary.ScopedLine) -> NSView {
        let label = HomeText.label(line.label, size: 12, color: BrandPalette.secondaryLabel)
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setAccessibilityElement(false)

        let value = HomeText.label(line.value, size: 12, weight: .semibold, digits: true)
        value.setContentHuggingPriority(.required, for: .horizontal)
        value.setContentCompressionResistancePriority(.required, for: .horizontal)
        value.setAccessibilityLabel(line.accessibilityLabel)

        var views: [NSView] = [label, value]
        if !line.detail.isEmpty {
            let detail = HomeText.label(line.detail, size: 12, digits: true, color: BrandPalette.secondaryLabel)
            detail.setAccessibilityElement(false)
            views.append(detail)
        }
        if !line.segments.isEmpty {
            let spacer = NSView()
            spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            views.append(spacer)
            let bar = SegmentedQuotaBarView()
            bar.update(segments: line.segments.map { segment in
                SegmentedQuotaBarView.Segment(
                    weight: 1,
                    fillFraction: segment.remainingFraction,
                    color: BrandPalette.quotaFillColor(for: segment.tone, isStale: segment.isStale),
                    tooltip: segment.toolTip)
            }, barHeight: 4)
            bar.translatesAutoresizingMaskIntoConstraints = false
            bar.widthAnchor.constraint(equalToConstant: 72).isActive = true
            views.append(bar)
        }

        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.toolTip = line.toolTip
        return row
    }
}

@MainActor
final class HomeAccountLinkButton: NSButton {
    var onClick: (() -> Void)?

    private let baseTitle: String
    private let baseFont: NSFont
    private let baseColor: NSColor
    private var isHovered = false

    init(title: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) {
        self.baseTitle = title
        self.baseFont = .systemFont(ofSize: size, weight: weight)
        self.baseColor = color
        super.init(frame: .zero)
        isBordered = false
        bezelStyle = .inline
        focusRingType = .exterior
        setButtonType(.momentaryChange)
        target = self
        action = #selector(trigger(_:))
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        refreshTitle()
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds,
                                      options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                      owner: self, userInfo: nil))
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        refreshTitle()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        refreshTitle()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshTitle()
    }

    @objc private func trigger(_ sender: Any?) {
        onClick?()
    }

    private func refreshTitle() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        var attributes: [NSAttributedString.Key: Any] = [
            .font: baseFont,
            .foregroundColor: baseColor,
            .paragraphStyle: paragraph
        ]
        if isHovered {
            attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        attributedTitle = NSAttributedString(string: baseTitle, attributes: attributes)
    }
}
