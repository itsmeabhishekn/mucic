import SwiftData
import SwiftUI

struct PlaylistsView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Playlist.createdAt) private var playlists: [Playlist]
    @Query(filter: #Predicate<Track> { $0.isFavorite == true }) private var favorites: [Track]
    @Query private var allTracks: [Track]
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
                Section("Smart playlists") {
                    ForEach(SmartPlaylist.allCases) { smart in
                        let list = smart.tracks(from: allTracks)
                        NavigationLink {
                            TrackListScreen(title: smart.title, tracks: list)
                        } label: {
                            PlaylistLabel(name: smart.title, count: list.count, icon: smart.icon)
                        }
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
            .themed()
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

enum SmartPlaylist: String, CaseIterable, Identifiable {
    case recentlyAdded, mostPlayed, recentlyPlayed, neverPlayed
    var id: String { rawValue }

    var title: String {
        switch self {
        case .recentlyAdded: "Recently Added"
        case .mostPlayed: "Most Played"
        case .recentlyPlayed: "Recently Played"
        case .neverPlayed: "Never Played"
        }
    }

    var icon: String {
        switch self {
        case .recentlyAdded: "clock.badge.plus"
        case .mostPlayed: "flame"
        case .recentlyPlayed: "clock.arrow.circlepath"
        case .neverPlayed: "sparkles"
        }
    }

    func tracks(from all: [Track]) -> [Track] {
        switch self {
        case .recentlyAdded:
            let cutoff = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()
            return Array(all.filter { $0.dateAdded >= cutoff }.sorted { $0.dateAdded > $1.dateAdded }.prefix(100))
        case .mostPlayed:
            return Array(all.filter { $0.playCount > 0 }.sorted { $0.playCount > $1.playCount }.prefix(50))
        case .recentlyPlayed:
            return Array(all.filter { $0.lastPlayed != nil }
                .sorted { ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast) }.prefix(50))
        case .neverPlayed:
            return all.filter { $0.playCount == 0 }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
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
        .themed()
        .navigationTitle("Favorites")
    }
}

struct PlaylistDetailView: View {
    @Bindable var playlist: Playlist
    @Query private var allTracks: [Track]
    @Environment(Player.self) private var player
    @State private var selection = Set<Int>()
    @State private var isSelecting = false

    private var tracks: [Track] {
        let byID = Dictionary(allTracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return playlist.trackIDs.compactMap { byID[$0] }
    }

    var body: some View {
        let tracks = self.tracks
        List(selection: $selection) {
            PlayShuffleButtons(tracks: tracks)
            if tracks.isEmpty {
                Text("Long-press any song and choose Add to Playlist.")
                    .foregroundStyle(.secondary)
                    .listRowSeparator(.hidden)
            }
            ForEach(Array(tracks.enumerated()), id: \.offset) { i, track in
                if isSelecting {
                    TrackRow(track: track)
                } else {
                    Button {
                        Haptics.tap()
                        player.play(tracks, startAt: i)
                    } label: {
                        TrackRow(track: track)
                    }
                    .buttonStyle(.plain)
                    .trackActions(track)
                }
            }
            .onMove { pruneMissing(); playlist.trackIDs.move(fromOffsets: $0, toOffset: $1) }
            .onDelete { pruneMissing(); playlist.trackIDs.remove(atOffsets: $0) }
        }
        .listStyle(.plain)
        .themed()
        .navigationTitle($playlist.name)
        .navigationBarTitleDisplayMode(.inline)
        .modifier(TrackSelection(
            rows: tracks.enumerated().map { (id: $0.offset, track: $0.element) },
            selection: $selection,
            isSelecting: $isSelecting,
            onRemove: { offsets in
                pruneMissing()
                playlist.trackIDs.remove(atOffsets: IndexSet(offsets))
            }
        ))
        .onAppear { pruneMissing() }
        .onChange(of: allTracks.count) { _, _ in pruneMissing() }
    }

    /// Drops songs that were deleted from the library, so row positions
    /// match `trackIDs` before any edit uses them.
    private func pruneMissing() {
        let ids = Set(allTracks.map(\.id))
        if playlist.trackIDs.contains(where: { !ids.contains($0) }) {
            playlist.trackIDs.removeAll { !ids.contains($0) }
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
            .themed()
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
