import SwiftUI
import AVFoundation

@main
struct LeContreJourApp: App {
    init() {
        // Configure the audio session for playback up front so the live monitor and the
        // synthesized bed are audible the moment the user previews a clip.
        AudioSession.activatePlayback()
    }

    var body: some Scene {
        WindowGroup {
            StudioView()
                .preferredColorScheme(.dark)
                .tint(Palette.amber)
        }
    }
}
