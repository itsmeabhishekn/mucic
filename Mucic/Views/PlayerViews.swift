import SwiftData
import SwiftUI

// MARK: Mini player (sits above the tab bar)

struct MiniPlayer: View {
    @Environment(Player.self) private var player
    @Binding var showNowPlaying: Bool

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(track: player.current, size: 32, corner: 6)
            VStack(alignment: .leading, spacing: 0) {
                Text(player.current?.title ?? "Not playing")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let t = player.current {
                    Text(t.artistDisplay).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Button {
                player.togglePlay()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 40, height: 40)
            }
            Button {
                player.next()
            } label: {
                Image(systemName: "forward.fill").frame(width: 36, height: 40)
            }
        }
        .buttonStyle(.plain)
        .disabled(player.current == nil)
        .padding(.horizontal, 12)
        .contentShape(Rectangle())
        .onTapGesture {
            if player.current != nil { showNowPlaying = true }
        }
    }
}

// MARK: Now Playing

struct NowPlayingView: View {
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var scrub: Double?
    @State private var showQueue = false
    @State private var showAddToPlaylist = false
    @State private var dragOffset: CGFloat = 0

    var body: some View {
        ZStack {
            AmbientBackground(track: player.current)
            GeometryReader { geo in
                let artSize = max(120, min(geo.size.width - 48, geo.size.height * 0.45))
                VStack(spacing: 0) {
                    topBar
                    Spacer(minLength: 16)
                    ArtworkView(track: player.current, size: artSize, corner: 20)
                        .shadow(color: .black.opacity(0.5), radius: 30, y: 18)
                        .scaleEffect(player.isPlaying ? 1 : 0.86)
                        .animation(.spring(response: 0.45, dampingFraction: 0.75), value: player.isPlaying)
                        .frame(maxWidth: .infinity)
                    Spacer(minLength: 16)
                    titleRow
                    scrubber.padding(.top, 22)
                    controls.padding(.top, 18)
                    Spacer(minLength: 16)
                    bottomBar
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 8)
            }
        }
        .offset(y: dragOffset)
        .simultaneousGesture(
            DragGesture(minimumDistance: 20)
                .onChanged { v in
                    if v.translation.height > abs(v.translation.width) { dragOffset = max(0, v.translation.height) }
                }
                .onEnded { v in
                    if v.translation.height > 140 {
                        dismiss()
                    } else {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { dragOffset = 0 }
                    }
                }
        )
        .sheet(isPresented: $showQueue) {
            QueueView().environment(player)
        }
        .sheet(isPresented: $showAddToPlaylist) {
            if let t = player.current { AddToPlaylistSheet(tracks: [t]) }
        }
        .onChange(of: player.current == nil) { _, none in
            if none { dismiss() }
        }
    }

    private var topBar: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down").font(.title3.weight(.semibold)).frame(width: 44, height: 44)
            }
            Spacer()
            Capsule().fill(.white.opacity(0.35)).frame(width: 40, height: 5)
            Spacer()
            Menu {
                Button("Add to Playlist…", systemImage: "music.note.list") { showAddToPlaylist = true }
                Button("Show Queue", systemImage: "list.bullet") { showQueue = true }
            } label: {
                Image(systemName: "ellipsis").font(.title3.weight(.semibold)).frame(width: 44, height: 44)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.85))
    }

    private var titleRow: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(player.current?.title ?? "")
                    .font(.title2.bold())
                    .lineLimit(1)
                Text(player.current?.artistDisplay ?? "")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(1)
            }
            Spacer()
            if let t = player.current {
                Button {
                    t.isFavorite.toggle()
                } label: {
                    Image(systemName: t.isFavorite ? "heart.fill" : "heart")
                        .font(.title2)
                        .foregroundStyle(t.isFavorite ? Theme.accent : .white.opacity(0.8))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var scrubber: some View {
        let shown = scrub ?? player.currentTime
        return VStack(spacing: 6) {
            Slider(
                value: Binding(get: { scrub ?? player.currentTime }, set: { scrub = $0 }),
                in: 0...max(player.duration, 1),
                onEditingChanged: { editing in
                    if !editing, let s = scrub {
                        player.seek(to: s)
                        scrub = nil
                    }
                }
            )
            HStack {
                Text(shown.mmss)
                Spacer()
                Text("-" + max(0, player.duration - shown).mmss)
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.white.opacity(0.6))
        }
    }

    private var controls: some View {
        HStack {
            Button { player.toggleShuffle() } label: {
                Image(systemName: "shuffle")
                    .font(.title3)
                    .foregroundStyle(player.shuffle ? Theme.accent : .white.opacity(0.6))
                    .frame(width: 44, height: 44)
            }
            Spacer()
            Button { player.previous() } label: {
                Image(systemName: "backward.fill").font(.title).frame(width: 56, height: 56)
            }
            Spacer()
            Button { player.togglePlay() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 32, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(.black)
                    .frame(width: 78, height: 78)
                    .background(Circle().fill(.white))
            }
            Spacer()
            Button { player.next() } label: {
                Image(systemName: "forward.fill").font(.title).frame(width: 56, height: 56)
            }
            Spacer()
            Button { player.cycleRepeat() } label: {
                Image(systemName: player.repeatMode.icon)
                    .font(.title3)
                    .foregroundStyle(player.repeatMode == .off ? .white.opacity(0.6) : Theme.accent)
                    .frame(width: 44, height: 44)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    private var bottomBar: some View {
        HStack {
            Spacer()
            Button { showQueue = true } label: {
                Image(systemName: "list.bullet").font(.title3).frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.7))
        }
    }
}

/// Blurred, slowly drifting album art behind Now Playing.
struct AmbientBackground: View {
    let track: Track?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drift = false

    var body: some View {
        ZStack {
            Theme.background
            Color.clear
                .overlay {
                    if let track, let img = ArtworkCache.shared.image(for: track, size: 120) {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                            .scaleEffect(drift ? 1.9 : 1.6)
                            .rotationEffect(.degrees(drift ? 10 : -10))
                            .blur(radius: 70)
                            .opacity(0.7)
                            .id(track.id)
                            .transition(.opacity)
                    }
                }
                .clipped()
            LinearGradient(colors: [.black.opacity(0.15), .black.opacity(0.55), .black.opacity(0.85)],
                           startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.9), value: track?.id)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 14).repeatForever(autoreverses: true)) { drift = true }
        }
    }
}

// MARK: Queue

struct QueueView: View {
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let current = player.current {
                    Section("Now Playing") {
                        TrackRow(track: current)
                    }
                }
                Section(player.upNext.isEmpty ? "Nothing up next" : "Up Next") {
                    ForEach(Array(player.upNext.enumerated()), id: \.offset) { i, track in
                        Button {
                            player.jump(toUpNext: i)
                        } label: {
                            TrackRow(track: track)
                        }
                        .buttonStyle(.plain)
                    }
                    .onMove { player.moveUpNext(from: $0, to: $1) }
                    .onDelete { player.removeUpNext(at: $0) }
                }
            }
            .navigationTitle("Queue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
