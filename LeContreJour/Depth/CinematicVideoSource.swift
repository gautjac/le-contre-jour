import Foundation
import AVFoundation
import CoreImage
import CoreMedia
#if canImport(Cinematic)
import Cinematic
#endif

/// THE signature source. Reads a Cinematic-mode clip and — instead of using the framework's
/// focus-pull rendering — repurposes its **per-pixel disparity track** as a depth map that
/// drives the parallax / fog / focus-pulse music video.
///
/// `CNAssetInfo` exposes `cinematicVideoTrack` and `cinematicDisparityTrack`. We decode both
/// in lock-step with two `AVAssetReaderTrackOutput`s, pairing each colour frame with its
/// disparity frame. When the asset has no cinematic disparity (most clips), or when the
/// Cinematic framework isn't present (the Simulator — it's device-only), we decode the plain
/// video track and estimate depth per frame so the effect still renders.
///
/// All frames are decoded up front into an indexed table (typical music-video clips are short),
/// giving the compositor and the export pass deterministic random access by time.
final class CinematicVideoSource: DepthSource {
    let provenance: DepthProvenance
    let naturalSize: CGSize
    let duration: Double
    let isStill = false

    private let frames: [DepthFrame]
    private let frameInterval: Double   // seconds between decoded frames

    fileprivate init(frames: [DepthFrame], naturalSize: CGSize, duration: Double,
                     provenance: DepthProvenance, frameInterval: Double) {
        self.frames = frames
        self.naturalSize = naturalSize
        self.duration = duration
        self.provenance = provenance
        self.frameInterval = max(1.0 / 60.0, frameInterval)
    }

    func frame(at time: CMTime) -> DepthFrame? {
        guard !frames.isEmpty else { return nil }
        let t = max(0, time.seconds)
        let idx = min(frames.count - 1, max(0, Int((t / max(0.0001, frameInterval)).rounded())))
        let f = frames[idx]
        return DepthFrame(image: f.image, depth: f.depth, time: time,
                          isTrueCinematicDepth: f.isTrueCinematicDepth)
    }

    // MARK: - Loading

    /// Load a picked video URL. Tries the Cinematic disparity path first (device, Cinematic
    /// clip); on any miss, decodes the plain video and estimates depth. Caps decoded frames.
    static func load(url: URL, maxFrames: Int = 240) async -> CinematicVideoSource? {
        let asset = AVURLAsset(url: url)

        #if canImport(Cinematic)
        if #available(iOS 17.0, *) {
            let isCinematic = await CNAssetInfo.isCinematic(asset: asset)
            if isCinematic,
               let cine = try? await CNAssetInfo(asset: asset),
               let result = decodeCinematic(asset: asset, info: cine, maxFrames: maxFrames) {
                return result
            }
        }
        #endif

        // Fallback: plain decode + per-frame estimated depth (always available, incl. Simulator).
        return await decodePlain(asset: asset, maxFrames: maxFrames)
    }

    // MARK: - Plain decode + estimate

    private static func decodePlain(asset: AVURLAsset, maxFrames: Int) async -> CinematicVideoSource? {
        let tracks = try? await asset.loadTracks(withMediaType: .video)
        guard let track = tracks?.first else { return nil }
        let preferred = (try? await track.load(.preferredTransform)) ?? .identity
        let durCM = (try? await asset.load(.duration)) ?? CMTime(seconds: 8, preferredTimescale: 600)

        guard let reader = try? AVAssetReader(asset: asset) else { return nil }
        let out = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        out.alwaysCopiesSampleData = false
        guard reader.canAdd(out) else { return nil }
        reader.add(out)
        guard reader.startReading() else { return nil }

        var frames: [DepthFrame] = []
        var lastTime = CMTime.zero
        let stride = max(1, decodeStride(forDuration: durCM.seconds, maxFrames: maxFrames))
        var counter = 0
        var provenance: DepthProvenance = .radialEstimate

        while reader.status == .reading {
            guard let buf = out.copyNextSampleBuffer() else { break }
            defer { counter += 1 }
            if counter % stride != 0 { continue }
            guard let pix = CMSampleBufferGetImageBuffer(buf) else { continue }
            let pts = CMSampleBufferGetPresentationTimeStamp(buf)
            lastTime = pts
            var colour = CIImage(cvPixelBuffer: pix).transformed(by: preferred)
            colour = colour.cropped(to: colour.extent)
            let (depth, prov) = DepthEstimator.estimate(for: colour)
            if prov == .visionEstimate { provenance = .visionEstimate }
            frames.append(DepthFrame(image: colour, depth: depth, time: pts, isTrueCinematicDepth: false))
            if frames.count >= maxFrames { break }
        }

        guard !frames.isEmpty else { return nil }
        let size = frames[0].image.extent.size
        let dur = max(0.5, lastTime.seconds)
        let interval = dur / Double(max(1, frames.count - 1))
        return CinematicVideoSource(frames: frames, naturalSize: size, duration: dur,
                                    provenance: provenance, frameInterval: interval)
    }

    // MARK: - Shared helpers

    private static func decodeStride(forDuration seconds: Double, maxFrames: Int) -> Int {
        // Aim for ~30 decoded fps but never exceed maxFrames over the clip.
        let assumedFps = 30.0
        let totalFrames = max(1.0, seconds * assumedFps)
        return max(1, Int((totalFrames / Double(maxFrames)).rounded(.up)))
    }
}

#if canImport(Cinematic)
import Cinematic

@available(iOS 17.0, *)
extension CinematicVideoSource {

    /// Decode a Cinematic clip's colour + disparity tracks in lock-step, repurposing the
    /// disparity as the depth map.
    static func decodeCinematic(asset: AVURLAsset, info: CNAssetInfo,
                                maxFrames: Int) -> CinematicVideoSource? {
        let videoTrack = info.cinematicVideoTrack
        let disparityTrack = info.cinematicDisparityTrack

        guard let reader = try? AVAssetReader(asset: asset) else { return nil }

        let videoOut = AVAssetReaderTrackOutput(
            track: videoTrack,
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        videoOut.alwaysCopiesSampleData = false

        // Disparity arrives as a single-component float disparity buffer.
        let dispOut = AVAssetReaderTrackOutput(
            track: disparityTrack,
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_DisparityFloat32])
        dispOut.alwaysCopiesSampleData = false

        guard reader.canAdd(videoOut), reader.canAdd(dispOut) else { return nil }
        reader.add(videoOut)
        reader.add(dispOut)
        guard reader.startReading() else { return nil }

        let preferred = info.preferredTransform
        var frames: [DepthFrame] = []
        var lastTime = CMTime.zero
        let stride = max(1, decodeStride(forDuration: info.timeRange.duration.seconds, maxFrames: maxFrames))
        var counter = 0

        while reader.status == .reading {
            guard let vBuf = videoOut.copyNextSampleBuffer() else { break }
            let dBuf = dispOut.copyNextSampleBuffer()   // may lag/lead a frame; tolerate nil
            defer { counter += 1 }
            if counter % stride != 0 { continue }

            guard let vPix = CMSampleBufferGetImageBuffer(vBuf) else { continue }
            let pts = CMSampleBufferGetPresentationTimeStamp(vBuf)
            lastTime = pts

            let oriented = CIImage(cvPixelBuffer: vPix).transformed(by: preferred)
            let colour = oriented.cropped(to: oriented.extent)

            let depth: CIImage
            let isTrue: Bool
            if let dBuf, let dPix = CMSampleBufferGetImageBuffer(dBuf) {
                let d = CIImage(cvPixelBuffer: dPix).transformed(by: preferred)
                depth = DepthEstimator.scale(normalizeDisparity(d), to: colour.extent)
                isTrue = true
            } else {
                let (est, _) = DepthEstimator.estimate(for: colour)
                depth = est
                isTrue = false
            }
            frames.append(DepthFrame(image: colour, depth: depth, time: pts, isTrueCinematicDepth: isTrue))
            if frames.count >= maxFrames { break }
        }

        guard !frames.isEmpty else { return nil }
        let size = frames[0].image.extent.size
        let dur = max(0.5, lastTime.seconds)
        let interval = dur / Double(max(1, frames.count - 1))
        let anyTrue = frames.contains { $0.isTrueCinematicDepth }
        return CinematicVideoSource(frames: frames, naturalSize: size, duration: dur,
                                    provenance: anyTrue ? .cinematic : .visionEstimate,
                                    frameInterval: interval)
    }

    /// Map a float disparity buffer (≈ larger = nearer) to a 0...1 luminance where bright = near.
    private static func normalizeDisparity(_ d: CIImage) -> CIImage {
        d.applyingFilter("CIColorControls", parameters: [
            kCIInputContrastKey: 1.15,
            kCIInputBrightnessKey: 0.0,
            kCIInputSaturationKey: 0.0,
        ]).applyingFilter("CIGammaAdjust", parameters: ["inputPower": 0.85])
    }
}
#endif
