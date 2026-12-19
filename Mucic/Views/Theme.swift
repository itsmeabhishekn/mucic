import CoreImage
import ImageIO
import Observation
import SwiftUI
import UIKit

@MainActor
enum Theme {
    static var accent: Color { AppSettings.shared.accent.color }
    static var background: Color { AppSettings.shared.background.color }
    /// Text on a filled accent button. Every accent is light, so dark text reads best.
    static let onAccent = Color.black

    /// Accent for the playing song: from its artwork if that setting is on.
    static func accent(for track: Track?) -> Color {
        guard AppSettings.shared.artColors, let track, let c = ArtColor.shared.color(for: track) else { return accent }
        return c
    }
}

extension Notification.Name {
    /// A song's artwork or info changed; `object` is its id. The player
    /// updates the lock screen when it is the song that is playing.
    static let songInfoChanged = Notification.Name("mucic.songInfoChanged")
}

extension View {
    /// Shows the chosen background behind a screen. Lists and forms paint
    /// their own opaque background, which would hide it, so that is turned off.
    func themed() -> some View {
        scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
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

/// Decoded, resized artwork. Decoding happens off the main thread, so lists
/// scroll smoothly; songs without artwork are remembered so their (empty)
/// artwork isn't read again and again.
@MainActor
@Observable
final class ArtworkCache {
    static let shared = ArtworkCache()

    /// Bumped when a song's artwork changes, so views reload it.
    private var versions: [UUID: Int] = [:]
    @ObservationIgnored private let cache = NSCache<NSString, UIImage>()
    @ObservationIgnored private var missing: Set<UUID> = []

    nonisolated private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    func key(_ id: UUID, _ size: CGFloat) -> String { "\(id.uuidString)-\(Int(size))-\(versions[id] ?? 0)" }

    func cached(_ track: Track, size: CGFloat) -> UIImage? {
        cache.object(forKey: key(track.id, size) as NSString)
    }

    func load(_ track: Track, size: CGFloat) async -> UIImage? {
        let id = track.id
        let k = key(id, size) as NSString
        if let hit = cache.object(forKey: k) { return hit }
        if missing.contains(id) { return nil }
        guard let data = track.artwork else { missing.insert(id); return nil }
        let px = size * 3
        let img = await Task.detached(priority: .userInitiated) { Self.decode(data, maxPixel: px) }.value
        if let img { cache.setObject(img, forKey: k) }
        return img
    }

    /// A small, heavily blurred copy for backgrounds; blurred once, then just scaled.
    func blurred(_ track: Track) async -> UIImage? {
        let id = track.id
        let k = ("blur-" + key(id, 0)) as NSString
        if let hit = cache.object(forKey: k) { return hit }
        if missing.contains(id) { return nil }
        guard let data = track.artwork else { missing.insert(id); return nil }
        let img = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let small = Self.decode(data, maxPixel: 96)?.cgImage else { return nil }
            let input = CIImage(cgImage: small)
            let blurred = input.clampedToExtent()
                .applyingGaussianBlur(sigma: 9)
                .cropped(to: input.extent)
            guard let out = Self.ciContext.createCGImage(blurred, from: input.extent) else { return nil }
            return UIImage(cgImage: out)
        }.value
        if let img { cache.setObject(img, forKey: k) }
        return img
    }

    func invalidate(_ id: UUID) {
        versions[id, default: 0] += 1
        missing.remove(id)
        ArtColor.shared.invalidate(id)
        NotificationCenter.default.post(name: .songInfoChanged, object: id)
    }

    nonisolated static func decode(_ data: Data, maxPixel: CGFloat) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(maxPixel)),
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// Picks a bright, characterful colour out of a song's artwork (in the background).
@MainActor
@Observable
final class ArtColor {
    static let shared = ArtColor()
    private var colors: [UUID: Color] = [:]
    @ObservationIgnored private var started: Set<UUID> = []

    func color(for track: Track) -> Color? {
        let id = track.id
        if let c = colors[id] { return c }
        if !started.contains(id) {
            started.insert(id)
            Task {
                guard let data = track.artwork else { return }
                if let c = await Task.detached(priority: .utility, operation: { Self.dominant(data) }).value {
                    colors[id] = c
                }
            }
        }
        return nil
    }

    func invalidate(_ id: UUID) {
        started.remove(id)
        colors[id] = nil
    }

    nonisolated private static func dominant(_ data: Data) -> Color? {
        guard let cg = ArtworkCache.decode(data, maxPixel: 48)?.cgImage else { return nil }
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
        // Grey or dark artwork: keep the theme accent.
        guard best.score >= 0, best.s >= 0.18 else { return nil }
        return Color(hue: Double(best.h), saturation: Double(min(max(best.s, 0.45), 0.85)),
                     brightness: Double(max(best.b, 0.85)))
    }
}

struct ArtworkView: View {
    let track: Track?
    /// Fixed size in points; nil fills the available width as a square.
    var size: CGFloat?
    var corner: CGFloat = 8

    @State private var image: UIImage?
    @State private var loadedKey: String?

    var body: some View {
        let cacheSize = size ?? 200
        let key = track.map { ArtworkCache.shared.key($0.id, cacheSize) }
        let shown = track.flatMap { ArtworkCache.shared.cached($0, size: cacheSize) }
            ?? (loadedKey == key ? image : nil)
        ZStack {
            if let shown {
                Image(uiImage: shown).resizable().scaledToFill()
            } else {
                LinearGradient(colors: [Color(white: 0.2), Color(white: 0.1)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "music.note")
                    .font(.system(size: cacheSize * 0.32, weight: .light))
                    .foregroundStyle(Theme.accent.opacity(0.7))
            }
        }
        .frame(width: size, height: size)
        .frame(maxWidth: size == nil ? .infinity : nil)
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .task(id: key) {
            guard let track, let key else { image = nil; loadedKey = nil; return }
            let img = await ArtworkCache.shared.load(track, size: cacheSize)
            image = img
            loadedKey = key
        }
    }
}
