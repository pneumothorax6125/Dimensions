// View ▸ Compare Size With: a coin, a bank card, a battery or a can stood beside the part at its real size.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import Dimensions

@MainActor @Suite struct SizeObjectTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// A 20 mm button that slides far to the right, lifted 5 mm off the floor.
    private func button() async throws -> DocumentModel {
        var d = CADDocument()
        d.parameters = [Parameter("ButtonPressed", "0 mm")]
        d.features = [Feature(id: "button", name: "Button", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "20 mm", length: "20 mm", height: "10 mm"))),
                      Feature(id: "wall", name: "Wall", .primitive(PrimitiveFeature(kind: .box, plane: .xy, v: "60 mm", width: "20 mm", length: "20 mm", height: "10 mm", operation: .newBody))),
                      Feature(id: "up", name: "Move1", .move(MoveFeature(bodies: ["button", "wall"], dz: "5 mm"))),
                      Feature(id: "press", name: "Move2", .move(MoveFeature(bodies: ["button"], dx: "ButtonPressed")))]
        let model = DocumentModel(document: d)
        try await settle(model)
        return model
    }

    private func box(_ model: DocumentModel, _ id: FeatureID) throws -> (lo: SIMD3<Double>, hi: SIMD3<Double>) {
        let b = try #require(model.bodies.first { $0.id == id }?.body.bounds)
        return (b.min, b.max)
    }

    @Test(arguments: SizeObject.allCases) func itStandsBesideThePartAtItsRealSize(_ object: SizeObject) async throws {
        let model = try await button()
        model.setSizeObject(object, true)
        try await settle(model)
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        let part = try box(model, "button"), it = try box(model, object.id), size = it.hi - it.lo
        #expect(abs(size.x - object.size.x) < 0.05 && abs(size.y - object.size.y) < 0.05 && abs(size.z - object.size.z) < 0.05, "\(size)")
        #expect(it.lo.x > part.hi.x + 5, "beside it, not in it")
        #expect(abs(it.lo.z - part.lo.z) < 0.01, "standing on the same floor")
        #expect(model.isReference(object.id) && model.bodiesToExport(nil).map(\.id) == ["button", "wall"], "never printed")
        model.setSizeObject(object, false)
        try await settle(model)
        #expect(model.bodies.map(\.id) == ["button", "wall"] && model.document.features.count == 4 && model.document.referenceBodies.isEmpty)
    }

    /// It is there to be looked at, not to be bumped into.
    @Test func theMoveCheckLooksPastIt() async throws {
        let model = try await button()
        model.setSizeObject(.can, true)
        try await settle(model)
        let o = try MotionCheck.run(model.document, parameter: "ButtonPressed", from: "0", to: "60", steps: 6, pairs: [])
        #expect(!o.clashes, "\(MotionCheck.verdict(o))")
    }
}
