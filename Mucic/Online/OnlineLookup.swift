import Foundation
import Observation

/// Fills in missing artwork (Apple's public iTunes Search API) and lyrics
/// (lrclib.net, a free community lyrics database). Only song title, artist,
/// album and length are sent. Can be turned off in Settings.
@MainActor
@Observable
final class OnlineLookup {
    static let shared = OnlineLookup()

    var isBatchRunning = false
    var batchStatus = ""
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
        track.lyricsLookedUp = true
        guard let text = await Self.fetchLyrics(title: track.title, artist: track.artist,
                                                 album: track.album, duration: track.duration) else { return false }
        track.lyrics = text
        return true
    }

    @discardableResult
    func findArtwork(_ track: Track) async -> Bool {
        track.artworkLookedUp = true
        guard let data = await Self.fetchArtwork(artist: track.artist, album: track.album, title: track.title) else { return false }
        track.artwork = data
        ArtworkCache.shared.invalidate(track.id)
        return true
    }

    /// Looks up artwork for every song without it, one album at a time.
    func findAllMissingArtwork(in tracks: [Track]) {
        guard !isBatchRunning else { return }
        let missing = tracks.filter { $0.artwork == nil }
        let albums = Dictionary(grouping: missing, by: \.albumKey)
        guard !albums.isEmpty else { batchStatus = "Every song already has artwork"; return }
        isBatchRunning = true
        Task {
            var found = 0
            for (i, group) in albums.values.enumerated() {
                batchStatus = "Searching \(i + 1) of \(albums.count)…"
                guard let first = group.first else { continue }
                if let data = await Self.fetchArtwork(artist: first.artist, album: first.album, title: first.title) {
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
            batchStatus = "Found artwork for \(found) of \(albums.count) albums"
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

    nonisolated static func fetchLyrics(title: String, artist: String, album: String, duration: Double) async -> String? {
        guard !title.isEmpty, !artist.isEmpty else { return nil }
        struct Hit: Decodable {
            let syncedLyrics: String?
            let plainLyrics: String?
            var text: String? {
                let s = (syncedLyrics?.isEmpty == false ? syncedLyrics : plainLyrics)
                return s?.isEmpty == false ? s : nil
            }
        }

        var exact = URLComponents(string: "https://lrclib.net/api/get")!
        exact.queryItems = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist),
            URLQueryItem(name: "album_name", value: album),
            URLQueryItem(name: "duration", value: String(Int(duration.rounded()))),
        ]
        if let url = exact.url, let data = await get(url), let hit = try? JSONDecoder().decode(Hit.self, from: data),
           let text = hit.text {
            return text
        }

        var search = URLComponents(string: "https://lrclib.net/api/search")!
        search.queryItems = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist),
        ]
        guard let url = search.url, let data = await get(url),
              let hits = try? JSONDecoder().decode([Hit].self, from: data) else { return nil }
        return hits.lazy.compactMap(\.text).first
    }

    nonisolated static func fetchArtwork(artist: String, album: String, title: String) async -> Data? {
        struct Response: Decodable {
            struct Item: Decodable { let artworkUrl100: String? }
            let results: [Item]
        }
        let useAlbum = !album.isEmpty
        let term = [artist, useAlbum ? album : title].filter { !$0.isEmpty }.joined(separator: " ")
        guard !term.isEmpty else { return nil }
        var c = URLComponents(string: "https://itunes.apple.com/search")!
        c.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "entity", value: useAlbum ? "album" : "song"),
            URLQueryItem(name: "limit", value: "1"),
        ]
        guard let url = c.url, let data = await get(url),
              let r = try? JSONDecoder().decode(Response.self, from: data),
              let small = r.results.first?.artworkUrl100,
              let big = URL(string: small.replacingOccurrences(of: "100x100bb", with: "800x800bb")),
              let image = await get(big) else { return nil }
        return ImportHelpers.downscale(image)
    }

    private nonisolated static func get(_ url: URL) async -> Data? {
        guard let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
        return data
    }
}
