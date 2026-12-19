import Foundation
import SwiftData

/// Picks songs for the Home screen from your own library and listening
/// history. Fully offline. The picks are seeded by the day (plus the 🔀
/// button), so Home stays the same all day unless you ask for new ones.
@MainActor
enum Discover {
    struct Shelf: Identifiable {
        let id: String
        let title: String
        var subtitle: String?
        let tracks: [Track]
    }

    struct Result {
        var shelves: [Shelf] = []
        /// The song "Played together" is based on.
        var seed: Track?
    }

    static func build(tracks: [Track], events: [PlayEvent], lastPlayed: Track?, seed: UInt64) -> Result {
        guard !tracks.isEmpty else { return Result() }
        let byID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let now = Date()
        var result = Result()

        // 1. Try these: random, but leaning towards songs you rarely play.
        let recentCutoff = now.addingTimeInterval(-3 * 86400)
        let fresh = tracks.filter { ($0.lastPlayed ?? .distantPast) < recentCutoff }
        let pool = fresh.count >= 10 ? fresh : tracks
        let tryThese = weightedPick(pool, count: 12, seed: seed) { t in
            (1 / (1 + Double(t.playCount))) * (t.isFavorite ? 1.5 : 1)
        }
        result.shelves.append(Shelf(id: "try", title: "Try these", subtitle: "Picked from your library", tracks: tryThese))

        // 2. Played together: songs you play in the same listening sessions
        // as the last one. Uses only your history, so bad tags don't matter.
        if let seedTrack = lastPlayed ?? events.first.flatMap({ byID[$0.trackID] }) {
            let together = playedTogether(with: seedTrack.id, events: events, byID: byID)
            var picks = together
            if picks.count < 6 {
                picks += similarByTags(to: seedTrack, in: tracks, excluding: Set(picks.map(\.id)), seed: seed)
            }
            picks = Array(picks.prefix(12))
            if picks.count >= 3 {
                result.seed = seedTrack
                result.shelves.append(Shelf(id: "together", title: "Because you played",
                                            subtitle: seedTrack.title, tracks: picks))
            }
        }

        // 3. On repeat: most played in the last 30 days.
        let monthAgo = now.addingTimeInterval(-30 * 86400)
        var counts: [UUID: Int] = [:]
        for e in events where e.date >= monthAgo { counts[e.trackID, default: 0] += 1 }
        let onRepeat = counts.filter { $0.value >= 2 }
            .sorted { $0.value > $1.value }
            .compactMap { byID[$0.key] }
            .prefix(12)
        if onRepeat.count >= 3 {
            result.shelves.append(Shelf(id: "repeat", title: "On repeat", subtitle: "Your last 30 days", tracks: Array(onRepeat)))
        }

        // 4. Forgotten favourites: loved before, not played for two months.
        let twoMonthsAgo = now.addingTimeInterval(-60 * 86400)
        let forgotten = tracks.filter {
            ($0.playCount >= 3 || $0.isFavorite) && ($0.lastPlayed ?? .distantPast) < twoMonthsAgo
        }
        let forgottenPicks = weightedPick(forgotten, count: 12, seed: seed &+ 1) { Double($0.playCount) + ($0.isFavorite ? 5 : 1) }
        if forgottenPicks.count >= 3 {
            result.shelves.append(Shelf(id: "forgotten", title: "Forgotten favourites",
                                        subtitle: "Not played in a while", tracks: forgottenPicks))
        }

        // 5. Recently added.
        let added = tracks.sorted { $0.dateAdded > $1.dateAdded }.prefix(12)
        result.shelves.append(Shelf(id: "added", title: "Recently added", tracks: Array(added)))

        return result
    }

    /// Songs played within the same session (gaps under 30 minutes) as `id`,
    /// most often first.
    private static func playedTogether(with id: UUID, events: [PlayEvent], byID: [UUID: Track]) -> [Track] {
        let ordered = events.sorted { $0.date < $1.date }
        var sessions: [[UUID]] = []
        var current: [UUID] = []
        var last: Date?
        for e in ordered {
            if let last, e.date.timeIntervalSince(last) > 30 * 60, !current.isEmpty {
                sessions.append(current)
                current = []
            }
            current.append(e.trackID)
            last = e.date
        }
        if !current.isEmpty { sessions.append(current) }

        var score: [UUID: Int] = [:]
        for s in sessions where s.contains(id) {
            for other in Set(s) where other != id { score[other, default: 0] += 1 }
        }
        return score.sorted { $0.value > $1.value }.compactMap { byID[$0.key] }
    }

    /// Fallback when there is little history: same artist, then same genre.
    private static func similarByTags(to t: Track, in tracks: [Track], excluding: Set<UUID>,
                                      seed: UInt64) -> [Track] {
        func mixed(_ list: [Track]) -> [Track] { list.sorted { unit($0.id, seed) < unit($1.id, seed) } }
        let artist = Duplicates.fold(LyricsQuery.mainArtist(t.artist))
        let genre = t.genre.lowercased()
        var out: [Track] = []
        if !artist.isEmpty {
            out += mixed(tracks.filter {
                $0.id != t.id && !excluding.contains($0.id)
                    && Duplicates.fold(LyricsQuery.mainArtist($0.artist)) == artist
            })
        }
        if !genre.isEmpty, out.count < 8 {
            let have = Set(out.map(\.id)).union(excluding)
            out += mixed(tracks.filter { $0.id != t.id && !have.contains($0.id) && $0.genre.lowercased() == genre })
        }
        return Array(out.prefix(10))
    }

    /// Random picks without repeats, where a higher weight means more likely.
    /// Each song's random number comes from the seed and its own id, so
    /// playing one suggestion doesn't reshuffle all the others.
    private static func weightedPick(_ items: [Track], count: Int, seed: UInt64,
                                     weight: (Track) -> Double) -> [Track] {
        let keyed = items.map { t -> (Double, Track) in
            let w = max(weight(t), 0.0001)
            return (pow(unit(t.id, seed), 1 / w), t)
        }
        return keyed.sorted { $0.0 > $1.0 }.prefix(count).map(\.1)
    }

    /// Today's number, so the picks change once a day.
    static var dayNumber: UInt64 {
        let start = Calendar.current.startOfDay(for: Date())
        return UInt64(max(0, start.timeIntervalSince1970 / 86400))
    }
}

extension Discover {
    /// A repeatable random number in (0, 1) for one song and one seed.
    nonisolated static func unit(_ id: UUID, _ seed: UInt64) -> Double {
        let b = id.uuid
        let hi = [b.0, b.1, b.2, b.3, b.4, b.5, b.6, b.7].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let lo = [b.8, b.9, b.10, b.11, b.12, b.13, b.14, b.15].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        // SplitMix64 finaliser.
        var z = hi ^ (lo &* 0x9E37_79B9_7F4A_7C15) ^ (seed &* 0xD1B5_4A32_D192_ED03)
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return (Double(z >> 11) + 0.5) / Double(UInt64(1) << 53)
    }
}
