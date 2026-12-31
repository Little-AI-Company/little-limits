import AppKit

enum BrandPalette {
    static let pageHorizontalMargin: CGFloat = 24

    static let label = color(light: 0x352c42, dark: (0xf7f1e5, 1), lightIncreased: 0x1c1526, darkIncreased: (0xffffff, 1))
    static let secondaryLabel = color(light: 0x72667f, dark: (0xada3c7, 1), lightIncreased: 0x4a4058, darkIncreased: (0xdcd4ef, 1))
    static let tertiaryLabel = color(light: 0x948aa0, dark: (0x857b9f, 1), lightIncreased: 0x6a5f78, darkIncreased: (0xb8aed0, 1))
    static let contentBackground = color(light: 0xfff8ec, dark: (0x171324, 1), lightIncreased: 0xffffff, darkIncreased: (0x0b0814, 1))
    static let windowBackground = contentBackground
    static let sidebarBackground = color(light: 0xf7efe0, dark: (0x1c172c, 1), lightIncreased: 0xffffff, darkIncreased: (0x0b0814, 1))
    static let raisedBackground = color(light: 0xffffff, dark: (0x221d34, 1), lightIncreased: 0xffffff, darkIncreased: (0x171324, 1))
    static let separator = color(light: (0xefe4d0, 1), dark: (0xb6a6e0, 0.14), lightIncreased: (0x6a5f78, 1), darkIncreased: (0xcfc4ec, 0.7))
    static let selectedContentBackground = color(light: 0xfdebc8, dark: (0x362d54, 1), lightIncreased: 0xfbdc9c, darkIncreased: (0x493d70, 1))
    static let fill = color(light: (0xf1e8d8, 1), dark: (0xb6a6e0, 0.18), lightIncreased: (0xe3d8c3, 1), darkIncreased: (0xcfc4ec, 0.28))
    static let accentFill = color(light: 0xffba26, dark: (0xffba26, 1), lightIncreased: 0x352c42, darkIncreased: (0xffd060, 1))
    static let labelOnAccent = color(light: 0x2b2338, dark: (0x2b2338, 1), lightIncreased: 0xffffff, darkIncreased: (0x000000, 1))
    static let markBlue = color(light: 0x1f6ba6, dark: (0x6fbaf0, 1), lightIncreased: 0x0f4b7a, darkIncreased: (0xa8d6f8, 1))
    static let success = color(light: 0x1b7a4c, dark: (0x54cc93, 1), lightIncreased: 0x0f5533, darkIncreased: (0x8be5b8, 1))
    static let warning = color(light: 0x8a5a00, dark: (0xffc34d, 1), lightIncreased: 0x634000, darkIncreased: (0xffd98a, 1))
    static let destructive = color(light: 0xb83c2f, dark: (0xff8e81, 1), lightIncreased: 0x8c2419, darkIncreased: (0xffb3aa, 1))
    static let honey = color(light: 0xbb7a00, dark: (0xffba26, 1), lightIncreased: 0x7d5000, darkIncreased: (0xffd060, 1))
    static let coral = color(light: 0xdc584a, dark: (0xff7a6b, 1), lightIncreased: 0x8c2419, darkIncreased: (0xffa398, 1))
    static let sky = color(light: 0x2e85c7, dark: (0x4ca6e8, 1), lightIncreased: 0x0f4b7a, darkIncreased: (0x8dcaf5, 1))
    static let mint = color(light: 0x23925d, dark: (0x38b87c, 1), lightIncreased: 0x0f5533, darkIncreased: (0x6fe0aa, 1))
    static let lavender = color(light: 0x7a51ae, dark: (0xb795e3, 1), lightIncreased: 0x4f2d7d, darkIncreased: (0xd3bdf2, 1))
    static let cardShadow = color(light: (0x352c42, 0.06), dark: (0x000000, 0.28), lightIncreased: (0x000000, 0), darkIncreased: (0x000000, 0))

    @MainActor
    static var usesLiquidGlassSidebar: Bool {
        if #available(macOS 26.0, *) {
            return !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        }
        return false
    }

    @MainActor
    static func applySoftTopScrollEdgeEffect(to scrollView: NSScrollView) {
        if #available(macOS 26.0, *) {
            scrollView.automaticallyAdjustsContentInsets = true
        }
    }

    static func quotaFillColor(for tone: HomeReadingTone, isStale: Bool) -> NSColor {
        if isStale { return tertiaryLabel }
        switch tone {
        case .neutral: return mint
        case .useSoon: return sky
        case .warning: return honey
        case .almostOut, .critical: return coral
        }
    }

    @MainActor
    static func stylePrimaryButton(_ button: NSButton, title: String? = nil) {
        let resolvedTitle = title ?? button.title
        if let title, button.title != title {
            button.title = title
        }
        button.bezelStyle = .rounded
        let font = BrandTypography.rounded(size: NSFont.systemFontSize(for: button.controlSize), weight: .semibold)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        let isKeyActive = button.window?.isKeyWindow ?? true
        let showsAccentBezel = button.isEnabled && isKeyActive
        let foreground: NSColor = if !button.isEnabled {
            NSColor.disabledControlTextColor
        } else if showsAccentBezel {
            labelOnAccent
        } else {
            label
        }
        button.bezelColor = showsAccentBezel ? accentFill : nil
        button.contentTintColor = foreground
        button.attributedTitle = NSAttributedString(string: resolvedTitle, attributes: [
            .foregroundColor: foreground,
            .font: font,
            .paragraphStyle: paragraph
        ])
    }

    private static func color(light: Int, dark: (Int, CGFloat), lightIncreased: Int, darkIncreased: (Int, CGFloat)) -> NSColor {
        color(light: (light, 1), dark: dark, lightIncreased: (lightIncreased, 1), darkIncreased: darkIncreased)
    }

    private static func color(light: (Int, CGFloat), dark: (Int, CGFloat), lightIncreased: (Int, CGFloat),
                              darkIncreased: (Int, CGFloat)) -> NSColor {
        NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua,
                                                    .accessibilityHighContrastDarkAqua])
            let value = switch match {
            case .darkAqua: dark
            case .accessibilityHighContrastAqua: lightIncreased
            case .accessibilityHighContrastDarkAqua: darkIncreased
            default: light
            }
            return NSColor(srgbRed: CGFloat((value.0 >> 16) & 0xff) / 255, green: CGFloat((value.0 >> 8) & 0xff) / 255,
                           blue: CGFloat(value.0 & 0xff) / 255, alpha: value.1)
        }
    }
}

@MainActor
final class PrimaryActionButton: NSButton {
    private var isApplyingStyle = false
    private var windowObservers: [NSObjectProtocol] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        applyPrimaryStyle()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        applyPrimaryStyle()
    }

    override var title: String {
        didSet {
            if !isApplyingStyle { applyPrimaryStyle() }
        }
    }

    override var isEnabled: Bool {
        didSet {
            if !isApplyingStyle { applyPrimaryStyle() }
        }
    }

    override var controlSize: NSControl.ControlSize {
        didSet {
            if !isApplyingStyle { applyPrimaryStyle() }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        windowObservers = []
        if let window {
            let center = NotificationCenter.default
            windowObservers = [
                center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.applyPrimaryStyle() }
                },
                center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.applyPrimaryStyle() }
                }
            ]
        }
        applyPrimaryStyle()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyPrimaryStyle()
        needsDisplay = true
    }

    private func applyPrimaryStyle() {
        isApplyingStyle = true
        defer { isApplyingStyle = false }
        BrandPalette.stylePrimaryButton(self)
    }
}
