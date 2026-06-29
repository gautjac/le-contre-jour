import Foundation
import CoreImage
import CoreMedia
import AVFoundation

/// A source of depth-tagged frames. Three concrete backends share this protocol so the
/// compositor and export pipeline are agnostic to whether the depth is real Cinematic
/// disparity, a Vision estimate, or the bundled demo scene.
protocol DepthSource {
    var provenance: DepthProvenance { get }
    /// Natural pixel size of the colour frames.
    var naturalSize: CGSize { get }
    /// Duration of the source (a still reports a chosen default).
    var duration: Double { get }
    /// Whether the source loops a single still (true) or has moving frames.
    var isStill: Bool { get }

    /// Fetch the depth frame nearest `time`. For stills this always returns the same frame
    /// (with `time` stamped). Implementations may cache.
    func frame(at time: CMTime) -> DepthFrame?
}

/// A still image source: the bundled sample, or any picked image. Holds the colour image and
/// a depth map (authored for the bundled scene, estimated otherwise) and serves it at every time.
final class StillDepthSource: DepthSource {
    let provenance: DepthProvenance
    let naturalSize: CGSize
    let duration: Double
    let isStill = true

    private let colour: CIImage
    private let depth: CIImage

    init(colour: CIImage, depth: CIImage, provenance: DepthProvenance, duration: Double = 12.0) {
        self.colour = colour.cropped(to: colour.extent)
        self.depth = depth.cropped(to: colour.extent)
        self.provenance = provenance
        self.naturalSize = colour.extent.size
        self.duration = duration
    }

    func frame(at time: CMTime) -> DepthFrame? {
        DepthFrame(image: colour, depth: depth, time: time, isTrueCinematicDepth: false)
    }

    /// Build the shipped demo source from the bundled scene + authored depth PNG.
    static func bundledSample() -> StillDepthSource? {
        guard let sceneURL = Bundle.main.url(forResource: "contrejour_scene", withExtension: "jpg",
                                             subdirectory: "Sample")
                ?? Bundle.main.url(forResource: "contrejour_scene", withExtension: "jpg"),
              let depthURL = Bundle.main.url(forResource: "contrejour_depth", withExtension: "png",
                                             subdirectory: "Sample")
                ?? Bundle.main.url(forResource: "contrejour_depth", withExtension: "png"),
              let colour = CIImage(contentsOf: sceneURL),
              let depth = CIImage(contentsOf: depthURL) else {
            Log.depth.error("bundled sample assets missing")
            return nil
        }
        let depthAligned = DepthEstimator.scale(depth, to: colour.extent)
        return StillDepthSource(colour: colour, depth: depthAligned,
                                provenance: .bundledSample, duration: 12.0)
    }

    /// Build a source from a picked still image, estimating depth.
    static func fromPickedImage(_ image: CIImage) -> StillDepthSource {
        let (depth, prov) = DepthEstimator.estimate(for: image)
        return StillDepthSource(colour: image, depth: depth, provenance: prov, duration: 12.0)
    }
}
