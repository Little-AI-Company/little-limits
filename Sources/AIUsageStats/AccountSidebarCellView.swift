import AppKit
import UsageCore

@MainActor
final class AccountSidebarCellView: NSTableCellView {
    enum Indicator: Equatable {
        case none, useSoon, low, almostOut, limitReached, signInRequired, stale, unavailable, inactive, waitingForSignIn

        init(_ tone: HomeReadingTone) {
            switch tone {
            case .neutral: self = .none
            case .useSoon: self = .useSoon
            case .warning: self = .low
            case .almostOut: self = .almostOut
            case .critical: self = .limitReached
            }
        }

        @MainActor fileprivate var symbol: (name: String, color: NSColor)? {
            switch self {
            case .none: nil
            case .useSoon: ("hourglass", BrandPalette.markBlue)
            case .low: ("exclamationmark.triangle.fill", StateSymbolColor.warning)
            case .almostOut, .limitReached: ("exclamationmark.octagon.fill", BrandPalette.destructive)
            case .signInRequired: ("person.crop.circle.badge.exclamationmark.fill", BrandPalette.destructive)
            case .stale: ("clock", BrandPalette.secondaryLabel)
            case .unavailable: ("exclamationmark.circle", BrandPalette.secondaryLabel)
            case .inactive: ("pause.circle", BrandPalette.secondaryLabel)
            case .waitingForSignIn: ("person.crop.circle.badge.clock", BrandPalette.secondaryLabel)
            }
        }
    }

    struct Display: Equatable {
        let identity: String
        let provider: Provider
        let quotaText: String
        let indicator: Indicator
        let description: String
        let remainingFraction: Double?
        let barColor: NSColor?
        let showsMenuBarPin: Bool

        init(identity: String, provider: Provider, quotaText: String, indicator: Indicator, description: String,
             remainingFraction: Double? = nil, barColor: NSColor? = nil, showsMenuBarPin: Bool = false) {
            self.identity = identity
            self.provider = provider
            self.quotaText = quotaText
            self.indicator = indicator
            self.description = description
            self.remainingFraction = remainingFraction
            self.barColor = barColor
            self.showsMenuBarPin = showsMenuBarPin
        }
    }

    private static let quotaFontReduction: CGFloat = 2
    static let lineSpacing: CGFloat = 3
    static let barExtraHeight: CGFloat = 20

    private let icon = NSImageView()
    private let identity = NSTextField(labelWithString: "")
    private let menuBarPin = NSImageView()
    private let quota = NSTextField(labelWithString: "")
    private let indicator = NSImageView()
    private let quotaBar = QuotaBarView()
    private var displayed: Display?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        icon.imageScaling = .scaleProportionallyDown
        icon.contentTintColor = BrandPalette.label

        identity.textColor = BrandPalette.label
        identity.lineBreakMode = .byTruncatingTail
        identity.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        menuBarPin.image = NSImage(systemSymbolName: "menubar.rectangle", accessibilityDescription: "Shown in menu bar")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .regular))
        menuBarPin.imageScaling = .scaleProportionallyDown
        menuBarPin.contentTintColor = BrandPalette.secondaryLabel
        menuBarPin.setContentHuggingPriority(.required, for: .horizontal)
        menuBarPin.setContentCompressionResistancePriority(.required, for: .horizontal)
        menuBarPin.setAccessibilityLabel("Shown in menu bar")
        menuBarPin.isHidden = true

        quota.font = Self.quotaFont(identitySize: NSFont.systemFontSize)
        quota.textColor = BrandPalette.secondaryLabel
        quota.lineBreakMode = .byTruncatingTail
        quota.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        indicator.imageScaling = .scaleProportionallyDown
        indicator.symbolConfiguration = NSImage.SymbolConfiguration(scale: .small)
        indicator.setContentHuggingPriority(.required, for: .horizontal)
        indicator.setContentCompressionResistancePriority(.required, for: .horizontal)

        quotaBar.isHidden = true

        for view in [icon, identity, menuBarPin, quota, indicator, quotaBar] { view.setAccessibilityElement(false) }
        imageView = icon
        textField = identity

        let titleLine = NSStackView(views: [identity, menuBarPin])
        titleLine.orientation = .horizontal
        titleLine.alignment = .centerY
        titleLine.spacing = 4
        titleLine.detachesHiddenViews = true

        let quotaLine = NSStackView(views: [indicator, quota])
        quotaLine.orientation = .horizontal
        quotaLine.alignment = .centerY
        quotaLine.spacing = 3
        quotaLine.detachesHiddenViews = true

        let lines = NSStackView(views: [titleLine, quotaLine, quotaBar])
        lines.orientation = .vertical
        lines.alignment = .leading
        lines.spacing = Self.lineSpacing
        lines.setCustomSpacing(5, after: quotaLine)
        lines.detachesHiddenViews = true
        lines.translatesAutoresizingMaskIntoConstraints = false
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        addSubview(lines)

        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: identity.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.heightAnchor.constraint(equalToConstant: 18),
            lines.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 9),
            lines.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            lines.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLine.widthAnchor.constraint(equalTo: lines.widthAnchor),
            quotaBar.widthAnchor.constraint(equalTo: lines.widthAnchor),
            quotaBar.heightAnchor.constraint(equalToConstant: 6)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func render(_ display: Display) {
        guard displayed != display else { return }
        displayed = display
        icon.image = ProviderIcons.images[display.provider]
        identity.stringValue = display.identity
        menuBarPin.isHidden = !display.showsMenuBarPin
        quota.stringValue = display.quotaText
        if let symbol = display.indicator.symbol {
            indicator.image = NSImage(systemSymbolName: symbol.name, accessibilityDescription: nil)
            indicator.isHidden = false
        } else {
            indicator.image = nil
            indicator.isHidden = true
        }
        if let fraction = display.remainingFraction {
            quotaBar.update(fraction: fraction, fillColor: display.barColor ?? BrandPalette.mint, barHeight: 6)
            quotaBar.isHidden = false
        } else {
            quotaBar.isHidden = true
        }
        updateIndicatorTint()
        toolTip = display.description
        setAccessibilityLabel(display.description)
    }

    override func layout() {
        let size = identity.font?.pointSize ?? NSFont.systemFontSize
        let nameFont = BrandTypography.rounded(size: size)
        if identity.font != nameFont { identity.font = nameFont }
        let font = Self.quotaFont(identitySize: size)
        if quota.font != font { quota.font = font }
        super.layout()
    }

    private func updateIndicatorTint() {
        guard let color = displayed?.indicator.symbol?.color, indicator.contentTintColor != color else { return }
        indicator.contentTintColor = color
    }

    static func quotaFont(identitySize: CGFloat) -> NSFont {
        .monospacedDigitSystemFont(ofSize: max(10, identitySize - quotaFontReduction), weight: .regular)
    }
}

@MainActor
final class SidebarSectionHeaderCellView: NSTableCellView {
    init(title: String) {
        super.init(frame: .zero)
        let label = NSTextField(labelWithString: title)
        label.font = BrandTypography.rounded(size: 12)
        label.textColor = BrandPalette.secondaryLabel
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        textField = label
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2)
        ])
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { nil }
}

@MainActor
final class HomeSidebarCellView: NSTableCellView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let image = NSImageView()
        image.image = NSImage(systemSymbolName: "house.fill", accessibilityDescription: nil)
        image.imageScaling = .scaleProportionallyDown
        image.contentTintColor = BrandPalette.label
        image.setAccessibilityElement(false)
        let label = NSTextField(labelWithString: "Home")
        label.textColor = BrandPalette.label
        label.lineBreakMode = .byTruncatingTail
        label.setAccessibilityElement(false)
        imageView = image
        textField = label
        let row = NSStackView(views: [image, label])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: 16),
            image.heightAnchor.constraint(equalToConstant: 16)
        ])
        setAccessibilityLabel("Home")
        setAccessibilityHelp("See how much room you have left and when it resets.")
    }

    required init?(coder: NSCoder) { nil }
}

@MainActor
final class SidebarRowView: NSTableRowView {
    static let selectionCornerRadius: CGFloat = 12
    static let selectionInset: CGFloat = 10

    var isHoverable = true {
        didSet {
            if !isHoverable, isHovered {
                isHovered = false
                needsDisplay = true
            }
        }
    }

    private var isHovered = false
    private var hoverTrackingArea: NSTrackingArea?

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override var isSelected: Bool {
        didSet {
            if isSelected != oldValue { needsDisplay = true }
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        isHovered = false
        isHoverable = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self,
                                  userInfo: nil)
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard isHoverable else { return }
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        guard isHovered else { return }
        isHovered = false
        needsDisplay = true
    }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        if isSelected {
            let rect = bounds.insetBy(dx: Self.selectionInset, dy: 0.5)
            let path = NSBezierPath(roundedRect: rect,
                                    xRadius: Self.selectionCornerRadius,
                                    yRadius: Self.selectionCornerRadius)
            BrandPalette.selectedContentBackground.setFill()
            path.fill()
            let strokeColor: NSColor = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
                ? BrandPalette.label.withAlphaComponent(0.55)
                : BrandPalette.separator
            strokeColor.setStroke()
            path.lineWidth = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 1.5 : 1
            path.stroke()
            return
        }
        guard isHoverable, isHovered else { return }
        BrandPalette.selectedContentBackground.withAlphaComponent(0.5).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: Self.selectionInset, dy: 0),
                     xRadius: Self.selectionCornerRadius,
                     yRadius: Self.selectionCornerRadius).fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        BrandPalette.selectedContentBackground.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: Self.selectionInset, dy: 0),
                     xRadius: Self.selectionCornerRadius,
                     yRadius: Self.selectionCornerRadius).fill()
    }
}

@MainActor
final class AccountSidebarTableView: NSTableView {
    var accountMenu: ((Int) -> NSMenu?)?
    var removeSelectedAccount: (() -> Void)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        return accountMenu?(row(at: point))
    }

    override func keyDown(with event: NSEvent) {
        if (event.keyCode == 51 || event.keyCode == 117), event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            removeSelectedAccount?()
        } else { super.keyDown(with: event) }
    }
}
