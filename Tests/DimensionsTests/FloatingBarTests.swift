// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import Testing
@testable import Dimensions

/// The option bar over the viewport must never cover the Move manipulator.
@Suite @MainActor struct FloatingBarTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func theMoveBarStaysOffTheArrowsSquaresAndHandles() async throws {
        var d = CADDocument()
        d.features = [Feature(id: "b", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "20", length: "10", height: "5")))]
        let model = DocumentModel(document: d)
        model.undoManager = UndoManager()
        try await settle(model)
        model.click(PickID(body: 0, face: 0), additive: false)
        model.run(.move)
        try await settle(model)
        let id = try #require(model.selectedFeature)
        let renderer = try #require(Renderer())
        // No window, so the controls are the view's own subviews.
        let view = ViewportMTKView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700), device: renderer.device)
        view.renderer = renderer
        view.model = model
        model.viewportView = view
        // Looking along each axis too: seen that way an arrow or ring lies flat and the handles bunch up.
        let views: [StandardView?] = [nil] + StandardView.allCases.map { $0 }
        for (side, rotating) in views.flatMap({ v in [(v, false), (v, true)] }) {
            if let side { renderer.camera.setStandard(side) }
            model.setRotating(rotating, of: id)
            try await settle(model)
            view.refreshOverlay()
            view.updateLabels()
            let place = try #require(model.manipulatorPlacement)
            let layout = try #require(ManipulatorLayout(middle: place.middle, turn: place.turn, frame: place.frame,
                                                        camera: renderer.camera, viewSize: view.bounds.size))
            let r = ManipulatorLayout.handleRadius, dot = ManipulatorLayout.dotRadius
            var handles = (layout.arrows.map(\.polygon) + layout.squares.map(\.corners)).map { points in
                points.dropFirst().reduce(CGRect(origin: points[0], size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
            }
            handles += layout.rings.map { CGRect(x: $0.handle.x - r, y: $0.handle.y - r, width: 2 * r, height: 2 * r) }
            handles.append(CGRect(x: layout.center.x - dot, y: layout.center.y - dot, width: 2 * dot, height: 2 * dot))
            let bar = try #require(view.subviews.first { $0 is SelfSizingHostingView<FeatureHUD> })
            #expect(!handles.contains { $0.intersects(bar.frame) }, "view \(side?.rawValue ?? "start"), rotating \(rotating): bar \(bar.frame)")
        }
    }
}
