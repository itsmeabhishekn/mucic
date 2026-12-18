import AVFoundation
import Foundation

/// Thin wrapper around AVAudioEngine + AVAudioPlayerNode.
///
/// We use the engine (instead of AVPlayer) from day one so the equalizer,
/// crossfade, gapless playback and visualizer can plug into it later.
@MainActor
final class AudioEngine {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private var file: AVAudioFile?
    private var startFrame: AVAudioFramePosition = 0
    private var cachedTime: Double = 0
    /// Bumped whenever scheduled audio is thrown away, so stale
    /// completion callbacks are ignored.
    private var generation = 0
    private(set) var isPlaying = false
    private var configObserver: NSObjectProtocol?

    var onFinished: (() -> Void)?
    var onConfigurationChange: (() -> Void)?

    var hasFile: Bool { file != nil }

    init() {
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: nil)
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
        rewire()
    }

    /// Connects the player to the mixer using the current file's format.
    func rewire() {
        guard let file else { return }
        engine.disconnectNodeOutput(node)
        engine.connect(node, to: engine.mainMixerNode, format: file.processingFormat)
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

        node.scheduleSegment(file, startingFrame: start, frameCount: AVAudioFrameCount(remaining), at: nil,
                             completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == gen, self.isPlaying else { return }
                self.isPlaying = false
                self.cachedTime = Double(file.length) / sampleRate
                self.onFinished?()
            }
        }
        node.play()
        isPlaying = true
        return true
    }

    func pause() {
        cachedTime = currentTime
        stopNode()
        engine.pause()
    }

    func stop() {
        stopNode()
        engine.stop()
        file = nil
        cachedTime = 0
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
}
