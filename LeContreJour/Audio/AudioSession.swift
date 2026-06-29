import AVFoundation

/// AVAudioSession configuration. The whole app is playback-only — it never records — so we
/// take the polite, mix-friendly playback category with a short IO buffer for tight FFT-to-visual latency.
enum AudioSession {
    static func activatePlayback() {
        let s = AVAudioSession.sharedInstance()
        do {
            try s.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try s.setPreferredIOBufferDuration(0.005)
            try s.setActive(true)
        } catch {
            Log.audio.error("activatePlayback failed: \(error.localizedDescription)")
        }
    }

    static func deactivate() {
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            Log.audio.error("deactivate failed: \(error.localizedDescription)")
        }
    }
}
