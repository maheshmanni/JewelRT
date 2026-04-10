import SwiftUI
import MetalKit

// Cross-platform MTKView wrapper
#if os(iOS)
struct MetalView: UIViewRepresentable {
    let rendererState: RendererState

    func makeUIView(context: Context) -> MTKView {
        makeView(context: context)
    }

    func updateUIView(_ uiView: MTKView, context: Context) {}
}
#elseif os(macOS)
struct MetalView: NSViewRepresentable {
    let rendererState: RendererState

    func makeNSView(context: Context) -> MTKView {
        makeView(context: context)
    }

    func updateNSView(_ nsView: MTKView, context: Context) {}
}
#endif

// Shared setup
extension MetalView {
    func makeView(context: Context) -> MTKView {
        let view = MTKView()
        guard let device = MTLCreateSystemDefaultDevice() else {
            return view
        }
        view.device = device
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .invalid
        view.framebufferOnly = false
        view.preferredFramesPerSecond = 60

        let renderer = Renderer(mtkView: view)
        rendererState.renderer = renderer
        view.delegate = renderer

        // Gesture: drag to orbit
        addGestures(to: view, coordinator: context.coordinator)
        return view
    }

    func makeCoordinator() -> Coordinator { Coordinator(rendererState: rendererState) }

    private func addGestures(to view: MTKView, coordinator: Coordinator) {
#if os(iOS)
        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.handlePan(_:)))
        view.addGestureRecognizer(pan)
        let pinch = UIPinchGestureRecognizer(target: coordinator, action: #selector(Coordinator.handlePinch(_:)))
        view.addGestureRecognizer(pinch)
#elseif os(macOS)
        view.allowedTouchTypes = []
        let pan = NSPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.handlePan(_:)))
        view.addGestureRecognizer(pan)
        let mag = NSMagnificationGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleMag(_:)))
        view.addGestureRecognizer(mag)
#endif
    }

    // MARK: - Coordinator
    class Coordinator: NSObject {
        let rendererState: RendererState

        init(rendererState: RendererState) {
            self.rendererState = rendererState
        }

        // iOS gestures
#if os(iOS)
        @objc func handlePan(_ g: UIPanGestureRecognizer) {
            let t = g.translation(in: g.view)
            g.setTranslation(.zero, in: g.view)
            rendererState.renderer?.orbit(deltaX: Float(t.x), deltaY: Float(t.y))
        }
        @objc func handlePinch(_ g: UIPinchGestureRecognizer) {
            rendererState.renderer?.zoom(scale: Float(g.scale))
            g.scale = 1.0
        }
#elseif os(macOS)
        @objc func handlePan(_ g: NSPanGestureRecognizer) {
            let t = g.translation(in: g.view)
            g.setTranslation(.zero, in: g.view)
            rendererState.renderer?.orbit(deltaX: Float(t.x), deltaY: Float(t.y))
        }
        @objc func handleMag(_ g: NSMagnificationGestureRecognizer) {
            rendererState.renderer?.zoom(scale: Float(1.0 + g.magnification))
            g.magnification = 0
        }
#endif
    }
}
