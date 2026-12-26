// Faults found by trying every button of the app by hand.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import AppKit
import CADCore
import CADKernel
import Testing
import simd
@testable import Dimensions

@Suite @MainActor struct HandsOnFindingsTests {
    /// The Inspector said a coil 20 mm across, of 4 mm wire, was 36 x 40 mm: it showed the quick box, which is loose round curved faces.
    @Test func theInspectorShowsTheRealSizeOfRoundShapes() async throws {
        let coil = try KBody.primitive(.coil(diameter: 20, section: 4, pitch: 6, turns: 4), on: .xy, featureID: "c")
        let c = try #require(await BodySizeRows.box(of: coil)), size = c.max - c.min
        #expect(abs(size.x - 24) < 0.1 && abs(size.y - 24) < 0.1, "got \(size)")
        let torus = try KBody.primitive(.torus(diameter: 10, tube: 2.5), on: .xy, featureID: "t")
        let t = try #require(await BodySizeRows.box(of: torus))
        #expect(simd_length(t.max - t.min - SIMD3(12.5, 12.5, 2.5)) < 0.01, "got \(t.max - t.min)")
    }

    /// After a rebuild the 3D view forgot what was lit but the rest of the app did not, so the status line went on naming a face the
    /// pointer had long left.
    @Test func movingOffAFaceAfterARebuildForgetsIt() async throws {
        var d = CADDocument()
        d.features = [Feature(id: "b", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "20 mm", length: "20 mm", height: "20 mm")))]
        let model = DocumentModel(document: d)
        for _ in 0..<400 where model.result == nil || model.isRegenerating { try await Task.sleep(for: .milliseconds(5)) }
        let view = ViewportMTKView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), device: nil)
        let renderer = try #require(Renderer())
        view.device = renderer.device
        view.renderer = renderer
        view.model = model
        let face = PickID(body: 0, face: 0)
        view.pickResult(face.raw, at: SIMD2(10, 10))
        #expect(model.hovered == face)
        renderer.hovered = 0  // what a rebuild does
        view.pickResult(0, at: SIMD2(500, 300))  // the pointer is over nothing now
        #expect(model.hovered == nil)
    }
}
#endif
