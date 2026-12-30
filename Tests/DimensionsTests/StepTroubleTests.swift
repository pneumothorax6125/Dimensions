// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Testing
@testable import Dimensions

/// A change that breaks later steps names them, with Undo and Show, and the part doesn't go out without a question.
@Suite @MainActor struct StepTroubleTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        await model.rebuilt()
    }

    /// A plate `Width` wide with a post as thick as it is wide less 20 mm, and a hole 15 mm from the middle. At 10 mm the post can't be
    /// built and the hole is beside the plate; at 25 mm only the hole is.
    private func open(width: String = "60 mm") async throws -> DocumentModel {
        var hole = HoleFeature(face: FaceRef(body: "b", face: "b.top"), u: "15 mm", v: "0 mm", diameter: "4 mm", depth: nil)
        hole.fromPart = true
        var d = CADDocument()
        d.parameters = [Parameter("Width", width)]
        d.features = [Feature(id: "b", name: "Plate", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "Width", length: "20 mm", height: "5 mm"))),
                      Feature(id: "p", name: "Post", .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, u: "100 mm", height: "20 mm", diameter: "Width - 20 mm"))),
                      Feature(id: "h", name: "Hole1", .hole(hole))]
        let model = DocumentModel(document: d)
        model.undoManager = UndoManager()
        model.undoManager?.groupsByEvent = false
        try await settle(model)
        return model
    }

    /// One change, as one undo step (in the app each click is one).
    private func change(_ model: DocumentModel, _ edit: (inout CADDocument) -> Void) async throws {
        model.undoManager?.beginUndoGrouping()
        model.mutate("Change", edit)
        model.undoManager?.endUndoGrouping()
        try await settle(model)
    }

    private func setWidth(_ model: DocumentModel, _ width: String) async throws {
        try await change(model) { $0.parameters[0].expression = width }
    }

    @Test(arguments: [Workspace.design, .print, .test]) func aChangeNamesTheStepsItBreaks(in workspace: Workspace) async throws {
        let model = try await open()
        model.setWorkspace(workspace)
        #expect(model.stepTrouble == nil && model.brokenStepsWords == nil)
        try await setWidth(model, "10 mm")
        let trouble = try #require(model.stepTrouble)
        #expect(trouble.steps == ["p", "h"] && trouble.changes == 1)
        #expect(trouble.title == "2 steps no longer work")
        #expect(trouble.message.hasPrefix("Post and Hole1. "), Comment(rawValue: trouble.message))
        #expect(model.brokenStepsWords == "2 steps have a problem")
    }

    @Test func aHoleBesideThePartIsNamedAndSaysWhy() async throws {
        let model = try await open()
        try await setWidth(model, "25 mm")
        #expect(model.warningText(of: "h")?.hasPrefix("This hole takes nothing away") == true)
        #expect(model.stepTrouble?.title == "Hole1 no longer works")
        #expect(model.stepTrouble?.message.contains("This hole takes nothing away") == true)
        #expect(model.brokenStepsWords == "1 step has a problem")
        #expect(TimelineBar.tip(model.document.features[2], in: model).contains("takes nothing away"))
    }

    @Test func undoInTheMessageTakesTheChangeBack() async throws {
        let model = try await open()
        try await setWidth(model, "10 mm")
        model.undoStepTrouble(try #require(model.stepTrouble))
        try await settle(model)
        #expect(model.document.parameters[0].expression == "60 mm")
        #expect(model.stepTrouble == nil && model.brokenSteps.isEmpty)
    }

    @Test func showOpensTheStepInDesign() async throws {
        let model = try await open()
        model.setWorkspace(.print)
        try await setWidth(model, "25 mm")
        model.showBrokenStep("h")
        #expect(model.workspace == .design && model.showTimeline && model.selectedFeature == "h" && model.stepTrouble == nil)
        #expect(model.brokenStepsWords != nil, "it is still broken")
    }

    /// A step is named when it breaks, not at every change after that, nor when the part is opened with it.
    @Test func whatWasBrokenAlreadyIsNotSaidAgain() async throws {
        let model = try await open(width: "10 mm")
        #expect(model.stepTrouble == nil && model.brokenSteps == ["p", "h"], "opened with them: counted, not announced")
        try await setWidth(model, "11 mm")
        #expect(model.stepTrouble == nil)
        try await setWidth(model, "60 mm")
        #expect(model.brokenSteps.isEmpty && model.brokenStepsWords == nil)
        try await setWidth(model, "25 mm")
        #expect(model.stepTrouble?.steps == ["h"])
        model.stepTrouble = nil
        try await setWidth(model, "10 mm")
        #expect(model.stepTrouble?.steps == ["p"], "only the one this change broke")
    }

    /// Rolling the timeline back and forward builds a broken step again: that is no news.
    @Test func theTimelineMarkerBringsNoNews() async throws {
        let model = try await open()
        try await setWidth(model, "25 mm")
        model.stepTrouble = nil
        for position in [1, 3] {
            model.undoManager?.beginUndoGrouping()
            model.setMarker(position)
            model.undoManager?.endUndoGrouping()
            try await settle(model)
        }
        #expect(model.stepTrouble == nil && model.brokenSteps == ["h"])
    }

    /// While a value is typed the part follows it; only the value that stays is spoken of.
    @Test func aPreviewSaysNothing() async throws {
        let model = try await open()
        model.previewParameter("Width", expression: "10 mm")
        try await settle(model)
        #expect(model.stepTrouble == nil && model.brokenSteps.isEmpty)
        try await setWidth(model, "10 mm")
        #expect(model.stepTrouble?.steps == ["p", "h"])
    }

    @Test func undoingAMendSaysNothing() async throws {
        let model = try await open(width: "10 mm")
        try await setWidth(model, "60 mm")
        model.undoManager?.undo()
        try await settle(model)
        #expect(model.stepTrouble == nil && model.brokenSteps == ["p", "h"])
    }

    /// The panel of the step in hand says it already.
    @Test func theStepBeingChangedIsNotAnnounced() async throws {
        let model = try await open()
        model.selectedFeature = "h"
        try await change(model) { doc in
            guard case .hole(var h) = doc.features[2].kind else { return }
            h.u = "80 mm"
            doc.features[2].kind = .hole(h)
        }
        #expect(model.stepTrouble == nil && model.brokenSteps == ["h"])
    }

    @Test func manyNamesAreCutShort() {
        #expect(StepTrouble.list(["A", "B", "C", "D", "E", "F", "G"]).contains("3 more"))
    }

    #if os(macOS)
    @Test func exportAsksWhenStepsAreBroken() async throws {
        let model = try await open()
        var asked: [[String]] = [], choices = 0
        model.exportChoice = { _, _, _ in choices += 1; return nil }
        model.confirmBroken = { asked.append($0); return false }
        model.exportWithDialog()
        #expect(asked.isEmpty && choices == 1, "nothing broken, nothing asked")

        try await setWidth(model, "10 mm")
        model.exportWithDialog()
        // Required: without the question, the next line would open the save panel.
        try #require(asked == [["Post", "Hole1"]] && choices == 1, "Cancel stops the export")
        model.export(bodies: ["b"], format: .stl)
        #expect(asked.count == 2, "one body's own Export asks too")
        model.confirmBroken = { asked.append($0); return true }
        model.exportWithDialog()
        #expect(asked.count == 3 && choices == 2)
    }

    /// What Open in Bambu Studio asks before it writes its file, whether or not Bambu Studio is there.
    @Test func theHandOffAsksToo() async throws {
        let model = try await open()
        var asked: [[String]] = []
        model.confirmBroken = { asked.append($0); return false }
        #expect(model.readyToGoOut() && asked.isEmpty)
        try await setWidth(model, "25 mm")
        #expect(!model.readyToGoOut() && asked == [["Hole1"]])
    }
    #endif
}
