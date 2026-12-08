import AppKit

@MainActor
final class QuotaBarView: NSView {
    private var fraction: Double?
    private var fillColor: NSColor = BrandPalette.accentFill
    private var paceFraction: Double?
    private var barHeight: CGFloat = 5

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: max(barHeight + 4, 8))
    }

    func update(fraction: Double?, fillColor: NSColor, paceFraction: Double? = nil, barHeight: CGFloat = 5) {
        let normalizedFraction = fraction.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil }
        let normalizedPace = paceFraction.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil }
        let normalizedHeight = max(barHeight, 2)
        guard normalizedFraction != self.fraction
                || fillColor != self.fillColor
                || normalizedPace != self.paceFraction
                || normalizedHeight != self.barHeight else { return }
        let heightChanged = normalizedHeight != self.barHeight
        self.fraction = normalizedFraction
        self.fillColor = fillColor
        self.paceFraction = normalizedPace
        self.barHeight = normalizedHeight
        if heightChanged { invalidateIntrinsicContentSize() }
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let fraction, bounds.width > 0, bounds.height > 0 else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let height = min(barHeight, bounds.height)
            let trackY = (bounds.height - height) / 2
            let trackRect = NSRect(x: 0, y: trackY, width: bounds.width, height: height)
            let radius = height / 2
            let trackPath = NSBezierPath(roundedRect: trackRect, xRadius: radius, yRadius: radius)
            BrandPalette.fill.setFill()
            trackPath.fill()

            if fraction > 0 {
                let fillWidth = min(bounds.width, max(height, bounds.width * CGFloat(fraction)))
                let fillRect = NSRect(x: 0, y: trackY, width: fillWidth, height: height)
                NSGraphicsContext.saveGraphicsState()
                trackPath.addClip()
                fillColor.setFill()
                NSBezierPath(roundedRect: fillRect, xRadius: radius, yRadius: radius).fill()
                NSGraphicsContext.restoreGraphicsState()
            }

            if let pace = paceFraction {
                let tickWidth: CGFloat = 1.5
                let tickExtension: CGFloat = 1.5
                let tickCenterX = min(max(bounds.width * CGFloat(pace), tickWidth / 2), bounds.width - tickWidth / 2)
                let tickY = max(0, trackY - tickExtension)
                let tickHeight = min(bounds.height - tickY, height + tickExtension * 2)
                let tickRect = NSRect(x: tickCenterX - tickWidth / 2, y: tickY, width: tickWidth, height: tickHeight)
                BrandPalette.secondaryLabel.setFill()
                NSBezierPath(roundedRect: tickRect, xRadius: tickWidth / 2, yRadius: tickWidth / 2).fill()
            }
        }
    }
}

@MainActor
final class SegmentedQuotaBarView: NSView, NSViewToolTipOwner {
    struct Segment: Equatable {
        let weight: Double
        let fillFraction: Double
        let color: NSColor
        let tooltip: String
    }

    private static let segmentGap: CGFloat = 2

    private var segments: [Segment] = []
    private var barHeight: CGFloat = 7
    private var toolTipByTag: [NSView.ToolTipTag: String] = [:]
    private var lastToolTipBounds: NSRect = .zero
    private var toolTipsNeedRebuild = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 160, height: barHeight + 2)
    }

    func update(segments: [Segment], barHeight: CGFloat = 7) {
        let normalizedHeight = max(barHeight, 2)
        let normalized = segments.compactMap { segment -> Segment? in
            guard segment.weight.isFinite, segment.weight > 0 else { return nil }
            let clampedFill = segment.fillFraction.isFinite ? min(max(segment.fillFraction, 0), 1) : 0
            return Segment(weight: segment.weight, fillFraction: clampedFill, color: segment.color, tooltip: segment.tooltip)
        }
        guard normalized != self.segments || normalizedHeight != self.barHeight else { return }
        let heightChanged = normalizedHeight != self.barHeight
        self.segments = normalized
        self.barHeight = normalizedHeight
        toolTipsNeedRebuild = true
        if heightChanged { invalidateIntrinsicContentSize() }
        rebuildToolTipsIfNeeded()
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        rebuildToolTipsIfNeeded()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        rebuildToolTipsIfNeeded()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !segments.isEmpty, bounds.width > 0, bounds.height > 0 else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let height = min(barHeight, bounds.height)
            let y = (bounds.height - height) / 2
            let outerRect = NSRect(x: 0, y: y, width: bounds.width, height: height)
            let outerRadius = height / 2
            let slots = slotRects(in: bounds, y: y, height: height)

            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: outerRect, xRadius: outerRadius, yRadius: outerRadius).addClip()
            for (index, segment) in segments.enumerated() {
                let slotRect = slots[index]
                BrandPalette.fill.setFill()
                slotRect.fill()

                if segment.fillFraction > 0, slotRect.width > 0 {
                    let minSliver = min(slotRect.width, max(2, height * 0.5))
                    let fillWidth = min(slotRect.width, max(minSliver, slotRect.width * CGFloat(segment.fillFraction)))
                    let fillRect = NSRect(x: slotRect.minX, y: slotRect.minY, width: fillWidth, height: slotRect.height)
                    segment.color.setFill()
                    fillRect.fill()
                }

                if index < segments.count - 1 {
                    let gapRect = NSRect(x: slotRect.maxX, y: slotRect.minY, width: Self.segmentGap, height: slotRect.height)
                    BrandPalette.contentBackground.setFill()
                    gapRect.fill()
                }
            }
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
              userData data: UnsafeMutableRawPointer?) -> String {
        toolTipByTag[tag] ?? ""
    }

    private func slotRects(in rect: NSRect, y: CGFloat, height: CGFloat) -> [NSRect] {
        guard !segments.isEmpty else { return [] }
        let totalGap = Self.segmentGap * CGFloat(max(0, segments.count - 1))
        let availableWidth = max(0, rect.width - totalGap)
        let totalWeight = segments.reduce(0.0) { $0 + $1.weight }
        guard totalWeight > 0 else { return [] }
        var rects: [NSRect] = []
        rects.reserveCapacity(segments.count)
        var x: CGFloat = 0
        for (index, segment) in segments.enumerated() {
            let slotWidth = index == segments.count - 1
                ? max(0, rect.width - x)
                : availableWidth * CGFloat(segment.weight / totalWeight)
            rects.append(NSRect(x: x, y: y, width: slotWidth, height: height))
            x += slotWidth + Self.segmentGap
        }
        return rects
    }

    private func rebuildToolTipsIfNeeded() {
        guard toolTipsNeedRebuild || lastToolTipBounds != bounds else { return }
        toolTipsNeedRebuild = false
        lastToolTipBounds = bounds
        removeAllToolTips()
        toolTipByTag.removeAll()
        guard !segments.isEmpty, bounds.width > 0, bounds.height > 0 else { return }
        let height = min(barHeight, bounds.height)
        let y = (bounds.height - height) / 2
        let slots = slotRects(in: bounds, y: y, height: height)
        for (segment, slotRect) in zip(segments, slots) where !segment.tooltip.isEmpty && slotRect.width > 0 {
            let hitRect = NSRect(x: slotRect.minX, y: 0, width: slotRect.width, height: bounds.height)
            let tag = addToolTip(hitRect, owner: self, userData: nil)
            toolTipByTag[tag] = segment.tooltip
        }
    }
}
