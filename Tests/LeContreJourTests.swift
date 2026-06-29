import XCTest
import CoreImage
import AVFoundation
@testable import LeContreJour

final class LeContreJourTests: XCTestCase {

    // MARK: - BedSynth

    func testBedRendersExpectedLength() {
        let s = BedSynth.render(seconds: 2.0)
        XCTAssertEqual(s.count, Int(2.0 * BedSynth.sampleRate))
    }

    func testBedIsBoundedAndNonSilent() {
        let s = BedSynth.render(seconds: 1.0)
        var peak: Float = 0
        var energy: Float = 0
        for v in s { peak = max(peak, abs(v)); energy += v * v }
        XCTAssertLessThanOrEqual(peak, 1.0, "bed must not clip the [-1,1] range")
        XCTAssertGreaterThan(energy, 0.1, "bed must carry audible energy")
    }

    func testBedFadesAtEdgesForSeamlessLoop() {
        let s = BedSynth.render(seconds: 1.0)
        XCTAssertLessThan(abs(s.first ?? 1), 0.05)
        XCTAssertLessThan(abs(s.last ?? 1), 0.05)
    }

    func testDeterministicPRNGRepeats() {
        var a = SystemRandomNumberSeed(seed: 42)
        var b = SystemRandomNumberSeed(seed: 42)
        for _ in 0..<100 { XCTAssertEqual(a.next(), b.next()) }
    }

    // MARK: - FFT / spectral

    func testFFTSeparatesBassFromHighs() {
        let core = FFTCore(fftSize: 2048)
        let sr: Float = 44_100
        // pure 60 Hz tone -> energy in bass band, little in high band
        var bass = [Float](repeating: 0, count: 2048)
        for i in 0..<2048 { bass[i] = sin(2 * .pi * 60 * Float(i) / sr) }
        let lowBands = bass.withUnsafeBufferPointer { core.bands(samples: $0.baseAddress!, count: 2048, sampleRate: sr) }
        XCTAssertGreaterThan(lowBands.bass, lowBands.high)

        // pure 8 kHz tone -> energy in high band
        var hi = [Float](repeating: 0, count: 2048)
        for i in 0..<2048 { hi[i] = sin(2 * .pi * 8000 * Float(i) / sr) }
        let hiBands = hi.withUnsafeBufferPointer { core.bands(samples: $0.baseAddress!, count: 2048, sampleRate: sr) }
        XCTAssertGreaterThan(hiBands.high, hiBands.bass)
    }

    func testSilenceProducesNearZeroBands() {
        let core = FFTCore(fftSize: 1024)
        let zeros = [Float](repeating: 0, count: 1024)
        let b = zeros.withUnsafeBufferPointer { core.bands(samples: $0.baseAddress!, count: 1024, sampleRate: 44_100) }
        XCTAssertEqual(b.bass, 0, accuracy: 1e-4)
        XCTAssertEqual(b.high, 0, accuracy: 1e-4)
    }

    func testBandSmootherAttacksFasterThanReleases() {
        var sm = BandSmoother(sensitivity: 1, attack: 0.5, release: 0.05)
        let hit = SpectralBands(bass: 1, mid: 1, high: 1, level: 1)
        let rise = sm.step(hit).bass
        let fall = sm.step(.silent).bass
        // After a single attack step then a release step, value should still be elevated.
        XCTAssertGreaterThan(rise, 0)
        XCTAssertGreaterThan(fall, 0)            // release is slow, doesn't snap to 0
        XCTAssertLessThan(fall, rise)
    }

    func testOfflineSpectrumProducesARowPerFrame() {
        let samples = BedSynth.render(seconds: 2.0)
        let rows = OfflineSpectrum.analyze(samples: samples, sampleRate: Float(BedSynth.sampleRate),
                                           frameCount: 60, fps: 30)
        XCTAssertEqual(rows.count, 60)
        // some frame should be non-silent
        XCTAssertTrue(rows.contains { $0.level > 0 })
    }

    // MARK: - Depth estimation

    func testRadialDepthIsBrightInCentreDarkAtEdge() {
        let extent = CGRect(x: 0, y: 0, width: 200, height: 200)
        let depth = DepthEstimator.radialDepth(extent: extent)
        let ctx = CIContext()
        func lum(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
            var px = [UInt8](repeating: 0, count: 4)
            ctx.render(depth, toBitmap: &px, rowBytes: 4,
                       bounds: CGRect(x: x, y: y, width: 1, height: 1),
                       format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
            return CGFloat(px[0])
        }
        XCTAssertGreaterThan(lum(100, 100), lum(2, 2), "centre should be nearer (brighter) than corner")
    }

    func testEstimateDepthAlignsToImageExtent() {
        let img = CIImage(color: CIColor(red: 0.3, green: 0.4, blue: 0.5))
            .cropped(to: CGRect(x: 0, y: 0, width: 320, height: 180))
        let (depth, prov) = DepthEstimator.estimate(for: img)
        XCTAssertEqual(depth.extent.size, img.extent.size)
        // a flat colour has no person, so we expect a radial estimate
        XCTAssertEqual(prov, .radialEstimate)
    }

    // MARK: - Compositor

    func testCompositorRendersFiniteImageOfSameExtent() {
        let extent = CGRect(x: 0, y: 0, width: 256, height: 144)
        let colour = CIImage(color: CIColor(red: 0.4, green: 0.3, blue: 0.2)).cropped(to: extent)
        let depth = DepthEstimator.radialDepth(extent: extent)
        let frame = DepthFrame(image: colour, depth: depth, time: .zero, isTrueCinematicDepth: false)
        let comp = DepthCompositor()
        let out = comp.render(frame, bands: SpectralBands(bass: 0.6, mid: 0.4, high: 0.7, level: 0.5),
                              params: RenderParams(), phase: 1.0)
        XCTAssertFalse(out.extent.isInfinite)
        XCTAssertEqual(out.extent.width, extent.width, accuracy: 1)
        XCTAssertEqual(out.extent.height, extent.height, accuracy: 1)
        // it must actually rasterise without crashing
        let ctx = CIContext()
        XCTAssertNotNil(ctx.createCGImage(out, from: out.extent))
    }

    func testAllLooksRenderWithoutCrash() {
        let extent = CGRect(x: 0, y: 0, width: 160, height: 90)
        let colour = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: extent)
        let depth = DepthEstimator.radialDepth(extent: extent)
        let frame = DepthFrame(image: colour, depth: depth, time: .zero, isTrueCinematicDepth: false)
        let comp = DepthCompositor()
        let ctx = CIContext()
        for look in RenderParams.Look.allCases {
            var p = RenderParams(); p.look = look
            let out = comp.render(frame, bands: .silent, params: p, phase: 0.5)
            XCTAssertNotNil(ctx.createCGImage(out, from: out.extent), "\(look) failed to rasterise")
        }
    }

    // MARK: - Exporter sizing

    func testOutputSizeClampsToMaxAndIsEven() {
        let s = VideoExporter.outputSize(for: CGSize(width: 4032, height: 3024), maxDim: 1080)
        XCTAssertLessThanOrEqual(max(s.width, s.height), 1080)
        XCTAssertEqual(Int(s.width) % 2, 0)
        XCTAssertEqual(Int(s.height) % 2, 0)
    }

    func testOutputSizeHandlesDegenerateInput() {
        let s = VideoExporter.outputSize(for: .zero, maxDim: 1080)
        XCTAssertGreaterThanOrEqual(s.width, 16)
        XCTAssertGreaterThanOrEqual(s.height, 16)
    }

    // MARK: - Audio buffer conversion

    func testMonoSampleBufferConversionSucceeds() {
        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 1, interleaved: false)!
        let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 512)!
        buf.frameLength = 512
        if let d = buf.floatChannelData?[0] { for i in 0..<512 { d[i] = sin(Float(i) * 0.1) } }
        let sb = buf.toCMSampleBuffer(presentationTime: .zero)
        XCTAssertNotNil(sb)
        XCTAssertEqual(CMSampleBufferGetNumSamples(sb!), 512)
    }

    func testMonoDownmixAveragesChannels() {
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 4)!
        buf.frameLength = 4
        for c in 0..<2 {
            if let d = buf.floatChannelData?[c] { for i in 0..<4 { d[i] = c == 0 ? 1.0 : 0.0 } }
        }
        let mono = buf.monoSamples()
        XCTAssertEqual(mono?.first ?? 0, Float(0.5), accuracy: 1e-5)
    }

    // MARK: - Provenance

    func testProvenanceLabels() {
        XCTAssertTrue(DepthProvenance.cinematic.isTrue)
        XCTAssertFalse(DepthProvenance.visionEstimate.isTrue)
        XCTAssertFalse(DepthProvenance.bundledSample.label.isEmpty)
    }

    // MARK: - Bundled sample

    func testBundledSampleLoads() {
        let sample = StillDepthSource.bundledSample()
        XCTAssertNotNil(sample, "the shipped demo scene + depth must load from the bundle")
        if let sample {
            XCTAssertTrue(sample.isStill)
            XCTAssertGreaterThan(sample.naturalSize.width, 0)
            XCTAssertNotNil(sample.frame(at: .zero))
        }
    }
}
