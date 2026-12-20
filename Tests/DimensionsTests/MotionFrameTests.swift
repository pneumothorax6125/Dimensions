// The Render view while orbiting: the picture drops to fewer pixels and comes back, and no frame is drawn with buffers of the
// other size (which left most of the window unpainted, bright pink, while orbiting).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import MetalKit
import Testing
@testable import Dimensions

@Suite @MainActor struct MotionFrameTests {
    @Test func noFrameIsDrawnWithBuffersOfTheOtherSize() async throws {
        let view = ViewportMTKView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), device: nil)
        let renderer = try #require(Renderer())
        view.device = renderer.device
        view.renderer = renderer
        view.colorPixelFormat = Renderer.colorFormat
        view.depthStencilPixelFormat = Renderer.depthFormat
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        defer { withExtendedLifetime(window) {} }
        var settings = RenderSettings()
        settings.physicalLight = true  // Studio: a look that draws fewer pixels while the camera moves
        renderer.renderSettings = settings
        renderer.motionResolution.movingPixels = 400 * 300  // so this small window counts as big

        var frames: [(pass: CGSize, drawable: CGSize)] = []
        renderer.onFrame = { frames.append($0) }
        // A frame that changes the buffers' size is skipped (the window's picture is still the old size) and a later one draws.
        // With the tests alongside holding the main actor and the GPU, that later frame came after the 0.12 s settle time and
        // every small frame was lost: so the settle time is long while orbiting and none when still, and each step draws
        // until a frame is drawn.
        func frame() async throws {
            let before = frames.count
            for _ in 0..<20 where frames.count == before {
                view.draw(view.bounds)
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        try await frame()                                   // still: every pixel
        renderer.motionResolution.settle = 60
        for i in 0..<4 {                                    // orbiting: fewer
            renderer.camera.yaw += 0.1 * Float(i + 1)
            try await frame()
            try await frame()
        }
        renderer.motionResolution.settle = 0                // still again: every pixel comes back
        try await frame()
        try await frame()
        #expect(frames.contains { $0.drawable.width < 1000 }, "it did draw smaller while moving: \(frames)")
        #expect(frames.contains { $0.drawable.width >= 1600 }, "and in full when still: \(frames)")
        for f in frames { #expect(f.pass == f.drawable, "a frame drawn with buffers of another size: \(f)") }
    }
}
