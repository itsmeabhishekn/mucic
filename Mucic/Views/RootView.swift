import SwiftData
import SwiftUI

struct RootView: View {
    @Environment(Player.self) private var player
    @Environment(LibraryImporter.self) private var importer
    @Environment(TrackActionCenter.self) private var actions
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @State private var showNowPlaying = false
    @State private var showResetNote = MucicApp.libraryWasReset

    var body: some View {
        TabView {
            Tab("Library", systemImage: "music.note.house") {
                LibraryView()
            }
            Tab("Playlists", systemImage: "music.note.list") {
                PlaylistsView()
            }
            Tab("Stats", systemImage: "chart.bar") {
                StatsView()
            }
            Tab("Search", systemImage: "magnifyingglass", role: .search) {
                SearchView()
            }
        }
        .tabViewBottomAccessory {
            MiniPlayer(showNowPlaying: $showNowPlaying)
        }
        .fullScreenCover(isPresented: $showNowPlaying) {
            NowPlayingView()
                .environment(player)
                .environment(importer)
        }
        .task {
            OnlineLookup.resetFailedLyricsLookups(in: context)
            LibraryActions.removeMissing(context: context, player: player)
            player.restore(context: context)
            importer.scanForNewFiles(context: context)
            await AppExpiry.scheduleReminders()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                importer.scanForNewFiles(context: context)
                Task { await AppExpiry.scheduleReminders() }
            } else {
                player.saveState()
            }
        }
        .modifier(TrackActionPresenter(actions: actions))
        .onOpenURL { url in
            importer.importItems([url], into: context)
        }
        .alert("Library started fresh", isPresented: $showResetNote) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("mucic couldn't open its library database, so it started a new one. Your songs are being added back; playlists and play counts from before could not be read. The old database was kept, not deleted.")
        }
        .tint(Theme.accent)
        .background(Theme.background.ignoresSafeArea())
    }
}
