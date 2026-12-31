import AppKit

enum BrandTypography {
    static func rounded(size: CGFloat, weight: NSFont.Weight = .semibold) -> NSFont {
        let base = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        guard let descriptor = base.fontDescriptor.withDesign(.rounded) else { return base }
        return NSFont(descriptor: descriptor, size: size) ?? base
    }

    static func text(size: CGFloat, weight: NSFont.Weight = .regular, digits: Bool = false) -> NSFont {
        if weight.rawValue >= NSFont.Weight.semibold.rawValue { return rounded(size: size, weight: weight) }
        return digits ? .monospacedDigitSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
    }

    static var sectionTitle: NSFont { rounded(size: 17, weight: .bold) }
}
