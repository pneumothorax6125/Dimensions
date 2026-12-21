// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Testing
@testable import Dimensions

/// The origin planes' name labels, shown while a sketch asks for its plane.
@Suite @MainActor struct PlaneLabelHoverTests {
    /// Clicking a label takes it away under the pointer, so AppKit never says the pointer left it.
    @Test func clickingAPlaneLabelDoesNotLeaveThatPlaneHovered() throws {
        let model = DocumentModel()
        let view = ViewportMTKView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), device: nil)
        let renderer = try #require(Renderer())
        view.device = renderer.device
        view.renderer = renderer
        view.model = model

        model.startSketch()
        view.updateLabels()
        let label = try #require(view.subviews.compactMap { $0 as? DimensionLabelView }.first { $0.stringValue == "Floor (XY)" })
        label.onHover?(true)
        label.onClick?()
        try #require(model.sketchSession != nil, "the label answers which plane to sketch on")
        view.updateLabels()
        try #require(label.superview == nil, "the label went away without a mouse-exited")
        model.finishSketch()

        let face = PickID(body: 0, face: 0)
        view.pickResult(face.raw, at: SIMD2(400, 300))
        #expect(model.hovered == face, "the pointer is over the face now, not over the XY plane")
    }
}
