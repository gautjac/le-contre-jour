import SwiftUI

/// A decorative focus-rack reticle drawn over the preview — corner brackets and a centre ring
/// with ticks, the way a cine camera's focus assist frames the plane of attention. Slowly
/// breathes so the monitor always feels alive.
struct FocusReticleOverlay: View {
    @State private var breathe = false

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let inset = min(w, h) * 0.10
            let arm = min(w, h) * 0.07
            ZStack {
                // corner brackets
                Path { p in
                    // top-left
                    p.move(to: CGPoint(x: inset + arm, y: inset)); p.addLine(to: CGPoint(x: inset, y: inset)); p.addLine(to: CGPoint(x: inset, y: inset + arm))
                    // top-right
                    p.move(to: CGPoint(x: w - inset - arm, y: inset)); p.addLine(to: CGPoint(x: w - inset, y: inset)); p.addLine(to: CGPoint(x: w - inset, y: inset + arm))
                    // bottom-left
                    p.move(to: CGPoint(x: inset, y: h - inset - arm)); p.addLine(to: CGPoint(x: inset, y: h - inset)); p.addLine(to: CGPoint(x: inset + arm, y: h - inset))
                    // bottom-right
                    p.move(to: CGPoint(x: w - inset, y: h - inset - arm)); p.addLine(to: CGPoint(x: w - inset, y: h - inset)); p.addLine(to: CGPoint(x: w - inset - arm, y: h - inset))
                }
                .stroke(Palette.amber.opacity(0.55), lineWidth: 1.4)

                // centre reticle
                Circle()
                    .stroke(Palette.tealBright.opacity(0.5), lineWidth: 1.2)
                    .frame(width: min(w, h) * 0.13)
                    .scaleEffect(breathe ? 1.06 : 0.94)
                Path { p in
                    let cx = w / 2, cy = h / 2, r = min(w, h) * 0.065, t = min(w, h) * 0.028
                    for a in [0.0, 90.0, 180.0, 270.0] {
                        let rad = a * .pi / 180
                        p.move(to: CGPoint(x: cx + cos(rad) * r, y: cy + sin(rad) * r))
                        p.addLine(to: CGPoint(x: cx + cos(rad) * (r + t), y: cy + sin(rad) * (r + t)))
                    }
                }
                .stroke(Palette.tealBright.opacity(0.55), lineWidth: 1.2)
            }
            .onAppear {
                withAnimation(.easeInOut(duration: 2.6).repeatForever(autoreverses: true)) {
                    breathe = true
                }
            }
        }
    }
}
