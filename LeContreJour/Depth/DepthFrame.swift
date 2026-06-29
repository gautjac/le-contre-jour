import CoreImage
import CoreMedia

/// A single frame handed to the compositor: the colour image plus a single-channel depth map
/// where bright = near, dark = far. `depth` is already aligned to `image.extent`.
struct DepthFrame {
    var image: CIImage
    /// Single-component depth/disparity, normalised so brighter = nearer.
    var depth: CIImage
    var time: CMTime
    /// True when the depth came from a real Cinematic disparity track (vs. estimated).
    var isTrueCinematicDepth: Bool
}

/// How the depth for the loaded source was obtained — surfaced in the UI so Jac knows whether
/// he's seeing true Cinematic depth or a graceful estimate.
enum DepthProvenance: Equatable {
    case cinematic           // real CNAssetInfo disparity track
    case visionEstimate      // Vision person-segmentation → coarse depth
    case radialEstimate      // generated radial depth (no subject found)
    case bundledSample       // the shipped demo scene + its authored depth

    var label: String {
        switch self {
        case .cinematic: return "Profondeur Cinématique"
        case .visionEstimate: return "Profondeur estimée (Vision)"
        case .radialEstimate: return "Profondeur estimée (radiale)"
        case .bundledSample: return "Exemple embarqué"
        }
    }

    var isTrue: Bool { self == .cinematic }
}
