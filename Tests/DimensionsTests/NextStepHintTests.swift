// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Testing
@testable import Dimensions

/// The hint at the bottom of the view says what to do next when nothing else is going on: how to start on an
/// empty part, and how to make a solid from a sketch that was just finished.
@Suite @MainActor struct NextStepHintTests {
    private func loaded(_ doc: CADDocument) async throws -> DocumentModel {
        let model = DocumentModel(document: doc)
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        return model
    }

    private func square() -> Sketch {
        var s = Sketch()
        _ = s.addRectangle(0, 0, 20, 10)
        return s
    }

    @Test func anEmptyPartSaysHowToStart() async throws {
        let model = try await loaded(CADDocument())
        #expect(model.idleHint.hasPrefix("Start with Sketch"), "\(model.idleHint)")
        #expect(!model.idleHint.contains("Click faces or edges"))
    }

    @Test func aFinishedClosedSketchSaysToExtrudeIt() async throws {
        var doc = CADDocument()
        doc.features = [Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: square())))]
        let model = try await loaded(doc)
        model.editSketch("sk")
        model.finishSketch()
        for _ in 0..<1000 where model.isRegenerating { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.idleHint.hasPrefix("Next: click inside the shape you drew, then Extrude"), "\(model.idleHint)")
    }

    @Test func aPartWithASolidKeepsTheSelectionHint() async throws {
        let model = try await loaded(.demo())
        #expect(model.idleHint.hasPrefix("Click faces or edges to select"), "\(model.idleHint)")
    }

    /// Test and Print have nothing to do with outlines and edges: their panel says what to do.
    @Test func testAndPrintDoNotTeachSelectingEdges() async throws {
        let model = try await loaded(.demo())
        for workspace in [Workspace.test, .print] {
            model.setWorkspace(workspace)
            #expect(!model.idleHint.contains("edge"), "\(workspace): \(model.idleHint)")
        }
    }

    /// In Motion a click presses the button; "Click a face to pick it" stood next to "Click Button knob to press it".
    @Test func motionDoesNotTeachPickingFaces() async throws {
        let model = try await loaded(.demo())
        model.openTest(.motion)
        #expect(!model.idleHint.contains("face"), "\(model.idleHint)")
        model.openTest(.strength)
        #expect(model.idleHint.contains("Click a face"), "\(model.idleHint)")
    }

    @Test func aSketchWithOnlyALineIsNotOfferedForExtrude() async throws {
        var s = Sketch()
        let a = s.addPoint(0, 0), b = s.addPoint(10, 0)
        s.addLine(a, b, id: "L")
        var doc = CADDocument()
        doc.features = [Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: s)))]
        let model = try await loaded(doc)
        #expect(model.idleHint.hasPrefix("Start with Sketch"), "an open line makes no solid: \(model.idleHint)")
    }
}
