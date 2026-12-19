import SwiftData
import SwiftUI

/// Listening history and stats.
struct StatsView: View {
    @Query(sort: \PlayEvent.date, order: .reverse) private var events: [PlayEvent]
    @Query private var tracks: [Track]

    var body: some View {
        NavigationStack {
            List {
                if events.isEmpty {
                    ContentUnavailableView("No listening history yet", systemImage: "chart.bar",
                                           description: Text("Play some music. A song counts after 30 seconds."))
                        .listRowSeparator(.hidden)
                } else {
                    summary
                    topSongs
                    topArtists
                    history
                }
            }
            .listStyle(.insetGrouped)
            .themed()
            .navigationTitle("Stats")
        }
    }

    private var summary: some View {
        let totalSeconds = tracks.reduce(0) { $0 + $1.listenedSeconds }
        let weekAgo = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date()
        let thisWeek = events.filter { $0.date >= weekAgo }.count
        return Section {
            HStack(spacing: 0) {
                stat(value: hours(totalSeconds), label: "listened")
                stat(value: "\(events.count)", label: "plays")
                stat(value: "\(thisWeek)", label: "this week")
            }
            .padding(.vertical, 8)
        }
    }

    private func stat(value: String, label: String) -> some View {
        VStack(spacing: 4) {
            Text(value).font(.title.bold()).foregroundStyle(Theme.accent).minimumScaleFactor(0.6).lineLimit(1)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var topSongs: some View {
        let top = tracks.filter { $0.playCount > 0 }.sorted { $0.playCount > $1.playCount }.prefix(10)
        let maxCount = top.first?.playCount ?? 1
        return Section("Top songs") {
            ForEach(Array(top.enumerated()), id: \.offset) { i, t in
                HStack(spacing: 12) {
                    Text("\(i + 1)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary).frame(width: 20)
                    ArtworkView(track: t, size: 40, corner: 6)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(t.title).lineLimit(1)
                        bar(Double(t.playCount) / Double(maxCount))
                    }
                    Text("\(t.playCount)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var topArtists: some View {
        let counts = Dictionary(grouping: tracks, by: \.artistDisplay)
            .map { (name: $0.key, plays: $0.value.reduce(0) { $0 + $1.playCount }) }
            .filter { $0.plays > 0 }
            .sorted { $0.plays > $1.plays }
            .prefix(8)
        let maxCount = counts.first?.plays ?? 1
        return Section("Top artists") {
            ForEach(Array(counts), id: \.name) { a in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(a.name).lineLimit(1)
                        Spacer()
                        Text("\(a.plays) plays").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    bar(Double(a.plays) / Double(maxCount))
                }
            }
        }
    }

    private var history: some View {
        Section("Recently played") {
            ForEach(events.prefix(40)) { e in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.title).lineLimit(1)
                        Text(e.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Text(e.date, format: .relative(presentation: .named))
                        .font(.caption).foregroundStyle(.tertiary)
                }
            }
        }
    }

    private func bar(_ fraction: Double) -> some View {
        GeometryReader { geo in
            Capsule().fill(Theme.accent.opacity(0.8))
                .frame(width: max(4, geo.size.width * fraction))
        }
        .frame(height: 5)
    }

    private func hours(_ seconds: Double) -> String {
        let h = seconds / 3600
        return h >= 1 ? String(format: "%.1f h", h) : "\(Int(seconds / 60)) min"
    }
}
