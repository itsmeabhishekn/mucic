import Foundation
import Observation
import SwiftData

// MARK: - Duplicates

/// A set of songs that look like the same recording. The best copy is first.
struct DuplicateGroup: Identifiable {
    let id: String
    let tracks: [Track]
}

@MainActor
enum Duplicates {
    private static let ignoredKey = "duplicates.ignored"

    /// Groups that the user said are not duplicates.
    static var ignored: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: ignoredKey) ?? [])
    }

    static func ignore(_ group: DuplicateGroup) {
        var all = ignored
        all.insert(group.id)
        UserDefaults.standard.set(Array(all), forKey: ignoredKey)
    }

    /// Same title (after tidying), compatible artist and a length within 3 seconds.
    static func find(_ tracks: [Track]) -> [DuplicateGroup] {
        let skip = ignored
        var byTitle: [String: [(Track, String)]] = [:]
        for t in tracks {
            let clean = TagCleaner.tidy(title: t.title, artist: t.artist)
            let key = fold(clean.title)
            guard !key.isEmpty else { continue }
            byTitle[key, default: []].append((t, fold(LyricsQuery.mainArtist(clean.artist))))
        }

        var groups: [DuplicateGroup] = []
        for (_, same) in byTitle where same.count > 1 {
            var clusters: [[(Track, String)]] = []
            for item in same.sorted(by: { $0.0.duration < $1.0.duration }) {
                if let i = clusters.firstIndex(where: { fits(item, $0) }) {
                    clusters[i].append(item)
                } else {
                    clusters.append([item])
                }
            }
            for c in clusters where c.count > 1 {
                let ranked = c.map(\.0).sorted { score($0) > score($1) }
                let id = ranked.map(\.id.uuidString).sorted().joined(separator: ",")
                if !skip.contains(id) { groups.append(DuplicateGroup(id: id, tracks: ranked)) }
            }
        }
        return groups.sorted {
            $0.tracks[0].title.localizedStandardCompare($1.tracks[0].title) == .orderedAscending
        }
    }

    /// A song joins a group only if it matches every song already in it, so
    /// a song with no artist can't pull "Intro" by X and "Intro" by Y together.
    /// Songs of unknown length never count as copies.
    private static func fits(_ item: (Track, String), _ cluster: [(Track, String)]) -> Bool {
        cluster.allSatisfy { other in
            let artistsOK = item.1.isEmpty || other.1.isEmpty || item.1 == other.1
            let da = item.0.duration, db = other.0.duration
            return artistsOK && da > 0 && db > 0 && abs(da - db) <= 3
        }
    }

    /// Lower case, no accents, letters and digits only.
    nonisolated static func fold(_ s: String) -> String {
        let f = s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return String(f.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    static func kbps(_ t: Track) -> Int {
        guard t.duration > 0, t.fileSize > 0 else { return 0 }
        return Int(Double(t.fileSize) * 8 / 1000 / t.duration)
    }

    /// Better sound first, then the copy with the most complete info.
    static func score(_ t: Track) -> Double {
        var s = Double(min(kbps(t), 1500))
        if t.artwork != nil { s += 40 }
        if !(t.lyrics ?? "").isEmpty { s += 20 }
        if !t.album.isEmpty { s += 20 }
        if !t.artist.isEmpty { s += 20 }
        if TagCleaner.tidy(title: t.title, artist: t.artist).title == t.title { s += 10 }
        s += Double(min(t.playCount, 50))
        return s
    }

    /// Keeps one copy, moves plays, favourites, playlists and missing info
    /// over to it, then deletes the other copies and their files.
    static func merge(keep: Track, remove: [Track], context: ModelContext, player: Player) {
        let gone = Set(remove.map(\.id))
        guard !gone.isEmpty, !gone.contains(keep.id) else { return }
        for t in remove {
            keep.playCount += t.playCount
            keep.listenedSeconds += t.listenedSeconds
            keep.isFavorite = keep.isFavorite || t.isFavorite
            if let d = t.lastPlayed, d > (keep.lastPlayed ?? .distantPast) { keep.lastPlayed = d }
            if t.dateAdded < keep.dateAdded { keep.dateAdded = t.dateAdded }
            if (keep.lyrics ?? "").isEmpty, let l = t.lyrics, !l.isEmpty {
                keep.lyrics = l
                keep.lyricsOffset = t.lyricsOffset
            }
            if keep.artwork == nil, let a = t.artwork {
                keep.artwork = a
                ArtworkCache.shared.invalidate(keep.id)
            }
            if keep.artist.isEmpty { keep.artist = t.artist }
            if keep.album.isEmpty { keep.album = t.album }
            if keep.albumArtist.isEmpty { keep.albumArtist = t.albumArtist }
            if keep.genre.isEmpty { keep.genre = t.genre }
            if keep.year == 0 { keep.year = t.year }
            if keep.trackNumber == 0 { keep.trackNumber = t.trackNumber }
            if keep.discNumber == 0 { keep.discNumber = t.discNumber }
        }

        let playlists = (try? context.fetch(FetchDescriptor<Playlist>())) ?? []
        for p in playlists where p.trackIDs.contains(where: { gone.contains($0) }) {
            if p.trackIDs.contains(keep.id) {
                // The kept copy is already there (maybe on purpose more than
                // once): just drop the extra copies.
                p.trackIDs.removeAll { gone.contains($0) }
            } else {
                // Only extra copies are there: the first one becomes the kept
                // song (repeats included), the other copies go.
                let first = p.trackIDs.first { gone.contains($0) }
                p.trackIDs = p.trackIDs.compactMap { id in
                    guard gone.contains(id) else { return id }
                    return id == first ? keep.id : nil
                }
            }
        }

        let events = (try? context.fetch(FetchDescriptor<PlayEvent>())) ?? []
        for e in events where gone.contains(e.trackID) { e.trackID = keep.id }

        LibraryActions.delete(remove, context: context, player: player)
    }
}

// MARK: - Tidying song info

/// Proposed song info. Starts as a copy of the song's current info.
struct TagProposal: Equatable {
    var title: String
    var artist: String
    var album: String
    var albumArtist: String
    var genre: String
    var year: Int
    var trackNumber: Int
    var discNumber: Int
    var artworkURL: URL?

    init(_ t: Track) {
        title = t.title
        artist = t.artist
        album = t.album
        albumArtist = t.albumArtist
        genre = t.genre
        year = t.year
        trackNumber = t.trackNumber
        discNumber = t.discNumber
    }
}

struct TagChange: Identifiable {
    let label: String
    let old: String
    let new: String
    var id: String { label }
}

/// A suggested change for one song.
struct TagFix: Identifiable {
    let track: Track
    var proposal: TagProposal
    var online = false
    var accepted = true
    var id: UUID { track.id }

    var changes: [TagChange] {
        let t = track, p = proposal
        var out: [TagChange] = []
        func text(_ label: String, _ old: String, _ new: String) {
            if old != new { out.append(TagChange(label: label, old: old.isEmpty ? "—" : old, new: new.isEmpty ? "—" : new)) }
        }
        func number(_ label: String, _ old: Int, _ new: Int) {
            if old != new { out.append(TagChange(label: label, old: old == 0 ? "—" : "\(old)", new: new == 0 ? "—" : "\(new)")) }
        }
        text("Title", t.title, p.title)
        text("Artist", t.artist, p.artist)
        text("Album", t.album, p.album)
        text("Album artist", t.albumArtist, p.albumArtist)
        text("Genre", t.genre, p.genre)
        number("Year", t.year, p.year)
        number("Track", t.trackNumber, p.trackNumber)
        number("Disc", t.discNumber, p.discNumber)
        if t.artwork == nil, p.artworkURL != nil { out.append(TagChange(label: "Artwork", old: "none", new: "add cover")) }
        return out
    }

    var hasChanges: Bool { !changes.isEmpty }
}

/// Offline clean-up rules for messy titles, artists and albums.
enum TagCleaner {
    private static let junkWords: Set<String> = [
        "official", "video", "audio", "lyric", "lyrics", "visualizer", "visualiser", "hd", "hq", "4k",
        "mv", "m/v", "kbps", "320kbps", "256kbps", "192kbps", "128kbps", "mp3", "download", "copy",
    ]
    /// A "Song - Live" title is a version, not "Artist - Song".
    private static let versionWords = [
        "live", "remaster", "remix", "acoustic", "radio edit", "edit", "version", "mono", "stereo", "demo",
        "instrumental", "bonus", "single", "extended", "from ", "feat", "ft.", "unplugged", "reprise", "mix",
    ]
    private static let placeholders: Set<String> = [
        // Not "various": that is a real album artist for compilations.
        "unknown", "unknown artist", "unknown album", "<unknown>", "artist", "album", "track", "untitled",
    ]

    /// Cleans one title, and splits "Artist - Title" when the artist is missing.
    static func tidy(title raw: String, artist rawArtist: String) -> (title: String, artist: String, trackNumber: Int) {
        var title = raw.replacingOccurrences(of: "_", with: " ")
        var artist = tidyArtist(rawArtist)
        var number = 0

        title = removeWebsites(title)
        title = removeJunkBrackets(title)

        // "01 - Song", "1. Song", "03) Song", "01 Song"
        if let re = numberedRegex,
           let m = re.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)) {
            let rest = String(title[Range(m.range, in: title)!.upperBound...])
            if rest.rangeOfCharacter(from: .letters) != nil {
                let digits = [1, 2].compactMap { Range(m.range(at: $0), in: title) }.first.map { String(title[$0]) }
                number = Int(digits ?? "") ?? 0
                title = rest
            }
        }

        // "Artist - Title" or "Title - Artist"
        if let r = title.range(of: " - ") {
            let left = String(title[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
            let right = String(title[r.upperBound...]).trimmingCharacters(in: .whitespaces)
            let a = Duplicates.fold(artist), main = Duplicates.fold(LyricsQuery.mainArtist(artist))
            let l = Duplicates.fold(left), rr = Duplicates.fold(right)
            if !l.isEmpty, !rr.isEmpty {
                if !a.isEmpty, l == a || l == main {
                    title = right
                } else if !a.isEmpty, rr == a || rr == main {
                    title = left
                } else if artist.isEmpty, left.count <= 60,
                          !versionWords.contains(where: { right.lowercased().hasPrefix($0) }) {
                    artist = left
                    title = right
                }
            }
        }

        // "Song - Copy", "Song - Copy 2", "Song copy 2". A plain "Carbon Copy" is a real title.
        title = title.replacingOccurrences(of: #"(?i)(\s+-\s+copy(\s*\(?\d+\)?)?|\s+copy\s*\(?\d+\)?)$"#,
                                           with: "", options: .regularExpression)
        title = collapse(title)
        title = fixCase(title)
        if title.isEmpty { title = collapse(raw) }
        return (title, artist, number)
    }

    static func tidyArtist(_ raw: String) -> String {
        var a = collapse(raw.replacingOccurrences(of: "_", with: " "))
        if a.hasSuffix(" - Topic") { a = String(a.dropLast(8)) }
        if a.count > 4, a.hasSuffix("VEVO") { a = String(a.dropLast(4)) }
        a = collapse(removeWebsites(a))
        return placeholders.contains(a.lowercased()) ? "" : a
    }

    static func tidyAlbum(_ raw: String) -> String {
        let a = collapse(removeJunkBrackets(removeWebsites(raw.replacingOccurrences(of: "_", with: " "))))
        return placeholders.contains(a.lowercased()) ? "" : a
    }

    /// Suggestions for the whole library: tidy each song, then make the
    /// songs of one album share an album artist so they group together.
    static func suggestions(for tracks: [Track]) -> [TagFix] {
        var proposals: [UUID: TagProposal] = [:]
        for t in tracks {
            var p = TagProposal(t)
            let clean = tidy(title: t.title, artist: t.artist)
            p.title = clean.title
            p.artist = clean.artist
            if p.trackNumber == 0 { p.trackNumber = clean.trackNumber }
            p.album = tidyAlbum(t.album)
            p.albumArtist = tidyArtist(t.albumArtist)
            p.genre = collapse(t.genre)
            proposals[t.id] = p
        }

        // "A", "A feat. B" and "A & C" on the same album end up as three
        // albums. Give them one album artist.
        let byAlbum = Dictionary(grouping: tracks.filter { !(proposals[$0.id]?.album.isEmpty ?? true) }) {
            Duplicates.fold(proposals[$0.id]!.album)
        }
        for (_, songs) in byAlbum where songs.count > 1 {
            func shown(_ t: Track) -> String {
                let p = proposals[t.id]!
                return p.albumArtist.isEmpty ? p.artist : p.albumArtist
            }
            let clusters = Dictionary(grouping: songs) { Duplicates.fold(LyricsQuery.mainArtist(shown($0))) }
            for (key, cluster) in clusters where !key.isEmpty && cluster.count > 1 {
                let names = cluster.map(shown)
                guard Set(names.map { $0.lowercased() }).count > 1 else { continue }
                let counts = Dictionary(names.map { ($0, 1) }, uniquingKeysWith: +)
                let best = counts.max { a, b in
                    a.value != b.value ? a.value < b.value : a.key.count > b.key.count
                }!.key
                for t in cluster { proposals[t.id]!.albumArtist = best }
            }
        }

        return tracks.compactMap { t in
            let fix = TagFix(track: t, proposal: proposals[t.id]!)
            return fix.hasChanges ? fix : nil
        }
        .sorted { $0.track.title.localizedStandardCompare($1.track.title) == .orderedAscending }
    }

    // MARK: Helpers

    private static func removeWebsites(_ s: String) -> String {
        var t = s
        let patterns = [
            #"(?i)\s*[\(\[]\s*(www\.)?[a-z0-9-]+\.(com|net|org|info|in|co|me|pk|cc|to|fm|io|mobi|ws)(\.[a-z]{2})?\s*[\)\]]"#,
            #"(?i)\s*[-|~]?\s*www\.[^\s\)\]]+"#,
            #"(?i)\s+[-|~]\s+[a-z0-9-]+\.(com|net|org|info|in|pk|cc|to|fm|io|mobi|ws)$"#,
        ]
        for p in patterns { t = t.replacingOccurrences(of: p, with: "", options: .regularExpression) }
        return t
    }

    private static let numberedRegex = try? NSRegularExpression(
        pattern: #"^\s*(\d{1,3})\s*[-.)]\s*(?=[^\s\d])|^\s*(0\d)\s+(?=[^\s\d])"#)
    private static let bracketRegex = try? NSRegularExpression(pattern: #"\s*[\(\[\{]([^\)\]\}]*)[\)\]\}]"#)

    private static func removeJunkBrackets(_ s: String) -> String {
        guard let re = bracketRegex else { return s }
        let ns = s as NSString
        var out = s
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
            let inner = ns.substring(with: m.range(at: 1)).lowercased().trimmingCharacters(in: .whitespaces)
            let words = inner.components(separatedBy: CharacterSet(charactersIn: " -_,|"))
            let junk = inner.isEmpty || inner.allSatisfy(\.isNumber) || words.contains { junkWords.contains($0) }
            if junk { out = (out as NSString).replacingCharacters(in: m.range, with: "") }
        }
        return out
    }

    private static func collapse(_ s: String) -> String {
        s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—_|~")))
    }

    /// "SONG NAME" or "song name" → "Song Name". Mixed case is left alone.
    private static func fixCase(_ s: String) -> String {
        let letters = s.filter(\.isLetter)
        guard letters.count > 3 else { return s }
        let allUpper = letters == letters.uppercased() && letters != letters.lowercased()
        let allLower = letters == letters.lowercased() && letters != letters.uppercased()
        guard allUpper || allLower else { return s }
        return s.split(separator: " ", omittingEmptySubsequences: false).map { word in
            guard let first = word.first else { return String(word) }
            return first.uppercased() + word.dropFirst().lowercased()
        }.joined(separator: " ")
    }
}

// MARK: - Tidy-up session

/// Holds suggestions and runs the online album lookup, so it keeps going
/// when the screen is closed.
@MainActor
@Observable
final class LibraryTidy {
    static let shared = LibraryTidy()

    var fixes: [TagFix] = []
    var isLookingUp = false
    var lookupStatus = ""
    @ObservationIgnored private var lookupTask: Task<Void, Never>?

    func refresh(_ tracks: [Track]) {
        let online = fixes.filter { $0.online && !$0.track.isGone }
        var merged = TagCleaner.suggestions(for: tracks)
        for o in online {
            if let i = merged.firstIndex(where: { $0.id == o.id }) {
                merged[i] = o
            } else if o.hasChanges {
                merged.append(o)
            }
        }
        fixes = merged
    }

    var acceptedCount: Int { fixes.filter(\.accepted).count }

    func setAll(_ on: Bool) {
        for i in fixes.indices { fixes[i].accepted = on }
    }

    func apply(context: ModelContext, player: Player) {
        let chosen = fixes.filter { $0.accepted && !$0.track.isGone }
        guard !chosen.isEmpty else { return }
        fixes.removeAll { $0.accepted }
        Task {
            for fix in chosen {
                let t = fix.track, p = fix.proposal
                t.title = p.title
                t.artist = p.artist
                t.album = p.album
                t.albumArtist = p.albumArtist
                t.genre = p.genre
                t.year = p.year
                t.trackNumber = p.trackNumber
                t.discNumber = p.discNumber
                if t.artwork == nil, let url = p.artworkURL, let data = await OnlineLookup.get(url) {
                    t.artwork = ImportHelpers.downscale(data)
                    t.artworkLookedUp = true
                    ArtworkCache.shared.invalidate(t.id)
                }
            }
            try? context.save()
            player.refreshNowPlaying()
        }
    }

    /// Asks Apple's catalog for the album, year, genre and track number of
    /// each song. Apple allows about 20 searches a minute, hence the pause.
    func lookUp(_ tracks: [Track]) {
        guard !isLookingUp, !tracks.isEmpty else { return }
        isLookingUp = true
        lookupTask = Task {
            var found = 0
            for (i, t) in tracks.enumerated() {
                if Task.isCancelled || t.isGone { continue }
                lookupStatus = "Looking up \(i + 1) of \(tracks.count)…"
                let base = fixes.first { $0.id == t.id }?.proposal ?? TagProposal(t)
                if let song = await Catalog.lookUp(title: base.title, artist: base.artist, duration: t.duration),
                   !t.isGone {
                    var p = base
                    p.title = song.title
                    p.artist = song.artist
                    p.album = song.album
                    p.albumArtist = song.albumArtist
                    if !song.genre.isEmpty { p.genre = song.genre }
                    if song.year > 0 { p.year = song.year }
                    if song.trackNumber > 0 { p.trackNumber = song.trackNumber }
                    if song.discNumber > 0 { p.discNumber = song.discNumber }
                    p.artworkURL = song.artworkURL
                    let fix = TagFix(track: t, proposal: p, online: true)
                    if let j = fixes.firstIndex(where: { $0.id == t.id }) {
                        fixes[j] = fix
                    } else if fix.hasChanges {
                        fixes.insert(fix, at: 0)
                    }
                    found += 1
                }
                if i < tracks.count - 1 { try? await Task.sleep(for: .seconds(3)) }
            }
            lookupStatus = Task.isCancelled
                ? "Stopped. Matched \(found) songs."
                : "Matched \(found) of \(tracks.count) songs"
            isLookingUp = false
        }
    }

    func stopLookUp() { lookupTask?.cancel() }

    /// Called when songs are deleted, so no row or lookup touches them again.
    func forget(_ ids: Set<UUID>) {
        fixes.removeAll { ids.contains($0.id) }
    }
}

/// Song details from Apple's public iTunes Search API.
enum Catalog {
    struct Song: Sendable {
        var title: String
        var artist: String
        var album: String
        var albumArtist: String
        var genre: String
        var year: Int
        var trackNumber: Int
        var discNumber: Int
        var artworkURL: URL?
    }

    nonisolated static func lookUp(title: String, artist: String, duration: Double) async -> Song? {
        struct Response: Decodable {
            struct Item: Decodable {
                let trackName: String?
                let artistName: String?
                let collectionName: String?
                let collectionArtistName: String?
                let primaryGenreName: String?
                let releaseDate: String?
                let trackNumber: Int?
                let discNumber: Int?
                let trackTimeMillis: Double?
                let artworkUrl100: String?
            }
            let results: [Item]
        }

        let cleanTitle = LyricsQuery.cleanTitle(title)
        let mainArtist = LyricsQuery.mainArtist(artist)
        guard !cleanTitle.isEmpty else { return nil }
        var c = URLComponents(string: "https://itunes.apple.com/search")!
        c.queryItems = [
            URLQueryItem(name: "term", value: [mainArtist, cleanTitle].filter { !$0.isEmpty }.joined(separator: " ")),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "15"),
            URLQueryItem(name: "country", value: Locale.current.region?.identifier ?? "US"),
        ]
        guard let url = c.url, let data = await OnlineLookup.get(url),
              let items = try? JSONDecoder().decode(Response.self, from: data).results else { return nil }

        let wantTitle = fold(cleanTitle), wantArtist = fold(mainArtist)
        func ok(_ i: Response.Item) -> Bool {
            guard let name = i.trackName, let a = i.artistName, i.collectionName != nil else { return false }
            let got = fold(LyricsQuery.cleanTitle(name))
            guard !got.isEmpty, got == wantTitle || got.contains(wantTitle) || wantTitle.contains(got) else { return false }
            if !wantArtist.isEmpty {
                let ga = fold(a)
                guard ga.contains(wantArtist) || wantArtist.contains(fold(LyricsQuery.mainArtist(a))) else { return false }
            }
            if duration > 0, let ms = i.trackTimeMillis { return abs(ms / 1000 - duration) <= 4 }
            return duration <= 0
        }
        /// Prefer the real album over compilations and singles.
        func rank(_ i: Response.Item) -> Int {
            var r = 0
            if i.collectionArtistName?.lowercased() == "various artists" { r += 2 }
            let album = i.collectionName?.lowercased() ?? ""
            if album.hasSuffix(" - single") || album.hasSuffix(" - ep") { r += 1 }
            return r
        }
        guard let best = items.filter(ok).min(by: { rank($0) < rank($1) }) else { return nil }

        var album = best.collectionName ?? ""
        for suffix in [" - Single", " - EP"] where album.hasSuffix(suffix) { album = String(album.dropLast(suffix.count)) }
        let year = Int(best.releaseDate?.prefix(4) ?? "") ?? 0
        let art = best.artworkUrl100.flatMap { URL(string: $0.replacingOccurrences(of: "100x100bb", with: "800x800bb")) }
        return Song(title: best.trackName ?? title, artist: best.artistName ?? artist, album: album,
                    albumArtist: best.collectionArtistName ?? best.artistName ?? "",
                    genre: best.primaryGenreName ?? "", year: year,
                    trackNumber: best.trackNumber ?? 0, discNumber: best.discNumber ?? 0, artworkURL: art)
    }

    private nonisolated static func fold(_ s: String) -> String {
        let f = s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return String(f.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }
}
