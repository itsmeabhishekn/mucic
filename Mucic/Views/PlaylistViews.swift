import SwiftData
import SwiftUI

struct PlaylistsView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Playlist.createdAt) private var playlists: [Playlist]
    @Query(filter: #Predicate<Track> { $0.isFavorite == true }) private var favorites: [Track]
    @State private var showNew = false
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        FavoritesView()
                    } label: {
                        PlaylistLabel(name: "Favorites", count: favorites.count, icon: "heart.fill")
                    }
                }
                Section("Your playlists") {
                    if playlists.isEmpty {
                        Text("Tap + to make your first playlist.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(playlists) { playlist in
                        NavigationLink {
                            PlaylistDetailView(playlist: playlist)
                        } label: {
                            PlaylistLabel(name: playlist.name, count: playlist.trackIDs.count, icon: "music.note.list")
                        }
                    }
                    .onDelete { offsets in
                        for i in offsets { context.delete(playlists[i]) }
                    }
                }
            }
            .navigationTitle("Playlists")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        newName = ""
                        showNew = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .alert("New Playlist", isPresented: $showNew) {
                TextField("Name", text: $newName)
                Button("Create") {
                    let name = newName.trimmingCharacters(in: .whitespaces)
                    if !name.isEmpty { context.insert(Playlist(name: name)) }
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }
}

struct PlaylistLabel: View {
    let name: String
    let count: Int
    let icon: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(Theme.accent)
                .frame(width: 52, height: 52)
                .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(name).lineLimit(1)
                Text("\(count) song\(count == 1 ? "" : "s")").font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}

struct FavoritesView: View {
    @Query(filter: #Predicate<Track> { $0.isFavorite == true }, sort: \Track.title) private var favorites: [Track]

    var body: some View {
        Group {
            if favorites.isEmpty {
                ContentUnavailableView("No favorites yet", systemImage: "heart",
                                       description: Text("Long-press a song or tap the heart in Now Playing."))
            } else {
                TrackListScreen(title: "Favorites", tracks: favorites)
            }
        }
        .navigationTitle("Favorites")
    }
}

struct PlaylistDetailView: View {
    @Bindable var playlist: Playlist
    @Query private var allTracks: [Track]
    @Environment(Player.self) private var player

    private var tracks: [Track] {
        let byID = Dictionary(allTracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return playlist.trackIDs.compactMap { byID[$0] }
    }

    var body: some View {
        let tracks = self.tracks
        List {
            PlayShuffleButtons(tracks: tracks)
            if tracks.isEmpty {
                Text("Long-press any song and choose Add to Playlist.")
                    .foregroundStyle(.secondary)
                    .listRowSeparator(.hidden)
            }
            ForEach(Array(tracks.enumerated()), id: \.offset) { i, track in
                Button {
                    player.play(tracks, startAt: i)
                } label: {
                    TrackRow(track: track)
                }
                .buttonStyle(.plain)
                .trackActions(track)
            }
            .onMove { playlist.trackIDs.move(fromOffsets: $0, toOffset: $1) }
            .onDelete { playlist.trackIDs.remove(atOffsets: $0) }
        }
        .listStyle(.plain)
        .navigationTitle($playlist.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
        .onAppear {
            // Drop songs that were deleted from the library, so row positions match ids.
            let ids = Set(allTracks.map(\.id))
            if playlist.trackIDs.contains(where: { !ids.contains($0) }) {
                playlist.trackIDs.removeAll { !ids.contains($0) }
            }
        }
    }
}

struct AddToPlaylistSheet: View {
    let tracks: [Track]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \Playlist.createdAt) private var playlists: [Playlist]
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("New playlist name", text: $newName)
                            .submitLabel(.done)
                            .onSubmit(create)
                        Button("Create", action: create)
                            .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                if !playlists.isEmpty {
                    Section("Add to") {
                        ForEach(playlists) { playlist in
                            Button {
                                playlist.trackIDs.append(contentsOf: tracks.map(\.id))
                                dismiss()
                            } label: {
                                Label(playlist.name, systemImage: "music.note.list")
                            }
                        }
                    }
                }
            }
            .navigationTitle("Add to Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func create() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        context.insert(Playlist(name: name, trackIDs: tracks.map(\.id)))
        dismiss()
    }
}
