import Accelerate
import AVFoundation
import Foundation

/// AVAudioEngine graph:  player → time/pitch (speed) → 10-band EQ → mixer.
/// A tap on the mixer feeds the visualizer.
@MainActor
final class AudioEngine {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private let eq = AVAudioUnitEQ(numberOfBands: EQPreset.frequencies.count)
    let analyzer = SpectrumAnalyzer()

    private var file: AVAudioFile?
    private var wiredFormat: AVAudioFormat?
    private var startFrame: AVAudioFramePosition = 0
    private var cachedTime: Double = 0
    /// Bumped whenever scheduled audio is thrown away, so stale
    /// completion callbacks are ignored.
    private var generation = 0
    private var tapInstalled = false
    private(set) var isPlaying = false
    private var configObserver: NSObjectProtocol?
    private var idleStop: Task<Void, Never>?

    var onFinished: (() -> Void)?
    var onConfigurationChange: (() -> Void)?

    var hasFile: Bool { file != nil }

    init() {
        engine.attach(node)
        engine.attach(timePitch)
        engine.attach(eq)
        for (band, freq) in zip(eq.bands, EQPreset.frequencies) {
            band.filterType = .parametric
            band.frequency = freq
            band.bandwidth = 1.0
            band.gain = 0
            band.bypass = false
        }
        eq.bypass = true
        engine.connect(node, to: timePitch, format: nil)
        engine.connect(timePitch, to: eq, format: nil)
        engine.connect(eq, to: engine.mainMixerNode, format: nil)
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.onConfigurationChange?() }
        }
    }

    func load(url: URL) throws {
        stopNode()
        let f = try AVAudioFile(forReading: url)
        file = f
        startFrame = 0
        cachedTime = 0
        let fmt = f.processingFormat
        if wiredFormat?.sampleRate != fmt.sampleRate || wiredFormat?.channelCount != fmt.channelCount {
            rewire()
        }
    }

    /// Connects the chain using the current file's format.
    func rewire() {
        guard let file else { return }
        let fmt = file.processingFormat
        engine.disconnectNodeOutput(node)
        engine.disconnectNodeOutput(timePitch)
        engine.disconnectNodeOutput(eq)
        engine.connect(node, to: timePitch, format: fmt)
        engine.connect(timePitch, to: eq, format: fmt)
        engine.connect(eq, to: engine.mainMixerNode, format: fmt)
        wiredFormat = fmt
    }

    @discardableResult
    func play(from seconds: Double) -> Bool {
        guard let file else { return false }
        stopNode()
        let sampleRate = file.processingFormat.sampleRate
        let safeSeconds = seconds.isFinite ? max(0, seconds) : 0
        let start = min(AVAudioFramePosition(safeSeconds * sampleRate), file.length)
        let remaining = file.length - start
        startFrame = start
        cachedTime = Double(start) / sampleRate

        idleStop?.cancel()
        idleStop = nil
        if !engine.isRunning {
            do { try engine.start() } catch { return false }
        }

        let gen = generation
        guard remaining > 0 else {
            Task { @MainActor [weak self] in
                guard let self, self.generation == gen else { return }
                self.onFinished?()
            }
            return true
        }

        let endTime = Double(file.length) / sampleRate
        node.scheduleSegment(file, startingFrame: start, frameCount: AVAudioFrameCount(remaining), at: nil,
                             completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == gen, self.isPlaying else { return }
                self.isPlaying = false
                self.cachedTime = endTime
                self.onFinished?()
            }
        }
        node.play()
        isPlaying = true
        return true
    }

    /// Keeps the engine warm for a while so pressing play again is instant;
    /// only after 20 s of silence is it paused to save battery.
    func pause() {
        cachedTime = currentTime
        stopNode()
        analyzer.reset()
        idleStop?.cancel()
        idleStop = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard let self, !Task.isCancelled, !self.isPlaying else { return }
            self.engine.pause()
        }
    }

    func stop() {
        stopNode()
        engine.stop()
        file = nil
        cachedTime = 0
        analyzer.reset()
    }

    private func stopNode() {
        generation += 1
        node.stop()
        isPlaying = false
    }

    var currentTime: Double {
        guard isPlaying, let file,
              let nodeTime = node.lastRenderTime,
              let playerTime = node.playerTime(forNodeTime: nodeTime) else { return cachedTime }
        let t = Double(startFrame + playerTime.sampleTime) / playerTime.sampleRate
        let length = Double(file.length) / file.processingFormat.sampleRate
        return min(max(0, t), length)
    }

    // MARK: Sound settings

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
