import AppKit
import UsageCore

@MainActor
final class ProviderChoiceButton: NSButton {
    enum Purpose { case action, selection }

    let provider: Provider
    private let purpose: Purpose
    private let icon = HomePassImageView()
    private let titleField: NSTextField
    private let descriptionField: NSTextField
    private var isHovered = false { didSet { needsDisplay = true } }

    var isChosen = false {
        didSet {
            state = isChosen ? .on : .off
            setAccessibilityValue(isChosen)
            needsDisplay = true
        }
    }

    override var isEnabled: Bool { didSet { alphaValue = isEnabled ? 1 : 0.55 } }

    init(provider: Provider, description: String, purpose: Purpose) {
        self.provider = provider
        self.purpose = purpose
        let name = InterfaceFormatting.providerChoiceTitle(provider)
        titleField = HomeText.label(name, size: 15, weight: .semibold)
        descriptionField = InterfaceControls.label(description, size: 12)
        super.init(frame: .zero)
        title = ""
        isBordered = false
        imagePosition = .noImage
        setButtonType(.momentaryChange)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        focusRingType = .exterior
        translatesAutoresizingMaskIntoConstraints = false

        icon.image = ProviderIcons.images[provider]
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.contentTintColor = BrandPalette.label
        icon.translatesAutoresizingMaskIntoConstraints = false
        descriptionField.textColor = BrandPalette.secondaryLabel
        descriptionField.isSelectable = false
        descriptionField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for view in [icon, titleField, descriptionField] { view.setAccessibilityElement(false) }

        let text = NSStackView(views: [titleField, descriptionField])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        text.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        addSubview(text)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 24),
            icon.heightAnchor.constraint(equalToConstant: 24),
            text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 14),
            text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            text.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            text.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12)
        ])
        setAccessibilityLabel(purpose == .action ? "Connect \(name)" : name)
        setAccessibilityHelp(description)
        if purpose == .selection { setAccessibilityRole(.radioButton) }
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        guard let layer else { return }
        let isHighlighted = isChosen || (isHovered && isEnabled)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.backgroundColor = (isChosen ? BrandPalette.selectedContentBackground : BrandPalette.raisedBackground).cgColor
            layer.borderColor = (isHighlighted ? BrandPalette.honey : BrandPalette.separator).cgColor
        }
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        layer.borderWidth = isChosen ? 2 : 1
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                      owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }

    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14).fill()
    }
}
