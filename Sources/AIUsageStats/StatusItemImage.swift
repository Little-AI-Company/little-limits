import AppKit
import UsageCore

struct StatusItemSummary: Equatable {
    struct Reading: Equatable {
        let provider: Provider
        let remainingPercent: Int?
        let level: QuotaLevel?
    }

    let readings: [Reading]
    let isStale: Bool
    let appearance: NSAppearance.Name?
}

@MainActor
enum StatusItemImage {
    static let appGlyph: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 16), flipped: false) { _ in
            NSColor.black.set()
            let bubble = NSBezierPath()
            bubble.lineWidth = 1.6
            bubble.lineJoinStyle = .round
            bubble.lineCapStyle = .round
            bubble.appendArc(withCenter: NSPoint(x: 9.5, y: 7), radius: 6.6, startAngle: 0, endAngle: 180)
            bubble.line(to: NSPoint(x: 2.9, y: 6.2))
            bubble.line(to: NSPoint(x: 2.2, y: 1.6))
            bubble.line(to: NSPoint(x: 6.4, y: 4.6))
            bubble.line(to: NSPoint(x: 15.2, y: 4.6))
            bubble.curve(to: NSPoint(x: 16.1, y: 7), controlPoint1: NSPoint(x: 15.9, y: 4.6), controlPoint2: NSPoint(x: 16.1, y: 5.6))
            bubble.stroke()
            let needle = NSBezierPath()
            needle.lineWidth = 1.6
            needle.lineCapStyle = .round
            needle.move(to: NSPoint(x: 9.5, y: 7))
            needle.line(to: NSPoint(x: 5.3, y: 9.6))
            needle.stroke()
            NSBezierPath(ovalIn: NSRect(x: 8.2, y: 5.7, width: 2.6, height: 2.6)).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Little Limits"
        return image
    }()

    static func render(_ summary: StatusItemSummary, appearance: NSAppearance) -> NSImage {
        guard summary.appearance != nil, summary.readings.contains(where: { $0.level != nil }) else {
            return render(summary, colors: nil)
        }
        var image = NSImage()
        appearance.performAsCurrentDrawingAppearance {
            image = render(summary, colors: summary.readings.map { $0.level.map(color) ?? .labelColor })
        }
        return image
    }

    private static func color(_ level: QuotaLevel) -> NSColor {
        switch level {
        case .useSoon: BrandPalette.markBlue
        case .low: StateSymbolColor.warning
        case .almostOut, .limitReached: StateSymbolColor.critical
        }
    }

    private static func render(_ summary: StatusItemSummary, colors: [NSColor]?) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let neutral = colors == nil ? NSColor.black : NSColor.labelColor
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: neutral]
        let labels = summary.readings.map { $0.remainingPercent.map { "\($0)%" } ?? "?" }
        let sizes = labels.map { ($0 as NSString).size(withAttributes: attributes) }
        let iconSize: CGFloat = 14
        let valueSpacing: CGFloat = 3
        let providerSpacing: CGFloat = 9
        let height: CGFloat = 18
        let indicatorSize = ("!" as NSString).size(withAttributes: attributes)
        let width = sizes.reduce(0) { $0 + iconSize + valueSpacing + ceil($1.width) }
            + CGFloat(max(0, labels.count - 1)) * providerSpacing
            + (summary.isStale ? 5 + ceil(indicatorSize.width) : 0)
        let pixelWidth = max(1, Int(ceil(width)))
        let pixelHeight = Int(height)
        let baselineY = round((height - font.capHeight) * 1.0) / 2
        let image = NSImage(size: NSSize(width: width, height: height))
        for scale in [1, 2] {
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixelWidth * scale, pixelsHigh: pixelHeight * scale,
                                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { continue }
            bitmap.size = image.size
            bitmap.isOpaque = false
            guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { continue }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            context.imageInterpolation = .high
            context.shouldAntialias = true
            var x: CGFloat = 0
            for (index, reading) in summary.readings.enumerated() {
                let iconRect = NSRect(x: x, y: (height - iconSize) / 2, width: iconSize, height: iconSize)
                ProviderIcons.images[reading.provider]?.draw(in: iconRect)
                if colors != nil {
                    neutral.set()
                    iconRect.fill(using: .sourceAtop)
                }
                x += iconSize + valueSpacing
                var labelAttributes = attributes
                labelAttributes[.foregroundColor] = colors?[index] ?? neutral
                let labelWidth = ceil(sizes[index].width)
                (labels[index] as NSString).draw(with: NSRect(x: x, y: baselineY, width: labelWidth, height: height),
                                                 options: [], attributes: labelAttributes, context: nil)
                x += labelWidth + providerSpacing
            }
            if summary.isStale {
                let indicatorWidth = ceil(indicatorSize.width)
                ("!" as NSString).draw(with: NSRect(x: width - indicatorWidth, y: baselineY, width: indicatorWidth, height: height),
                                       options: [], attributes: attributes, context: nil)
            }
            NSGraphicsContext.restoreGraphicsState()
            image.addRepresentation(bitmap)
        }
        image.isTemplate = colors == nil
        return image
    }
}
