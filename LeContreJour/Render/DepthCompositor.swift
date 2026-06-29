import CoreImage
import CoreImage.CIFilterBuiltins
import CoreMedia
import Metal

/// The visual heart of Le Contre-jour. Per frame, it uses the depth map to:
///   (a) PARALLAX-SHIFT near vs far layers — near pixels slide one way, far pixels the other,
///       the displacement swelling with the audio bass.
///   (b) Lay DEPTH FOG — distant pixels fade toward the look's haze colour, the haze breathing
///       with the mids.
///   (c) PULSE THE FOCAL PLANE — a depth-isolated band blooms, brightened and sharpened by the
///       highs, with a contre-jour amber bloom and a focus-rack reticle feel.
/// All built from Core Image built-in filters over a shared Metal `CIContext`, so the same code
/// renders the live preview and the exported video identically.
final class DepthCompositor {
    let context: CIContext

    init(context: CIContext? = nil) {
        if let context {
            self.context = context
        } else if let device = MTLCreateSystemDefaultDevice() {
            self.context = CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
        } else {
            self.context = CIContext(options: [.useSoftwareRenderer: false])
        }
    }

    /// Render one composited frame.
    /// - Parameters:
    ///   - frame: colour + depth (bright = near)
    ///   - bands: spectral energy driving the motion
    ///   - params: user controls + look
    ///   - phase: a 0...∞ time phase (seconds) for autonomous drift
    func render(_ frame: DepthFrame, bands: SpectralBands, params: RenderParams, phase: Double) -> CIImage {
        let extent = frame.image.extent
        let style = LookStyle.style(for: params.look)
        let depth = frame.depth.clampedToExtent()
        let colour = frame.image.clampedToExtent()

        let minDim = min(extent.width, extent.height)

        // ---- (a) PARALLAX -------------------------------------------------------------
        // Near layer slides with bass; far layer slides opposite. We separate by depth using
        // the depth map as a soft mask, shift each, and recombine. A slow autonomous sway keeps
        // it alive even in near-silence.
        let bassDrive = Double(bands.bass)
        let sway = sin(phase * 0.6) * 0.5 + sin(phase * 0.27 + 1.3) * 0.5
        let maxShift = minDim * 0.06 * params.parallax
        let shiftNear = CGFloat(maxShift * (0.35 + 0.65 * bassDrive) * (0.5 + 0.5 * sway))
        let shiftFar = -shiftNear * 0.55

        // near mask = bright part of depth; far mask = inverse.
        let nearMask = depth
        let farMask = depth.applyingFilter("CIColorInvert")

        let nearLayer = colour
            .transformed(by: CGAffineTransform(translationX: shiftNear, y: shiftNear * 0.12))
        let farLayer = colour
            .transformed(by: CGAffineTransform(translationX: shiftFar, y: 0))

        // Compose: far first, near over it, each gated by its depth mask.
        let farMasked = blend(image: farLayer, background: colour, mask: farMask, extent: extent)
        var composite = blend(image: nearLayer, background: farMasked, mask: nearMask, extent: extent)

        // ---- (b) DEPTH FOG ------------------------------------------------------------
        // Distant pixels (dark in depth) fade toward the haze colour. Far mask = how foggy.
        // Mids make the whole curtain breathe.
        let midDrive = Double(bands.mid)
        let fogStrength = params.fog * (0.55 + 0.45 * midDrive)
        let hazeBreath = 0.85 + 0.15 * sin(phase * 0.9 + 0.5)
        let fogColour = CIImage(color: style.fogColor).cropped(to: extent)
        // soften the far mask so fog gradients are smooth, and scale by strength
        let fogMask = farMask
            .applyingGaussianBlur(sigma: minDim * 0.01)
            .cropped(to: extent)
            .applyingFilter("CIColorMatrix", parameters: [
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(fogStrength * hazeBreath))])
        composite = blendOver(top: fogColour.applyingAlpha(from: fogMask, extent: extent),
                              bottom: composite, extent: extent)

        // Far layers also lose focus: blur weighted by distance for true atmospheric recession.
        let blurred = composite.applyingGaussianBlur(sigma: minDim * 0.012 * params.fog)
            .cropped(to: extent)
        composite = blend(image: blurred, background: composite,
                          mask: fogMask.applyingFilter("CIColorMatrix", parameters: [
                            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)]).applyingGaussianBlur(sigma: 3).cropped(to: extent),
                          extent: extent)

        // ---- contre-jour grade: teal shadows, amber highlights ------------------------
        composite = grade(composite, style: style, extent: extent)

        // ---- (c) FOCAL-PLANE PULSE / BLOOM -------------------------------------------
        // A focus plane sweeps slowly through depth (the focus-rack), and the pixels at that
        // depth bloom. Highs sharpen and brighten the pulse; the bloom is contre-jour amber.
        let highDrive = Double(bands.high)
        let focusCenter = 0.5 + 0.35 * sin(phase * 0.45)        // depth value in focus, drifts
        let focusBand = isolateFocusBand(depth: depth, center: focusCenter,
                                         width: 0.18 + 0.12 * highDrive, extent: extent)
        let pulseAmt = params.pulse * (0.4 + 0.6 * highDrive)
        let beat = 0.6 + 0.4 * sin(phase * 2.2)                 // a steady pulse cadence
        let bloomRadius = minDim * 0.02 * style.bloomSoftness * (0.6 + 0.8 * pulseAmt)

        // The in-focus region, brightened, blurred into a bloom, tinted amber, screened back.
        let brightCore = composite
            .applyingFilter("CIColorControls", parameters: [
                kCIInputBrightnessKey: 0.15 * pulseAmt * beat,
                kCIInputContrastKey: 1.0 + 0.2 * pulseAmt])
        let coreMasked = applyAlpha(image: brightCore, alpha: focusBand, extent: extent)
        var bloom = coreMasked
            .applyingGaussianBlur(sigma: max(0.5, bloomRadius))
            .cropped(to: extent)
        // tint bloom toward the look's colour
        bloom = bloom.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: style.bloomTint.red, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: style.bloomTint.green, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: style.bloomTint.blue, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(0.5 + 0.5 * pulseAmt))])

        composite = screen(top: bloom, bottom: composite, extent: extent)

        // A subtle vignette to seat the contre-jour frame.
        composite = vignette(composite, extent: extent, amount: 0.5 + 0.2 * params.fog)

        return composite.cropped(to: extent)
    }

    // MARK: - Building blocks

    private func blend(image: CIImage, background: CIImage, mask: CIImage, extent: CGRect) -> CIImage {
        let f = CIFilter.blendWithMask()
        f.inputImage = image
        f.backgroundImage = background
        f.maskImage = mask
        return (f.outputImage ?? background).cropped(to: extent)
    }

    private func blendOver(top: CIImage, bottom: CIImage, extent: CGRect) -> CIImage {
        top.composited(over: bottom).cropped(to: extent)
    }

    private func screen(top: CIImage, bottom: CIImage, extent: CGRect) -> CIImage {
        let f = CIFilter.screenBlendMode()
        f.inputImage = top
        f.backgroundImage = bottom
        return (f.outputImage ?? bottom).cropped(to: extent)
    }

    /// Isolate a depth band centred at `center` (0=far..1=near) of half-width `width`.
    /// Returns a single-channel alpha image, 1 inside the band falling to 0 outside.
    private func isolateFocusBand(depth: CIImage, center: Double, width: Double, extent: CGRect) -> CIImage {
        // band = 1 - clamp(|depth - center| / width). Build via colour math:
        // shift so center→0, take abs via two clamps, invert.
        let shifted = depth.applyingFilter("CIColorMatrix", parameters: [
            "inputBiasVector": CIVector(x: CGFloat(-center), y: CGFloat(-center), z: CGFloat(-center), w: 0)])
        // |x|: max(x, -x). Use CIColorClamp twice.
        let pos = shifted.applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)])
        let negSrc = shifted.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: -1, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: -1, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: -1, w: 0)])
        let neg = negSrc.applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)])
        let absx = CIFilter.maximumCompositing()
        absx.inputImage = pos
        absx.backgroundImage = neg
        var dist = (absx.outputImage ?? pos)
        // scale by 1/width, clamp, invert → in-band = bright.
        let inv = 1.0 / max(0.05, width)
        dist = dist.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: CGFloat(inv), y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: CGFloat(inv), z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: CGFloat(inv), w: 0)])
        dist = dist.applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)])
        let band = dist.applyingFilter("CIColorInvert")
        // turn luminance into alpha
        return band.applyingFilter("CIMaskToAlpha").applyingGaussianBlur(sigma: 2).cropped(to: extent)
    }

    private func applyAlpha(image: CIImage, alpha: CIImage, extent: CGRect) -> CIImage {
        let clear = CIImage.empty().cropped(to: extent)
        let f = CIFilter.blendWithMask()
        f.inputImage = image
        f.backgroundImage = clear
        f.maskImage = alpha
        return (f.outputImage ?? image).cropped(to: extent)
    }

    /// Contre-jour colour grade: push shadows teal, highlights amber, set saturation.
    private func grade(_ image: CIImage, style: LookStyle, extent: CGRect) -> CIImage {
        var out = image.applyingFilter("CIColorControls", parameters: [
            kCIInputSaturationKey: style.saturation,
            kCIInputContrastKey: 1.06])
        // teal shadows via a gentle colour matrix lifting blue/green in the low end,
        // amber highlights via temperature/tint warm push.
        out = out.applyingFilter("CITemperatureAndTint", parameters: [
            "inputNeutral": CIVector(x: 6500, y: 0),
            "inputTargetNeutral": CIVector(x: 6500 + CGFloat(style.highlightAmber * 900), y: 0)])
        out = out.applyingFilter("CIColorMatrix", parameters: [
            "inputBiasVector": CIVector(x: 0, y: CGFloat(0.01 * style.shadowTeal),
                                        z: CGFloat(0.02 * style.shadowTeal), w: 0)])
        return out.cropped(to: extent)
    }

    private func vignette(_ image: CIImage, extent: CGRect, amount: Double) -> CIImage {
        image.applyingFilter("CIVignette", parameters: [
            kCIInputRadiusKey: 1.8,
            kCIInputIntensityKey: amount]).cropped(to: extent)
    }
}

// MARK: - CIImage conveniences

extension CIImage {
    /// Build an image whose alpha = the luminance of `mask`, keeping self's RGB.
    func applyingAlpha(from mask: CIImage, extent: CGRect) -> CIImage {
        let alpha = mask.applyingFilter("CIMaskToAlpha")
        let f = CIFilter.blendWithMask()
        f.inputImage = self
        f.backgroundImage = CIImage.empty().cropped(to: extent)
        f.maskImage = alpha
        return (f.outputImage ?? self).cropped(to: extent)
    }
}
