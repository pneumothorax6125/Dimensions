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
        #expect(model.idleHint.hasPrefix("Next: Extrude"), "\(model.idleHint)")
    }

    private func sketched(_ sketch: Sketch) async throws -> DocumentModel {
        var doc = CADDocument()
        doc.features = [Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: sketch)))]
        return try await loaded(doc)
    }

    /// Extrude waited for a click on the only shape there was.
    @Test func extrudeTakesTheOneShapeJustDrawn() async throws {
        let model = try await sketched(square())
        model.editSketch("sk")
        model.finishSketch()
        for _ in 0..<1000 where model.isRegenerating { try await Task.sleep(for: .milliseconds(5)) }
        model.run(.extrude)
        #expect(model.pendingTool == nil, "nothing left to ask")
        #expect(model.document.features.count == 2)
        guard case .extrude? = model.document.features.last?.kind else { Issue.record("no extrude"); return }
    }

    /// With two shapes only the user knows which one is meant, so it still asks, and the hint says to click one.
    @Test func extrudeStillAsksWhichOfTwoShapes() async throws {
        var two = square()
        _ = two.addRectangle(40, 0, 60, 10)
        let model = try await sketched(two)
        #expect(model.idleHint.hasPrefix("Next: click inside the shape you want, then Extrude"), "\(model.idleHint)")
        model.run(.extrude)
        #expect(model.pendingTool == .extrude && model.document.features.count == 1)
    }

    /// A sketch that already became a solid isn't extruded a second time by itself.
    @Test func extrudeDoesNotReuseASpentSketch() async throws {
        let model = try await sketched(square())
        model.run(.extrude)
        for _ in 0..<1000 where model.isRegenerating { try await Task.sleep(for: .milliseconds(5)) }
        model.finishFeatureEdit()
        model.selection = []
        let steps = model.document.features.count
        model.run(.extrude)
        #expect(model.pendingTool == .extrude && model.document.features.count == steps)
    }

    @Test func aPartWithASolidKeepsTheSelectionHint() async throws {
        let model = try await loaded(.demo())
        #expect(model.idleHint.hasPrefix("Click a side or edge · ⇧-click the part · ⌘-click to add"), "\(model.idleHint)")
    }

    /// How to click and orbit is learnt once and then goes; what to do next is always said.
    @Test func onlyTheMouseHelpGoesAwayAfterAFewPicks() async throws {
        #expect(!Preferences.knowsTheMouse(picks: 0) && !Preferences.knowsTheMouse(picks: 4))
        #expect(Preferences.knowsTheMouse(picks: 5))
        let solid = try await loaded(.demo())
        for workspace in [Workspace.design, .print, .test] {
            solid.setWorkspace(workspace)
            #expect(solid.idleHintIsMouseHelp, "\(workspace): \(solid.idleHint)")
        }
        let empty = try await loaded(CADDocument())
        #expect(!empty.idleHintIsMouseHelp, "\(empty.idleHint)")
        let drawn = try await sketched(square())
        #expect(!drawn.idleHintIsMouseHelp, "\(drawn.idleHint)")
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

    /// Fillet in an empty part said "Select edges or faces to fillet" and waited for ever.
    @Test func aToolWithNothingToPickSaysWhatHasToComeFirst() async throws {
        let model = try await loaded(CADDocument())
        for tool in [DesignTool.fillet, .chamfer, .hole, .shell, .combine, .mirror, .split, .pattern, .project, .rib, .measure, .layOnFloor] {
            model.run(tool)
            #expect(model.toolPrompt == "Make a body first", "\(tool.rawValue): \(model.toolPrompt ?? "")")
            model.cancelTool()
        }
        for tool in [DesignTool.extrude, .revolve, .sweep, .loft, .pipe, .move, .scale] {
            model.run(tool)
            #expect(model.toolPrompt == "Draw a shape with Sketch first", "\(tool.rawValue): \(model.toolPrompt ?? "")")
            model.cancelTool()
        }
        for tool in [DesignTool.box, .plane] {
            model.run(tool)
            #expect(model.toolPrompt?.contains("first") == false, "\(tool.rawValue) has the floor: \(model.toolPrompt ?? "")")
            model.cancelTool()
        }

        var two = square()  // with one shape Extrude has nothing to ask
        _ = two.addRectangle(40, 0, 60, 10)
        let sketched = try await sketched(two)
        sketched.run(.extrude)
        #expect(sketched.toolPrompt?.hasPrefix("Select a profile") == true, "\(sketched.toolPrompt ?? "")")
        sketched.run(.fillet)
        #expect(sketched.toolPrompt == "Make a body first", "\(sketched.toolPrompt ?? "")")
    }
}
