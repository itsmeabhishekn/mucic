import SwiftUI

struct LyricLine: Identifiable {
    let id: Int
    let time: Double?
    let text: String
}

enum LyricsParser {
    /// Reads LRC ("[01:23.45] line") or plain text.
    static func parse(_ raw: String) -> (lines: [LyricLine], synced: Bool) {
        var timed: [(Double, String)] = []
        var plain: [String] = []
        for rawLine in raw.components(separatedBy: .newlines) {
            var line = Substring(rawLine.trimmingCharacters(in: .whitespaces))
            var times: [Double] = []
            var isTag = false
            while line.hasPrefix("["), let close = line.firstIndex(of: "]") {
                let tag = line[line.index(after: line.startIndex)..<close]
                if let t = time(tag) { times.append(t) } else { isTag = true }
                line = line[line.index(after: close)...]
            }
            let text = line.trimmingCharacters(in: .whitespaces)
            if !times.isEmpty {
                for t in times { timed.append((t, text)) }
            } else if !isTag {
                plain.append(text)
            }
        }
        if timed.count >= 3 {
            let sorted = timed.sorted { $0.0 < $1.0 }
            return (sorted.enumerated().map { LyricLine(id: $0.offset, time: $0.element.0, text: $0.element.1) }, true)
        }
        while plain.first?.isEmpty == true { plain.removeFirst() }
        while plain.last?.isEmpty == true { plain.removeLast() }
        return (plain.enumerated().map { LyricLine(id: $0.offset, time: nil, text: $0.element) }, false)
    }

    private static func time(_ tag: Substring) -> Double? {
        let parts = tag.split(separator: ":")
        guard parts.count == 2, let m = Double(parts[0]), let s = Double(parts[1]) else { return nil }
        return m * 60 + s
    }
}

struct LyricsView: View {
    let track: Track
    var color: Color
    @Environment(Player.self) private var player
    @State private var searching = false

    var body: some View {
        let parsed = LyricsParser.parse(track.lyrics ?? "")
        Group {
            if parsed.lines.isEmpty {
                empty
            } else if parsed.synced {
                SyncedLyrics(lines: parsed.lines)
            } else {
                ScrollView {
                    Text(parsed.lines.map(\.text).joined(separator: "\n"))
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 24)
                }
                .scrollIndicators(.hidden)
            }
        }
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.1),
                                     .init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
                             startPoint: .top, endPoint: .bottom))
    }

    private var empty: some View {
        let busy = searching || OnlineLookup.shared.searchingLyrics.contains(track.id)
        return VStack(spacing: 14) {
            Image(systemName: "quote.bubble").font(.largeTitle).foregroundStyle(color)
            Text(busy ? "Looking for lyrics…" : "No lyrics for this song").font(.headline)
            Text("Add them in Edit Info, put a .lrc file next to the song, or search online.")
                .font(.subheadline).foregroundStyle(.white.opacity(0.6)).multilineTextAlignment(.center)
            Button {
                searching = true
                Task {
                    await OnlineLookup.shared.findLyrics(track)
                    searching = false
                }
            } label: {
                if busy { ProgressView() } else { Label("Search again", systemImage: "magnifyingglass") }
            }
            .buttonStyle(.bordered)
            .disabled(busy)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}

/// Only this part re-renders as the song plays.
struct SyncedLyrics: View {
    let lines: [LyricLine]
    @Environment(Player.self) private var player

    var body: some View {
        let now = player.currentTime + 0.25
        let active = lines.lastIndex { ($0.time ?? 0) <= now }
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(lines) { line in
                        Text(line.text.isEmpty ? "♪" : line.text)
                            .font(.title2.weight(.bold))
                            .foregroundStyle(line.id == active ? .white : .white.opacity(0.32))
                            .scaleEffect(line.id == active ? 1.0 : 0.97, anchor: .leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if let t = line.time { player.seek(to: t) }
                            }
                            .id(line.id)
                    }
                }
                .padding(.vertical, 140)
                .animation(.easeInOut(duration: 0.3), value: active)
            }
            .scrollIndicators(.hidden)
            .onChange(of: active) { _, a in
                guard let a else { return }
                withAnimation(.easeInOut(duration: 0.5)) { proxy.scrollTo(a, anchor: .center) }
            }
            .onAppear {
                if let active { proxy.scrollTo(active, anchor: .center) }
            }
        }
    }
}
