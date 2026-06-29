import Foundation
import AVFoundation
import Combine

/// Owns the live playback graph for the preview: schedules either the bundled synthesized bed
/// or an imported audio file on an `AVAudioPlayerNode`, taps the main mixer, and publishes
/// smoothed `SpectralBands` for the Metal renderer to read each frame.
///
/// Publishing happens on the main actor; the FFT runs on the audio render thread.
@MainActor
final class AudioConductor: ObservableObject {
    @Published private(set) var bands: SpectralBands = .silent
    @Published private(set) var isPlaying = false
    @Published private(set) var sourceName: String = "Lit synthétisé"

    /// Mono samples + sample rate of the current source, kept for the deterministic export pass.
    private(set) var sourceSamples: [Float] = []
    private(set) var sourceSampleRate: Float = Float(BedSynth.sampleRate)
    private(set) var sourceDuration: Double = 0

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var attached = false
    private var currentBuffer: AVAudioPCMBuffer?

    // Read from the audio render thread inside the nonisolated tap; the FFT core is itself
    // thread-confined per call and the smoother is only touched there, so this is safe.
    private nonisolated(unsafe) let core = FFTCore(fftSize: 2048)
    private nonisolated(unsafe) var smoother = BandSmoother(sensitivity: 1.1, attack: 0.5, release: 0.07)

    init() {
        loadBundledBed()
    }

    // MARK: - Sources

    /// The default: a looping cinematic bed rendered in `BedSynth`.
    func loadBundledBed() {
        let samples = BedSynth.render(seconds: 16.0)
        sourceSamples = samples
        sourceSampleRate = Float(BedSynth.sampleRate)
        sourceDuration = Double(samples.count) / BedSynth.sampleRate
        sourceName = "Lit synthétisé"
        currentBuffer = makeBuffer(samples, sampleRate: BedSynth.sampleRate)
        rescheduleIfPlaying()
    }

    /// Import a user audio file (Files). Decodes to mono `[Float]`, builds the playback buffer,
    /// and caches the samples for export. Falls back to the bed on failure.
    func loadAudioFile(url: URL) {
        let needsStop = url.startAccessingSecurityScopedResource()
        defer { if needsStop { url.stopAccessingSecurityScopedResource() } }

        guard let file = try? AVAudioFile(forReading: url) else {
            Log.audio.error("could not open audio file")
            loadBundledBed()
            return
        }
        let fmt = file.processingFormat
        let frames = AVAudioFrameCount(file.length)
        guard frames > 0,
              let inBuf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames),
              (try? file.read(into: inBuf)) != nil,
              let mono = inBuf.monoSamples() else {
            loadBundledBed()
            return
        }

        sourceSamples = mono
        sourceSampleRate = Float(fmt.sampleRate)
        sourceDuration = Double(mono.count) / fmt.sampleRate
        sourceName = url.deletingPathExtension().lastPathComponent

        // Build a standard mono playback buffer at the file's sample rate.
        currentBuffer = makeBuffer(mono, sampleRate: fmt.sampleRate)
        rescheduleIfPlaying()
    }

    // MARK: - Transport

    func play() {
        guard let buffer = currentBuffer else { return }
        prepareGraph(format: buffer.format)
        do {
            if !engine.isRunning { try engine.start() }
            player.stop()
            player.scheduleBuffer(buffer, at: nil, options: [.loops], completionHandler: nil)
            player.play()
            isPlaying = true
        } catch {
            Log.audio.error("play failed: \(error.localizedDescription)")
        }
    }

    func stop() {
        player.stop()
        bands = .silent
        isPlaying = false
    }

    func toggle() { isPlaying ? stop() : play() }

    private func rescheduleIfPlaying() {
        if isPlaying { play() }
    }

    // MARK: - Graph

    private func prepareGraph(format: AVAudioFormat) {
        if !attached {
            engine.attach(player)
            attached = true
            installTap()
        }
        // (Re)connect in case the source format changed.
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.prepare()
    }

    private func installTap() {
        let mixer = engine.mainMixerNode
        let fmt = mixer.outputFormat(forBus: 0)
        mixer.removeTap(onBus: 0)
        mixer.installTap(onBus: 0, bufferSize: AVAudioFrameCount(core.fftSize), format: fmt) { [weak self] buffer, _ in
            self?.processTap(buffer)
        }
    }

    private nonisolated func processTap(_ buffer: AVAudioPCMBuffer) {
        guard let ch = buffer.floatChannelData else { return }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return }
        let sr = Float(buffer.format.sampleRate)
        let raw = core.bands(samples: ch[0], count: count, sampleRate: sr)
        let smoothed = smoother.step(raw)
        Task { @MainActor [weak self] in
            self?.bands = smoothed
        }
    }

    // MARK: - Buffer helpers

    private func makeBuffer(_ samples: [Float], sampleRate: Double) -> AVAudioPCMBuffer? {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                            frameCapacity: AVAudioFrameCount(max(1, samples.count))) else {
            return nil
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        if let ptr = buffer.floatChannelData?[0] {
            samples.withUnsafeBufferPointer { src in
                if let base = src.baseAddress { ptr.update(from: base, count: samples.count) }
            }
        }
        return buffer
    }
}

extension AVAudioPCMBuffer {
    /// Down-mix any channel layout to a single mono `[Float]`.
    func monoSamples() -> [Float]? {
        guard let chans = floatChannelData else { return nil }
        let n = Int(frameLength)
        guard n > 0 else { return nil }
        let channelCount = Int(format.channelCount)
        var out = [Float](repeating: 0, count: n)
        if channelCount == 1 {
            out.withUnsafeMutableBufferPointer { dst in
                dst.baseAddress!.update(from: chans[0], count: n)
            }
        } else {
            for c in 0..<channelCount {
                let src = chans[c]
                for i in 0..<n { out[i] += src[i] }
            }
            let scale = 1.0 / Float(channelCount)
            for i in 0..<n { out[i] *= scale }
        }
        return out
    }
}
