import Accelerate
import AVFoundation
import Foundation

/// One of the two players ("decks"). Two decks let the next song start
/// while the current one fades out (crossfade).
@MainActor
final class Deck {
    let node = AVAudioPlayerNode()
    let bus: AVAudioNodeBus
    var file: AVAudioFile?
    var format: AVAudioFormat?
    /// Player sample time at which `startFrame` of `file` plays.
    var timeBase: AVAudioFramePosition = 0
    var startFrame: AVAudioFramePosition = 0
    var cachedTime: Double = 0
    var isPlaying = false
    /// Bumped whenever scheduled audio is thrown away, so stale callbacks are ignored.
    var generation = 0
    /// A song scheduled right after the current one on this deck (gapless).
    var chained: (file: AVAudioFile, boundary: AVAudioFramePosition)?

    init(bus: AVAudioNodeBus) { self.bus = bus }

    var length: Double {
        guard let file else { return 0 }
        return Double(file.length) / file.processingFormat.sampleRate
    }
}

/// AVAudioEngine graph:
///   deck A ─┐
///           ├→ deck mixer → time/pitch (speed) → 10-band EQ → main mixer
///   deck B ─┘
/// A tap on the main mixer feeds the visualizer.
@MainActor
final class AudioEngine {
    private let engine = AVAudioEngine()
    private let decks = [Deck(bus: 0), Deck(bus: 1)]
    private var activeIndex = 0
    private let deckMixer = AVAudioMixerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private let eq = AVAudioUnitEQ(numberOfBands: EQPreset.frequencies.count)
    let analyzer = SpectrumAnalyzer()

    private var tapInstalled = false
    private var configObserver: NSObjectProtocol?
    private var idleStop: Task<Void, Never>?
    private var fadeTimer: Timer?
    private var fadingDeck: Deck?
    /// Volume for the current song (volume normalization).
    private var activeGain: Float = 1
    private var gainRamp: Task<Void, Never>?

    var onFinished: (() -> Void)?
    /// A gapless (chained) song just started.
    var onAdvanced: (() -> Void)?
    var onConfigurationChange: (() -> Void)?

    private var active: Deck { decks[activeIndex] }
    private var other: Deck { decks[1 - activeIndex] }

    var hasFile: Bool { active.file != nil }
    var isPlaying: Bool { active.isPlaying }
    var isCrossfading: Bool { fadingDeck != nil }
    var duration: Double { active.length }
    var chainedURL: URL? { active.chained?.file.url }

    init() {
        engine.attach(deckMixer)
        engine.attach(timePitch)
        engine.attach(eq)
        for d in decks { engine.attach(d.node) }
        for (band, freq) in zip(eq.bands, EQPreset.frequencies) {
            band.filterType = .parametric
            band.frequency = freq
            band.bandwidth = 1.0
            band.gain = 0
            band.bypass = false
        }
        eq.bypass = true

        let hwRate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        let fmt = AVAudioFormat(standardFormatWithSampleRate: hwRate > 0 ? hwRate : 44100, channels: 2)!
        engine.connect(deckMixer, to: timePitch, format: fmt)
        engine.connect(timePitch, to: eq, format: fmt)
        engine.connect(eq, to: engine.mainMixerNode, format: fmt)
        for d in decks {
            engine.connect(d.node, to: deckMixer, fromBus: 0, toBus: d.bus, format: nil)
        }

        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.onConfigurationChange?() }
        }
    }

    private func connect(_ d: Deck, format: AVAudioFormat) {
        if d.format?.sampleRate == format.sampleRate && d.format?.channelCount == format.channelCount { return }
        engine.disconnectNodeOutput(d.node)
        engine.connect(d.node, to: deckMixer, fromBus: 0, toBus: d.bus, format: format)
        d.format = format
    }

    /// After an audio route change the engine has stopped; connections are kept.
    func rewire() {
        engine.prepare()
    }

    // MARK: Loading and playing

    func load(url: URL) throws {
        finishFade()
        for d in decks { stop(d) }
        // Forget the old song first, so a file that fails to open can't
        // leave the previous song playable under the new song's title.
        let d = active
        d.file = nil
        d.startFrame = 0
        d.timeBase = 0
        d.cachedTime = 0
        let f = try AVAudioFile(forReading: url)
        connect(d, format: f.processingFormat)
        d.file = f
        d.startFrame = 0
        d.timeBase = 0
        d.cachedTime = 0
    }

    @discardableResult
    func play(from seconds: Double) -> Bool {
        finishFade()
        let d = active
        guard let file = d.file else { return false }
        stop(d)
        let sampleRate = file.processingFormat.sampleRate
        let safeSeconds = seconds.isFinite ? max(0, seconds) : 0
        let start = min(AVAudioFramePosition(safeSeconds * sampleRate), file.length)
        let remaining = file.length - start
        d.startFrame = start
        d.timeBase = 0
        d.cachedTime = Double(start) / sampleRate
        d.node.volume = activeGain

        guard startEngine() else { return false }
        let gen = d.generation
        guard remaining > 0 else {
            Task { @MainActor [weak self] in
                guard let self, d.generation == gen else { return }
                self.onFinished?()
            }
            return true
        }
        d.node.scheduleSegment(file, startingFrame: start, frameCount: AVAudioFrameCount(remaining), at: nil,
                               completionCallbackType: .dataPlayedBack,
                               completionHandler: Self.completion(self, deck: activeIndex, generation: gen))
        d.node.play()
        d.isPlaying = true
        return true
    }

    /// Keeps the engine warm for a while so pressing play again is instant;
    /// only after 20 s of silence is it paused to save battery.
    func pause() {
        finishFade()
        let d = active
        d.cachedTime = currentTime
        stop(d)
        analyzer.reset()
        idleStop?.cancel()
        idleStop = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard let self, !Task.isCancelled, !self.active.isPlaying else { return }
            self.engine.pause()
        }
    }

    func stop() {
        finishFade()
        for d in decks {
            stop(d)
            d.file = nil
            d.cachedTime = 0
        }
        engine.stop()
        analyzer.reset()
    }

    private func stop(_ d: Deck) {
        d.generation += 1
        d.node.stop()
        d.isPlaying = false
        d.chained = nil
    }

    private func startEngine() -> Bool {
        idleStop?.cancel()
        idleStop = nil
        if !engine.isRunning {
            do { try engine.start() } catch { return false }
        }
        return true
    }

    var currentTime: Double { time(of: active) }

    private func time(of d: Deck) -> Double {
        guard d.isPlaying, let file = d.file,
              let nodeTime = d.node.lastRenderTime,
              let playerTime = d.node.playerTime(forNodeTime: nodeTime) else { return d.cachedTime }
        let frames = playerTime.sampleTime - d.timeBase + d.startFrame
        let t = Double(frames) / playerTime.sampleRate
        return min(max(0, t), Double(file.length) / file.processingFormat.sampleRate)
    }

    /// Built outside the main actor: called on an audio thread.
    nonisolated private static func completion(_ engine: AudioEngine, deck: Int, generation: Int) -> AVAudioPlayerNodeCompletionHandler {
        { [weak engine] _ in
            Task { @MainActor in engine?.segmentEnded(deck: deck, generation: generation) }
        }
    }

    private func segmentEnded(deck i: Int, generation: Int) {
        let d = decks[i]
        guard d.generation == generation, d.isPlaying else { return }
        if let next = d.chained {
            // Gapless hand-over: the next song is already playing on this deck.
            d.file = next.file
            d.timeBase = next.boundary
            d.startFrame = 0
            d.chained = nil
            if i == activeIndex { onAdvanced?() }
            return
        }
        d.isPlaying = false
        d.cachedTime = d.length
        if i == activeIndex {
            onFinished?()
        } else if d === fadingDeck {
            finishFade()
        }
    }

    // MARK: Gapless

    /// Schedules the next song to start the instant this one ends. Only
    /// possible when both songs have the same sample rate and channels.
    func chainNext(url: URL) -> Bool {
        let d = active
        guard d.isPlaying, d.chained == nil, fadingDeck == nil, let cur = d.file, let fmt = d.format,
              let f = try? AVAudioFile(forReading: url),
              f.processingFormat.sampleRate == fmt.sampleRate,
              f.processingFormat.channelCount == fmt.channelCount else { return false }
        let boundary = d.timeBase + (cur.length - d.startFrame)
        d.chained = (f, boundary)
        d.node.scheduleFile(f, at: nil, completionCallbackType: .dataPlayedBack,
                            completionHandler: Self.completion(self, deck: activeIndex, generation: d.generation))
        return true
    }

    /// The queue changed after the next song was lined up: drop it.
    func cancelChain() {
        guard active.chained != nil else { return }
        let t = currentTime
        play(from: t)
    }

    // MARK: Crossfade

    /// Starts `url` on the other deck and fades between the two.
    func crossfade(to url: URL, duration: Double, gain: Float) -> Bool {
        guard fadingDeck == nil, active.isPlaying, let f = try? AVAudioFile(forReading: url) else { return false }
        let old = active
        let new = other
        stop(new)
        connect(new, format: f.processingFormat)
        new.file = f
        new.startFrame = 0
        new.timeBase = 0
        new.cachedTime = 0
        new.node.volume = 0
        guard startEngine() else { return false }
        let newIndex = 1 - activeIndex
        new.node.scheduleFile(f, at: nil, completionCallbackType: .dataPlayedBack,
                              completionHandler: Self.completion(self, deck: newIndex, generation: new.generation))
        new.node.play()
        new.isPlaying = true

        old.chained = nil
        activeIndex = newIndex
        activeGain = gain
        fadingDeck = old

        let startVolume = old.node.volume
        let started = Date()
        let length = max(0.3, duration)
        fadeTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let fading = self.fadingDeck else { return }
                let p = min(1, Date().timeIntervalSince(started) / length)
                // Equal-power curves keep the loudness steady through the fade.
                fading.node.volume = startVolume * Float(cos(p * .pi / 2))
                self.active.node.volume = self.activeGain * Float(sin(p * .pi / 2))
                if p >= 1 { self.finishFade() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        fadeTimer = timer
        return true
    }

    /// Ends a crossfade at once: the old song stops, the new one is at full volume.
    private func finishFade() {
        guard let old = fadingDeck else { return }
        fadeTimer?.invalidate()
        fadeTimer = nil
        fadingDeck = nil
        stop(old)
        old.file = nil
        active.node.volume = activeGain
    }

    // MARK: Sound settings

    /// Volume for the current song (used by volume normalization).
    /// With `ramp`, glides to the new volume over that many seconds, so a
    /// change in the middle of a song isn't a sudden jump.
    func setGain(_ gain: Float, ramp: Double = 0) {
        let target = min(max(gain, 0), 1)
        gainRamp?.cancel()
        gainRamp = nil
        activeGain = target
        guard fadingDeck == nil else { return }
        let node = active.node
        let start = node.volume
        guard ramp > 0, abs(start - target) > 0.01 else { node.volume = target; return }
        gainRamp = Task { [weak self] in
            let began = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                guard let self, !Task.isCancelled, self.fadingDeck == nil, self.active.node === node else { return }
                let p = Float(min(1, Date().timeIntervalSince(began) / ramp))
                node.volume = start + (target - start) * p
                if p >= 1 { return }
            }
        }
    }

    func setRate(_ rate: Float) {
        timePitch.rate = min(max(rate, 0.5), 2)
    }

    func setEQ(enabled: Bool, gains: [Float]) {
        for (band, gain) in zip(eq.bands, gains) { band.gain = min(max(gain, -12), 12) }
        // Lower the overall level a little when boosting, so loud songs don't distort.
        let maxBoost = gains.max() ?? 0
        eq.globalGain = enabled ? -max(0, maxBoost) * 0.6 : 0
        eq.bypass = !enabled
    }

    // MARK: Visualizer

    func setAnalyzing(_ on: Bool) {
        guard on != tapInstalled else { return }
        let mixer = engine.mainMixerNode
        if on {
            mixer.installTap(onBus: 0, bufferSize: 2048, format: nil, block: Self.makeTap(analyzer))
        } else {
            mixer.removeTap(onBus: 0)
            analyzer.reset()
        }
        tapInstalled = on
    }

    /// The tap runs on the audio thread, so build it outside the main actor.
    nonisolated private static func makeTap(_ analyzer: SpectrumAnalyzer) -> AVAudioNodeTapBlock {
        { buffer, _ in analyzer.process(buffer) }
    }
}

/// Measures how loud a song is, once, so loud songs can be turned down.
enum Loudness {
    /// Average loudness in dB (gated like broadcast loudness meters, unweighted).
    static func measure(url: URL) -> Double? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let fmt = file.processingFormat
        let block = AVAudioFrameCount(max(1024, fmt.sampleRate * 0.4))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: block) else { return nil }
        var energies: [Float] = []
        while file.framePosition < file.length {
            do { try file.read(into: buffer, frameCount: block) } catch { break }
            let n = Int(buffer.frameLength)
            guard n > 0, let channels = buffer.floatChannelData else { break }
            var sum: Float = 0
            for c in 0..<Int(fmt.channelCount) {
                var ms: Float = 0
                vDSP_measqv(channels[c], 1, &ms, vDSP_Length(n))
                sum += ms
            }
            energies.append(sum / Float(max(1, fmt.channelCount)))
        }
        let audible = energies.filter { $0 > 1e-7 }   // ignore silence (below -70 dB)
        guard !audible.isEmpty else { return nil }
        let firstMean = audible.reduce(0, +) / Float(audible.count)
        let loud = audible.filter { $0 > firstMean * 0.1 }   // ignore quiet parts (10 dB below average)
        let set = loud.isEmpty ? audible : loud
        let mean = set.reduce(0, +) / Float(set.count)
        return Double(10 * log10f(mean))
    }

    /// Turns songs louder than the target down (never up, to avoid distortion).
    static func gain(for loudness: Double?) -> Float {
        guard let loudness else { return 1 }
        let db = min(0, max(-12, -14 - loudness))
        return powf(10, Float(db) / 20)
    }
}

/// Turns audio into 32 frequency levels and a 64-point waveform, both 0…1.
final class SpectrumAnalyzer: @unchecked Sendable {
    static let bandCount = 32
    static let waveCount = 64
    private static let n = 1024

    private let lock = NSLock()
    private var _bands = [Float](repeating: 0, count: bandCount)
    private var _wave = [Float](repeating: 0, count: waveCount)
    private let fft = vDSP.FFT(log2n: 10, radix: .radix2, ofType: DSPSplitComplex.self)
    private let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: 1024, isHalfWindow: false)

    var bands: [Float] {
        lock.lock(); defer { lock.unlock() }
        return _bands
    }

    var wave: [Float] {
        lock.lock(); defer { lock.unlock() }
        return _wave
    }

    func reset() {
        lock.lock()
        _bands = [Float](repeating: 0, count: Self.bandCount)
        _wave = [Float](repeating: 0, count: Self.waveCount)
        lock.unlock()
    }

    func process(_ buffer: AVAudioPCMBuffer) {
        let n = Self.n
        guard let channels = buffer.floatChannelData, let fft, Int(buffer.frameLength) >= n else { return }
        var samples = Array(UnsafeBufferPointer(start: channels[0], count: n))

        var wave = [Float](repeating: 0, count: Self.waveCount)
        let step = n / Self.waveCount
        for i in 0..<Self.waveCount { wave[i] = max(-1, min(1, samples[i * step] * 2)) }

        vDSP.multiply(samples, window, result: &samples)
        var real = [Float](repeating: 0, count: n / 2)
        var imag = [Float](repeating: 0, count: n / 2)
        var mags = [Float](repeating: 0, count: n / 2)
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                samples.withUnsafeBytes { raw in
                    vDSP_ctoz(raw.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(n / 2))
                }
                fft.forward(input: split, output: &split)
                mags.withUnsafeMutableBufferPointer { mp in
                    vDSP_zvmags(&split, 1, mp.baseAddress!, 1, vDSP_Length(n / 2))
                }
            }
        }

        // Group FFT bins into log-spaced bands, then map decibels to 0…1.
        var bands = [Float](repeating: 0, count: Self.bandCount)
        let minBin: Float = 2
        let maxBin = Float(n / 2 - 1)
        for b in 0..<Self.bandCount {
            let lo = Int(minBin * powf(maxBin / minBin, Float(b) / Float(Self.bandCount)))
            let hi = max(lo + 1, Int(minBin * powf(maxBin / minBin, Float(b + 1) / Float(Self.bandCount))))
            var sum: Float = 0
            for k in lo..<min(hi, n / 2) { sum += mags[k] }
            let avg = sum / Float(max(1, hi - lo))
            let db = 10 * log10f(avg + 1e-9)
            bands[b] = min(1, max(0, (db - 5) / 50))
        }

        lock.lock()
        for i in 0..<Self.bandCount {
            // Rise fast, fall slowly.
            _bands[i] = bands[i] > _bands[i] ? bands[i] : _bands[i] * 0.82 + bands[i] * 0.18
        }
        _wave = wave
        lock.unlock()
    }
}
