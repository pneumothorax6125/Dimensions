// A view out of sight (a tab behind another) lets go of its picture's buffers: 29 open tabs held 14 GB of them.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import MetalKit
import Testing
@testable import Dimensions

@Suite @MainActor struct HiddenViewMemoryTests {
    @Test func aViewOutOfSightKeepsNoBuffers() async throws {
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
        renderer.renderSettings = RenderSettings()  // the Render view uses the most buffers
        let empty = renderer.device.currentAllocatedSize

        func frame() async throws {
            for _ in 0..<20 where renderer.viewSizedMemory == 0 {
                view.draw(view.bounds)
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        try await frame()
        #expect(renderer.viewSizedMemory > 1_000_000, "a frame was drawn")

        // The window was never shown, so it is out of sight when it says that this has changed.
        #expect(!window.occlusionState.contains(.visible))
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        #expect(renderer.viewSizedMemory == 0, "\(renderer.viewSizedMemory / 1_000_000) MB kept out of sight")

        try await frame()
        #expect(renderer.viewSizedMemory > 1_000_000, "and the next frame makes them again")

        // Nor does the graphics device hold more for it than the window's two pictures, which its layer keeps: the system's view had
        // buffers of its own (its multisampled one took 150 MB of a 4K screen), and so does the shadow map.
        let pictures = Int(view.drawableSize.width * view.drawableSize.height) * 4 * 2
        renderer.waitForGPU()
        let drawn = renderer.device.currentAllocatedSize
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        renderer.waitForGPU()
        let most = empty + pictures + 1_000_000
        for _ in 0..<40 where renderer.device.currentAllocatedSize > most { try await Task.sleep(for: .milliseconds(50)) }
        let left = renderer.device.currentAllocatedSize
        #expect(drawn > most + 50_000_000, "\(drawn / 1000) KB with a frame drawn")
        #expect(left < most, "\((left - empty) / 1000) KB still held, its pictures take \(pictures / 1000)")

        // A part that changes, or is opened, behind another tab draws without ever having been in sight: nothing says it went out of it.
        for _ in 0..<100 where renderer.viewSizedMemory > 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(renderer.viewSizedMemory == 0, "\(renderer.viewSizedMemory / 1_000_000) MB kept after a frame nobody saw")
    }
}
