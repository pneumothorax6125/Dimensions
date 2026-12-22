// A strength test with nothing fixed stands on the desk: the flat faces at the very bottom are fixed for it.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@MainActor @Suite struct DeskHoldTests {
    private func open(_ features: [Feature]) async throws -> DocumentModel {
        var d = CADDocument()
        d.features = features
        let model = DocumentModel(document: d)
        model.printSettings = { BambuStudioProcess(name: "Solid", layerHeight: 0.2, lineWidth: 0.42, infill: 1) }
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        model.setWorkspace(.test)
        return model
    }

    private func box(_ id: String, u: String = "0 mm", height: String = "20 mm") -> Feature {
        Feature(id: id, name: id, .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: u, height: height, operation: .newBody)))
    }

    /// The flat face of a body all of whose points are at z.
    private func face(_ model: DocumentModel, _ body: Int, z: Float) -> PickID {
        let m = model.meshes[body].mesh
        let t = (0..<m.triangleFace.count).first { t in (0..<3).allSatisfy { k in abs(m.positions[Int(m.indices[3 * t + k]) * 3 + 2] - z) < 1e-3 } }!
        return PickID(body: body, face: Int(m.triangleFace[t]))
    }

    @Test func aBoxStandsOnItsBottomAndRuns() async throws {
        let model = try await open([box("a")])
        model.click(face(model, 0, z: 20), additive: false)
        model.pushOnSelectedFaces(amount: 2, unit: .kilograms, direction: .down)
        let test = try #require(model.activeStressTest)
        #expect(model.deskFaces(for: test) == [try #require(model.faceRef(face(model, 0, z: 0)))])
        #expect(model.strengthMarks.contains { $0.kind == .desk })
        model.mutate("Coarse") { $0.stressTests[0].size = .coarse }
        model.runStressTest()
        await model.stressTask?.value
        #expect(model.stressOutcome != nil, "\(model.stressMessage ?? "")")
        #expect(model.activeStressTest?.held.isEmpty == true, "the test itself is left as it was")
        // A face fixed by hand takes over.
        model.selectFaces([])
        model.click(face(model, 0, z: 0), additive: false)
        model.holdSelectedFaces()
        #expect(model.deskFaces(for: try #require(model.activeStressTest)).isEmpty)
    }

    @Test func aBallHasNothingToStandOn() async throws {
        let model = try await open([Feature(id: "a", name: "Ball", .primitive(PrimitiveFeature(kind: .sphere, plane: .xy)))])
        model.click(PickID(body: 0, face: 0), additive: false)
        model.pushOnSelectedFaces(amount: 1, unit: .kilograms, direction: .down)
        #expect(model.deskFaces(for: try #require(model.activeStressTest)).isEmpty)
    }

    /// A weight pushing on the bottom face itself cannot also be the desk.
    @Test func aPushedBottomIsNotTheDesk() async throws {
        let model = try await open([box("a")])
        model.click(face(model, 0, z: 0), additive: false)
        model.pushOnSelectedFaces(amount: 1, unit: .kilograms, direction: .up)
        #expect(model.deskFaces(for: try #require(model.activeStressTest)).isEmpty)
    }

    /// A weight on a lid stands on the box under it; a body apart from both is left out.
    @Test func aLidStandsOnItsBox() async throws {
        let model = try await open([box("a"), box("lid", height: "5 mm"), box("far", u: "100 mm"),
                                    Feature(id: "up", name: "Move1", .move(MoveFeature(bodies: ["lid"], dz: "20 mm")))])
        let lid = try #require(model.meshes.firstIndex { $0.id == "lid" })
        model.click(face(model, lid, z: 25), additive: false)
        model.pushOnSelectedFaces(amount: 1, unit: .kilograms, direction: .down)
        #expect(Set(model.deskFaces(for: try #require(model.activeStressTest)).map(\.body)) == ["a"])
    }
}
