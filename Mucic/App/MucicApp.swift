import SwiftData
import SwiftUI

@main
struct MucicApp: App {
    let container: ModelContainer
    @State private var player = Player()
    @State private var importer = LibraryImporter()

    init() {
        LibraryStore.prepare()
        container = Self.makeContainer()
    }

    /// Opens the library database. If it can't be opened (e.g. a failed upgrade),
    /// it starts a fresh one; the songs are still in the Music folder and are
    /// re-added by "Check for new files", which runs on launch.
    private static func makeContainer() -> ModelContainer {
        let schema = Schema([Track.self, Playlist.self, PlayEvent.self])
        let config = ModelConfiguration(schema: schema)
        if let c = try? ModelContainer(for: schema, configurations: config) { return c }
        let store = config.url
        for suffix in ["", "-shm", "-wal"] {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: store.path + suffix))
        }
        do {
            return try ModelContainer(for: schema, configurations: config)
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
