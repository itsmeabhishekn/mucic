import Foundation
import Observation
import SwiftData

/// Fills in missing artwork (Apple's public iTunes Search API) and lyrics
/// (lrclib.net, a free community lyrics database). Only song title, artist,
/// album and length are sent. Can be turned off in Settings.
@MainActor
@Observable
final class OnlineLookup {
    static let shared = OnlineLookup()

    var isBatchRunning = false
    var batchStatus = ""
    var isLyricsBatchRunning = false
    var lyricsBatchStatus = ""
    /// Songs whose lyrics are being looked up right now.
    private(set) var searchingLyrics: Set<UUID> = []
    @ObservationIgnored private var inFlight: Set<UUID> = []

    /// Called when a song starts playing.
    func enrich(_ track: Track) {
        guard AppSettings.shared.onlineLookup, !inFlight.contains(track.id) else { return }
        let needsArt = track.artwork == nil && !track.artworkLookedUp
        let needsLyrics = (track.lyrics ?? "").isEmpty && !track.lyricsLookedUp
        guard needsArt || needsLyrics else { return }
        inFlight.insert(track.id)
        Task {
            if needsArt { await findArtwork(track) }
            if needsLyrics { await findLyrics(track) }
            inFlight.remove(track.id)
        }
    }

    /// Returns true when lyrics were found.
    @discardableResult
    func findLyrics(_ track: Track) async -> Bool {
        let id = track.id
        searchingLyrics.insert(id)
        defer { searchingLyrics.remove(id) }
        let result = await Self.fetchLyrics(title: track.title, artist: track.artist,
                                            album: track.album, duration: track.duration)
        // Offline or a server error: try again another time.
        guard !track.isGone, !result.failed else { return false }
        track.lyricsLookedUp = true
        guard case .found(let text) = result else { return false }
        track.lyrics = text
        track.lyricsOffset = 0  // a timing fix for other lyrics wouldn't fit these
        return true
    }

    /// Fetches lyrics ahead of time (for the next song in the queue).
    func prefetchLyrics(_ track: Track) {
        guard AppSettings.shared.onlineLookup, (track.lyrics ?? "").isEmpty, !track.lyricsLookedUp,
              !inFlight.contains(track.id) else { return }
        inFlight.insert(track.id)
        Task {
            await findLyrics(track)
            inFlight.remove(track.id)
        }
    }

    /// Looks up lyrics for every song without them, one at a time.
    func findAllMissingLyrics(in tracks: [Track]) {
        guard !isLyricsBatchRunning else { return }
        let missing = tracks.filter { ($0.lyrics ?? "").isEmpty }
        guard !missing.isEmpty else { lyricsBatchStatus = "Every song already has lyrics"; return }
        isLyricsBatchRunning = true
        Task {
            var found = 0
            for (i, t) in missing.enumerated() {
                lyricsBatchStatus = "Searching \(i + 1) of \(missing.count)…"
                if await findLyrics(t) { found += 1 }
                try? await Task.sleep(for: .milliseconds(150))
            }
            lyricsBatchStatus = "Found lyrics for \(found) of \(missing.count) songs"
            isLyricsBatchRunning = false
        }
    }

    /// The lyrics search got smarter; give songs that failed before another try.
    static func resetFailedLyricsLookups(in context: ModelContext) {
        let key = "lyricsLookupVersion"
        guard UserDefaults.standard.integer(forKey: key) < 2 else { return }
        let tracks = (try? context.fetch(FetchDescriptor<Track>())) ?? []
        for t in tracks where (t.lyrics ?? "").isEmpty && t.lyricsLookedUp { t.lyricsLookedUp = false }
        UserDefaults.standard.set(2, forKey: key)
    }

    @discardableResult
    func findArtwork(_ track: Track) async -> Bool {
        let result = await Self.fetchArtwork(artist: track.artist, album: track.album, title: track.title)
        guard !track.isGone, !result.failed else { return false }
        track.artworkLookedUp = true
        guard case .found(let data) = result else { return false }
        track.artwork = data
        ArtworkCache.shared.invalidate(track.id)
        return true
    }

    /// Looks up artwork for every song without it, one album at a time.
    func findAllMissingArtwork(in tracks: [Track]) {
        guard !isBatchRunning else { return }
        let missing = tracks.filter { $0.artwork == nil }
        // Songs of one real album share a cover. Songs with no album are
        // looked up one by one, or they would all get the first one's cover.
        let withAlbum = Dictionary(grouping: missing.filter { !$0.album.isEmpty }, by: \.albumKey)
        let albums = Array(withAlbum.values) + missing.filter { $0.album.isEmpty }.map { [$0] }
        guard !albums.isEmpty else { batchStatus = "Every song already has artwork"; return }
        isBatchRunning = true
        Task {
            var found = 0
            for (i, group) in albums.enumerated() {
                batchStatus = "Searching \(i + 1) of \(albums.count)…"
                guard let first = group.first(where: { !$0.isGone }) else { continue }
                let result = await Self.fetchArtwork(artist: first.artist, album: first.album, title: first.title)
                let group = group.filter { !$0.isGone }
                if result.failed { continue }
                if case .found(let data) = result {
                    for t in group {
                        t.artwork = data
                        t.artworkLookedUp = true
                        ArtworkCache.shared.invalidate(t.id)
                    }
                    found += 1
                } else {
                    for t in group { t.artworkLookedUp = true }
                }
            }
            batchStatus = "Found artwork for \(found) of \(albums.count) albums and songs"
            isBatchRunning = false
        }
    }

    // MARK: Network

    private nonisolated static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 15
        c.httpAdditionalHeaders = ["User-Agent": "mucic/0.2 (personal music player)"]
        return URLSession(configuration: c)
    }()

    /// Tries several searches on lrclib.net, from exact to loose, and accepts
    /// a match only if its length is close to the song's. Synced lyrics win.
    nonisolated static func fetchLyrics(title: String, artist: String, album: String, duration: Double) async -> LookupResult<String> {
        struct Hit: Decodable {
            let trackName: String?
            let artistName: String?
            let duration: Double?
            let instrumental: Bool?
            let syncedLyrics: String?
            let plainLyrics: String?
            var synced: String? { syncedLyrics?.isEmpty == false ? syncedLyrics : nil }
            var text: String? { synced ?? (plainLyrics?.isEmpty == false ? plainLyrics : nil) }
        }

        let cleanTitle = LyricsQuery.cleanTitle(title)
        let mainArtist = LyricsQuery.mainArtist(artist)
        guard !cleanTitle.isEmpty else { return .notFound }
        var failed = false

        func fits(_ h: Hit) -> Bool {
            guard h.text != nil else { return false }
            guard duration > 0, let d = h.duration else { return true }
            return abs(d - duration) <= 4
        }
        func best(_ hits: [Hit]) -> String? {
            let ok = hits.filter(fits)
            return (ok.first { $0.synced != nil } ?? ok.first)?.text
        }

        // 1. Exact lookups (original tags, then cleaned-up ones).
        var exactTries: [(String, String, String)] = []
        if !artist.isEmpty { exactTries.append((title, artist, album)) }
        if !mainArtist.isEmpty, (cleanTitle, mainArtist) != (title, artist) {
            exactTries.append((cleanTitle, mainArtist, album))
        }
        for (t, a, al) in exactTries {
            var c = URLComponents(string: "https://lrclib.net/api/get")!
            c.queryItems = [
                URLQueryItem(name: "track_name", value: t),
                URLQueryItem(name: "artist_name", value: a),
                URLQueryItem(name: "album_name", value: al),
                URLQueryItem(name: "duration", value: String(Int(duration.rounded()))),
            ]
            guard let url = c.url else { continue }
            let got = await fetch(url)
            if case .failed = got { failed = true }
            if case .data(let data) = got,
               let hit = try? JSONDecoder().decode(Hit.self, from: data), let text = hit.text {
                return .found(text)
            }
        }

        // 2. Searches, from specific to loose.
        var searches: [[URLQueryItem]] = []
        if !mainArtist.isEmpty {
            searches.append([URLQueryItem(name: "track_name", value: cleanTitle),
                             URLQueryItem(name: "artist_name", value: mainArtist)])
            searches.append([URLQueryItem(name: "q", value: "\(mainArtist) \(cleanTitle)")])
        }
        searches.append([URLQueryItem(name: "q", value: cleanTitle)])
        for items in searches {
            var c = URLComponents(string: "https://lrclib.net/api/search")!
            c.queryItems = items
            guard let url = c.url else { continue }
            let got = await fetch(url)
            if case .failed = got { failed = true }
            if case .data(let data) = got,
               let hits = try? JSONDecoder().decode([Hit].self, from: data), let text = best(hits) {
                return .found(text)
            }
        }
        return failed ? .failed : .notFound
    }

    nonisolated static func fetchArtwork(artist: String, album: String, title: String) async -> LookupResult<Data> {
        struct Response: Decodable {
            struct Item: Decodable { let artworkUrl100: String? }
            let results: [Item]
        }
        let useAlbum = !album.isEmpty
        let term = [artist, useAlbum ? album : title].filter { !$0.isEmpty }.joined(separator: " ")
        guard !term.isEmpty else { return .notFound }
        var c = URLComponents(string: "https://itunes.apple.com/search")!
        c.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "entity", value: useAlbum ? "album" : "song"),
            URLQueryItem(name: "limit", value: "1"),
        ]
        guard let url = c.url else { return .notFound }
        let search = await fetch(url)
        guard case .data(let data) = search else { return search.isFailure ? .failed : .notFound }
        guard let r = try? JSONDecoder().decode(Response.self, from: data),
              let small = r.results.first?.artworkUrl100,
              let big = URL(string: small.replacingOccurrences(of: "100x100bb", with: "800x800bb")) else { return .notFound }
        let image = await fetch(big)
        guard case .data(let bytes) = image else { return image.isFailure ? .failed : .notFound }
        guard let small800 = ImportHelpers.downscale(bytes) else { return .notFound }
        return .found(small800)
    }

    nonisolated static func fetch(_ url: URL) async -> Fetched {
        guard let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse else { return .failed }
        switch http.statusCode {
        case 200: return .data(data)
        case 429, 500...: return .failed
        default: return .missing
        }
    }

    nonisolated static func get(_ url: URL) async -> Data? {
        if case .data(let d) = await fetch(url) { return d }
        return nil
    }
}

/// The answer to one web request.
enum Fetched: Sendable {
    case data(Data)
    /// The server answered, but there was nothing (404 and the like).
    case missing
    /// No answer: offline, a timeout, or a server error. Worth retrying later.
    case failed
    var isFailure: Bool { if case .failed = self { return true }; return false }
}

enum LookupResult<T: Sendable>: Sendable {
    case found(T)
    case notFound
    /// Offline or the server didn't answer: don't remember it as "not found".
    case failed
    var failed: Bool { if case .failed = self { return true }; return false }
}

extension Track {
    /// Deleted from the library (also after the deletion was saved).
    var isGone: Bool { isDeleted || modelContext == nil }
}

/// Turns messy file tags into something a lyrics search can match.
enum LyricsQuery {
    private static let junkWords = [
        "official", "video", "audio", "lyric", "lyrics", "visualizer", "visualiser", "remaster", "remastered",
        "hd", "hq", "4k", "explicit", "clean", "mv", "m/v", "music video", "full song", "radio edit",
    ]

    /// Words that start a version note, as in "Song - Live at Wembley".
    static let versionWords = [
        "live", "remaster", "remix", "acoustic", "radio edit", "edit", "version", "mono", "stereo", "demo",
        "instrumental", "bonus", "single", "extended", "from ", "unplugged", "reprise", "mix", "original",
        "deluxe", "bonus", "19", "20",
    ]

    static func cleanTitle(_ raw: String) -> String {
        var t = raw
        // "01 - Song", "01. Song", "1 Song"
        if let r = t.range(of: #"^\s*\d{1,3}\s*[-._)]?\s+"#, options: .regularExpression) { t.removeSubrange(r) }
        // Bracketed junk: (Official Video), [Lyrics], (feat. X), (Remastered 2011)
        if let re = try? NSRegularExpression(pattern: #"\s*[\(\[\{]([^\)\]\}]*)[\)\]\}]"#) {
            let ns = t as NSString
            var out = t
            for m in re.matches(in: t, range: NSRange(location: 0, length: ns.length)).reversed() {
                let inner = ns.substring(with: m.range(at: 1)).lowercased()
                if inner.hasPrefix("feat") || inner.hasPrefix("ft") || inner.hasPrefix("with ")
                    || junkWords.contains(where: { inner.contains($0) }) || inner.range(of: #"^\d{4}"#, options: .regularExpression) != nil {
                    out = (out as NSString).replacingCharacters(in: m.range, with: "")
                }
            }
            t = out
        }
        // " - Official Video", " feat. X" left outside brackets
        for sep in [" feat. ", " feat ", " ft. ", " ft ", " - official", " | "] {
            if let r = t.range(of: sep, options: .caseInsensitive) { t = String(t[..<r.lowerBound]) }
        }
        // "Title - Remastered 2011" is a version: keep the title.
        // "Artist - Title" is a file name: keep the part after the dash.
        if let r = t.range(of: " - "), t.components(separatedBy: " - ").count == 2 {
            let before = t[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
            let after = t[r.upperBound...].trimmingCharacters(in: .whitespaces)
            let isVersion = versionWords.contains { after.lowercased().hasPrefix($0) }
            if isVersion, !before.isEmpty {
                t = before
            } else if !after.isEmpty {
                t = after
            }
        }
        t = t.replacingOccurrences(of: "_", with: " ")
        return t.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—.")))
    }

    /// "Artist feat. Other", "A & B", "A, B" → "Artist" / "A".
    static func mainArtist(_ raw: String) -> String {
        var a = raw
        for sep in [" feat. ", " feat ", " ft. ", " ft ", " featuring ", " x ", " & ", ", ", "; ", " / ", " and "] {
            if let r = a.range(of: sep, options: .caseInsensitive) { a = String(a[..<r.lowerBound]) }
        }
        return a.trimmingCharacters(in: .whitespaces)
    }
}
