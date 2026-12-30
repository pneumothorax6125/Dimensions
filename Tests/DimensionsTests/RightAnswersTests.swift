// The workspaces agree about the facts: one margin for one test, a part checked the way it is printed, a turned part that asks
// before it is tested again, no tick for an empty part, no size kept that can't be built, and a part that stays in view.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import CADStress
import Foundation
import Testing
import simd
@testable import Dimensions

@MainActor @Suite struct RightAnswersTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func box(_ w: String, _ l: String, _ h: String) async throws -> DocumentModel {
        var d = CADDocument()
        d.features = [Feature(id: "b", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: w, length: l, height: h)))]
        let model = DocumentModel(document: d)
        try await settle(model)
        return model
    }

    private func pick(_ model: DocumentModel, _ face: String) throws -> PickID {
        PickID(body: 0, face: try #require(model.meshes.first?.mesh.faceNames.firstIndex(of: face)))
    }

    // MARK: one margin

    /// The status bar and the panel give the same number: the smaller margin, which the verdict goes by.
    @Test func theStatusBarSaysTheMarginThePanelSays() async throws {
        // A standing post pushed sideways: its layers are pulled apart, so their margin is the smaller one.
        let model = try await box("10 mm", "10 mm", "60 mm")
        model.printSettings = { BambuStudioProcess(name: "Solid", layerHeight: 0.2, lineWidth: 0.42, infill: 1) }
        model.setWorkspace(.test)
        model.click(try pick(model, "b.bottom"), additive: false)
        model.holdSelectedFaces()
        model.click(try pick(model, "b.top"), additive: false)
        model.pushOnSelectedFaces(amount: 1, unit: .kilograms, direction: .plusX)
        model.mutate("Coarse") { $0.stressTests[0].size = .coarse }
        model.runStressTest()
        await model.stressTask?.value
        var o = try #require(model.stressOutcome, "\(model.stressMessage ?? "")")
        // Whichever way it is printed, the layers are made the weak side here.
        o.parts[0].margin = 10
        o.parts[0].layerMargin = 4
        o.check = nil  // the run's second level of detail knows nothing of these numbers
        let test = try #require(model.activeStressTest)
        model.stressOutcomes[test.id] = o
        let f = StressPanel.heldFraction(longTerm: test.longTerm, material: o.material)
        let text = StrengthToolbar.statusText(model)
        #expect(text.contains("\(StressPanel.times(4 * f))×"), "\(text)")
        #expect(!text.contains("\(StressPanel.times(10 * f))×"), "\(text)")
    }

    // MARK: a part turned in the design

    /// Lay on Floor in Design makes the test's "down" another way for the part: it must not be run again as if nothing happened.
    @Test func aTurnedPartIsNotTestedAgainWithoutAsking() async throws {
        let model = try await box("10 mm", "10 mm", "60 mm")
        model.setWorkspace(.test)
        model.click(try pick(model, "b.bottom"), additive: false)
        model.holdSelectedFaces()
        model.click(try pick(model, "b.top"), additive: false)
        model.pushOnSelectedFaces(amount: 1, unit: .kilograms, direction: .down)
        model.mutate("Coarse") { $0.stressTests[0].size = .coarse }
        model.runStressTest()
        await model.stressTask?.value
        try #require(model.stressOutcome != nil)
        let runs = model.stressRun
        model.setWorkspace(.design)
        model.mutate("Turn") { $0.features.append(Feature(id: "m", name: "Turn", .move(MoveFeature(bodies: ["b"], rx: "90 deg")))) }
        try await settle(model)
        model.setWorkspace(.test)
        await model.stressTask?.value
        #expect(model.stressRun == runs, "it ran again with another down, and said nothing")
    }

    // MARK: checked as printed

    /// A tall post is exported lying down, so nothing is said about it wobbling: that is about a way it is never printed.
    @Test func aPartIsCheckedTheWayItIsPrinted() async throws {
        let model = try await box("8 mm", "8 mm", "100 mm")
        let down = PrintLayout.bestDown(of: try #require(model.result?.bodies.first).body, bed: Preferences.printerVolume)
        try #require(abs(down.z) < 0.5, "the export lays it on its side")
        #expect(!model.printFindings().contains { $0.code == "SMALL_FOOTPRINT" })
    }

    /// A block leaning one degree beside another: 0.2 mm apart at one end and over 1 mm at the other. Only faces square to each other
    /// were compared, so a wedge's or a click's gap that closes at one end was not seen at all.
    @Test func aGapThatNarrowsIsJudgedAtItsNarrowest() async throws {
        var d = CADDocument()
        d.features = [Feature(id: "a", name: "A", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "20 mm", length: "20 mm", height: "60 mm"))),
                      Feature(id: "b", name: "B", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "20.7 mm", width: "20 mm", length: "20 mm",
                                                                             height: "60 mm", operation: .newBody))),
                      Feature(id: "lean", name: "Lean", .move(MoveFeature(bodies: ["b"], ry: "1 deg")))]
        let model = DocumentModel(document: d)
        try await settle(model)
        let bodies = try #require(model.result?.bodies)
        let apart = try bodies[0].body.distance(.body, to: bodies[1].body, .body).distance
        try #require(apart > 0.02 && apart < 0.9, "\(apart)")
        #expect(model.printFindings().contains { $0.code == "CLEARANCE" && $0.message.contains(AIValues.number((apart * 100).rounded() / 100)) },
                "\(apart) \(model.printFindings())")
    }

    /// Two bodies are laid out one by one, but how they fit together is judged where they are drawn.
    @Test func theFitBetweenBodiesIsJudgedWhereTheyAreDrawn() async throws {
        var d = CADDocument()
        d.features = [Feature(id: "a", name: "A", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "20 mm", length: "20 mm", height: "60 mm"))),
                      Feature(id: "b", name: "B", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "20.05 mm", width: "20 mm", length: "20 mm",
                                                                             height: "60 mm", operation: .newBody)))]
        let model = DocumentModel(document: d)
        try await settle(model)
        #expect(model.printFindings().contains { $0.code == "CLEARANCE" && $0.message.contains("0.05 mm") }, "\(model.printFindings())")
    }

    // MARK: an empty part

    @Test func anEmptyPartIsNotGivenATick() async throws {
        let model = DocumentModel(document: CADDocument())
        #expect(PrintCheckPanel.verdict(of: [], anythingToPrint: !model.printBodies.isEmpty).good == false)
        #expect(PrintCheckPanel.verdict(of: [], anythingToPrint: true).good)
    }

    // MARK: a size that can't be built

    /// Return stores the size and closes the field at once, before the rebuild says it can't be built: the size that worked
    /// comes back, and the reason is said.
    @Test func aSizeThatCannotBeBuiltIsNotKept() async throws {
        let model = try await box("20 mm", "20 mm", "10 mm")
        model.click(try pick(model, "b.top"), additive: false)
        model.run(.fillet)
        try await settle(model)
        let id = try #require(model.document.features.last).id
        func radius() -> String? {
            if case .fillet(let e)? = model.document.features.first(where: { $0.id == id })?.kind { return e.size }
            return nil
        }
        let before = try #require(radius())
        #expect(model.commitHandle("999"))
        model.finishFeatureEdit()
        try await settle(model)
        #expect(radius() == before, "the radius that worked is back, not \(radius() ?? "gone")")
        #expect(model.result?.errors.isEmpty == true)
        #expect(model.alert?.message.contains(before) == true, "\(model.alert?.message ?? "nothing said")")
    }

    // MARK: Split to Mold

    @Test func thePartStaysInViewFromSplitToMold() async throws {
        let model = try await box("20 mm", "20 mm", "10 mm")
        model.setWorkspace(.split)
        model.setWorkspace(.mold)
        #expect(model.choosingWorkspaceBody, "Mold asks for a body")
        #expect(model.visibleMeshes.map(\.id) == ["b"], "so the body is there to click")
        model.setWorkspace(.split)
        #expect(model.choosingWorkspaceBody && model.visibleMeshes.map(\.id) == ["b"], "and the other way round")
    }
}
