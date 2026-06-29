import AVFoundation

/// A short, looping, cinematic synthesized bed so the depth-music-video experience works
/// out of the box with no imported audio and no MusicKit/DRM dependency. Pure DSP into
/// an `[Float]` buffer — a slow Am9-ish pad over a pulsing sub-bass heartbeat with shimmer,
/// engineered to give the FFT analyzer clear, musical bass / mid / high motion to react to.
enum BedSynth {
    static let sampleRate: Double = 44_100

    /// Render `seconds` of the bed. Designed to loop seamlessly (whole number of bars).
    static func render(seconds: Double = 16.0) -> [Float] {
        let sr = sampleRate
        let n = Int(seconds * sr)
        var out = [Float](repeating: 0, count: n)

        // A minor 9 voicing — low, warm, contre-jour.   A2 C4 E4 G4 B4
        let pad: [Double] = [110.00, 261.63, 329.63, 392.00, 493.88]
        let bpm = 76.0
        let beat = 60.0 / bpm
        let bar = beat * 4

        var rng = SystemRandomNumberSeed(seed: 0xC0FFEE)

        for i in 0..<n {
            let t = Double(i) / sr
            let barPhase = (t.truncatingRemainder(dividingBy: bar)) / bar

            // --- Sub-bass heartbeat: a soft kick swell on beats 1 and 3 (drives bass band) ---
            let beatPhase = (t.truncatingRemainder(dividingBy: beat)) / beat
            let onBeat = (Int(t / beat) % 2 == 0)
            let kickEnv = onBeat ? exp(-beatPhase * 9.0) : exp(-beatPhase * 16.0) * 0.4
            let kickFreq = 55.0 * (1.0 + kickEnv * 0.6)   // pitch drop
            let kick = sin(2 * .pi * kickFreq * t) * kickEnv * 0.55

            // --- Pad: detuned sines with a slow LFO swell (drives the mid band) ---
            var pad_s = 0.0
            let swell = 0.5 + 0.5 * sin(2 * .pi * (t / (bar * 2)))   // breathes over two bars
            for (vi, f) in pad.enumerated() {
                let detune = 1.0 + (Double(vi) - 2.0) * 0.0008
                let voiceLFO = 0.85 + 0.15 * sin(2 * .pi * (0.07 * t + Double(vi) * 0.4))
                pad_s += sin(2 * .pi * f * detune * t) * voiceLFO
                pad_s += sin(2 * .pi * f * detune * 2 * t) * 0.18 * voiceLFO  // a little 2nd harmonic air
            }
            pad_s = (pad_s / Double(pad.count)) * (0.18 + 0.16 * swell)

            // --- Shimmer: high bell partials sparkling near the bar turnaround (drives highs) ---
            let shimmerGate = pow(barPhase, 3.0)   // builds toward the downbeat
            var shimmer = 0.0
            shimmer += sin(2 * .pi * 1567.98 * t)             // G6
            shimmer += sin(2 * .pi * 1975.53 * t) * 0.7       // B6
            shimmer += sin(2 * .pi * 2637.02 * t) * 0.5       // E7
            shimmer *= shimmerGate * 0.045

            // --- A whisper of teal noise for haze ---
            let noise = (Double(rng.nextUnitFloat()) - 0.5) * 0.012

            var s = kick + pad_s + shimmer + noise

            // gentle soft-clip for glue
            s = tanh(s * 1.4)

            // global fade in/out at the very edges so the loop is seamless
            let edge = 0.04
            var gain = 1.0
            if t < edge { gain = t / edge }
            if t > seconds - edge { gain = (seconds - t) / edge }

            out[i] = Float(s * 0.9 * gain)
        }
        return out
    }
}

/// A tiny deterministic PRNG so the bed renders identically every launch.
struct SystemRandomNumberSeed {
    private var state: UInt64
    init(seed: UInt64) { state = seed != 0 ? seed : 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return state
    }
    mutating func nextUnitFloat() -> Float {
        Float(next() >> 40) / Float(1 << 24)
    }
}
