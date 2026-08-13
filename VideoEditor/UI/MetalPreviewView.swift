import MetalKit
import SwiftUI

/// Hosts the `MTKView` the compositor draws into.
///
/// The view runs a free-running display-linked loop rather than
/// `enableSetNeedsDisplay`. The engine early-outs when paused and nothing has
/// changed, so an idle editor still costs almost nothing, while playback gets a
/// steady vsync-aligned cadence without the transport having to drive redraws.
struct MetalPreviewView: NSViewRepresentable {
    let engine: PlaybackEngine

    func makeNSView(context: Context) -> MTKView {
        let view = MTKView()
        view.device = engine.context?.device
        view.delegate = engine
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        view.preferredFramesPerSecond = 60
        view.autoResizeDrawable = true
        view.clearColor = MTLClearColorMake(0.06, 0.06, 0.07, 1)
        view.layer?.isOpaque = true
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {
        if view.delegate !== engine { view.delegate = engine }
        if view.device == nil { view.device = engine.context?.device }
    }

    static func dismantleNSView(_ view: MTKView, coordinator: ()) {
        view.delegate = nil
        view.isPaused = true
    }
}
