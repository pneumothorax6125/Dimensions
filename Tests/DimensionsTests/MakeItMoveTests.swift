// Motion ▸ Make It Move: a clicked piece is made to move without knowing about parameters, in one undo step, and can be pressed at once.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import Dimensions

@MainActor @Suite struct MakeItMoveTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// A button and a case beside it, with no parameters: nothing moves.
    private func model() async throws -> DocumentModel {
        func block(_ id: String, _ name: String) -> Feature {
            Feature(id: id, name: name, .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "10 mm", length: "10 mm", height: "10 mm", operation: .newBody)))
        }
        var d = CADDocument()
        d.features = [block("button", "Button cap (print face down)"), block("case", "Case"),
                      Feature(id: "aside", name: "Move1", .move(MoveFeature(bodies: ["case"], dx: "30 mm")))]
        d.bodyNames = ["button": "Button cap (print face down)"]
        let model = DocumentModel(document: d)
        try await settle(model)
        model.openTest(.motion)
        return model
    }

    private func click(_ model: DocumentModel, _ id: FeatureID) throws {
        model.click(PickID(body: try #require(model.meshes.firstIndex { $0.id == id }), face: 0), additive: false)
    }

    private func bottom(_ model: DocumentModel, _ id: FeatureID) -> Double? {
        guard let m = model.visibleMeshes.first(where: { $0.id == id })?.mesh else { return nil }
        return stride(from: 2, to: m.positions.count, by: 3).map { Double(m.positions[$0]) }.min()
    }

    @Test func aClickedPieceIsMadeToMoveAndCanBePressed() async throws {
        let model = try await model()
        let before = model.document
        model.startMakingMove()
        #expect(model.makingMoveMissing != nil && model.cursorPrompt == "Click the piece that should move")
        try click(model, "button")
        #expect(model.makingMove?.body == "button" && model.makingMoveMissing == nil)
        model.makingMove?.way = .down
        model.makingMove?.distance = "4"
        let undo = UndoManager()
        model.undoManager = undo
        model.makeItMove()
        try await settle(model)
        #expect(model.makingMove == nil)
        let p = try #require(model.document.parameters.first)
        #expect(p.name == "ButtonCapMoved" && p.expression == "0 mm" && !p.comment.isEmpty)
        #expect(model.result?.errors.isEmpty == true)
        #expect(abs(bottom(model, "button") ?? -1) < 1e-3, "the design stays as it was")
        #expect(model.motionSetup.parameter == "ButtonCapMoved" && model.motionSetup.to == "4")

        model.prepareMotion()
        for _ in 0..<500 where model.motionPositions == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.motionPositions?.moved == ["button"])
        try click(model, "button")
        for _ in 0..<300 where model.motion.playing != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(abs((bottom(model, "button") ?? 0) + 4) < 1e-3, "pressed 4 mm down")

        undo.undo()
        #expect(model.document.features == before.features && model.document.parameters.isEmpty, "one undo takes it all out")
    }

    @Test func aDistanceOfNothingIsRefused() async throws {
        let model = try await model()
        model.startMakingMove()
        try click(model, "case")
        for bad in ["", "0", "-3", "abc"] {
            model.makingMove?.distance = bad
            #expect(model.makingMoveMissing != nil, "\(bad)")
        }
        let before = model.document
        model.makeItMove()
        #expect(model.document == before)
        model.setWorkspace(.design)
        #expect(model.makingMove == nil, "leaving ends the asking")
    }

    @Test func theSizeGetsAPlainFreeName() {
        #expect(DocumentModel.moveParameterName(for: "Button cap", taken: []) == "ButtonCapMoved")
        #expect(DocumentModel.moveParameterName(for: "Lid", taken: ["LidMoved"]) == "LidMoved2")
        #expect(DocumentModel.moveParameterName(for: "3 gears", taken: []) == "Piece3GearsMoved")
        #expect(ParameterEvaluator.isValidName(DocumentModel.moveParameterName(for: "—", taken: [])))
    }
}
