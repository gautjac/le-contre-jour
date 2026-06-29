import CoreImage
import SwiftUI

/// The user-tunable parameters that shape the depth music video, plus the three named looks.
struct RenderParams: Equatable {
    /// How far near vs. far layers slide apart (px at full depth separation, ×audio).
    var parallax: Double = 0.5      // 0...1
    /// Atmospheric haze strength on distant pixels.
    var fog: Double = 0.5           // 0...1
    /// Strength of the focal-plane pulse / bloom.
    var pulse: Double = 0.5         // 0...1
    var look: Look = .neon

    enum Look: String, CaseIterable, Identifiable {
        case neon = "Néon"
        case brume = "Brume"
        case onirique = "Onirique"
        var id: String { rawValue }

        var subtitle: String {
            switch self {
            case .neon: return "Téal électrique, bloom ambré tranchant"
            case .brume: return "Brouillard dense, silhouettes noyées"
            case .onirique: return "Halos doux, dérive onirique"
            }
        }
    }
}

/// Per-look colour grade + haze tint + bloom character.
struct LookStyle {
    let fogColor: CIColor       // colour the distance fades toward
    let bloomTint: CIColor      // colour of the focal-plane bloom
    let shadowTeal: Double      // how strongly shadows push teal
    let highlightAmber: Double  // how strongly highlights push amber
    let bloomSoftness: Double   // bloom blur radius scale
    let saturation: Double

    static func style(for look: RenderParams.Look) -> LookStyle {
        switch look {
        case .neon:
            return LookStyle(fogColor: CIColor(red: 0.06, green: 0.30, blue: 0.34),
                             bloomTint: CIColor(red: 1.0, green: 0.74, blue: 0.34),
                             shadowTeal: 0.55, highlightAmber: 0.7,
                             bloomSoftness: 1.0, saturation: 1.18)
        case .brume:
            return LookStyle(fogColor: CIColor(red: 0.10, green: 0.22, blue: 0.25),
                             bloomTint: CIColor(red: 0.95, green: 0.66, blue: 0.40),
                             shadowTeal: 0.4, highlightAmber: 0.45,
                             bloomSoftness: 1.8, saturation: 0.82)
        case .onirique:
            return LookStyle(fogColor: CIColor(red: 0.16, green: 0.18, blue: 0.30),
                             bloomTint: CIColor(red: 1.0, green: 0.82, blue: 0.62),
                             shadowTeal: 0.5, highlightAmber: 0.55,
                             bloomSoftness: 2.4, saturation: 1.05)
        }
    }
}
