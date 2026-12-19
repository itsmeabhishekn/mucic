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
        var fileOffset = 0.0
        for rawLine in raw.components(separatedBy: .newlines) {
            var line = Substring(rawLine.trimmingCharacters(in: .whitespaces))
            var times: [Double] = []
            var isTag = false
            while line.hasPrefix("["), let close = line.firstIndex(of: "]") {
                let tag = line[line.index(after: line.startIndex)..<close]
                if let t = time(tag) {
                    times.append(t)
                } else {
                    isTag = true
                    let lower = tag.lowercased().replacingOccurrences(of: " ", with: "")
                    if lower.hasPrefix("offset:"), let ms = Double(lower.dropFirst(7)) { fileOffset = ms / 1000 }
                }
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
            return (sorted.enumerated().map {
                LyricLine(id: $0.offset, time: max(0, $0.element.0 - fileOffset), text: $0.element.1)
            }, true)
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
        if parsed.synced, !parsed.lines.isEmpty {
            // Fades its own scrolling lines, so the sync controls stay sharp.
            SyncedLyrics(track: track, lines: parsed.lines, color: color)
        } else {
            other(parsed)
        }
    }

    private func other(_ parsed: (lines: [LyricLine], synced: Bool)) -> some View {
        Group {
            if parsed.lines.isEmpty {
                empty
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
        .mask(Self.edgeFade)
    }

    /// Fades lyrics out at the top and bottom edges.
    static let edgeFade = LinearGradient(
        stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.1),
                .init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
        startPoint: .top, endPoint: .bottom)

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
    @Bindable var track: Track
    let lines: [LyricLine]
    var color: Color
    @Environment(Player.self) private var player
    @State private var syncing = false

    /// Roughly how long it takes to see the line start and tap it.
    private static let reaction = 0.3

    var body: some View {
        let offset = track.lyricsOffset
        let now = player.currentTime + 0.25
        let active = lines.lastIndex { ($0.time ?? 0) + offset <= now }
        ZStack(alignment: .bottom) {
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
                                .onTapGesture { tapped(line) }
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
            .mask(LyricsView.edgeFade)
            if syncing {
                syncBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .overlay(alignment: .topTrailing) {
            if !syncing {
                Button {
                    Haptics.tap()
                    withAnimation(.spring(response: 0.35)) { syncing = true }
                } label: {
                    Label(offset == 0 ? "Sync" : Self.format(offset), systemImage: "timer")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(offset == 0 ? Color.white.opacity(0.75) : color)
            }
        }
    }

    /// Normally a tap jumps to the line. While syncing, it means "this line
    /// is being sung right now", and the whole song's timing moves to match.
    private func tapped(_ line: LyricLine) {
        guard let t = line.time else { return }
        if syncing {
            Haptics.select()
            set(player.currentTime - Self.reaction - t)
        } else {
            player.seek(to: max(0, t + track.lyricsOffset))
        }
    }

    private func set(_ value: Double) {
        // Rounded to 0.05 s, so the label stays readable.
        track.lyricsOffset = min(max((value * 20).rounded() / 20, -600), 600)
    }

    private var syncBar: some View {
        VStack(spacing: 10) {
            Text("Tap the line being sung right now, or nudge the timing.")
                .font(.caption).foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
            HStack(spacing: 8) {
                nudge("-0.5", by: -0.5)
                nudge("-0.1", by: -0.1)
                VStack(spacing: 0) {
                    Text(Self.format(track.lyricsOffset))
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(color)
                    Text(Self.meaning(track.lyricsOffset))
                        .font(.caption2).foregroundStyle(.white.opacity(0.6))
                }
                .frame(minWidth: 92)
                nudge("+0.1", by: 0.1)
                nudge("+0.5", by: 0.5)
            }
            HStack {
                Button("Reset") {
                    Haptics.tap()
                    track.lyricsOffset = 0
                }
                .disabled(track.lyricsOffset == 0)
                Spacer()
                Button("Done") {
                    Haptics.success()
                    try? track.modelContext?.save()
                    withAnimation(.spring(response: 0.35)) { syncing = false }
                }
                .fontWeight(.semibold)
            }
            .font(.subheadline)
            .buttonStyle(.borderless)
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(.bottom, 6)
    }

    private func nudge(_ label: String, by step: Double) -> some View {
        Button {
            Haptics.select()
            set(track.lyricsOffset + step)
        } label: {
            Text(label)
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .frame(minWidth: 44, minHeight: 34)
                .background(.white.opacity(0.1), in: Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    static func format(_ offset: Double) -> String {
        offset == 0 ? "0.00 s" : String(format: "%+.2f s", offset)
    }

    static func meaning(_ offset: Double) -> String {
        offset == 0 ? "in sync" : offset > 0 ? "lyrics later" : "lyrics sooner"
    }
}
