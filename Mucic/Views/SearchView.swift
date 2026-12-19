import SwiftData
import SwiftUI

struct SearchView: View {
    @Query(sort: \Track.title) private var tracks: [Track]
    @State private var text = ""

    var body: some View {
        let q = text.trimmingCharacters(in: .whitespaces)
        let songs = q.isEmpty ? [] : tracks.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || $0.artist.localizedCaseInsensitiveContains(q)
                || $0.album.localizedCaseInsensitiveContains(q)
        }
        let albums = q.isEmpty ? [] : Grouping.albums(tracks).filter {
            $0.title.localizedCaseInsensitiveContains(q) || $0.artist.localizedCaseInsensitiveContains(q)
        }
        let artists = q.isEmpty ? [] : Grouping.artists(tracks).filter { $0.name.localizedCaseInsensitiveContains(q) }

        NavigationStack {
            List {
                if q.isEmpty {
                    ContentUnavailableView("Search your music", systemImage: "magnifyingglass",
                                           description: Text("Songs, albums and artists."))
                        .listRowSeparator(.hidden)
                } else if songs.isEmpty && albums.isEmpty && artists.isEmpty {
                    ContentUnavailableView.search(text: q)
                        .listRowSeparator(.hidden)
                } else {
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
                    if !songs.isEmpty {
                        Section("Songs") {
                            TrackListRows(tracks: Array(songs.prefix(200)))
                        }
                    }
                }
            }
            .listStyle(.plain)
            .themed()
            .navigationTitle("Search")
            .searchable(text: $text, prompt: "Songs, albums, artists")
        }
    }
}
