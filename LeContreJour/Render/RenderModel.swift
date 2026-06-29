import Foundation
import Metal
import CoreMedia
import SwiftUI
import Combine

/// Shared observable render state: the active depth source, the live spectral bands, the user
/// params, and the loop play-head. Both the live `PreviewMetalView` and the UI read from it.
@MainActor
final class RenderModel: ObservableObject {
    @Published var source: DepthSource?
    @Published var params = RenderParams()
    @Published var currentBands: SpectralBands = .silent
    @Published var provenance: DepthProvenance = .bundledSample
    @Published var isLoading = false

    let metalDevice: MTLDevice = MTLCreateSystemDefaultDevice() ?? defaultDevice()

    private var loopStart: CFTimeInterval = CACurrentMediaTime()

    func setSource(_ source: DepthSource) {
        self.source = source
        self.provenance = source.provenance
        loopStart = CACurrentMediaTime()
    }

    /// The looping play-head time for the preview, in seconds.
    func playheadTime(at now: CFTimeInterval) -> Double {
        guard let source else { return 0 }
        let dur = max(0.5, source.duration)
        if source.isStill { return now - loopStart } // stills ignore time but feed phase
        let elapsed = now - loopStart
        return elapsed.truncatingRemainder(dividingBy: dur)
    }

    private static func defaultDevice() -> MTLDevice {
        // Should never hit on real hardware/simulator; satisfies non-optional storage.
        guard let d = MTLCreateSystemDefaultDevice() else {
            fatalError("Metal is required")
        }
        return d
    }
}

import QuartzCore
