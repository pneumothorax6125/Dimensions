// Found by trying every button of the app by hand.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import CADCore
import CADKernel
import Testing
@testable import Dimensions

/// A plate extruded on its own, far from everything, silently became part of the newest body: the tools always began as Join.
@Suite @MainActor struct NewShapeHomeTests {
    /// Two boxes, 20 mm wide, the older at x 0 and the newer at x 100, and a sketched rectangle at `x`.
    private func model(rectangleAt x: Double) async throws -> DocumentModel {
        func box(_ id: String, _ u: String) -> Feature {
            Feature(id: id, name: id, .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: u, width: "20 mm", length: "20 mm", height: "20 mm")))
        }
        var sketch = Sketch()
        _ = sketch.addRectangle(x - 5, -5, x + 5, 5)
        var d = CADDocument()
        d.features = [box("old", "0 mm"), box("new", "100 mm"),
                      Feature(id: "s", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: sketch)))]
        let model = DocumentModel(document: d)
        try await settle(model)
        return model
    }

    private func settle(_ model: DocumentModel) async throws {
        for _ in 0..<400 where model.result == nil || model.isRegenerating { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func extrude(_ model: DocumentModel) async throws -> ExtrudeFeature {
        let profile = try #require((0..<10).flatMap { r in (0..<10).map { PickID(region: r, slot: $0) } }.first { model.profile(of: $0) != nil })
        model.selection = [profile]
        #expect(model.perform(.extrude))
        try await settle(model)
        guard case .extrude(let e)? = model.document.features.last?.kind else { throw CancellationError() }
        return e
    }

    @Test func aShapeThatReachesNothingIsANewBody() async throws {
        let model = try await model(rectangleAt: 50)
        #expect(try await extrude(model).operation == .newBody)
        #expect(model.result?.bodies.count == 3)
    }

    @Test func aShapeOnTheOlderBodyJoinsThatOne() async throws {
        let model = try await model(rectangleAt: 12)
        let e = try await extrude(model)
        #expect(e.operation == .join && e.target == "old")
        #expect(model.result?.bodies.count == 2)
    }

    @Test func aShapeOnTheNewestBodyJoinsItAsBefore() async throws {
        let model = try await model(rectangleAt: 112)
        let e = try await extrude(model)
        #expect(e.operation == .join && e.target == nil)
        #expect(model.result?.bodies.count == 2)
    }
}
#endif
