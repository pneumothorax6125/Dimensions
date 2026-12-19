// The Strength workspace: the stress test's own place. The colours show there only, a part changed elsewhere is tested again
// on coming back, a run going when leaving still finishes, and the status bar says the margin.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import Dimensions

@MainActor @Suite struct StrengthWorkspaceTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// A PLA bar 100 × 10 × 10 held at x-min with 1 kg on x-max, at Coarse, in Strength.
    private func bar() async throws -> DocumentModel {
        var d = CADDocument()
        d.features = [Feature(id: "bar", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "100 mm",
                                                                                   length: "10 mm", height: "10 mm")))]
        d.bodyFilaments = ["bar": "PLA Basic"]
        let model = DocumentModel(document: d)
        try await settle(model)
        model.setWorkspace(.strength)
        let mesh = try #require(model.meshes.first).mesh
        let xs = stride(from: 0, to: mesh.positions.count, by: 3).map { mesh.positions[$0] }
        func face(atX x: Float) -> Int {
            let t = (0..<mesh.triangleFace.count).first { t in
                (0..<3).allSatisfy { k in abs(mesh.positions[Int(mesh.indices[3 * t + k]) * 3] - x) < 1e-3 }
            }!
            return Int(mesh.triangleFace[t])
        }
        model.click(PickID(body: 0, face: face(atX: xs.min()!)), additive: false)
        model.holdSelectedFaces()
        model.click(PickID(body: 0, face: face(atX: xs.max()!)), additive: false)
        model.pushOnSelectedFaces(amount: 1, unit: .kilograms, direction: .down)
        model.mutate("Coarse") { $0.stressTests[0].size = .coarse }
        model.selection = []
        return model
    }

    private func lengthen(_ model: DocumentModel) async throws {
        model.mutate("Longer") { doc in
            if case .primitive(var p) = doc.features[0].kind { p.width = "120 mm"; doc.features[0].kind = .primitive(p) }
        }
        try await settle(model)
    }

    @Test func theColoursShowOnlyInStrength() async throws {
        let model = try await bar()
        model.runStressTest()
        await model.stressTask?.value
        #expect(model.stressOverlay() != nil)
        model.setWorkspace(.design)
        #expect(model.stressOverlay() == nil)
        model.setWorkspace(.strength)
        #expect(model.stressOverlay() != nil)
    }

    @Test func comingBackAfterAChangeRunsAgain() async throws {
        let model = try await bar()
        model.runStressTest()
        await model.stressTask?.value
        model.setWorkspace(.design)
        try await lengthen(model)
        #expect(model.stressStale)
        model.setWorkspace(.strength)
        #expect(model.stressRunning, "tested again on the way in")
        await model.stressTask?.value
        #expect(!model.stressStale)
    }

    @Test func aRunGoingWhenLeavingFinishes() async throws {
        let model = try await bar()
        model.runStressTest()
        model.setWorkspace(.print)
        await model.stressTask?.value
        #expect(model.stressOutcome != nil)
        model.setWorkspace(.strength)
        #expect(model.stressOverlay() != nil)
    }

    @Test func theStatusSaysTheMargin() async throws {
        let empty = DocumentModel(document: CADDocument())
        #expect(StrengthToolbar.statusText(empty) == "Hold a face and push on another to start")
        let model = try await bar()
        #expect(StrengthToolbar.statusText(model) == "Test 1: not run yet")
        model.runStressTest()
        await model.stressTask?.value
        let text = StrengthToolbar.statusText(model)
        #expect(text.hasPrefix("Test 1: safety margin "), "\(text)")
        #expect(text.hasSuffix("×, Comfortable"), "\(text)")
    }

    @Test func theMenuItemGoesToStrength() async throws {
        let model = try await bar()
        model.setWorkspace(.design)
        model.openStrength()
        #expect(model.workspace == .strength)
    }

    @Test func theStrengthToolsAreAllThere() async throws {
        let model = try await bar()
        #expect(StrengthToolbar(model: model).sections.map(\.id) == ["test", "setup", "run", "view"])
    }
}
