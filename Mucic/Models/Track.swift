import Foundation
import SwiftData

/// One song in the library. The audio file itself is copied into
/// Documents/Music so it survives re-installs and re-signing.
@Model
final class Track {
    @Attribute(.unique) var id: UUID
    var title: String
    var artist: String
    var album: String
    var albumArtist: String
    var genre: String
    var trackNumber: Int
    var discNumber: Int
    var year: Int
    var duration: Double
    /// File name inside `LibraryStore.musicFolder`.
    var fileName: String
    /// Name of the file when it was imported, used to skip duplicates.
    var originalName: String
    var fileSize: Int64
    @Attribute(.externalStorage) var artwork: Data?
    var dateAdded: Date
    var playCount: Int
    var lastPlayed: Date?
    var isFavorite: Bool
    // Added in round 2. Default values let SwiftData upgrade existing libraries.
    var lyrics: String? = nil
    var lyricsLookedUp: Bool = false
    var artworkLookedUp: Bool = false
    var listenedSeconds: Double = 0
    // Added in round 3: measured loudness in dB, for volume normalization.
    var loudness: Double? = nil
    // Added in round 4: seconds to move synced lyrics by (+ = later), set in
    // the lyrics sync controls when they run early or late.
    var lyricsOffset: Double = 0

    init(id: UUID, fileName: String, originalName: String, fileSize: Int64, meta: TrackMetadata) {
        self.id = id
        self.title = meta.title
        self.artist = meta.artist
        self.album = meta.album
        self.albumArtist = meta.albumArtist
        self.genre = meta.genre
        self.trackNumber = meta.trackNumber
        self.discNumber = meta.discNumber
        self.year = meta.year
        self.duration = meta.duration
        self.fileName = fileName
        self.originalName = originalName
        self.fileSize = fileSize
        self.artwork = meta.artwork
        self.dateAdded = Date()
        self.playCount = 0
        self.lastPlayed = nil
        self.isFavorite = false
        self.lyrics = meta.lyrics
    }

    var fileURL: URL { LibraryStore.musicFolder.appending(path: fileName) }

    var artistDisplay: String { artist.isEmpty ? "Unknown Artist" : artist }
    var albumDisplay: String { album.isEmpty ? "Unknown Album" : album }
    var albumArtistDisplay: String { albumArtist.isEmpty ? artistDisplay : albumArtist }
    var genreDisplay: String { genre.isEmpty ? "Unknown Genre" : genre }
    var albumKey: String { "\(albumArtistDisplay.lowercased())|\(albumDisplay.lowercased())" }
    var subtitle: String { album.isEmpty ? artistDisplay : "\(artistDisplay) · \(album)" }
}

/// Values read from a file's tags before it becomes a `Track`.
struct TrackMetadata: Sendable {
    var title: String
    var artist = ""
    var album = ""
    var albumArtist = ""
    var genre = ""
    var trackNumber = 0
    var discNumber = 0
    var year = 0
    var duration: Double = 0
    var artwork: Data?
    var lyrics: String?
}

/// One listen (counted after 30 seconds, or half the song).
@Model
final class PlayEvent {
    var date: Date
    var trackID: UUID
    var title: String
    var artist: String

    init(track: Track) {
        date = Date()
        trackID = track.id
        title = track.title
        artist = track.artistDisplay
    }
}

enum LibraryStore {
    static var musicFolder: URL {
        URL.documentsDirectory.appending(path: "Music", directoryHint: .isDirectory)
    }

    static func prepare() {
        try? FileManager.default.createDirectory(at: musicFolder, withIntermediateDirectories: true)
    }
}
