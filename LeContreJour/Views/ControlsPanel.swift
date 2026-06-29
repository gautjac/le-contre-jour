import SwiftUI

/// The control deck: parallax / fog / pulse sliders and the look picker, styled as a
/// contre-jour focus-rack panel.
struct ControlsPanel: View {
    @Binding var params: RenderParams
    let bands: SpectralBands

    var body: some View {
        VStack(spacing: 18) {
            // Look picker — three named grades.
            VStack(alignment: .leading, spacing: 8) {
                Label("Look", systemImage: "camera.filters")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Palette.inkDim)
                Picker("Look", selection: $params.look) {
                    ForEach(RenderParams.Look.allCases) { look in
                        Text(look.rawValue).tag(look)
                    }
                }
                .pickerStyle(.segmented)
                Text(params.look.subtitle)
                    .font(.caption2)
                    .foregroundStyle(Palette.inkDim.opacity(0.8))
            }

            ReticleSlider(label: "Parallaxe", systemImage: "square.3.layers.3d",
                          value: $params.parallax, energy: Double(bands.bass))
            ReticleSlider(label: "Brume", systemImage: "cloud.fog",
                          value: $params.fog, energy: Double(bands.mid))
            ReticleSlider(label: "Pulsation", systemImage: "circle.dashed",
                          value: $params.pulse, energy: Double(bands.high))
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Palette.abyss.opacity(0.78))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(Palette.teal.opacity(0.35), lineWidth: 1)
                )
        )
    }
}

/// A slider whose track glows with the band energy it controls — the panel breathes with the music.
struct ReticleSlider: View {
    let label: String
    let systemImage: String
    @Binding var value: Double
    let energy: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(label, systemImage: systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Palette.ink)
                Spacer()
                Text("\(Int(value * 100))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(Palette.amber)
            }
            ZStack(alignment: .leading) {
                // energy glow bar behind the slider
                GeometryReader { geo in
                    Capsule()
                        .fill(Palette.amber.opacity(0.18 + 0.5 * min(1, energy)))
                        .frame(width: max(4, geo.size.width * min(1, energy)))
                        .blur(radius: 2)
                        .animation(.easeOut(duration: 0.12), value: energy)
                }
                .frame(height: 6)
                Slider(value: $value, in: 0...1)
                    .tint(Palette.amber)
            }
        }
    }
}
