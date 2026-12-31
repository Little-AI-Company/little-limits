import AppKit
import SwiftUI

struct GaugeCharacterLoadingView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
            let pose = GaugeCharacterPose(elapsed: reduceMotion ? 0 : context.date.timeIntervalSince(start))
            Canvas { graphics, size in pose.draw(in: &graphics, size: size) }
        }
        .accessibilityHidden(true)
    }
}

private struct GaugeCharacterPose {
    @MainActor static let head = Bundle.appResources
        .url(forResource: "gauge-head-blank", withExtension: "png", subdirectory: "Character")
        .flatMap(NSImage.init(contentsOf:))
        .map(Image.init(nsImage:))

    let needleRadians: Double
    let eyeOpening: Double

    init(elapsed: TimeInterval) {
        let sweep = elapsed.truncatingRemainder(dividingBy: 2.4) / 2.4
        needleRadians = -56 * cos(2 * .pi * sweep) * .pi / 180
        let blink = elapsed.truncatingRemainder(dividingBy: 3.7)
        eyeOpening = blink < 0.16 ? max(abs(cos(.pi * blink / 0.16)), 0.12) : 1
    }

    @MainActor func draw(in graphics: inout GraphicsContext, size: CGSize) {
        let side = min(size.width, size.height)
        let ink = GraphicsContext.Shading.color(Color(red: 0.16, green: 0.08, blue: 0.04))
        if let head = Self.head {
            graphics.draw(head, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        for eyeX in [0.368, 0.623] {
            let center = CGPoint(x: (eyeX + 0.009 * sin(needleRadians)) * side, y: 0.623 * side)
            let width = 0.058 * side
            let height = width * eyeOpening
            let eye = CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
            graphics.fill(Path(ellipseIn: eye), with: ink)
            let highlight = CGRect(x: eye.minX + width * 0.23, y: eye.minY + height * 0.18,
                                   width: width * 0.24, height: height * 0.21)
            graphics.fill(Path(ellipseIn: highlight), with: .color(.white.opacity(0.9)))
        }
        let hub = CGPoint(x: 0.495 * side, y: 0.504 * side)
        let length = 0.19 * side
        let tip = CGPoint(x: hub.x + length * sin(needleRadians), y: hub.y - length * cos(needleRadians))
        let coral = Gradient(colors: [Color(red: 1, green: 0.48, blue: 0.42),
                                      Color(red: 0.94, green: 0.28, blue: 0.17),
                                      Color(red: 0.74, green: 0.17, blue: 0.08)])
        var needle = Path()
        needle.move(to: hub)
        needle.addLine(to: tip)
        graphics.stroke(needle, with: .linearGradient(coral, startPoint: tip, endPoint: hub),
                        style: StrokeStyle(lineWidth: 0.052 * side, lineCap: .round))
        let hubRadius = 0.061 * side
        let light = CGPoint(x: hub.x - hubRadius * 0.4, y: hub.y - hubRadius * 0.6)
        graphics.fill(Path(ellipseIn: CGRect(x: hub.x - hubRadius, y: hub.y - hubRadius, width: hubRadius * 2, height: hubRadius * 2)),
                      with: .radialGradient(coral, center: light, startRadius: 0, endRadius: hubRadius * 1.7))
    }
}
