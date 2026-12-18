import Foundation

struct AlbumGroup: Identifiable {
    let id: String
    let title: String
    let artist: String
    let year: Int
    let tracks: [Track]
}

struct NamedGroup: Identifiable {
    var id: String { name }
    let name: String
    let tracks: [Track]
}

enum Grouping {
    static func albums(_ tracks: [Track]) -> [AlbumGroup] {
        Dictionary(grouping: tracks, by: \.albumKey)
            .map { key, items in
                let sorted = sortedForAlbum(items)
                let first = sorted[0]
                return AlbumGroup(
                    id: key,
                    title: first.albumDisplay,
                    artist: first.albumArtistDisplay,
                    year: sorted.map(\.year).max() ?? 0,
                    tracks: sorted
                )
            }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    static func artists(_ tracks: [Track]) -> [NamedGroup] {
        named(Dictionary(grouping: tracks, by: \.artistDisplay))
    }

    static func genres(_ tracks: [Track]) -> [NamedGroup] {
        named(Dictionary(grouping: tracks, by: \.genreDisplay))
    }

    static func sortedForAlbum(_ tracks: [Track]) -> [Track] {
        tracks.sorted {
            ($0.discNumber, $0.trackNumber, $0.title.lowercased()) <
                ($1.discNumber, $1.trackNumber, $1.title.lowercased())
        }
    }

    private static func named(_ dict: [String: [Track]]) -> [NamedGroup] {
        dict.map { NamedGroup(name: $0.key, tracks: $0.value.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
