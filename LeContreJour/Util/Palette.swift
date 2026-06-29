import SwiftUI

/// The Contre-jour identity: deep teal-and-amber haze, silhouette black, lens-bloom gold.
/// A backlit / contre-jour VFX feel — every surface reads like a frame caught against the light.
enum Palette {
    /// Near-black teal, the bottom of the night sky.
    static let abyss = Color(red: 0.024, green: 0.075, blue: 0.098)
    /// Teal haze — the colour of distance.
    static let teal = Color(red: 0.106, green: 0.310, blue: 0.353)
    static let tealBright = Color(red: 0.290, green: 0.706, blue: 0.690)
    /// The amber horizon glow.
    static let amber = Color(red: 0.992, green: 0.706, blue: 0.286)
    static let amberHot = Color(red: 1.0, green: 0.878, blue: 0.659)
    static let ember = Color(red: 0.925, green: 0.588, blue: 0.235)
    static let silhouette = Color(red: 0.008, green: 0.039, blue: 0.055)
    static let ink = Color(red: 0.86, green: 0.90, blue: 0.91)
    static let inkDim = Color(red: 0.58, green: 0.66, blue: 0.68)

    /// The signature backlit gradient — abyss up top falling to an amber horizon.
    static var skyGradient: LinearGradient {
        LinearGradient(
            colors: [abyss, Color(red: 0.043, green: 0.16, blue: 0.196), teal.opacity(0.6), ember.opacity(0.32)],
            startPoint: .top, endPoint: .bottom
        )
    }

    static var amberGlow: RadialGradient {
        RadialGradient(colors: [amberHot.opacity(0.55), amber.opacity(0.18), .clear],
                       center: .center, startRadius: 2, endRadius: 240)
    }
}
