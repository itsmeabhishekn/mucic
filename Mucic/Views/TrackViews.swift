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
    @Environment(\.editMode) private var editMode

    var body: some View {
        let selecting = editMode?.wrappedValue.isEditing == true
        ForEach(Array(tracks.enumerated()), id: \.element.id) { i, track in
            let row = TrackRow(track: track, number: numbered ? (track.trackNumber > 0 ? track.trackNumber : i + 1) : nil)
            if selecting {
                row
            } else {
                Button {
                    Haptics.tap()
                    player.play(tracks, startAt: i)
                } label: {
                    row
                }
                .buttonStyle(.plain)
                .trackActions(track)
            }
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

// MARK: Long-press menu and swipe actions for a song

struct TrackBatch: Identifiable {
    let id = UUID()
    let tracks: [Track]
}

/// One shared place for the song popups (edit, add to playlist, delete),
/// instead of every row in a long list carrying its own.
@MainActor
@Observable
final class TrackActionCenter {
    var editing: Track?
    var addingToPlaylist: TrackBatch?
    var deleting: Track?
    var deletingMany: TrackBatch?
}

struct TrackActions: ViewModifier {
    let track: Track
    @Environment(Player.self) private var player
    @Environment(TrackActionCenter.self) private var actions

    func body(content: Content) -> some View {
        content
            .contextMenu {
                Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext(track) }
                Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { player.addToQueue(track) }
                Button("Add to Playlist…", systemImage: "music.note.list") {
                    actions.addingToPlaylist = TrackBatch(tracks: [track])
                }
                Divider()
                Button(track.isFavorite ? "Remove from Favorites" : "Add to Favorites",
                       systemImage: track.isFavorite ? "heart.slash" : "heart") {
                    Haptics.select()
                    track.isFavorite.toggle()
                }
                Button("Edit Info", systemImage: "pencil") { actions.editing = track }
                Divider()
                Button("Delete from Library", systemImage: "trash", role: .destructive) { actions.deleting = track }
            }
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                Button { Haptics.tap(); player.playNext(track) } label: {
                    Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward")
                }
                .tint(Theme.accent)
                Button { Haptics.tap(); player.addToQueue(track) } label: {
                    Label("Queue", systemImage: "text.line.last.and.arrowtriangle.forward")
                }
                .tint(.indigo)
            }
    }
}

/// Hosts the shared song popups. Attached once, at the root.
struct TrackActionPresenter: ViewModifier {
    @Environment(Player.self) private var player
    @Environment(\.modelContext) private var context
    @Bindable var actions: TrackActionCenter

    func body(content: Content) -> some View {
        content
            .sheet(item: $actions.editing) { track in
                EditTrackSheet(track: track)
            }
            .sheet(item: $actions.addingToPlaylist) { batch in
                AddToPlaylistSheet(tracks: batch.tracks)
            }
            .confirmationDialog(
                "Delete “\(actions.deleting?.title ?? "")”?",
                isPresented: Binding(get: { actions.deleting != nil }, set: { if !$0 { actions.deleting = nil } }),
                titleVisibility: .visible,
                presenting: actions.deleting
            ) { track in
                Button("Delete Song", role: .destructive) {
                    LibraryActions.delete([track], context: context, player: player)
                    actions.deleting = nil
                }
            } message: { _ in
                Text("The file is removed from your iPhone. This can't be undone.")
            }
            .confirmationDialog(
                "Delete \(actions.deletingMany?.tracks.count ?? 0) songs?",
                isPresented: Binding(get: { actions.deletingMany != nil }, set: { if !$0 { actions.deletingMany = nil } }),
                titleVisibility: .visible,
                presenting: actions.deletingMany
            ) { batch in
                Button("Delete \(batch.tracks.count) Songs", role: .destructive) {
                    LibraryActions.delete(batch.tracks, context: context, player: player)
                    actions.deletingMany = nil
                }
            } message: { _ in
                Text("The files are removed from your iPhone. This can't be undone.")
            }
    }
}

extension View {
    func trackActions(_ track: Track) -> some View { modifier(TrackActions(track: track)) }
}
