import SwiftUI
import UIKit

enum Theme {
    /// Soft teal glow on near-black.
    static let accent = Color(red: 0.31, green: 0.85, blue: 0.80)
    static let background = Color(red: 0.035, green: 0.04, blue: 0.047)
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
        let key = "\(track.id.uuidString)-\(Int(size))" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let data = track.artwork, let img = UIImage(data: data) else { return nil }
        let px = size * 3
        let s = img.size
        let scale = min(1, px / max(s.width, s.height, 1))
        let target = CGSize(width: s.width * scale, height: s.height * scale)
        let thumb = img.preparingThumbnail(of: target) ?? img
        cache.setObject(thumb, forKey: key)
        return thumb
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
