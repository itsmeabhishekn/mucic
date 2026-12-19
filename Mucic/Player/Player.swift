import AVFoundation
import Foundation
import MediaPlayer
import Observation
import SwiftData
import SwiftUI
import UIKit

enum RepeatMode: Int, Codable {
    case off, all, one

    var icon: String { self == .one ? "repeat.1" : "repeat" }
    var next: RepeatMode {
        switch self {
        case .off: .all
        case .all: .one
        case .one: .off
        }
    }
}

/// The queue, playback state, lock screen and remote controls.
@MainActor
@Observable
final class Player {
    private(set) var queue: [Track] = []
    private(set) var index = 0
    private(set) var isPlaying = false
    var currentTime: Double = 0
    private(set) var shuffle = false
    private(set) var repeatMode: RepeatMode = .off
    private(set) var rate: Float = 1
    /// Sleep timer: pause at this time, or when the current song ends.
    private(set) var sleepEnd: Date?
    private(set) var sleepAtTrackEnd = false

    /// Queue order before shuffling, so shuffle can be turned off again.
    @ObservationIgnored private var original: [Track] = []
    @ObservationIgnored private let audio = AudioEngine()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastSave = Date.distantPast
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var restored = false
    @ObservationIgnored private var pausedByInterruption = false
    @ObservationIgnored private var context: ModelContext?
    @ObservationIgnored private var lastTick: Date?
    @ObservationIgnored private var listenedThisTrack: Double = 0
    @ObservationIgnored private var countedThisTrack = false
    /// Listening time not yet written to the song (writing every tick made
    /// every library screen redraw 4 times a second).
    @ObservationIgnored private var pendingListen: Double = 0
    @ObservationIgnored private var lastFlush = Date()
    @ObservationIgnored private var sessionActive = false
    @ObservationIgnored private var nowPlayingArt: (id: UUID, art: MPMediaItemArtwork?)?
    /// Gapless/crossfade bookkeeping for the hand-over to the next song.
    @ObservationIgnored private var chainedIndex: Int?
    @ObservationIgnored private var transitionTriedFor: UUID?
    /// Songs in a row that could not be opened, so skipping stops after one lap.
    @ObservationIgnored private var failedLoads = 0
    @ObservationIgnored private var measuring: Set<UUID> = []

    var current: Track? { queue.indices.contains(index) ? queue[index] : nil }
    var upNext: [Track] { index + 1 < queue.count ? Array(queue[(index + 1)...]) : [] }
    var duration: Double { current?.duration ?? 0 }
    var analyzer: SpectrumAnalyzer { audio.analyzer }
    var sleepActive: Bool { sleepEnd != nil || sleepAtTrackEnd }

    init() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio)
        audio.onFinished = { [weak self] in self?.trackFinished() }
        audio.onAdvanced = { [weak self] in self?.chainAdvanced() }
        audio.onConfigurationChange = { [weak self] in self?.engineReset() }
        setUpRemoteCommands()
        observeSession()
        NotificationCenter.default.addObserver(forName: .songInfoChanged, object: nil, queue: .main) { [weak self] note in
            let id = note.object as? UUID
            MainActor.assumeIsolated {
                guard let self, let id, self.current?.id == id else { return }
                self.refreshNowPlaying()
            }
        }
        rate = AppSettings.shared.speed
        audio.setRate(rate)
        applyEQ()
    }

    // MARK: Sound

    func setRate(_ value: Float) {
        rate = min(max(value, 0.5), 2)
        audio.setRate(rate)
        AppSettings.shared.speed = rate
        changed()
    }

    func applyEQ() {
        let s = AppSettings.shared
        audio.setEQ(enabled: s.eqEnabled, gains: s.eqGains)
    }

    func setVisualizer(_ on: Bool) {
        audio.setAnalyzing(on)
    }

    // MARK: Sleep timer

    func setSleep(minutes: Int) {
        sleepAtTrackEnd = false
        sleepEnd = Date().addingTimeInterval(Double(minutes) * 60)
    }

    func setSleepAtTrackEnd() {
        sleepEnd = nil
        sleepAtTrackEnd = true
    }

    func cancelSleep() {
        sleepEnd = nil
        sleepAtTrackEnd = false
    }

    // MARK: Starting playback

    func play(_ tracks: [Track], startAt start: Int = 0, shuffled: Bool = false) {
        guard !tracks.isEmpty else { return }
        let i = min(max(0, start), tracks.count - 1)
        original = tracks
        if shuffled {
            shuffle = true
            queue = tracks.shuffled()
            index = 0
        } else if shuffle {
            var rest = tracks
            let first = rest.remove(at: i)
            queue = [first] + rest.shuffled()
            index = 0
        } else {
            queue = tracks
            index = i
        }
        loadCurrent(autoplay: true)
    }

    func togglePlay() { isPlaying ? pause() : resume() }

    func pause() {
        guard isPlaying else { return }
        currentTime = audio.currentTime
        audio.pause()
        isPlaying = false
        lastTick = nil
        flushListening()
        changed()
    }

    func resume() {
        guard current != nil else { return }
        // The user chose to play: an old interruption no longer counts, and a
        // sleep timer that ran out while paused must not pause again.
        pausedByInterruption = false
        if let end = sleepEnd, Date() >= end { sleepEnd = nil }
        guard audio.hasFile else { loadCurrent(autoplay: true, at: currentTime); return }
        chainedIndex = nil
        transitionTriedFor = nil
        activateSession()
        isPlaying = audio.play(from: currentTime)
        changed()
    }

    func next() { advance(auto: false) }

    func previous() {
        if currentTime > 3 || index == 0 {
            seek(to: 0)
        } else {
            index -= 1
            loadCurrent(autoplay: isPlaying)
        }
    }

    func seek(to time: Double) {
        chainedIndex = nil
        transitionTriedFor = nil
        currentTime = min(max(0, time), max(duration, 0))
        if isPlaying { audio.play(from: currentTime) }
        changed()
    }

    // MARK: Queue

    func jump(toUpNext offset: Int) {
        let target = index + 1 + offset
        guard queue.indices.contains(target) else { return }
        index = target
        loadCurrent(autoplay: true)
    }

    func playNext(_ track: Track) {
        guard current != nil else { play([track]); return }
        queue.insert(track, at: index + 1)
        if let cur = current, let pos = original.firstIndex(where: { $0.id == cur.id }) {
            original.insert(track, at: pos + 1)
        } else {
            original.append(track)
        }
        changed()
    }

    /// Several songs, in order, right after the current one.
    func playNext(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        guard current != nil else { play(tracks); return }
        queue.insert(contentsOf: tracks, at: index + 1)
        if let cur = current, let pos = original.firstIndex(where: { $0.id == cur.id }) {
            original.insert(contentsOf: tracks, at: pos + 1)
        } else {
            original.append(contentsOf: tracks)
        }
        changed()
    }

    func addToQueue(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        guard current != nil else { play(tracks); return }
        queue.append(contentsOf: tracks)
        original.append(contentsOf: tracks)
        changed()
    }

    func addToQueue(_ track: Track) {
        guard current != nil else { play([track]); return }
        queue.append(track)
        original.append(track)
        changed()
    }

    func removeUpNext(at offsets: IndexSet) {
        let indices = offsets.map { $0 + index + 1 }.filter { queue.indices.contains($0) }
        let removed = indices.map { queue[$0] }
        for i in indices.sorted(by: >) { queue.remove(at: i) }
        for t in removed where !queue.contains(where: { $0.id == t.id }) {
            original.removeAll { $0.id == t.id }
        }
        changed()
    }

    func moveUpNext(from source: IndexSet, to destination: Int) {
        var up = upNext
        up.move(fromOffsets: source, toOffset: destination)
        queue = Array(queue[...index]) + up
        if !shuffle { original = queue }
        changed()
    }

    func toggleShuffle() {
        shuffle.toggle()
        guard let cur = current else { changed(); return }
        if shuffle {
            original = queue
            var rest = queue
            rest.remove(at: index)
            queue = [cur] + rest.shuffled()
            index = 0
        } else {
            queue = original.isEmpty ? queue : original
            index = queue.firstIndex(where: { $0.id == cur.id }) ?? 0
        }
        changed()
    }

    func cycleRepeat() {
        repeatMode = repeatMode.next
        changed()
    }

    /// Call when songs are deleted from the library.
    func forget(_ ids: Set<UUID>) {
        let cur = current
        // Songs removed before the current one shift it towards the front.
        let removedBefore = queue.prefix(index).filter { ids.contains($0.id) }.count
        queue.removeAll { ids.contains($0.id) }
        original.removeAll { ids.contains($0.id) }
        if let cur, ids.contains(cur.id) {
            audio.stop()
            index = max(0, min(index - removedBefore, queue.count - 1))
            isPlaying = false
            currentTime = 0
            if current != nil { loadCurrent(autoplay: false) } else { changed() }
        } else if let cur {
            index = queue.firstIndex(where: { $0.id == cur.id }) ?? 0
            changed()
        }
    }

    // MARK: Internals

    private func advance(auto: Bool) {
        let keepPlaying = isPlaying || auto
        if index + 1 < queue.count {
            index += 1
            loadCurrent(autoplay: keepPlaying)
        } else {
            index = 0
            loadCurrent(autoplay: keepPlaying && repeatMode == .all)
        }
    }

    private func trackFinished() {
        countListenIfNeeded(force: true)
        if sleepAtTrackEnd {
            sleepAtTrackEnd = false
            isPlaying = false
            if index + 1 < queue.count { index += 1 }
            loadCurrent(autoplay: false)
            return
        }
        if repeatMode == .one {
            loadCurrent(autoplay: true)
        } else {
            advance(auto: true)
        }
    }

    private func loadCurrent(autoplay: Bool, at time: Double = 0) {
        guard let track = current else {
            audio.stop()
            isPlaying = false
            changed()
            return
        }
        flushListening()
        currentTime = time
        listenedThisTrack = 0
        countedThisTrack = false
        OnlineLookup.shared.enrich(track)
        if queue.indices.contains(index + 1) { OnlineLookup.shared.prefetchLyrics(queue[index + 1]) }
        chainedIndex = nil
        transitionTriedFor = nil
        do {
            try audio.load(url: track.fileURL)
            failedLoads = 0
        } catch {
            isPlaying = false
            changed()
            // Missing or damaged file: move on, unless every song failed.
            failedLoads += 1
            if autoplay, failedLoads < queue.count, (index + 1 < queue.count || repeatMode == .all) {
                index = (index + 1) % queue.count
                Task { @MainActor in self.loadCurrent(autoplay: true) }
            } else {
                failedLoads = 0
            }
            return
        }
        audio.setGain(gain(for: track))
        measureLoudness(track)
        if autoplay {
            activateSession()
            isPlaying = audio.play(from: time)
        } else {
            isPlaying = false
        }
        changed()
    }

    private func activateSession() {
        guard !sessionActive else { return }
        sessionActive = (try? AVAudioSession.sharedInstance().setActive(true)) != nil
    }

    private func flushListening() {
        guard pendingListen > 0 else { return }
        current?.listenedSeconds += pendingListen
        pendingListen = 0
        lastFlush = Date()
    }

    private func engineReset() {
        audio.rewire()
        if isPlaying { isPlaying = audio.play(from: currentTime) }
    }

    /// Runs after every state change: lock screen info, timer, saving.
    /// While playing, saving happens every 10 s from `tick` instead.
    private func changed() {
        updateNowPlaying()
        if isPlaying {
            if timer == nil {
                let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                    Task { @MainActor in self?.tick() }
                }
                RunLoop.main.add(t, forMode: .common)
                timer = t
            }
        } else {
            timer?.invalidate()
            timer = nil
        }
        if !isPlaying || Date().timeIntervalSince(lastSave) > 2 { saveState() }
    }

    private func tick() {
        guard isPlaying else { lastTick = nil; return }
        currentTime = audio.currentTime
        let now = Date()
        if let last = lastTick {
            let dt = min(now.timeIntervalSince(last), 1)
            listenedThisTrack += dt
            pendingListen += dt
        }
        lastTick = now
        countListenIfNeeded(force: false)
        manageTransition()
        if let end = sleepEnd, now >= end {
            sleepEnd = nil
            pause()
            return
        }
        if now.timeIntervalSince(lastFlush) > 60 { flushListening() }
        if now.timeIntervalSince(lastSave) > 10 { saveState() }
    }

    // MARK: Gapless, crossfade, volume normalization

    /// The song that plays after this one on its own.
    private func upcomingIndex() -> Int? {
        if repeatMode == .one { return index }
        if index + 1 < queue.count { return index + 1 }
        if repeatMode == .all, !queue.isEmpty { return 0 }
        return nil
    }

    /// Near the end of a song, lines up the next one: gapless (same deck)
    /// or a crossfade (second deck), depending on Settings.
    private func manageTransition() {
        guard isPlaying, !sleepAtTrackEnd, let cur = current, let ni = upcomingIndex() else {
            if audio.chainedURL != nil { audio.cancelChain(); chainedIndex = nil }
            return
        }
        let next = queue[ni]
        let s = AppSettings.shared

        // Something already lined up? Keep it only if it's still the right song.
        if audio.chainedURL != nil {
            if chainedIndex != ni || audio.chainedURL?.lastPathComponent != next.fileName {
                audio.cancelChain()
                chainedIndex = nil
                transitionTriedFor = nil
            }
            return
        }
        guard !audio.isCrossfading else { return }

        let length = audio.duration > 0 ? audio.duration : cur.duration
        let remaining = (length - currentTime) / Double(max(rate, 0.1))
        if remaining < 45 { measureLoudness(next) }
        guard transitionTriedFor != next.id else { return }

        let fade = crossfadeLength(from: cur, to: next, sameSong: ni == index)
        if fade > 0 {
            if remaining <= fade {
                transitionTriedFor = next.id
                startCrossfade(to: ni, duration: remaining)
            }
        } else if s.gapless, remaining <= 6 {
            transitionTriedFor = next.id
            if audio.chainNext(url: next.fileURL) { chainedIndex = ni }
        }
    }

    private func crossfadeLength(from cur: Track, to next: Track, sameSong: Bool) -> Double {
        let s = AppSettings.shared
        guard s.crossfade > 0, !sameSong else { return 0 }
        // Albums meant to flow into each other stay gapless.
        if s.crossfadeSkipAlbums, !cur.album.isEmpty, cur.albumKey == next.albumKey,
           next.trackNumber == cur.trackNumber + 1 { return 0 }
        // Very short songs don't get a crossfade longer than a third of them.
        return min(s.crossfade, min(cur.duration, next.duration) / 3)
    }

    private func startCrossfade(to ni: Int, duration: Double) {
        let next = queue[ni]
        guard audio.crossfade(to: next.fileURL, duration: duration, gain: gain(for: next)) else { return }
        finishedCurrent()
        index = ni
        switchedTrack()
    }

    /// The chained song took over (gapless).
    private func chainAdvanced() {
        guard let ni = chainedIndex, queue.indices.contains(ni) else { return }
        finishedCurrent()
        index = ni
        chainedIndex = nil
        audio.setGain(gain(for: queue[ni]))
        switchedTrack()
    }

    /// Bookkeeping when a song ends without going through `loadCurrent`.
    private func finishedCurrent() {
        countListenIfNeeded(force: true)
        flushListening()
    }

    private func switchedTrack() {
        listenedThisTrack = 0
        countedThisTrack = false
        transitionTriedFor = nil
        currentTime = audio.currentTime
        if let t = current {
            OnlineLookup.shared.enrich(t)
            measureLoudness(t)
        }
        if queue.indices.contains(index + 1) { OnlineLookup.shared.prefetchLyrics(queue[index + 1]) }
        changed()
    }

    private func gain(for track: Track) -> Float {
        AppSettings.shared.normalize ? Loudness.gain(for: track.loudness) : 1
    }

    /// Normalization was switched on or off in Settings.
    func applyGain() {
        if let t = current { audio.setGain(gain(for: t)) }
        if AppSettings.shared.normalize, let t = current { measureLoudness(t) }
    }

    /// Measures a song's loudness once (in the background) and remembers it.
    private func measureLoudness(_ track: Track) {
        guard AppSettings.shared.normalize, track.loudness == nil, !measuring.contains(track.id) else { return }
        let id = track.id
        let url = track.fileURL
        measuring.insert(id)
        Task {
            let value = await Task.detached(priority: .utility) { Loudness.measure(url: url) }.value
            // A file that can't be measured stays in `measuring`, so it isn't retried every tick.
            guard let value, !track.isGone else { return }
            measuring.remove(id)
            track.loudness = value
            if current?.id == id { audio.setGain(gain(for: track), ramp: 2) }
        }
    }

    /// A song counts as played after 30 seconds or half its length.
    private func countListenIfNeeded(force: Bool) {
        guard !countedThisTrack, let t = current else { return }
        guard force || listenedThisTrack >= min(30, max(t.duration * 0.5, 5)) else { return }
        countedThisTrack = true
        t.playCount += 1
        t.lastPlayed = Date()
        context?.insert(PlayEvent(track: t))
    }

    // MARK: Lock screen

    /// Call after a song's info or artwork was edited.
    func refreshNowPlaying() {
        nowPlayingArt = nil
        updateNowPlaying()
    }

    private func updateNowPlaying() {
        let center = MPNowPlayingInfoCenter.default()
        guard let t = current else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: t.title,
            MPMediaItemPropertyArtist: t.artistDisplay,
            MPMediaItemPropertyAlbumTitle: t.albumDisplay,
            MPMediaItemPropertyPlaybackDuration: t.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(rate) : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(rate),
            MPNowPlayingInfoPropertyPlaybackQueueIndex: index,
            MPNowPlayingInfoPropertyPlaybackQueueCount: queue.count,
        ]
        if nowPlayingArt?.id != t.id {
            let art = t.artwork.flatMap { UIImage(data: $0) }.map { Self.makeArtwork($0) }
            nowPlayingArt = (t.id, art)
        }
        if let art = nowPlayingArt?.art { info[MPMediaItemPropertyArtwork] = art }
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
    }

    /// Built outside the main actor: iOS calls the image handler on a background queue.
    nonisolated private static func makeArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    private func setUpRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        c.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlay() }
            return .success
        }
        c.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        c.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }
        c.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let time = e.positionTime
            Task { @MainActor in self?.seek(to: time) }
            return .success
        }
    }

    // MARK: Interruptions (calls, Siri) and headphones unplugged

    private func observeSession() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor in self?.handleInterruption(type: type, options: options) }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor in
                if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { self?.pause() }
            }
        })
    }

    private func handleInterruption(type: UInt?, options: UInt?) {
        guard let type, let kind = AVAudioSession.InterruptionType(rawValue: type) else { return }
        switch kind {
        case .began:
            sessionActive = false
            if isPlaying {
                pausedByInterruption = true
                pause()
            } else {
                pausedByInterruption = false
            }
        case .ended:
            let opts = AVAudioSession.InterruptionOptions(rawValue: options ?? 0)
            if pausedByInterruption, opts.contains(.shouldResume) { resume() }
            pausedByInterruption = false
        @unknown default:
            break
        }
    }

    // MARK: Resume where you left off

    private struct SavedState: Codable {
        var queue: [UUID]
        var original: [UUID]
        var index: Int
        var time: Double
        var shuffle: Bool
        var repeatMode: Int
    }

    private static let stateKey = "player.state.v1"

    func saveState() {
        lastSave = Date()
        flushListening()
        let s = SavedState(queue: queue.map(\.id), original: original.map(\.id), index: index,
                           time: currentTime, shuffle: shuffle, repeatMode: repeatMode.rawValue)
        if let data = try? JSONEncoder().encode(s) {
            UserDefaults.standard.set(data, forKey: Self.stateKey)
        }
    }

    func restore(context: ModelContext) {
        guard !restored else { return }
        restored = true
        self.context = context
        guard let data = UserDefaults.standard.data(forKey: Self.stateKey),
              let s = try? JSONDecoder().decode(SavedState.self, from: data) else { return }
        let all = (try? context.fetch(FetchDescriptor<Track>())) ?? []
        let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        queue = s.queue.compactMap { byID[$0] }
        original = s.original.compactMap { byID[$0] }
        shuffle = s.shuffle
        repeatMode = RepeatMode(rawValue: s.repeatMode) ?? .off
        guard !queue.isEmpty else { return }
        // Find the saved song by id: songs removed since then shift positions.
        if s.queue.indices.contains(s.index), let i = queue.firstIndex(where: { $0.id == s.queue[s.index] }) {
            index = i
            loadCurrent(autoplay: false, at: s.time)
        } else {
            index = min(max(0, s.index), queue.count - 1)
            loadCurrent(autoplay: false)
        }
    }
}
