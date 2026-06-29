import Foundation
import Accelerate
import AVFoundation

/// One frame of spectral energy, normalised 0...~1 and smoothed. Drives the whole effect:
/// bass swells the parallax, mids set the haze breath, highs sparkle the focus pulse.
struct SpectralBands: Equatable {
    var bass: Float = 0
    var mid: Float = 0
    var high: Float = 0
    var level: Float = 0

    static let silent = SpectralBands()
}

/// A pure, reusable Hann-windowed real FFT that integrates the magnitude spectrum into
/// bass / mid / high bands. Used by both the live tap (preview) and the offline pass (export),
/// so the look you preview is exactly the look you export.
final class FFTCore {
    let fftSize: Int
    private let halfSize: Int
    private let log2n: vDSP_Length
    private let fft: FFTSetup?
    private var window: [Float]

    init(fftSize: Int = 2048) {
        self.fftSize = fftSize
        self.halfSize = fftSize / 2
        self.log2n = vDSP_Length(log2(Double(fftSize)))
        self.fft = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))
        self.window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
    }

    deinit { if let fft { vDSP_destroy_fftsetup(fft) } }

    /// Compute raw (unsmoothed) band energies for one window of mono samples.
    /// `count` may be shorter than `fftSize`; the remainder is treated as zero-padding.
    func bands(samples: UnsafePointer<Float>, count: Int, sampleRate: Float) -> SpectralBands {
        guard let fft else { return .silent }
        let n = fftSize
        let half = halfSize

        var windowed = [Float](repeating: 0, count: n)
        let c = min(count, n)
        windowed.withUnsafeMutableBufferPointer { dst in
            vDSP_vmul(samples, 1, window, 1, dst.baseAddress!, 1, vDSP_Length(c))
        }

        var realp = [Float](repeating: 0, count: half)
        var imagp = [Float](repeating: 0, count: half)
        var mags = [Float](repeating: 0, count: half)

        realp.withUnsafeMutableBufferPointer { rp in
            imagp.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBufferPointer { wp in
                    wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { typed in
                        vDSP_ctoz(typed, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(fft, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &mags, 1, vDSP_Length(half))
            }
        }

        let binHz = sampleRate / Float(n)
        func band(_ loHz: Float, _ hiHz: Float) -> Float {
            let lo = max(1, Int(loHz / binHz))
            let hi = min(half - 1, Int(hiHz / binHz))
            guard hi > lo else { return 0 }
            var sum: Float = 0
            for i in lo...hi { sum += mags[i] }
            let avg = sum / Float(hi - lo + 1)
            let amp = sqrt(avg)
            return log10(1 + amp * 0.06)
        }

        let bass = band(30, 220)
        let mid = band(220, 2_000)
        let high = band(2_000, 13_000)
        return SpectralBands(bass: bass, mid: mid, high: high,
                             level: (bass + mid + high) / 3)
    }
}

/// Asymmetric one-pole smoother (fast attack, slow release) so the visuals snap to a kick
/// but ease back down — exactly the contre-jour breathing we want.
struct BandSmoother {
    private var b: Float = 0, m: Float = 0, h: Float = 0, l: Float = 0
    var sensitivity: Float = 1.0
    var attack: Float = 0.5
    var release: Float = 0.08

    mutating func step(_ raw: SpectralBands) -> SpectralBands {
        func s(_ state: inout Float, _ target: Float) {
            let scaled = min(1.0, target * sensitivity * 2.4)
            let k = scaled > state ? attack : release
            state += (scaled - state) * k
        }
        s(&b, raw.bass); s(&m, raw.mid); s(&h, raw.high); s(&l, raw.level)
        return SpectralBands(bass: b, mid: m, high: h, level: l)
    }
}

/// Pre-analyses an entire mono signal offline into per-output-frame `SpectralBands`, so the
/// export pass can look up the spectrum for any video time deterministically. The preview's
/// live tap and this offline table use the identical `FFTCore`, guaranteeing the exported
/// clip matches what was previewed.
enum OfflineSpectrum {
    /// - Parameters:
    ///   - samples: mono PCM
    ///   - sampleRate: of `samples`
    ///   - frameCount: number of video frames to produce a row for
    ///   - fps: video frame rate
    static func analyze(samples: [Float], sampleRate: Float,
                        frameCount: Int, fps: Double) -> [SpectralBands] {
        guard frameCount > 0 else { return [] }
        let core = FFTCore(fftSize: 2048)
        var smoother = BandSmoother(sensitivity: 1.0, attack: 0.55, release: 0.12)
        var rows = [SpectralBands](repeating: .silent, count: frameCount)
        let win = core.fftSize

        // Smoothing in time order requires stepping through frames sequentially.
        let total = samples.count
        for f in 0..<frameCount {
            let center = Int((Double(f) / fps) * Double(sampleRate))
            let start = max(0, min(total - 1, center - win / 2))
            let avail = max(0, min(win, total - start))
            let raw: SpectralBands
            if avail >= 64 {
                raw = samples.withUnsafeBufferPointer { buf in
                    core.bands(samples: buf.baseAddress!.advanced(by: start),
                               count: avail, sampleRate: sampleRate)
                }
            } else {
                raw = .silent
            }
            rows[f] = smoother.step(raw)
        }
        return rows
    }
}
