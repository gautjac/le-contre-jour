import SwiftUI
import MetalKit
import CoreImage
import CoreMedia
import QuartzCore

/// Live GPU preview. An `MTKView` whose delegate, each frame, asks the `DepthSource` for the
/// frame at the current play-head, runs the `DepthCompositor` with the latest spectral bands,
/// and renders the result straight into the drawable with the shared Metal `CIContext`.
struct PreviewMetalView: UIViewRepresentable {
    let renderModel: RenderModel

    func makeCoordinator() -> Coordinator { Coordinator(renderModel: renderModel) }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        view.device = context.coordinator.device
        view.delegate = context.coordinator
        view.framebufferOnly = false                    // we write into the drawable texture
        view.colorPixelFormat = .bgra8Unorm
        view.preferredFramesPerSecond = 60
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        view.autoResizeDrawable = true
        view.clearColor = MTLClearColor(red: 0.024, green: 0.075, blue: 0.098, alpha: 1)
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.renderModel = renderModel
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        var renderModel: RenderModel
        let device: MTLDevice
        private let queue: MTLCommandQueue
        private let ciContext: CIContext
        private let compositor: DepthCompositor
        private let startTime = CACurrentMediaTime()

        init(renderModel: RenderModel) {
            self.renderModel = renderModel
            self.device = MTLCreateSystemDefaultDevice() ?? renderModel.metalDevice
            self.queue = device.makeCommandQueue()!
            self.ciContext = CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
            self.compositor = DepthCompositor(context: ciContext)
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            guard let drawable = view.currentDrawable,
                  let source = renderModel.source else {
                return
            }
            let now = CACurrentMediaTime()
            let phase = now - startTime
            let playhead = renderModel.playheadTime(at: now)
            let cm = CMTime(seconds: playhead, preferredTimescale: 600)
            guard let frame = source.frame(at: cm) else { return }

            let bands = renderModel.currentBands
            let params = renderModel.params
            let output = compositor.render(frame, bands: bands, params: params, phase: phase)

            // Aspect-fit the output into the drawable.
            let dw = CGFloat(drawable.texture.width)
            let dh = CGFloat(drawable.texture.height)
            let e = output.extent
            guard e.width > 0, e.height > 0, dw > 0, dh > 0 else { return }
            let scale = min(dw / e.width, dh / e.height)
            let sw = e.width * scale
            let sh = e.height * scale
            let tx = (dw - sw) / 2 - e.minX * scale
            let ty = (dh - sh) / 2 - e.minY * scale
            let fitted = output
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                .transformed(by: CGAffineTransform(translationX: tx, y: ty))

            guard let buffer = queue.makeCommandBuffer() else { return }
            let dest = CIRenderDestination(width: drawable.texture.width,
                                           height: drawable.texture.height,
                                           pixelFormat: view.colorPixelFormat,
                                           commandBuffer: buffer) { drawable.texture }
            dest.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
            // clear to abyss first by rendering the fitted image over a filled background.
            let background = CIImage(color: CIColor(red: 0.024, green: 0.075, blue: 0.098))
                .cropped(to: CGRect(x: 0, y: 0, width: dw, height: dh))
            let composited = fitted.composited(over: background)
            _ = try? ciContext.startTask(toRender: composited, to: dest)
            buffer.present(drawable)
            buffer.commit()
        }
    }
}
