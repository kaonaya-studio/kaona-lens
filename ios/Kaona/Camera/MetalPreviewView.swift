import CoreImage
import MetalKit
import SwiftUI

/// Renders the processed preview through Metal.
///
/// `AVCaptureVideoPreviewLayer` is not usable here: it shows the raw camera feed
/// and gives no hook to insert the LUT. So we take the frames ourselves and draw
/// them with the same `CIContext` that renders the stills — the preview therefore
/// runs through the identical code path, which is the whole point of a
/// what-you-see-is-what-you-get camera.
struct MetalPreviewView: UIViewRepresentable {
    let pipeline: RenderPipeline
    let controller: CameraController

    func makeCoordinator() -> Renderer {
        Renderer(pipeline: pipeline)
    }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: pipeline.device)
        view.delegate = context.coordinator
        view.framebufferOnly = false          // CIContext renders into the drawable
        view.isPaused = true                  // driven by frame arrival, not a clock
        view.enableSetNeedsDisplay = false
        view.colorPixelFormat = .bgra8Unorm
        view.contentScaleFactor = UIScreen.main.scale
        view.autoResizeDrawable = true

        // `context` must not be captured by an escaping closure — it is a SwiftUI
        // value whose lifetime ends with this call. Take the coordinator out now.
        let renderer = context.coordinator
        renderer.controller = controller
        // `controller` weakly too: this closure is stored *on* the controller, so
        // capturing it strongly would be a cycle with itself.
        controller.onPreviewFrame = { [weak view, weak controller] image in
            renderer.latest = image

            // One draw in flight at a time, never a queue of them.
            //
            // Frames arrive on the video queue whether or not the main thread has
            // kept up. Posting a draw for each one meant that a main thread busy
            // for three frames' worth of time then ran three draws back to back -
            // and since `latest` had been overwritten twice over, two of them
            // redrew a picture already on the glass. That is the shape of a stutter
            // rather than a slowdown: work arrives in bursts precisely when there
            // is least room for it.
            //
            // Coalescing keeps the newest frame and drops the rest, which is what
            // a viewfinder wants: it is showing now, not a backlog.
            guard renderer.beginDraw() else {
                controller?.notePreviewCoalesced()
                return
            }
            DispatchQueue.main.async {
                renderer.endDraw()
                view?.draw()
            }
        }
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {}

    final class Renderer: NSObject, MTKViewDelegate {
        private let pipeline: RenderPipeline
        /// Weak: the controller owns the closure that owns this renderer.
        weak var controller: CameraController?
        private let commandQueue: MTLCommandQueue?
        private let lock = NSLock()
        private var _latest: CIImage?

        /// Written on the video queue, read on the main thread.
        var latest: CIImage? {
            get { lock.withLock { _latest } }
            set { lock.withLock { _latest = newValue } }
        }

        private var drawQueued = false

        /// False when a draw is already on its way to the main thread.
        func beginDraw() -> Bool {
            lock.withLock {
                if drawQueued { return false }
                drawQueued = true
                return true
            }
        }

        func endDraw() { lock.withLock { drawQueued = false } }

        init(pipeline: RenderPipeline) {
            self.pipeline = pipeline
            self.commandQueue = pipeline.device.makeCommandQueue()
            super.init()
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            // Order matters: the drawable is taken last. A drawable acquired and
            // then abandoned is never returned to the pool, and three of those
            // stall the preview for good.
            guard let image = latest,
                  let commandBuffer = commandQueue?.makeCommandBuffer(),
                  let drawable = view.currentDrawable
            else { return }

            let dest = CGRect(x: 0, y: 0,
                              width: drawable.texture.width,
                              height: drawable.texture.height)

            // Fill for photography, fit for video, and the difference is not taste.
            //
            // A still is composed inside the frame the aspect control draws, so
            // filling the glass around it costs nothing. A clip has no such frame:
            // what is recorded is the whole 16:9 sensor read-out, and this screen is
            // taller and narrower than that. Filling therefore crops away part of
            // what is going into the file, and the photographer composes against an
            // edge the recording does not have.
            //
            // It is also what made rotation look broken. The interface animates as
            // the phone turns, so for the length of that animation a portrait-shaped
            // image is being drawn into an increasingly landscape-shaped view;
            // `max()` over two diverging ratios magnifies the mismatch into a hard
            // zoom that snaps back once the two agree. Fitting shows the same frame
            // throughout and simply letterboxes it while the shapes disagree.
            let fit = controller?.isVideoMode ?? false
            let scale = fit
                ? min(dest.width / image.extent.width, dest.height / image.extent.height)
                : max(dest.width / image.extent.width, dest.height / image.extent.height)
            let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let centered = scaled.transformed(by: CGAffineTransform(
                translationX: (dest.width - scaled.extent.width) / 2 - scaled.extent.origin.x,
                y: (dest.height - scaled.extent.height) / 2 - scaled.extent.origin.y
            ))

            pipeline.ciContext.render(
                centered,
                to: drawable.texture,
                commandBuffer: commandBuffer,
                bounds: dest,
                colorSpace: RenderPipeline.workingColorSpace
            )

            commandBuffer.present(drawable)
            commandBuffer.commit()
        }
    }
}
