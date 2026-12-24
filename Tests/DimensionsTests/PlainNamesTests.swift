// What the panels call a face, an edge and a test: never the kernel's own names, and never still at work once it is done.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Observation
import Testing
@testable import Dimensions

@MainActor @Suite struct PlainNamesTests {
    /// "Face b.side.25403090" tells nobody which face it is; the body it is on does.
    @Test func facesAndEdgesAreNamedAfterTheirBody() {
        var d = CADDocument()
        d.features = [Feature(id: "b", name: "Hook", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "10 mm", length: "10 mm", height: "10 mm")))]
        let model = DocumentModel(document: d)
        let face = FaceRef(body: "b", face: "b.side.25403090")
        #expect(model.planeName(.face(face)) == "Face of Hook")
        #expect(model.axisName(.cylinder(face)) == "Round face of Hook")
        #expect(model.axisName(.edge(EdgeRef(body: "b", edge: "b.top|b.side.L3"))) == "Edge of Hook")
    }

    /// The list's spinner goes by the running tests, so the list has to hear when they end.
    @Test func theTestsListHearsWhenATestEnds() {
        let model = DocumentModel(document: CADDocument())
        model.stressRunningIDs = ["t"]
        nonisolated(unsafe) var heard = false
        withObservationTracking { _ = model.stressRunningIDs } onChange: { heard = true }
        model.cancelStressTest()
        #expect(heard)
    }
}
