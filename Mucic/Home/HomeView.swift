import SwiftData
import SwiftUI

/// The first screen: continue the last song, and songs to try.
struct HomeView: View {
    @Environment(Player.self) private var player
    @Query private var tracks: [Track]
    @Query(sort: \PlayEvent.date, order: .reverse) private var events: [PlayEvent]
    @AppStorage("home.shuffle") private var shuffleCount = 0
    @State private var result = Discover.Result()
    /// What the shelves were built for; coming back to Home doesn't rebuild them.
    @State private var builtKey = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                if tracks.isEmpty {
                    ContentUnavailableView {
                        Label("Nothing here yet", systemImage: "house")
                    } description: {
                        Text("Import songs in the Library tab. Then this is where you'll find songs to play.")
                    }
                    .padding(.top, 80)
                } else {
                    LazyVStack(alignment: .leading, spacing: 28) {
                        if let t = continueTrack {
                            ContinueCard(track: t)
                                .padding(.horizontal, 16)
                        }
                        ForEach(result.shelves) { shelf in
                            // Songs deleted since the shelves were built are left out.
                            let live = shelf.tracks.filter { !$0.isGone }
                            if !live.isEmpty || shelf.id == "try" {
                                ShelfView(shelf: Discover.Shelf(id: shelf.id, title: shelf.title,
                                                                subtitle: shelf.subtitle, tracks: live),
                                          onShuffle: shelf.id == "try" ? reshuffle : nil)
                            }
                        }
                        NavigationLink {
                            StatsScreen()
                        } label: {
                            StatsCard(events: events.count, seconds: tracks.reduce(0) { $0 + $1.listenedSeconds })
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 16)
                    }
                    .padding(.vertical, 12)
                }
            }
            .refreshable { reshuffle() }
            .themed()
            .navigationTitle(greeting)
            .task(id: rebuildKey) { rebuild() }
        }
    }

    /// The song playing or paused now, or else the last one played.
    private var continueTrack: Track? {
        if let c = player.current { return c }
        guard let id = events.first?.trackID else { return nil }
        return tracks.first { $0.id == id }
    }

    /// Picks change once a day, on 🔀, and when songs are added or removed.
    private var rebuildKey: String {
        let ids = tracks.reduce(0) { $0 ^ $1.id.hashValue }
        return "\(Discover.dayNumber)-\(shuffleCount)-\(tracks.count)-\(ids)"
    }

    private func rebuild() {
        guard rebuildKey != builtKey else { return }
        builtKey = rebuildKey
        let seed = Discover.dayNumber &* 1_000_003 &+ UInt64(max(0, shuffleCount))
        result = Discover.build(tracks: tracks, events: Array(events.prefix(3000)),
                                lastPlayed: continueTrack, seed: seed)
    }

    private func reshuffle() {
        Haptics.select()
        shuffleCount += 1
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 5..<12: return "Good morning"
        case 12..<17: return "Good afternoon"
        case 17..<22: return "Good evening"
        default: return "Late night"
        }
    }
}

/// The last song, big, with a play button that carries on where it stopped.
private struct ContinueCard: View {
    let track: Track
    @Environment(Player.self) private var player

    var body: some View {
        let isCurrent = player.current?.id == track.id
        let accent = Theme.accent(for: track)
        HStack(spacing: 14) {
            ArtworkView(track: track, size: 92, corner: 12)
                .shadow(color: .black.opacity(0.35), radius: 10, y: 6)
            VStack(alignment: .leading, spacing: 4) {
                Text(isCurrent && player.isPlaying ? "NOW PLAYING" : "CONTINUE LISTENING")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(accent)
                Text(track.title).font(.headline).lineLimit(2)
                Text(track.artistDisplay).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                if isCurrent { ContinueProgress(duration: track.duration, color: accent) }
            }
            Spacer(minLength: 0)
            Button {
                Haptics.tap()
                if isCurrent {
                    player.togglePlay()
                } else {
                    player.play([track])
                }
            } label: {
                Image(systemName: isCurrent && player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title2)
                    .foregroundStyle(Theme.onAccent)
                    .frame(width: 52, height: 52)
                    .background(accent, in: Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .trackActions(track)
    }
}

/// Only this part re-renders as the song plays.
private struct ContinueProgress: View {
    let duration: Double
    let color: Color
    @Environment(Player.self) private var player

    var body: some View {
        let p = duration > 0 ? min(1, player.currentTime / duration) : 0
        VStack(alignment: .leading, spacing: 3) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.15))
                    Capsule().fill(color).frame(width: geo.size.width * p)
                }
            }
            .frame(height: 4)
            Text("\(player.currentTime.mmss) / \(duration.mmss)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.top, 4)
    }
}

/// A titled row of songs you swipe through sideways.
private struct ShelfView: View {
    let shelf: Discover.Shelf
    var onShuffle: (() -> Void)?
    @Environment(Player.self) private var player

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(shelf.title).font(.title3.bold())
                    if let s = shelf.subtitle {
                        Text(s).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                if let onShuffle {
                    Button(action: onShuffle) {
                        Image(systemName: "shuffle")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 34, height: 34)
                            .background(.white.opacity(0.08), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.accent)
                    .accessibilityLabel("New suggestions")
                }
                Button {
                    Haptics.tap()
                    player.play(shelf.tracks)
                } label: {
                    Image(systemName: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 34, height: 34)
                        .background(.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.accent)
                .accessibilityLabel("Play all")
            }
            .padding(.horizontal, 16)

            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(Array(shelf.tracks.enumerated()), id: \.element.id) { i, t in
                        Button {
                            Haptics.tap()
                            player.play(shelf.tracks, startAt: i)
                        } label: {
                            SongCard(track: t)
                        }
                        .buttonStyle(.plain)
                        .trackActions(t)
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
        }
    }
}

private struct SongCard: View {
    let track: Track
    @Environment(Player.self) private var player

    var body: some View {
        let isCurrent = player.current?.id == track.id
        VStack(alignment: .leading, spacing: 6) {
            ArtworkView(track: track, size: 140, corner: 12)
                .overlay(alignment: .bottomTrailing) {
                    if isCurrent {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.caption)
                            .padding(6)
                            .background(.ultraThinMaterial, in: Circle())
                            .padding(6)
                    }
                }
            Text(track.title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(isCurrent ? Theme.accent : .primary)
                .lineLimit(1)
            Text(track.artistDisplay)
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: 140)
        .contentShape(Rectangle())
    }
}

private struct StatsCard: View {
    let events: Int
    let seconds: Double

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "chart.bar.fill")
                .font(.title2)
                .foregroundStyle(Theme.accent)
                .frame(width: 48, height: 48)
                .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 2) {
                Text("Your stats").font(.headline)
                Text(events == 0 ? "Top songs, artists and history"
                     : "\(Int(seconds / 3600)) h listened · \(events) plays")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
        }
        .padding(14)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contentShape(Rectangle())
    }
}
