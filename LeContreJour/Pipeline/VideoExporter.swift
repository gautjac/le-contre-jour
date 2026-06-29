import Foundation
import AVFoundation
import CoreImage
import CoreMedia
import Photos
import UIKit

/// Renders the finished depth music video to an .mp4 and saves it to Photos.
///
/// Pipeline: pre-analyse the audio into per-frame `SpectralBands` (deterministic, identical to
/// the preview's FFT), render each output frame through the `DepthCompositor`, append the
/// CVPixelBuffers through an `AVAssetWriterInputPixelBufferAdaptor`, and mux the audio bed/file
/// as an AAC track. Non-realtime with back-pressure so it runs as fast as the GPU allows.
actor VideoExporter {

    struct Settings {
        var fps: Double = 30
        var duration: Double = 8.0          // seconds of finished video
        var maxDimension: CGFloat = 1080     // longest side of the output
    }

    enum ExportError: Error { case writerInit, noFrames, cancelled, save }

    private let compositor = DepthCompositor()

    /// Render + save. `progress` is called on the main actor with 0...1.
    func export(source: DepthSource,
                audioSamples: [Float],
                audioSampleRate: Float,
                params: RenderParams,
                settings: Settings,
                progress: @escaping @Sendable (Double) -> Void) async throws -> URL {

        let fps = settings.fps
        let duration = max(1.0, min(settings.duration, max(1.0, source.duration > 0.5 ? max(source.duration, 4) : 8)))
        let frameCount = Int((duration * fps).rounded())
        guard frameCount > 0 else { throw ExportError.noFrames }

        // Output dimensions: scale the source's natural size to fit maxDimension, even values.
        let outSize = Self.outputSize(for: source.naturalSize, maxDim: settings.maxDimension)

        // Pre-analyse audio for deterministic, preview-matching reactivity.
        let bandsTable = OfflineSpectrum.analyze(samples: audioSamples,
                                                 sampleRate: audioSampleRate,
                                                 frameCount: frameCount, fps: fps)

        // --- Writer setup ---
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("contre-jour-\(Int(Date().timeIntervalSince1970)).mp4")
        try? FileManager.default.removeItem(at: url)

        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else {
            throw ExportError.writerInit
        }

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(outSize.width),
            AVVideoHeightKey: Int(outSize.height),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Int(outSize.width * outSize.height) * 10,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: Int(fps),
            ],
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false
        let adaptorAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(outSize.width),
            kCVPixelBufferHeightKey as String: Int(outSize.height),
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput,
                                                           sourcePixelBufferAttributes: adaptorAttrs)

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: Double(audioSampleRate),
            AVEncoderBitRateKey: 128_000,
        ]
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        audioInput.expectsMediaDataInRealTime = false

        guard writer.canAdd(videoInput), writer.canAdd(audioInput) else { throw ExportError.writerInit }
        writer.add(videoInput)
        writer.add(audioInput)
        guard writer.startWriting() else { throw ExportError.writerInit }
        writer.startSession(atSourceTime: .zero)

        // --- Video render loop ---
        let timescale: CMTimeScale = 600
        let ctx = compositor.context
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)

        try await renderVideo(frameCount: frameCount, fps: fps, outSize: outSize, source: source,
                              bandsTable: bandsTable, params: params, adaptor: adaptor,
                              videoInput: videoInput, ctx: ctx, colorSpace: colorSpace,
                              timescale: timescale) { p in
            Task { @MainActor in progress(p * 0.85) }
        }
        videoInput.markAsFinished()

        // --- Audio track ---
        await appendAudio(samples: audioSamples, sampleRate: audioSampleRate,
                          duration: duration, input: audioInput)
        audioInput.markAsFinished()

        // --- Finalise ---
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            writer.finishWriting { cont.resume() }
        }
        guard writer.status == .completed else {
            Log.export.error("writer failed: \(String(describing: writer.error))")
            throw ExportError.writerInit
        }
        Task { @MainActor in progress(0.92) }

        try await saveToPhotos(url: url)
        Task { @MainActor in progress(1.0) }
        return url
    }

    // MARK: - Video frames

    private func renderVideo(frameCount: Int, fps: Double, outSize: CGSize, source: DepthSource,
                             bandsTable: [SpectralBands], params: RenderParams,
                             adaptor: AVAssetWriterInputPixelBufferAdaptor,
                             videoInput: AVAssetWriterInput, ctx: CIContext,
                             colorSpace: CGColorSpace?, timescale: CMTimeScale,
                             progress: @escaping (Double) -> Void) async throws {
        let outRect = CGRect(origin: .zero, size: outSize)
        let background = CIImage(color: CIColor(red: 0.024, green: 0.075, blue: 0.098)).cropped(to: outRect)

        for f in 0..<frameCount {
            // back-pressure
            while !videoInput.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 4_000_000)
            }
            let t = Double(f) / fps
            let phase = t                       // export phase is the linear timeline
            let cm = CMTime(seconds: source.isStill ? 0 : t, preferredTimescale: 600)
            guard let frame = source.frame(at: cm) else { continue }
            let bands = f < bandsTable.count ? bandsTable[f] : .silent

            let rendered = compositor.render(frame, bands: bands, params: params, phase: phase)

            // fit into outSize
            let e = rendered.extent
            guard e.width > 0, e.height > 0 else { continue }
            let scale = min(outSize.width / e.width, outSize.height / e.height)
            let sw = e.width * scale, sh = e.height * scale
            let tx = (outSize.width - sw) / 2 - e.minX * scale
            let ty = (outSize.height - sh) / 2 - e.minY * scale
            let fitted = rendered
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                .transformed(by: CGAffineTransform(translationX: tx, y: ty))
                .composited(over: background)
                .cropped(to: outRect)

            guard let pool = adaptor.pixelBufferPool else { throw ExportError.writerInit }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
            guard let buffer = pb else { continue }
            ctx.render(fitted, to: buffer, bounds: outRect, colorSpace: colorSpace ?? CGColorSpaceCreateDeviceRGB())

            let pts = CMTime(value: CMTimeValue(Double(f) / fps * Double(timescale)), timescale: timescale)
            adaptor.append(buffer, withPresentationTime: pts)
            progress(Double(f + 1) / Double(frameCount))
        }
    }

    // MARK: - Audio

    /// Encode the (looped, if needed) mono samples to the writer's audio input.
    private func appendAudio(samples: [Float], sampleRate: Float, duration: Double,
                             input: AVAssetWriterInput) async {
        guard !samples.isEmpty,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                         sampleRate: Double(sampleRate), channels: 1, interleaved: false) else {
            return
        }
        let totalNeeded = Int(duration * Double(sampleRate))
        let chunk = Int(sampleRate)   // ~1s chunks
        var written = 0

        while written < totalNeeded {
            while !input.isReadyForMoreMediaData {
                try? await Task.sleep(nanoseconds: 4_000_000)
            }
            let n = min(chunk, totalNeeded - written)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) else { break }
            buffer.frameLength = AVAudioFrameCount(n)
            if let dst = buffer.floatChannelData?[0] {
                for i in 0..<n {
                    dst[i] = samples[(written + i) % samples.count]   // loop the bed to fill duration
                }
            }
            let pts = CMTime(value: CMTimeValue(written), timescale: CMTimeScale(sampleRate))
            if let sample = buffer.toCMSampleBuffer(presentationTime: pts) {
                input.append(sample)
            }
            written += n
        }
    }

    // MARK: - Save

    private func saveToPhotos(url: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw ExportError.save }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.creationRequestForAssetFromVideo(atFileURL: url)
        }
    }

    // MARK: - Sizing

    static func outputSize(for natural: CGSize, maxDim: CGFloat) -> CGSize {
        var w = natural.width, h = natural.height
        if w < 16 || h < 16 { w = 1280; h = 720 }
        let longest = max(w, h)
        if longest > maxDim {
            let s = maxDim / longest
            w *= s; h *= s
        }
        // even dimensions for H.264
        func even(_ v: CGFloat) -> CGFloat { let i = Int(v.rounded()); return CGFloat(i - (i % 2)) }
        return CGSize(width: max(16, even(w)), height: max(16, even(h)))
    }
}

extension AVAudioPCMBuffer {
    /// Convert a float PCM buffer to a `CMSampleBuffer` for the asset writer's audio input.
    func toCMSampleBuffer(presentationTime: CMTime) -> CMSampleBuffer? {
        let audioBufferList = self.mutableAudioBufferList
        var formatDesc: CMAudioFormatDescription?
        var asbd = self.format.streamDescription.pointee
        guard CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault,
                                             asbd: &asbd, layoutSize: 0, layout: nil,
                                             magicCookieSize: 0, magicCookie: nil,
                                             extensions: nil,
                                             formatDescriptionOut: &formatDesc) == noErr,
              let formatDesc else { return nil }

        var sampleBuffer: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(format.sampleRate)),
                                        presentationTimeStamp: presentationTime,
                                        decodeTimeStamp: .invalid)
        let status = CMSampleBufferCreate(allocator: kCFAllocatorDefault,
                                          dataBuffer: nil, dataReady: false,
                                          makeDataReadyCallback: nil, refcon: nil,
                                          formatDescription: formatDesc,
                                          sampleCount: CMItemCount(frameLength),
                                          sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                          sampleSizeEntryCount: 0, sampleSizeArray: nil,
                                          sampleBufferOut: &sampleBuffer)
        guard status == noErr, let sampleBuffer else { return nil }
        guard CMSampleBufferSetDataBufferFromAudioBufferList(sampleBuffer,
                                                             blockBufferAllocator: kCFAllocatorDefault,
                                                             blockBufferMemoryAllocator: kCFAllocatorDefault,
                                                             flags: 0,
                                                             bufferList: audioBufferList) == noErr else {
            return nil
        }
        return sampleBuffer
    }
}
