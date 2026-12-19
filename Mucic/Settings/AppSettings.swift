import Foundation
import Observation
import SwiftUI
import UIKit

enum VisualizerStyle: String, CaseIterable, Identifiable {
    case blobs, bars, wave, off
    var id: String { rawValue }
    var label: String {
        switch self {
        case .blobs: "Glow blobs"
        case .bars: "Bars"
        case .wave: "Waveform"
        case .off: "Off"
        }
    }
}

enum AccentChoice: String, CaseIterable, Identifiable {
    case teal, sky, violet, rose, coral, amber, lime, mono
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var color: Color {
        switch self {
        case .teal: Color(red: 0.31, green: 0.85, blue: 0.80)
        case .sky: Color(red: 0.36, green: 0.68, blue: 1.00)
        case .violet: Color(red: 0.66, green: 0.52, blue: 1.00)
        case .rose: Color(red: 1.00, green: 0.45, blue: 0.62)
        case .coral: Color(red: 1.00, green: 0.50, blue: 0.40)
        case .amber: Color(red: 1.00, green: 0.75, blue: 0.30)
        case .lime: Color(red: 0.65, green: 0.90, blue: 0.35)
        case .mono: Color(white: 0.78)
        }
    }
}

enum BackgroundChoice: String, CaseIterable, Identifiable {
    case midnight, black, graphite, ocean
    var id: String { rawValue }
    var label: String {
        switch self {
        case .midnight: "Midnight"
        case .black: "Pure black"
        case .graphite: "Graphite"
        case .ocean: "Deep ocean"
        }
    }
    var color: Color {
        switch self {
        case .midnight: Color(red: 0.035, green: 0.04, blue: 0.047)
        case .black: .black
        case .graphite: Color(red: 0.11, green: 0.11, blue: 0.12)
        case .ocean: Color(red: 0.02, green: 0.06, blue: 0.10)
        }
    }
}

enum SongSort: String, CaseIterable, Identifiable {
    case title, artist, album, dateAdded, mostPlayed, recentlyPlayed
    var id: String { rawValue }
    var label: String {
        switch self {
        case .title: "Title"
        case .artist: "Artist"
        case .album: "Album"
        case .dateAdded: "Recently added"
        case .mostPlayed: "Most played"
        case .recentlyPlayed: "Recently played"
        }
    }

    func sort(_ tracks: [Track]) -> [Track] {
        func byTitle(_ a: Track, _ b: Track) -> Bool {
            a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
        }
        switch self {
        case .title:
            return tracks.sorted(by: byTitle)
        case .artist:
            return tracks.sorted {
                let c = $0.artistDisplay.localizedCaseInsensitiveCompare($1.artistDisplay)
                return c == .orderedSame ? byTitle($0, $1) : c == .orderedAscending
            }
        case .album:
            return tracks.sorted {
                let c = $0.albumDisplay.localizedCaseInsensitiveCompare($1.albumDisplay)
                if c != .orderedSame { return c == .orderedAscending }
                return ($0.discNumber, $0.trackNumber) < ($1.discNumber, $1.trackNumber)
            }
        case .dateAdded:
            return tracks.sorted { $0.dateAdded > $1.dateAdded }
        case .mostPlayed:
            return tracks.sorted { $0.playCount == $1.playCount ? byTitle($0, $1) : $0.playCount > $1.playCount }
        case .recentlyPlayed:
            return tracks.sorted { ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast) }
        }
    }
}

enum AlbumSort: String, CaseIterable, Identifiable {
    case title, artist, year, recentlyAdded
    var id: String { rawValue }
    var label: String {
        switch self {
        case .title: "Title"
        case .artist: "Artist"
        case .year: "Year"
        case .recentlyAdded: "Recently added"
        }
    }

    func sort(_ albums: [AlbumGroup]) -> [AlbumGroup] {
        switch self {
        case .title: return albums
        case .artist:
            return albums.sorted { $0.artist.localizedCaseInsensitiveCompare($1.artist) == .orderedAscending }
        case .year: return albums.sorted { $0.year > $1.year }
        case .recentlyAdded:
            return albums.sorted {
                ($0.tracks.map(\.dateAdded).max() ?? .distantPast) > ($1.tracks.map(\.dateAdded).max() ?? .distantPast)
            }
        }
    }
}

struct EQPreset: Identifiable {
    let name: String
    let gains: [Float]
    var id: String { name }

    static let frequencies: [Float] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let all: [EQPreset] = [
        EQPreset(name: "Flat", gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        EQPreset(name: "Bass Boost", gains: [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]),
        EQPreset(name: "Treble Boost", gains: [0, 0, 0, 0, 0, 1, 2, 4, 5, 6]),
        EQPreset(name: "Vocal", gains: [-2, -2, -1, 1, 3, 4, 3, 1, 0, -1]),
        EQPreset(name: "Rock", gains: [4, 3, 2, 0, -1, -1, 1, 2, 3, 4]),
        EQPreset(name: "Pop", gains: [-1, 1, 3, 4, 3, 0, -1, -1, 0, 1]),
        EQPreset(name: "Electronic", gains: [5, 4, 1, 0, -2, 1, 0, 1, 4, 5]),
        EQPreset(name: "Hip-Hop", gains: [5, 4, 2, 3, -1, -1, 1, -1, 2, 3]),
        EQPreset(name: "Acoustic", gains: [3, 3, 2, 1, 1, 1, 2, 2, 2, 1]),
        EQPreset(name: "Late Night", gains: [3, 2, 1, 0, -1, -1, 0, 1, 1, 0]),
    ]
}

/// Every user preference, saved to UserDefaults as it changes.
@MainActor
@Observable
final class AppSettings {
    static let shared = AppSettings()

    @ObservationIgnored private let d = UserDefaults.standard

    var accent: AccentChoice { didSet { d.set(accent.rawValue, forKey: "accent") } }
    var background: BackgroundChoice { didSet { d.set(background.rawValue, forKey: "background") } }
    var artColors: Bool { didSet { d.set(artColors, forKey: "artColors") } }
    var visualizer: VisualizerStyle { didSet { d.set(visualizer.rawValue, forKey: "visualizer") } }
    var haptics: Bool { didSet { d.set(haptics, forKey: "haptics") } }
    var onlineLookup: Bool { didSet { d.set(onlineLookup, forKey: "onlineLookup") } }
    var songSort: SongSort { didSet { d.set(songSort.rawValue, forKey: "songSort") } }
    var albumSort: AlbumSort { didSet { d.set(albumSort.rawValue, forKey: "albumSort") } }
    var eqEnabled: Bool { didSet { d.set(eqEnabled, forKey: "eqEnabled") } }
    var eqPreset: String { didSet { d.set(eqPreset, forKey: "eqPreset") } }
    var eqGains: [Float] { didSet { d.set(eqGains, forKey: "eqGains") } }
    var speed: Float { didSet { d.set(speed, forKey: "speed") } }
    var gapless: Bool { didSet { d.set(gapless, forKey: "gapless") } }
    /// Albums, Artists and Genres in the Library. Off: most files are badly tagged.
    var showGroups: Bool { didSet { d.set(showGroups, forKey: "showGroups") } }
    var expiryReminders: Bool { didSet { d.set(expiryReminders, forKey: "expiryReminders") } }
    /// Crossfade length in seconds; 0 is off.
    var crossfade: Double { didSet { d.set(crossfade, forKey: "crossfade") } }
    var crossfadeSkipAlbums: Bool { didSet { d.set(crossfadeSkipAlbums, forKey: "crossfadeSkipAlbums") } }
    var normalize: Bool { didSet { d.set(normalize, forKey: "normalize") } }

    init() {
        let d = UserDefaults.standard
        accent = AccentChoice(rawValue: d.string(forKey: "accent") ?? "") ?? .teal
        background = BackgroundChoice(rawValue: d.string(forKey: "background") ?? "") ?? .midnight
        artColors = d.object(forKey: "artColors") as? Bool ?? true
        visualizer = VisualizerStyle(rawValue: d.string(forKey: "visualizer") ?? "") ?? .blobs
        haptics = d.object(forKey: "haptics") as? Bool ?? true
        onlineLookup = d.object(forKey: "onlineLookup") as? Bool ?? true
        songSort = SongSort(rawValue: d.string(forKey: "songSort") ?? "") ?? .title
        albumSort = AlbumSort(rawValue: d.string(forKey: "albumSort") ?? "") ?? .title
        eqEnabled = d.object(forKey: "eqEnabled") as? Bool ?? false
        eqPreset = d.string(forKey: "eqPreset") ?? "Flat"
        let gains = (d.array(forKey: "eqGains") as? [Float]) ?? (d.array(forKey: "eqGains") as? [Double])?.map(Float.init)
        eqGains = (gains?.count == 10 ? gains : nil) ?? Array(repeating: 0, count: 10)
        let s = d.float(forKey: "speed")
        speed = s > 0 ? s : 1
        gapless = d.object(forKey: "gapless") as? Bool ?? true
        showGroups = d.object(forKey: "showGroups") as? Bool ?? false
        expiryReminders = d.object(forKey: "expiryReminders") as? Bool ?? true
        crossfade = d.object(forKey: "crossfade") as? Double ?? 0
        crossfadeSkipAlbums = d.object(forKey: "crossfadeSkipAlbums") as? Bool ?? true
        normalize = d.object(forKey: "normalize") as? Bool ?? true
    }
}

@MainActor
enum Haptics {
    private static let impact = UIImpactFeedbackGenerator(style: .light)
    private static let selection = UISelectionFeedbackGenerator()
    private static let notification = UINotificationFeedbackGenerator()

    static func tap() {
        guard AppSettings.shared.haptics else { return }
        impact.impactOccurred()
        impact.prepare()
    }

    static func select() {
        guard AppSettings.shared.haptics else { return }
        selection.selectionChanged()
        selection.prepare()
    }

    static func success() {
        guard AppSettings.shared.haptics else { return }
        notification.notificationOccurred(.success)
    }
}
