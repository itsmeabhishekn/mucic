import SwiftData
import SwiftUI

/// Adds a Select button to a song list. While selecting, the list shows
/// checkmarks and an action bar: Play Next, Queue, Add to Playlist,
/// Favorite, Delete (and Remove, inside a playlist).
struct TrackSelection<ID: Hashable>: ViewModifier {
    /// Every row in list order, with the selection id each row is tagged with.
    let rows: [(id: ID, track: Track)]
    @Binding var selection: Set<ID>
    @Binding var isSelecting: Bool
    /// Extra action for playlists: remove the selected rows.
    var onRemove: ((Set<ID>) -> Void)?

    @Environment(Player.self) private var player
    @Environment(TrackActionCenter.self) private var actions

    private var selected: [Track] { rows.filter { selection.contains($0.id) }.map(\.track) }

    func body(content: Content) -> some View {
        content
            .environment(\.editMode, .constant(isSelecting ? .active : .inactive))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(isSelecting ? "Done" : "Select") {
                        withAnimation {
                            if isSelecting { finish() } else { isSelecting = true }
                        }
                    }
                    .fontWeight(isSelecting ? .semibold : .regular)
                    .disabled(rows.isEmpty)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if isSelecting { bar.transition(.move(edge: .bottom).combined(with: .opacity)) }
            }
    }

    private var bar: some View {
        let allSelected = !rows.isEmpty && selection.count == rows.count
        let allFavorite = !selected.isEmpty && selected.allSatisfy(\.isFavorite)
        return VStack(spacing: 8) {
            HStack {
                Text(selection.isEmpty ? "Tap songs to select" : "\(selection.count) selected")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button(allSelected ? "Deselect All" : "Select All") {
                    Haptics.select()
                    selection = allSelected ? [] : Set(rows.map(\.id))
                }
                .font(.subheadline)
            }
            HStack(spacing: 0) {
                barButton("Next", "text.line.first.and.arrowtriangle.forward") {
                    player.playNext(selected)
                }
                barButton("Queue", "text.line.last.and.arrowtriangle.forward") {
                    player.addToQueue(selected)
                }
                barButton("Playlist", "music.note.list") {
                    actions.addingToPlaylist = TrackBatch(tracks: selected)
                }
                barButton(allFavorite ? "Unfavorite" : "Favorite", allFavorite ? "heart.slash" : "heart") {
                    for t in selected { t.isFavorite = !allFavorite }
                }
                if let onRemove {
                    barButton("Remove", "minus.circle", role: .destructive) {
                        onRemove(selection)
                    }
                } else {
                    barButton("Delete", "trash", role: .destructive) {
                        actions.deletingMany = TrackBatch(tracks: selected)
                    }
                }
            }
            .disabled(selection.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }

    private func barButton(_ title: String, _ icon: String, role: ButtonRole? = nil,
                           action: @escaping () -> Void) -> some View {
        Button(role: role) {
            Haptics.tap()
            action()
            withAnimation { finish() }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.title3)
                Text(title).font(.caption2)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(role == .destructive ? Color.red : Theme.accent)
        }
        .buttonStyle(.plain)
    }

    private func finish() {
        isSelecting = false
        selection.removeAll()
    }
}

extension View {
    /// Multi-select for a list whose rows are tagged with the song id.
    func trackSelection(_ tracks: [Track], selection: Binding<Set<UUID>>, isSelecting: Binding<Bool>) -> some View {
        modifier(TrackSelection(rows: tracks.map { (id: $0.id, track: $0) }, selection: selection, isSelecting: isSelecting))
    }
}

/// A plain song list (genres, smart playlists, favorites) with Play/Shuffle and multi-select.
struct TrackListScreen: View {
    let title: String
    let tracks: [Track]
    @State private var selection = Set<UUID>()
    @State private var isSelecting = false

    var body: some View {
        List(selection: $selection) {
            PlayShuffleButtons(tracks: tracks)
            TrackListRows(tracks: tracks)
        }
        .listStyle(.plain)
        .themed()
        .navigationTitle(title)
        .trackSelection(tracks, selection: $selection, isSelecting: $isSelecting)
    }
}
