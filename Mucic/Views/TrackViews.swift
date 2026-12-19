import SwiftData
import SwiftUI

struct TrackRow: View {
    let track: Track
    var number: Int?
    @Environment(Player.self) private var player

    var body: some View {
        let isCurrent = player.current?.id == track.id
        HStack(spacing: 12) {
            if let number {
                Text("\(number)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(isCurrent ? Theme.accent : .secondary)
                    .frame(width: 26)
            } else {
                ArtworkView(track: track, size: 46, corner: 6)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .lineLimit(1)
                    .foregroundStyle(isCurrent ? Theme.accent : .primary)
                Text(number == nil ? track.subtitle : track.artistDisplay)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if track.isFavorite {
                Image(systemName: "heart.fill").font(.caption2).foregroundStyle(Theme.accent)
            }
            Text(track.duration.mmss)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }
}

/// Tappable song rows that play the given list starting at the tapped song.
struct TrackListRows: View {
    let tracks: [Track]
    var numbered = false
    @Environment(Player.self) private var player

    var body: some View {
        ForEach(Array(tracks.enumerated()), id: \.offset) { i, track in
            Button {
                Haptics.tap()
                player.play(tracks, startAt: i)
            } label: {
                TrackRow(track: track, number: numbered ? (track.trackNumber > 0 ? track.trackNumber : i + 1) : nil)
            }
            .buttonStyle(.plain)
            .trackActions(track)
        }
    }
}

struct PlayShuffleButtons: View {
    let tracks: [Track]
    @Environment(Player.self) private var player

    var body: some View {
        HStack(spacing: 12) {
            Button {
                player.play(tracks)
            } label: {
                Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity)
            }
            Button {
                player.play(tracks, shuffled: true)
            } label: {
                Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity)
            }
        }
        .font(.headline)
        .buttonStyle(.bordered)
        .controlSize(.large)
        .disabled(tracks.isEmpty)
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }
}

/// A plain screen of songs with Play / Shuffle on top.
struct TrackListScreen: View {
    let title: String
    let tracks: [Track]

    var body: some View {
        List {
            PlayShuffleButtons(tracks: tracks)
            TrackListRows(tracks: tracks)
        }
        .listStyle(.plain)
        .navigationTitle(title)
    }
}

// MARK: Long-press menu and swipe actions for a song

struct TrackActions: ViewModifier {
    let track: Track
    @Environment(Player.self) private var player
    @Environment(\.modelContext) private var context
    @State private var showAddToPlaylist = false
    @State private var showEdit = false
    @State private var confirmDelete = false

    func body(content: Content) -> some View {
        content
            .contextMenu {
                Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext(track) }
                Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { player.addToQueue(track) }
                Button("Add to Playlist…", systemImage: "music.note.list") { showAddToPlaylist = true }
                Divider()
                Button(track.isFavorite ? "Remove from Favorites" : "Add to Favorites",
                       systemImage: track.isFavorite ? "heart.slash" : "heart") {
                    Haptics.select()
                    track.isFavorite.toggle()
                }
                Button("Edit Info", systemImage: "pencil") { showEdit = true }
                Divider()
                Button("Delete from Library", systemImage: "trash", role: .destructive) { confirmDelete = true }
            }
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                Button { player.playNext(track) } label: {
                    Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward")
                }
                .tint(Theme.accent)
                Button { player.addToQueue(track) } label: {
                    Label("Queue", systemImage: "text.line.last.and.arrowtriangle.forward")
                }
                .tint(.indigo)
            }
            .sheet(isPresented: $showAddToPlaylist) {
                AddToPlaylistSheet(tracks: [track])
            }
            .sheet(isPresented: $showEdit) {
                EditTrackSheet(track: track)
            }
            .confirmationDialog("Delete “\(track.title)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete Song", role: .destructive) {
                    LibraryActions.delete([track], context: context, player: player)
                }
            } message: {
                Text("The file is removed from your iPhone. This can't be undone.")
            }
    }
}

extension View {
    func trackActions(_ track: Track) -> some View { modifier(TrackActions(track: track)) }
}
