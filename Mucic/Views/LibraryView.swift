import SwiftData
import SwiftUI
import UniformTypeIdentifiers

enum LibrarySection: String, CaseIterable, Identifiable {
    case songs = "Songs", albums = "Albums", artists = "Artists", genres = "Genres"
    var id: String { rawValue }
}

struct LibraryView: View {
    @Environment(LibraryImporter.self) private var importer
    @Environment(\.modelContext) private var context
    @Query(sort: \Track.title) private var tracks: [Track]
    @AppStorage("library.section") private var section: LibrarySection = .songs
    @State private var showPicker = false
    @State private var pickerTypes: [UTType] = [.audio]
    @State private var showSettings = false
    @State private var showWiFi = false
    @State private var selection = Set<UUID>()
    @State private var isSelecting = false
    @State private var duplicateCount = 0
    @State private var showDuplicates = false
    @AppStorage("duplicates.hintDismissedAt") private var dismissedAt = 0
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        NavigationStack {
            Group {
                if tracks.isEmpty {
                    emptyState
                } else {
                    VStack(spacing: 0) {
                        if settings.showGroups {
                            Picker("Section", selection: $section) {
                                ForEach(LibrarySection.allCases) { Text($0.rawValue).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                        }
                        sectionContent
                    }
                }
            }
            .themed()
            .navigationTitle(settings.showGroups ? "mucic" : "Songs")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                }
                if !tracks.isEmpty && (shownSection == .songs || shownSection == .albums) {
                    ToolbarItem(placement: .topBarTrailing) { sortMenu }
                }
                ToolbarItem(placement: .topBarTrailing) { importMenu }
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(isPresented: $showWiFi) { WiFiTransferView() }
            .sheet(isPresented: $showDuplicates) {
                NavigationStack {
                    DuplicatesView()
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") { showDuplicates = false }
                            }
                        }
                }
            }
            .task(id: tracks.count) {
                guard !importer.isImporting else { return }
                duplicateCount = Duplicates.find(tracks).count
                if duplicateCount < dismissedAt { dismissedAt = duplicateCount }
            }
            .onChange(of: importer.isImporting) { _, busy in
                if !busy { duplicateCount = Duplicates.find(tracks).count }
            }
            .onChange(of: showDuplicates) { _, open in
                if !open { duplicateCount = Duplicates.find(tracks).count }
            }
            .fileImporter(isPresented: $showPicker, allowedContentTypes: pickerTypes,
                          allowsMultipleSelection: true) { result in
                if case .success(let urls) = result {
                    importer.importItems(urls, into: context)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if importer.isImporting || importer.lastResult != nil {
                    ImportBanner()
                }
            }
            .animation(.default, value: importer.isImporting)
            .onChange(of: section) { _, _ in
                isSelecting = false
                selection.removeAll()
            }
        }
    }

    /// Songs only, unless Albums & Artists are turned on in Settings.
    private var shownSection: LibrarySection { settings.showGroups ? section : .songs }

    @ViewBuilder private var sectionContent: some View {
        switch shownSection {
        case .songs:
            let sorted = settings.songSort.sort(tracks)
            List(selection: $selection) {
                if AppExpiry.isSoon && !isSelecting {
                    ExpiryHint()
                        .listRowSeparator(.hidden)
                }
                if duplicateCount > dismissedAt && !isSelecting {
                    DuplicatesHint(count: duplicateCount,
                                   onReview: { showDuplicates = true },
                                   onDismiss: { withAnimation { dismissedAt = duplicateCount } })
                        .listRowSeparator(.hidden)
                }
                PlayShuffleButtons(tracks: sorted)
                TrackListRows(tracks: sorted)
                Text("\(tracks.count) songs")
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .listRowSeparator(.hidden)
            }
            .listStyle(.plain)
            .trackSelection(sorted, selection: $selection, isSelecting: $isSelecting)
        case .albums:
            AlbumsGrid(albums: settings.albumSort.sort(Grouping.albums(tracks)))
        case .artists:
            List(Grouping.artists(tracks)) { artist in
                NavigationLink {
                    ArtistDetailView(artist: artist)
                } label: {
                    GroupRow(name: artist.name, count: artist.tracks.count, track: artist.tracks.first, round: true)
                }
            }
            .listStyle(.plain)
        case .genres:
            List(Grouping.genres(tracks)) { genre in
                NavigationLink {
                    TrackListScreen(title: genre.name, tracks: genre.tracks)
                } label: {
                    GroupRow(name: genre.name, count: genre.tracks.count, track: genre.tracks.first, round: false)
                }
            }
            .listStyle(.plain)
        }
    }

    private var sortMenu: some View {
        Menu {
            if shownSection == .songs {
                Picker("Sort songs by", selection: $settings.songSort) {
                    ForEach(SongSort.allCases) { Text($0.label).tag($0) }
                }
            } else {
                Picker("Sort albums by", selection: $settings.albumSort) {
                    ForEach(AlbumSort.allCases) { Text($0.label).tag($0) }
                }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
        }
    }

    private var importMenu: some View {
        Menu {
            Button("Import Songs", systemImage: "music.note") { openPicker([.audio]) }
            Button("Import a Folder", systemImage: "folder") { openPicker([.folder]) }
            Button("Wi-Fi Transfer from Computer", systemImage: "wifi") { showWiFi = true }
        } label: {
            Image(systemName: "plus")
        }
        .disabled(importer.isImporting)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Your library is empty", systemImage: "music.note")
        } description: {
            Text("Import songs or a whole folder from the Files app. They're copied into mucic, so they keep working offline.")
        } actions: {
            Button("Import Songs") { openPicker([.audio]) }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(Theme.onAccent)
            Button("Import a Folder") { openPicker([.folder]) }
            Button("Wi-Fi Transfer from Computer") { showWiFi = true }
        }
    }

    private func openPicker(_ types: [UTType]) {
        pickerTypes = types
        showPicker = true
    }
}

struct ImportBanner: View {
    @Environment(LibraryImporter.self) private var importer

    var body: some View {
        HStack(spacing: 10) {
            if importer.isImporting {
                ProgressView()
                Text(importer.status)
            } else if let result = importer.lastResult {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                Text(result)
            }
        }
        .font(.subheadline)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .padding(.bottom, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

struct GroupRow: View {
    let name: String
    let count: Int
    let track: Track?
    let round: Bool

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(track: track, size: 52, corner: round ? 26 : 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).lineLimit(1)
                Text("\(count) song\(count == 1 ? "" : "s")")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: Albums

struct AlbumsGrid: View {
    let albums: [AlbumGroup]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)],
                      spacing: 20) {
                ForEach(albums) { album in
                    NavigationLink {
                        AlbumDetailView(album: album)
                    } label: {
                        AlbumCell(album: album)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
        }
    }
}

struct AlbumCell: View {
    let album: AlbumGroup

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ArtworkView(track: album.tracks.first, size: nil, corner: 10)
            Text(album.title).font(.subheadline.weight(.medium)).lineLimit(1)
            Text(album.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

struct AlbumDetailView: View {
    let album: AlbumGroup
    @State private var selection = Set<UUID>()
    @State private var isSelecting = false

    var body: some View {
        List(selection: $selection) {
            VStack(spacing: 10) {
                ArtworkView(track: album.tracks.first, size: 240, corner: 14)
                    .shadow(color: .black.opacity(0.4), radius: 20, y: 10)
                Text(album.title).font(.title2.bold()).multilineTextAlignment(.center)
                Text(album.artist).font(.title3).foregroundStyle(Theme.accent)
                Text(details).font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            PlayShuffleButtons(tracks: album.tracks)
            TrackListRows(tracks: album.tracks, numbered: true)
        }
        .listStyle(.plain)
        .themed()
        .navigationBarTitleDisplayMode(.inline)
        .trackSelection(album.tracks, selection: $selection, isSelecting: $isSelecting)
    }

    private var details: String {
        let total = album.tracks.reduce(0) { $0 + $1.duration }
        var parts: [String] = []
        if album.year > 0 { parts.append(String(album.year)) }
        parts.append("\(album.tracks.count) songs")
        parts.append("\(Int(total / 60)) min")
        return parts.joined(separator: " · ")
    }
}

// MARK: Artists

struct ArtistDetailView: View {
    let artist: NamedGroup
    @State private var selection = Set<UUID>()
    @State private var isSelecting = false

    var body: some View {
        let albums = Grouping.albums(artist.tracks)
        List(selection: $selection) {
            PlayShuffleButtons(tracks: artist.tracks)
            if albums.count > 0 {
                Section("Albums") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 14) {
                            ForEach(albums) { album in
                                NavigationLink {
                                    AlbumDetailView(album: album)
                                } label: {
                                    AlbumCell(album: album).frame(width: 140)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .listRowSeparator(.hidden)
                }
            }
            Section("Songs") {
                TrackListRows(tracks: artist.tracks)
            }
        }
        .listStyle(.plain)
        .themed()
        .navigationTitle(artist.name)
        .trackSelection(artist.tracks, selection: $selection, isSelecting: $isSelecting)
    }
}
