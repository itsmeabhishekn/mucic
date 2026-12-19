import SwiftData
import SwiftUI

struct SearchView: View {
    @Query(sort: \Track.title) private var tracks: [Track]
    @State private var text = ""
    private let settings = AppSettings.shared

    var body: some View {
        let q = text.trimmingCharacters(in: .whitespaces)
        let songs = q.isEmpty ? [] : SongSearch.find(q, in: tracks)
        let groups = settings.showGroups && !q.isEmpty
        let albums = !groups ? [] : Grouping.albums(tracks).filter {
            $0.title.localizedCaseInsensitiveContains(q) || $0.artist.localizedCaseInsensitiveContains(q)
        }
        let artists = !groups ? [] : Grouping.artists(tracks).filter { $0.name.localizedCaseInsensitiveContains(q) }

        NavigationStack {
            List {
                if q.isEmpty {
                    ContentUnavailableView("Search your music", systemImage: "magnifyingglass",
                                           description: Text(settings.showGroups ? "Songs, albums and artists." : "Song titles, artists and file names."))
                        .listRowSeparator(.hidden)
                } else if songs.isEmpty && albums.isEmpty && artists.isEmpty {
                    ContentUnavailableView.search(text: q)
                        .listRowSeparator(.hidden)
                } else {
                    if !songs.isEmpty {
                        Section("Songs") {
                            TrackListRows(tracks: Array(songs.prefix(200)))
                        }
                    }
                    if !artists.isEmpty {
                        Section("Artists") {
                            ForEach(artists.prefix(5)) { artist in
                                NavigationLink {
                                    ArtistDetailView(artist: artist)
                                } label: {
                                    GroupRow(name: artist.name, count: artist.tracks.count,
                                             track: artist.tracks.first, round: true)
                                }
                            }
                        }
                    }
                    if !albums.isEmpty {
                        Section("Albums") {
                            ForEach(albums.prefix(6)) { album in
                                NavigationLink {
                                    AlbumDetailView(album: album)
                                } label: {
                                    HStack(spacing: 12) {
                                        ArtworkView(track: album.tracks.first, size: 52, corner: 8)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(album.title).lineLimit(1)
                                            Text(album.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .themed()
            .navigationTitle("Search")
            .searchable(text: $text, prompt: settings.showGroups ? "Songs, albums, artists" : "Songs")
        }
    }
}

/// Finds songs for a search. Every word must match somewhere (title,
/// artist, album or the original file name); songs whose title matches
/// best come first.
@MainActor
enum SongSearch {
    static func find(_ query: String, in tracks: [Track]) -> [Track] {
        let q = fold(query)
        let words = q.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return [] }
        var hits: [(rank: Int, track: Track)] = []
        for t in tracks {
            let title = fold(t.title)
            let hay = title + " " + fold(t.artist) + " " + fold(t.album) + " " + fold(t.originalName)
            guard words.allSatisfy({ hay.contains($0) }) else { continue }
            hits.append((rank(title: title, query: q, track: t), t))
        }
        return hits.sorted {
            $0.rank != $1.rank ? $0.rank < $1.rank
                : $0.track.title.localizedStandardCompare($1.track.title) == .orderedAscending
        }.map(\.track)
    }

    /// 0 = title starts with it, 1 = a word in the title does, 2 = title
    /// contains it, 3 = artist matches, 4 = anything else (album, file name).
    private static func rank(title: String, query q: String, track t: Track) -> Int {
        if title.hasPrefix(q) { return 0 }
        if title.contains(" " + q) { return 1 }
        if title.contains(q) { return 2 }
        if fold(t.artist).contains(q) { return 3 }
        return 4
    }

    private static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "_", with: " ")
    }
}
