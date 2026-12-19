import PhotosUI
import SwiftData
import SwiftUI

/// Edit a song's title, artist, album, artwork and lyrics.
struct EditTrackSheet: View {
    @Bindable var track: Track
    @Environment(\.dismiss) private var dismiss
    @State private var photo: PhotosPickerItem?
    @State private var searchingArt = false
    @State private var searchingLyrics = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 16) {
                        ArtworkView(track: track, size: 96, corner: 12)
                        VStack(alignment: .leading, spacing: 10) {
                            PhotosPicker(selection: $photo, matching: .images) {
                                Label("Choose Photo", systemImage: "photo")
                            }
                            Button {
                                searchingArt = true
                                Task {
                                    await OnlineLookup.shared.findArtwork(track)
                                    searchingArt = false
                                }
                            } label: {
                                Label(searchingArt ? "Searching…" : "Find Online", systemImage: "magnifyingglass")
                            }
                            .disabled(searchingArt)
                            if track.artwork != nil {
                                Button("Remove", systemImage: "trash", role: .destructive) {
                                    track.artwork = nil
                                    ArtworkCache.shared.invalidate(track.id)
                                }
                            }
                        }
                        .buttonStyle(.borderless)
                        .font(.subheadline)
                    }
                }

                Section("Song") {
                    field("Title", $track.title)
                    field("Artist", $track.artist)
                    field("Album", $track.album)
                    field("Album artist", $track.albumArtist)
                    field("Genre", $track.genre)
                    numberField("Track number", $track.trackNumber)
                    numberField("Disc number", $track.discNumber)
                    numberField("Year", $track.year)
                }

                Section {
                    TextEditor(text: Binding(
                        get: { track.lyrics ?? "" },
                        set: { track.lyrics = $0.isEmpty ? nil : $0 }
                    ))
                    .frame(minHeight: 160)
                    .font(.callout)
                    Button {
                        searchingLyrics = true
                        Task {
                            await OnlineLookup.shared.findLyrics(track)
                            searchingLyrics = false
                        }
                    } label: {
                        Label(searchingLyrics ? "Searching…" : "Find Lyrics Online", systemImage: "magnifyingglass")
                    }
                    .disabled(searchingLyrics)
                    if track.lyricsOffset != 0 {
                        HStack {
                            LabeledContent("Timing fix", value: "\(SyncedLyrics.format(track.lyricsOffset)) · \(SyncedLyrics.meaning(track.lyricsOffset))")
                            Button("Reset") { track.lyricsOffset = 0 }
                                .buttonStyle(.borderless)
                        }
                    }
                } header: {
                    Text("Lyrics")
                } footer: {
                    Text("Plain text, or synced LRC lines like [01:23.45] Hello. If synced lyrics run early or late, tap Sync above the lyrics in Now Playing.")
                }

                Section("File") {
                    LabeledContent("Original name", value: track.originalName)
                    LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: track.fileSize, countStyle: .file))
                    LabeledContent("Plays", value: "\(track.playCount)")
                }
            }
            .themed()
            .navigationTitle("Edit Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onDisappear {
                // Title or artist edits show on the lock screen right away.
                if !track.isDeleted { NotificationCenter.default.post(name: .songInfoChanged, object: track.id) }
            }
            .onChange(of: photo) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let small = ImportHelpers.downscale(data) {
                        track.artwork = small
                        ArtworkCache.shared.invalidate(track.id)
                    }
                    photo = nil
                }
            }
        }
    }

    private func field(_ label: String, _ text: Binding<String>) -> some View {
        LabeledContent(label) {
            TextField(label, text: text).multilineTextAlignment(.trailing)
        }
    }

    private func numberField(_ label: String, _ value: Binding<Int>) -> some View {
        LabeledContent(label) {
            TextField(label, value: value, format: .number.grouping(.never))
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
        }
    }
}
