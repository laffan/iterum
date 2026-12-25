//
//  PreviewRenderer.swift
//  Iterum
//
//  Draws filtered camera frames into an MTKView.
//
//  We render the preview ourselves rather than using AVCaptureVideoPreviewLayer
//  because the preview has to show the same grade as the file that gets saved.
//  A preview layer would show the ungraded sensor feed.
//

import CoreImage
import MetalKit

final class PreviewRenderer: NSObject, MTKViewDelegate {

    let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let context: CIContext
    private let outputColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Frames arrive on the capture queue and are consumed on the main thread,
    /// so the hand-off needs guarding.
    private let lock = NSLock()
    private var pendingImage: CIImage?
    /// True while something covers the preview. Frames keep arriving and the
    /// latest is still kept — PS and the background snapshot read it — but
    /// none is drawn: grading and drawing thirty frames a second under a
    /// sheet nobody can see past is work taken from the sheet.
    private var isSuspended = false

    private weak var view: MTKView?

    override init() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            fatalError("Iterum requires a Metal-capable device.")
        }
        self.device = device
        self.commandQueue = queue
        self.context = CIContext(mtlCommandQueue: queue, options: [
            .cacheIntermediates: false,
            .name: "IterumPreview",
        ])
        super.init()
    }

    func attach(to view: MTKView) {
        self.view = view
    }

    /// Called once per captured frame, off the main thread.
    func setImage(_ image: CIImage) {
        lock.lock()
        pendingImage = image
        let suspended = isSuspended
        lock.unlock()

        guard !suspended else { return }
        DispatchQueue.main.async { [weak self] in
            self?.view?.setNeedsDisplay()
        }
    }

    /// Stops drawing while the preview is covered, and draws the latest frame
    /// at once when it is uncovered.
    func setSuspended(_ suspended: Bool) {
        lock.lock()
        let changed = isSuspended != suspended
        isSuspended = suspended
        lock.unlock()

        guard changed, !suspended else { return }
        DispatchQueue.main.async { [weak self] in
            self?.view?.setNeedsDisplay()
        }
    }

    /// Whatever is on screen right now, for grabbing the preview as a photo.
    var currentImage: CIImage? {
        lock.lock()
        defer { lock.unlock() }
        return pendingImage
    }

    func clear() {
        lock.lock()
        pendingImage = nil
        lock.unlock()
    }

    // MARK: - MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        lock.lock()
        let image = pendingImage
        lock.unlock()

        guard let image,
              !image.extent.isEmpty,
              let drawable = view.currentDrawable,
              let commandBuffer = commandQueue.makeCommandBuffer() else { return }

        let target = view.drawableSize
        guard target.width > 0, target.height > 0 else { return }

        // Whole, in the middle of the square the view is. A square frame fills
        // it — and is made to, so that a side rounded off by a fraction of a
        // point doesn't leave a hairline — and a 4:5 stands in it with black
        // down either side, or lies in it with black above and below.
        let across = target.width / image.extent.width
        let down = target.height / image.extent.height
        let fills = abs(across - down) < 0.01 * max(across, down)
        let scale = fills ? max(across, down) : min(across, down)
        var output = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        output = output.transformed(by: CGAffineTransform(
            translationX: (target.width - output.extent.width) / 2 - output.extent.origin.x,
            y: (target.height - output.extent.height) / 2 - output.extent.origin.y))
        if !fills {
            // Drawn rather than left: the drawable is one of a few taken in
            // turn, and what an earlier frame left at the sides is still in it.
            output = output.composited(over: CIImage(color: .black)
                .cropped(to: CGRect(origin: .zero, size: target)))
        }

        context.render(output,
                       to: drawable.texture,
                       commandBuffer: commandBuffer,
                       bounds: CGRect(origin: .zero, size: target),
                       colorSpace: outputColorSpace)

        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}
