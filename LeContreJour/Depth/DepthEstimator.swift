import CoreImage
import CoreImage.CIFilterBuiltins
import Vision

/// Graceful-degradation depth: when a clip has no Cinematic disparity, we still need a depth
/// map so the parallax/fog/pulse render. Strategy, best-to-worst:
///  1. Vision person segmentation → the subject is "near", the rest recedes with a vertical ramp.
///  2. A generated radial depth (centre near, edges far) when no person is found.
enum DepthEstimator {

    /// Estimate a depth map for a still colour image. Returns the depth (bright = near) aligned
    /// to `image.extent`, plus how it was derived.
    static func estimate(for image: CIImage) -> (depth: CIImage, provenance: DepthProvenance) {
        if let matte = personMatte(for: image) {
            return (composeDepthFromMatte(matte, extent: image.extent), .visionEstimate)
        }
        return (radialDepth(extent: image.extent), .radialEstimate)
    }

    /// Run Vision person segmentation. Returns a mask CIImage scaled to `image.extent`, or nil.
    static func personMatte(for image: CIImage) -> CIImage? {
        guard let cg = sharedContext.createCGImage(image, from: image.extent) else { return nil }
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .balanced
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do {
            try handler.perform([request])
        } catch {
            Log.depth.error("person segmentation failed: \(error.localizedDescription)")
            return nil
        }
        guard let mask = request.results?.first?.pixelBuffer else { return nil }
        var m = CIImage(cvPixelBuffer: mask)
        m = scale(m, to: image.extent)
        return m
    }

    /// Combine a foreground matte with a back-to-front vertical ramp: the subject sits up front,
    /// the ground recedes toward the top of the frame. Gives parallax something to grab.
    private static func composeDepthFromMatte(_ matte: CIImage, extent: CGRect) -> CIImage {
        // Vertical ramp: bottom of frame (near) bright → top (far) dark.
        let ramp = verticalRamp(extent: extent, nearBottom: true).applyingGaussianBlur(sigma: 12)
            .cropped(to: extent)
        // Subject = brightest (nearest). Lighten-blend the matte over the ramp.
        let subject = matte.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 1, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: 1, y: 0, z: 0, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        ])
        let lighten = CIFilter.lightenBlendMode()
        lighten.inputImage = subject
        lighten.backgroundImage = ramp
        let out = (lighten.outputImage ?? ramp).cropped(to: extent)
        return out.applyingGaussianBlur(sigma: 4).cropped(to: extent)
    }

    /// A radial depth: bright (near) in the centre, fading dark (far) toward the edges.
    static func radialDepth(extent: CGRect) -> CIImage {
        let grad = CIFilter.radialGradient()
        grad.center = CGPoint(x: extent.midX, y: extent.midY)
        grad.radius0 = Float(min(extent.width, extent.height) * 0.12)
        grad.radius1 = Float(max(extent.width, extent.height) * 0.72)
        grad.color0 = CIColor(red: 1, green: 1, blue: 1)
        grad.color1 = CIColor(red: 0.05, green: 0.05, blue: 0.05)
        return (grad.outputImage ?? CIImage(color: .gray)).cropped(to: extent)
    }

    /// Linear vertical luminance ramp across `extent`.
    static func verticalRamp(extent: CGRect, nearBottom: Bool) -> CIImage {
        let grad = CIFilter.linearGradient()
        grad.point0 = CGPoint(x: extent.midX, y: extent.minY)
        grad.point1 = CGPoint(x: extent.midX, y: extent.maxY)
        let bright = CIColor(red: 1, green: 1, blue: 1)
        let dark = CIColor(red: 0.12, green: 0.12, blue: 0.12)
        grad.color0 = nearBottom ? bright : dark
        grad.color1 = nearBottom ? dark : bright
        return (grad.outputImage ?? CIImage(color: .gray)).cropped(to: extent)
    }

    // MARK: helpers

    static let sharedContext: CIContext = {
        if let device = MTLCreateSystemDefaultDevice() {
            return CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
        }
        return CIContext(options: [.useSoftwareRenderer: false])
    }()

    static func scale(_ image: CIImage, to target: CGRect) -> CIImage {
        let e = image.extent
        guard e.width > 0, e.height > 0 else { return image }
        let sx = target.width / e.width
        let sy = target.height / e.height
        return image
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            .transformed(by: CGAffineTransform(translationX: target.minX - e.minX * sx,
                                               y: target.minY - e.minY * sy))
            .cropped(to: target)
    }
}

import Metal
