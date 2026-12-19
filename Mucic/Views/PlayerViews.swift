import AVKit
import SwiftData
import SwiftUI

// MARK: Mini player (sits above the tab bar)

struct MiniPlayer: View {
    @Environment(Player.self) private var player
    @Binding var showNowPlaying: Bool
    @State private var dragX: CGFloat = 0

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
            .offset(x: dragX)
            Spacer(minLength: 4)
            Button {
                Haptics.tap()
                player.togglePlay()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 40, height: 40)
            }
            Button {
                Haptics.tap()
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
        .gesture(
            DragGesture(minimumDistance: 15)
                .onChanged { v in
                    if abs(v.translation.width) > abs(v.translation.height) { dragX = v.translation.width * 0.4 }
                }
                .onEnded { v in
                    if v.translation.width < -60 { Haptics.tap(); player.next() }
                    if v.translation.width > 60 { Haptics.tap(); player.previous() }
                    withAnimation(.spring(response: 0.3)) { dragX = 0 }
                }
        )
    }
}

// MARK: Now Playing

struct NowPlayingView: View {
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var showQueue = false
    /// The song the sheet was opened for. Kept fixed, so the sheet doesn't
    /// switch to the next song when this one ends while it is open.
    @State private var addingToPlaylist: Track?
    @State private var editing: Track?
    @State private var showEQ = false
    @State private var showLyrics = false
    @State private var ambient = false
    @State private var dragOffset: CGFloat = 0
    @State private var artSwipe: CGFloat = 0

    private var settings: AppSettings { AppSettings.shared }

    var body: some View {
        let accent = Theme.accent(for: player.current)
        ZStack {
            AmbientBackground(track: player.current, tint: accent)
            if settings.visualizer == .blobs || ambient {
                VisualizerView(style: ambient && settings.visualizer != .off ? .blobs : settings.visualizer,
                               analyzer: player.analyzer, color: accent, active: player.isPlaying)
                    .ignoresSafeArea()
                    .opacity(ambient ? 0.9 : 0.55)
            }
            if ambient {
                ambientLayout(accent)
                    .transition(.opacity)
            } else {
                mainLayout(accent)
                    .transition(.opacity)
            }
        }
        .tint(accent)
        .offset(y: dragOffset)
        .simultaneousGesture(
            DragGesture(minimumDistance: 20)
                .onChanged { v in
                    // With lyrics open, a downward drag scrolls them instead.
                    guard !(showLyrics && !ambient) else { return }
                    if v.translation.height > abs(v.translation.width) { dragOffset = max(0, v.translation.height) }
                }
                .onEnded { v in
                    guard !(showLyrics && !ambient) else { dragOffset = 0; return }
                    if v.translation.height > 140 && abs(v.translation.width) < v.translation.height {
                        dismiss()
                    } else {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { dragOffset = 0 }
                    }
                }
        )
        .statusBarHidden(ambient)
        .persistentSystemOverlays(ambient ? .hidden : .automatic)
        .sheet(isPresented: $showQueue) { QueueView().environment(player) }
        .sheet(item: $addingToPlaylist) { t in AddToPlaylistSheet(tracks: [t]) }
        .sheet(item: $editing) { t in EditTrackSheet(track: t) }
        .sheet(isPresented: $showEQ) {
            NavigationStack { EqualizerView() }
                .environment(player)
                .presentationDetents([.large])
        }
        .onAppear { player.setVisualizer(settings.visualizer != .off) }
        .onDisappear { player.setVisualizer(false) }
        .onChange(of: settings.visualizer) { _, v in player.setVisualizer(v != .off) }
        .onChange(of: player.current == nil) { _, none in
            if none { dismiss() }
        }
    }

    // MARK: Layouts

    private func mainLayout(_ accent: Color) -> some View {
        GeometryReader { geo in
            let artSize = max(120, min(geo.size.width - 48, geo.size.height * 0.42))
            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 12)
                if showLyrics, let t = player.current {
                    LyricsView(track: t, color: accent)
                        .id(t.id)  // a new song starts with sync mode closed
                        .frame(height: artSize + 40)
                } else {
                    artwork(size: artSize)
                    if settings.visualizer == .bars || settings.visualizer == .wave {
                        VisualizerView(style: settings.visualizer, analyzer: player.analyzer,
                                       color: accent, active: player.isPlaying)
                            .frame(height: 40)
                            .padding(.top, 14)
                    }
                }
                Spacer(minLength: 12)
                titleRow(accent)
                ScrubberView().padding(.top, 18)
                controls(accent).padding(.top, 14)
                Spacer(minLength: 12)
                bottomBar(accent)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 8)
        }
    }

    /// Full-screen, distraction-free: big art, title, soft motion. Tap to leave.
    private func ambientLayout(_ accent: Color) -> some View {
        GeometryReader { geo in
            VStack(spacing: 22) {
                Spacer()
                ArtworkView(track: player.current, size: min(geo.size.width - 64, geo.size.height * 0.5), corner: 24)
                    .shadow(color: accent.opacity(0.45), radius: 50)
                    .scaleEffect(player.isPlaying ? 1 : 0.92)
                    .animation(.spring(response: 0.6, dampingFraction: 0.8), value: player.isPlaying)
                VStack(spacing: 6) {
                    Text(player.current?.title ?? "").font(.title.bold()).lineLimit(2)
                    Text(player.current?.artistDisplay ?? "").font(.title3).foregroundStyle(.white.opacity(0.6))
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
                AmbientProgress(accent: accent)
                Spacer()
                Text("Tap to exit · double-tap to play/pause")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.35))
                    .padding(.bottom, 12)
            }
            .frame(maxWidth: .infinity)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            Haptics.tap()
            player.togglePlay()
        }
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.5)) { ambient = false }
        }
    }

    private func artwork(size: CGFloat) -> some View {
        ArtworkView(track: player.current, size: size, corner: 20)
            .shadow(color: .black.opacity(0.5), radius: 30, y: 18)
            .scaleEffect(player.isPlaying ? 1 : 0.86)
            .offset(x: artSwipe)
            .animation(.spring(response: 0.45, dampingFraction: 0.75), value: player.isPlaying)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.5)) { ambient = true }
            }
            .gesture(
                DragGesture(minimumDistance: 20)
                    .onChanged { v in
                        if abs(v.translation.width) > abs(v.translation.height) { artSwipe = v.translation.width * 0.5 }
                    }
                    .onEnded { v in
                        let w = v.translation.width
                        if abs(w) > abs(v.translation.height) {
                            if w < -70 { Haptics.tap(); player.next() }
                            if w > 70 { Haptics.tap(); player.previous() }
                        }
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { artSwipe = 0 }
                    }
            )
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
                Button("Ambient Mode", systemImage: "sparkles") {
                    withAnimation(.easeInOut(duration: 0.5)) { ambient = true }
                }
                Button("Equalizer", systemImage: "slider.vertical.3") { showEQ = true }
                SpeedMenu()
                Button("Add to Playlist…", systemImage: "music.note.list") { addingToPlaylist = player.current }
                Button("Edit Info", systemImage: "pencil") { editing = player.current }
                Button("Show Queue", systemImage: "list.bullet") { showQueue = true }
            } label: {
                Image(systemName: "ellipsis").font(.title3.weight(.semibold)).frame(width: 44, height: 44)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.85))
    }

    private func titleRow(_ accent: Color) -> some View {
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
                    Haptics.select()
                    t.isFavorite.toggle()
                } label: {
                    Image(systemName: t.isFavorite ? "heart.fill" : "heart")
                        .font(.title2)
                        .foregroundStyle(t.isFavorite ? accent : .white.opacity(0.8))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func controls(_ accent: Color) -> some View {
        HStack {
            Button { Haptics.select(); player.toggleShuffle() } label: {
                Image(systemName: "shuffle")
                    .font(.title3)
                    .foregroundStyle(player.shuffle ? accent : .white.opacity(0.6))
                    .frame(width: 44, height: 44)
            }
            Spacer()
            Button { Haptics.tap(); player.previous() } label: {
                Image(systemName: "backward.fill").font(.title).frame(width: 56, height: 56)
            }
            Spacer()
            Button { Haptics.tap(); player.togglePlay() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 32, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(.black)
                    .frame(width: 78, height: 78)
                    .background(Circle().fill(.white))
            }
            Spacer()
            Button { Haptics.tap(); player.next() } label: {
                Image(systemName: "forward.fill").font(.title).frame(width: 56, height: 56)
            }
            Spacer()
            Button { Haptics.select(); player.cycleRepeat() } label: {
                Image(systemName: player.repeatMode.icon)
                    .font(.title3)
                    .foregroundStyle(player.repeatMode == .off ? .white.opacity(0.6) : accent)
                    .frame(width: 44, height: 44)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    private func bottomBar(_ accent: Color) -> some View {
        HStack(spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.3)) { showLyrics.toggle() }
            } label: {
                Image(systemName: showLyrics ? "quote.bubble.fill" : "quote.bubble")
                    .foregroundStyle(showLyrics ? accent : .white.opacity(0.7))
                    .frame(width: 44, height: 44)
            }
            Spacer()
            SleepTimerMenu(accent: accent)
            Spacer()
            VisualizerMenu(accent: accent) {
                withAnimation(.easeInOut(duration: 0.5)) { ambient = true }
            }
            Spacer()
            AirPlayButton()
                .frame(width: 44, height: 44)
            Spacer()
            Button { showQueue = true } label: {
                Image(systemName: "list.bullet").frame(width: 44, height: 44)
            }
            .foregroundStyle(.white.opacity(0.7))
        }
        .font(.title3)
        .buttonStyle(.plain)
    }
}

struct SleepTimerMenu: View {
    let accent: Color
    @Environment(Player.self) private var player

    var body: some View {
        Menu {
            if player.sleepActive {
                Button("Turn Off Timer", systemImage: "xmark", role: .destructive) { player.cancelSleep() }
            }
            Button("End of This Song", systemImage: "music.note") { player.setSleepAtTrackEnd() }
            ForEach([5, 10, 15, 30, 45, 60, 90], id: \.self) { m in
                Button("\(m) minutes") { player.setSleep(minutes: m) }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: player.sleepActive ? "moon.zzz.fill" : "moon.zzz")
                if let end = player.sleepEnd {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        Text(max(0, end.timeIntervalSince(ctx.date)).mmss)
                            .font(.caption.monospacedDigit())
                    }
                } else if player.sleepAtTrackEnd {
                    Text("end").font(.caption)
                }
            }
            .foregroundStyle(player.sleepActive ? accent : .white.opacity(0.7))
            .frame(minWidth: 44, minHeight: 44)
        }
    }
}

/// Playback speed, as a submenu of the ⋯ menu.
struct SpeedMenu: View {
    @Environment(Player.self) private var player
    private let speeds: [Float] = [0.5, 0.75, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2]

    var body: some View {
        Menu {
            ForEach(speeds, id: \.self) { s in
                Button {
                    player.setRate(s)
                } label: {
                    if s == player.rate { Label(Self.label(s), systemImage: "checkmark") } else { Text(Self.label(s)) }
                }
            }
        } label: {
            Label("Playback Speed · \(Self.label(player.rate))", systemImage: "gauge.with.dots.needle.67percent")
        }
    }

    static func label(_ s: Float) -> String {
        s == Float(Int(s)) ? "\(Int(s))×" : String(format: "%g×", s)
    }
}

/// Quick switch between visualizer styles, and the way into ambient mode.
struct VisualizerMenu: View {
    let accent: Color
    let openAmbient: () -> Void
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        Menu {
            Button("Ambient Mode", systemImage: "sparkles") { openAmbient() }
            Divider()
            Picker("Visualizer", selection: $settings.visualizer) {
                Label("Glow blobs", systemImage: "circle.hexagongrid.fill").tag(VisualizerStyle.blobs)
                Label("Bars", systemImage: "chart.bar.fill").tag(VisualizerStyle.bars)
                Label("Waveform", systemImage: "waveform.path").tag(VisualizerStyle.wave)
                Label("Off", systemImage: "circle.slash").tag(VisualizerStyle.off)
            }
            Toggle(isOn: $settings.artColors) {
                Label("Colours from Album Art", systemImage: "paintpalette")
            }
        } label: {
            Image(systemName: settings.visualizer == .off ? "waveform.slash" : "waveform")
                .foregroundStyle(settings.visualizer == .off ? .white.opacity(0.7) : accent)
                .frame(minWidth: 44, minHeight: 44)
        }
    }
}

/// The only parts of Now Playing that change every tick live in their own
/// small views, so the rest of the screen doesn't redraw 4 times a second.
struct ScrubberView: View {
    @Environment(Player.self) private var player
    @State private var scrub: Double?

    var body: some View {
        let shown = scrub ?? player.currentTime
        VStack(spacing: 6) {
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
}

struct AmbientProgress: View {
    let accent: Color
    @Environment(Player.self) private var player

    var body: some View {
        ProgressView(value: min(player.currentTime, max(player.duration, 1)), total: max(player.duration, 1))
            .progressViewStyle(.linear)
            .tint(accent.opacity(0.8))
            .frame(width: 160)
    }
}

/// The system AirPlay / Bluetooth speaker picker.
struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = UIColor.white.withAlphaComponent(0.7)
        v.prioritizesVideoDevices = false
        return v
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

/// Blurred, slowly drifting album art behind Now Playing. The blur is done
/// once per song on a tiny image; animating it only moves a bitmap.
struct AmbientBackground: View {
    let track: Track?
    var tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drift = false
    @State private var image: UIImage?
    @State private var imageID: UUID?

    var body: some View {
        ZStack {
            Theme.background
            if AppSettings.shared.artColors {
                tint.opacity(0.18)
            }
            Color.clear
                .overlay {
                    if let image, imageID == track?.id {
                        Image(uiImage: image)
                            .resizable()
                            .interpolation(.medium)
                            .scaledToFill()
                            .scaleEffect(drift ? 1.5 : 1.25)
                            .rotationEffect(.degrees(drift ? 8 : -8))
                            .opacity(0.75)
                            .transition(.opacity)
                    }
                }
                .clipped()
            LinearGradient(colors: [.black.opacity(0.15), .black.opacity(0.55), .black.opacity(0.85)],
                           startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.8), value: imageID)
        .task(id: track.map { ArtworkCache.shared.key($0.id, 0) }) {
            guard let track else { image = nil; imageID = nil; return }
            let img = await ArtworkCache.shared.blurred(track)
            image = img
            imageID = track.id
        }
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
            .themed()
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
