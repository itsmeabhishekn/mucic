import SwiftData
import SwiftUI

@main
struct MucicApp: App {
    let container: ModelContainer
    @State private var player = Player()
    @State private var importer = LibraryImporter()
    @State private var actions = TrackActionCenter()

    init() {
        LibraryStore.prepare()
        container = Self.makeContainer()
    }

    /// Set when the library had to be started fresh at this launch.
    static var libraryWasReset = false

    /// Opens the library database. If it can't be opened, it tries again once
    /// (a locked or briefly full phone can cause that). If it still fails, the
    /// old database is moved aside, not deleted, and a fresh one is started;
    /// the songs are still in the Music folder and are added back on launch.
    private static func makeContainer() -> ModelContainer {
        let schema = Schema([Track.self, Playlist.self, PlayEvent.self])
        let config = ModelConfiguration(schema: schema)
        if let c = try? ModelContainer(for: schema, configurations: config) { return c }
        Thread.sleep(forTimeInterval: 0.5)
        if let c = try? ModelContainer(for: schema, configurations: config) { return c }

        let store = config.url
        let stamp = Int(Date().timeIntervalSince1970)
        for suffix in ["", "-shm", "-wal"] {
            let from = URL(fileURLWithPath: store.path + suffix)
            let to = URL(fileURLWithPath: store.path + ".broken-\(stamp)" + suffix)
            try? FileManager.default.moveItem(at: from, to: to)
        }
        libraryWasReset = true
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
                .environment(actions)
                .tint(Theme.accent)
                .preferredColorScheme(.dark)
        }
        .modelContainer(container)
    }
}
