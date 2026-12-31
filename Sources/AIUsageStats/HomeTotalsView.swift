import AppKit
import UsageCore

@MainActor
final class HomeTotalsView: NSView {
    var onSelectAccount: ((UUID) -> Void)?

    private static let minimumCardWidth: CGFloat = 270
    private static let cardSpacing: CGFloat = 16

    private var summaries: [HomeProviderSummary] = []
    private var rootStack: NSStackView?
    private var columnCount = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Room left this week")
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { nil }

    func apply(_ summaries: [HomeProviderSummary]) {
        let desiredCount = columns(for: summaries, width: bounds.width)
        guard summaries != self.summaries || desiredCount != columnCount || rootStack == nil else { return }
        self.summaries = summaries
        columnCount = desiredCount
        rebuild()
    }

    override func layout() {
        super.layout()
        let desiredCount = columns(for: summaries, width: bounds.width)
        if desiredCount != columnCount {
            columnCount = desiredCount
            rebuild()
        }
    }

    private func columns(for summaries: [HomeProviderSummary], width: CGFloat) -> Int {
        guard width > 1 else { return max(1, summaries.count) }
        let fitting = Int((width + Self.cardSpacing) / (Self.minimumCardWidth + Self.cardSpacing))
        return max(1, min(summaries.count, fitting))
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
        stack.spacing = Self.cardSpacing
        stack.translatesAutoresizingMaskIntoConstraints = false

        for start in stride(from: 0, to: summaries.count, by: columnCount) {
            let cards = summaries[start..<min(start + columnCount, summaries.count)].map { summary in
                CardSurfaceView(content: ProviderSummarySectionView(summary: summary) { [weak self] id in
                    self?.onSelectAccount?(id)
                })
            }
            let row = NSStackView(views: cards)
            row.orientation = .horizontal
            row.alignment = .top
            row.distribution = .fillEqually
            row.spacing = Self.cardSpacing
            row.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            for card in cards { card.heightAnchor.constraint(equalTo: row.heightAnchor).isActive = true }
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
}

@MainActor
private final class ProviderSummarySectionView: NSView {
    private static let labelWidth: CGFloat = 70

    private let onSelectAccount: (UUID) -> Void

    init(summary: HomeProviderSummary, onSelectAccount: @escaping (UUID) -> Void) {
        self.onSelectAccount = onSelectAccount
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        build(summary)
    }

    required init?(coder: NSCoder) { nil }

    private func build(_ summary: HomeProviderSummary) {
        let header = makeHeader(summary)
        let headline = makeHeadline(summary)
        let status = makeStatus(summary)
        var sections: [NSView] = [header, headline]
        if !summary.segments.isEmpty { sections.append(makeBar(summary.segments, height: 12)) }
        sections.append(status)
        let divider = InterfaceControls.separator()
        sections.append(divider)
        if let useFirst = summary.useFirst { sections.append(makeUseFirstRow(useFirst)) }
        sections.append(makeNextResetRow(summary))
        if let forecastSummary = summary.forecastSummary {
            sections.append(makeForecastRow(summary: forecastSummary, isAlert: summary.forecastIsAlert, toolTip: summary.forecastToolTip))
        }
        sections.append(contentsOf: summary.scopedLines.map(makeScopedRow))

        let column = NSStackView(views: sections)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 10
        column.setCustomSpacing(6, after: header)
        column.setCustomSpacing(14, after: status)
        column.setCustomSpacing(14, after: divider)
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: leadingAnchor),
            column.trailingAnchor.constraint(equalTo: trailingAnchor),
            column.topAnchor.constraint(equalTo: topAnchor),
            column.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor)
        ])
        for section in sections { section.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true }
        let fit = column.bottomAnchor.constraint(equalTo: bottomAnchor)
        fit.priority = .init(60)
        fit.isActive = true
    }

    private func makeHeader(_ summary: HomeProviderSummary) -> NSView {
        var views: [NSView] = []
        if let image = ProviderIcons.images[summary.provider] {
            let icon = HomePassImageView(image: image)
            icon.contentTintColor = BrandPalette.label
            icon.setAccessibilityElement(false)
            icon.translatesAutoresizingMaskIntoConstraints = false
            icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 18).isActive = true
            views.append(icon)
        }
        let title = HomeText.label(summary.provider.title, size: 15, weight: .semibold)
        title.setContentHuggingPriority(.required, for: .horizontal)
        title.setContentCompressionResistancePriority(.required, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let count = HomeText.label(summary.accountCountText, size: 12, color: BrandPalette.secondaryLabel)
        count.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        views.append(contentsOf: [title, spacer, count])
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    private func makeHeadline(_ summary: HomeProviderSummary) -> NSView {
        let size: CGFloat = summary.segments.isEmpty ? 20 : 34
        let value = HomeText.label(summary.headlineValue, size: size, weight: .bold, digits: true)
        value.setContentHuggingPriority(.required, for: .horizontal)
        value.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        value.setAccessibilityLabel(summary.headlineAccessibilityLabel)

        let detail = HomeText.label(summary.headlineDetail, size: 12, digits: true, color: BrandPalette.secondaryLabel)
        detail.setAccessibilityElement(false)

        let row = NSStackView(views: summary.headlineDetail.isEmpty ? [value] : [value, detail])
        row.orientation = .horizontal
        row.alignment = .firstBaseline
        row.spacing = 8
        row.toolTip = summary.headlineToolTip
        return row
    }

    private func makeBar(_ segments: [HomeProviderSummary.Segment], height: CGFloat) -> SegmentedQuotaBarView {
        let bar = SegmentedQuotaBarView()
        bar.update(segments: segments.map { segment in
            SegmentedQuotaBarView.Segment(
                weight: 1,
                fillFraction: segment.remainingFraction,
                color: BrandPalette.quotaFillColor(for: segment.tone, isStale: segment.isStale),
                tooltip: segment.toolTip)
        }, barHeight: height)
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.setContentHuggingPriority(.defaultLow, for: .horizontal)
        bar.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return bar
    }

    private func makeStatus(_ summary: HomeProviderSummary) -> NSView {
        let color = summary.status.isUnknown ? BrandPalette.secondaryLabel
            : summary.status.tone == .neutral ? BrandPalette.success : summary.status.tone.symbolColor
        var views: [NSView] = []
        if let image = NSImage(systemSymbolName: summary.status.symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)) {
            let icon = HomePassImageView(image: image)
            icon.contentTintColor = color
            icon.setAccessibilityElement(false)
            icon.setContentHuggingPriority(.required, for: .horizontal)
            icon.setContentCompressionResistancePriority(.required, for: .horizontal)
            views.append(icon)
        }
        let text = wrappingLabel(summary.status.text, size: 13, weight: .semibold, color: color)
        text.setAccessibilityLabel("\(summary.provider.title): \(summary.status.text)")
        views.append(text)
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .firstBaseline
        row.spacing = 6
        return row
    }

    private func makeUseFirstRow(_ useFirst: HomeProviderSummary.UseFirstSummary) -> NSView {
        let primary: NSView
        if let accountID = useFirst.accountID, !useFirst.isNoneUsable {
            let button = HomeAccountLinkButton(title: useFirst.accountName, size: 13, weight: .semibold, color: BrandPalette.markBlue)
            button.onClick = { [onSelectAccount] in onSelectAccount(accountID) }
            button.setAccessibilityLabel("Open \(useFirst.accountName)")
            button.setAccessibilityHelp(useFirst.toolTip)
            button.setContentHuggingPriority(.defaultHigh, for: .horizontal)
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            primary = button
        } else {
            primary = wrappingLabel(useFirst.accountName, size: 13, weight: .semibold, color: BrandPalette.label)
        }
        let row = detailRow(label: useFirst.label, primary: primary, detail: useFirst.context, toolTip: useFirst.toolTip)
        row.setAccessibilityElement(useFirst.accountID == nil)
        row.setAccessibilityLabel(useFirst.accessibilityLabel)
        return row
    }

    private func makeNextResetRow(_ summary: HomeProviderSummary) -> NSView {
        let value = wrappingLabel(summary.nextResetValue, size: 13, weight: .semibold, color: BrandPalette.label)
        value.setAccessibilityLabel("\(summary.provider.title) next weekly reset, \(summary.nextResetValue), \(summary.nextResetHelp)")
        return detailRow(label: "Next reset", primary: value, detail: summary.nextResetDetail, toolTip: summary.nextResetHelp)
    }

    private func makeForecastRow(summary: String, isAlert: Bool, toolTip: String?) -> NSView {
        let value = wrappingLabel(summary, size: 13, weight: isAlert ? .semibold : .regular,
                                  color: isAlert ? BrandPalette.warning : BrandPalette.label)
        return detailRow(label: "Forecast", primary: value, detail: "", toolTip: toolTip)
    }

    private func makeScopedRow(_ line: HomeProviderSummary.ScopedLine) -> NSView {
        let label = HomeText.label(line.label, size: 12, color: BrandPalette.secondaryLabel)
        label.setAccessibilityElement(false)
        let value = HomeText.label(line.value, size: 13, weight: .semibold, digits: true)
        value.setContentHuggingPriority(.required, for: .horizontal)
        value.setContentCompressionResistancePriority(.required, for: .horizontal)
        value.setAccessibilityLabel(line.accessibilityLabel)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let titles = NSStackView(views: [label, spacer, value])
        titles.orientation = .horizontal
        titles.alignment = .firstBaseline
        titles.spacing = 6
        let views: [NSView] = line.segments.isEmpty ? [titles] : [titles, makeBar(line.segments, height: 6)]
        let column = NSStackView(views: views)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 4
        for view in views { view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true }
        column.toolTip = line.toolTip
        return column
    }

    private func detailRow(label: String, primary: NSView, detail: String, toolTip: String?) -> NSStackView {
        let labelField = HomeText.label(label, size: 12, color: BrandPalette.secondaryLabel)
        labelField.setAccessibilityElement(false)
        labelField.widthAnchor.constraint(equalToConstant: Self.labelWidth).isActive = true
        var values = [primary]
        if !detail.isEmpty {
            let detailField = wrappingLabel(detail, size: 12, weight: .regular, color: BrandPalette.secondaryLabel)
            detailField.setAccessibilityElement(false)
            values.append(detailField)
        }
        let column = NSStackView(views: values)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 2
        for value in values { value.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor).isActive = true }
        let row = NSStackView(views: [labelField, column])
        row.orientation = .horizontal
        row.alignment = .firstBaseline
        row.spacing = 8
        row.toolTip = toolTip
        return row
    }

    private func wrappingLabel(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSTextField {
        let field = InterfaceControls.label(text, size: size, weight: weight)
        field.font = BrandTypography.text(size: size, weight: weight, digits: true)
        field.textColor = color
        field.isSelectable = false
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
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
        self.baseFont = BrandTypography.text(size: size, weight: weight)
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
