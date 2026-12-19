import SwiftUI
import UIKit

@MainActor
enum Theme {
    static var accent: Color { AppSettings.shared.accent.color }
    static var background: Color { AppSettings.shared.background.color }

    /// Accent for the playing song: from its artwork if that setting is on.
    static func accent(for track: Track?) -> Color {
        guard AppSettings.shared.artColors, let track, let c = ArtColor.shared.color(for: track) else { return accent }
        return c
    }
}

extension Double {
    /// 3:07, or 1:02:45 for long tracks.
    var mmss: String {
        guard isFinite, self >= 0 else { return "0:00" }
        let s = Int(self)
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Small in-memory cache of decoded, resized artwork.
@MainActor
final class ArtworkCache {
    static let shared = ArtworkCache()
    private let cache = NSCache<NSString, UIImage>()

    func image(for track: Track, size: CGFloat) -> UIImage? {
        guard let data = track.artwork else { return nil }
        let key = "\(track.id.uuidString)-\(Int(size))-\(data.count)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let img = UIImage(data: data) else { return nil }
        let px = size * 3
        let s = img.size
        let scale = min(1, px / max(s.width, s.height, 1))
        let target = CGSize(width: s.width * scale, height: s.height * scale)
        let thumb = img.preparingThumbnail(of: target) ?? img
        cache.setObject(thumb, forKey: key)
        return thumb
    }
}

/// Picks a bright, characterful colour out of a song's artwork.
@MainActor
final class ArtColor {
    static let shared = ArtColor()
    private var cache: [String: Color] = [:]

    func color(for track: Track) -> Color? {
        guard let data = track.artwork else { return nil }
        let key = "\(track.id.uuidString)-\(data.count)"
        if let hit = cache[key] { return hit }
        guard let img = UIImage(data: data), let c = Self.dominant(img) else { return nil }
        cache[key] = c
        return c
    }

    private static func dominant(_ image: UIImage) -> Color? {
        guard let cg = image.cgImage else { return nil }
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }

        var best: (score: CGFloat, h: CGFloat, s: CGFloat, b: CGFloat) = (-1, 0, 0, 0)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let ui = UIColor(red: CGFloat(pixels[i]) / 255, green: CGFloat(pixels[i + 1]) / 255,
                             blue: CGFloat(pixels[i + 2]) / 255, alpha: 1)
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            ui.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
            guard b > 0.2 else { continue }
            let score = s * 0.7 + b * 0.3
            if score > best.score { best = (score, h, s, b) }
        }
        guard best.score >= 0 else { return nil }
        // Grey artwork: fall back to the theme accent.
        if best.s < 0.18 { return nil }
        return Color(hue: Double(best.h), saturation: Double(min(max(best.s, 0.45), 0.85)),
                     brightness: Double(max(best.b, 0.85)))
    }
}

struct ArtworkView: View {
    let track: Track?
    /// Fixed size in points; nil fills the available width as a square.
    var size: CGFloat?
    var corner: CGFloat = 8

    var body: some View {
        let cacheSize = size ?? 300
        Group {
            if let track, let img = ArtworkCache.shared.image(for: track, size: cacheSize) {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: [Color(white: 0.2), Color(white: 0.1)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note")
                        .font(.system(size: cacheSize * 0.32, weight: .light))
                        .foregroundStyle(Theme.accent.opacity(0.7))
                }
            }
        }
        .frame(width: size, height: size)
        .frame(maxWidth: size == nil ? .infinity : nil)
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}
