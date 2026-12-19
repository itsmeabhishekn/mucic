import SwiftUI

/// Draws the music as glowing blobs, bars or a waveform, 30 times a second.
struct VisualizerView: View {
    let style: VisualizerStyle
    let analyzer: SpectrumAnalyzer
    var color: Color
    var active = true

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !active || style == .off)) { timeline in
            let bands = analyzer.bands
            let wave = analyzer.wave
            let t = timeline.date.timeIntervalSinceReferenceDate
            Canvas { ctx, size in
                switch style {
                case .bars: Self.drawBars(ctx, size, bands, color)
                case .wave: Self.drawWave(ctx, size, wave, color)
                case .blobs: Self.drawBlobs(ctx, size, bands, color, t)
                case .off: break
                }
            }
        }
        .allowsHitTesting(false)
    }

    private static func drawBars(_ ctx: GraphicsContext, _ size: CGSize, _ bands: [Float], _ color: Color) {
        let count = bands.count
        guard count > 0 else { return }
        let gap: CGFloat = 3
        let w = (size.width - gap * CGFloat(count - 1)) / CGFloat(count)
        for (i, v) in bands.enumerated() {
            let h = max(3, CGFloat(v) * size.height)
            let rect = CGRect(x: CGFloat(i) * (w + gap), y: size.height - h, width: w, height: h)
            ctx.fill(Path(roundedRect: rect, cornerRadius: min(w / 2, 3)),
                     with: .color(color.opacity(0.35 + Double(v) * 0.65)))
        }
    }

    private static func drawWave(_ ctx: GraphicsContext, _ size: CGSize, _ wave: [Float], _ color: Color) {
        guard wave.count > 1 else { return }
        var path = Path()
        let mid = size.height / 2
        for (i, v) in wave.enumerated() {
            let x = size.width * CGFloat(i) / CGFloat(wave.count - 1)
            let y = mid - CGFloat(v) * mid * 0.9
            if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
        }
        ctx.stroke(path, with: .color(color.opacity(0.25)), style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
        ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
    }

    private static func drawBlobs(_ ctx: GraphicsContext, _ size: CGSize, _ bands: [Float], _ color: Color, _ t: Double) {
        func level(_ r: Range<Int>) -> CGFloat {
            let slice = bands[r.clamped(to: 0..<bands.count)]
            guard !slice.isEmpty else { return 0 }
            return CGFloat(slice.reduce(0, +) / Float(slice.count))
        }
        let bass = level(0..<6), mid = level(6..<18), high = level(18..<32)
        let base = min(size.width, size.height)
        let blobs: [(level: CGFloat, speed: Double, phase: Double, scale: CGFloat, opacity: Double)] = [
            (bass, 0.21, 0, 0.55, 0.75),
            (mid, 0.33, 2.1, 0.42, 0.6),
            (high, 0.47, 4.2, 0.32, 0.5),
        ]
        for b in blobs {
            let r = base * b.scale * (0.8 + b.level * 0.9)
            let cx = size.width / 2 + CGFloat(cos(t * b.speed + b.phase)) * size.width * 0.18
            let cy = size.height / 2 + CGFloat(sin(t * b.speed * 1.3 + b.phase)) * size.height * 0.16
            let rect = CGRect(x: cx - r / 2, y: cy - r / 2, width: r, height: r)
            // Soft radial gradients look like blurred blobs without a costly blur.
            let o = min(1, b.opacity * (0.5 + Double(b.level)))
            let g = Gradient(stops: [.init(color: color.opacity(o), location: 0),
                                     .init(color: color.opacity(o * 0.35), location: 0.5),
                                     .init(color: color.opacity(0), location: 1)])
            ctx.fill(Path(ellipseIn: rect), with: .radialGradient(g, center: CGPoint(x: cx, y: cy),
                                                                   startRadius: 0, endRadius: r / 2))
        }
    }
}
