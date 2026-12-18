import SwiftData
import SwiftUI

@main
struct MucicApp: App {
    let container: ModelContainer
    @State private var player = Player()
    @State private var importer = LibraryImporter()

    init() {
        LibraryStore.prepare()
        do {
            container = try ModelContainer(for: Track.self, Playlist.self)
        } catch {
            fatalError("Could not open the library database: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(player)
                .environment(importer)
                .tint(Theme.accent)
                .preferredColorScheme(.dark)
        }
        .modelContainer(container)
    }
}
