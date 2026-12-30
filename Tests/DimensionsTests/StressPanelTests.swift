// The Stress Test panel's model side: picked faces are held or pushed, the run happens off the main thread and can be
// stopped, and what goes wrong reads as a plain sentence.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADStress
import Foundation
import Testing
@testable import Dimensions

@MainActor @Suite struct StressPanelTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func boxes(_ count: Int) -> CADDocument {
        var d = CADDocument()
        d.features = (0..<count).map { i in
            Feature(id: ["a", "b"][i], name: "Box\(i + 1)", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "\(i * 40) mm")))
        }
        return d
    }

    /// One box with face 0 held and 1 kg down on face 1.
    private func setUpBox() async throws -> DocumentModel {
        let model = DocumentModel(document: boxes(1))
        try await settle(model)
        model.click(PickID(body: 0, face: 0), additive: false)
        model.holdSelectedFaces()
        model.click(PickID(body: 0, face: 1), additive: false)
        model.pushOnSelectedFaces(amount: 1, unit: .kilograms, direction: .down)
        // Coarse: the runs here test the running, not the numbers (StressRunTests do those), and many run side by side.
        model.mutate("Coarse") { $0.stressTests[0].size = .coarse }
        return model
    }

    @Test func holdTakesTheSelectedFaces() async throws {
        let model = DocumentModel(document: boxes(1))
        try await settle(model)
        model.click(PickID(body: 0, face: 0), additive: false)
        model.click(PickID(body: 0, face: 2), additive: true)
        model.holdSelectedFaces()
        #expect(model.document.stressTests.count == 1)
        #expect(model.activeStressTest?.name == "Test 1")
        #expect(model.activeStressTest?.body == "a")
        #expect(model.activeStressTest?.held == [model.faceRef(PickID(body: 0, face: 0))!, model.faceRef(PickID(body: 0, face: 2))!])
    }

    /// Faces of two bodies picked together go into the one test (it used to refuse them: a test was on one body).
    @Test func facesOfTwoBodiesAreHeldTogether() async throws {
        let model = DocumentModel(document: boxes(2))
        try await settle(model)
        model.click(PickID(body: 0, face: 0), additive: false)
        model.click(PickID(body: 1, face: 0), additive: true)
        model.holdSelectedFaces()
        #expect(model.activeStressTest?.held.count == 2)
        #expect(model.activeStressTest?.bodies.count == 2)
        #expect(model.stressMessage == nil)
    }

    /// A face of another body joins the test already set up, keeping what it has (it used to be refused).
    @Test func aFaceOfAnotherBodyJoinsTheTest() async throws {
        let model = DocumentModel(document: boxes(2))
        try await settle(model)
        model.click(PickID(body: 0, face: 0), additive: false)
        model.holdSelectedFaces()
        model.click(PickID(body: 1, face: 0), additive: false)
        model.holdSelectedFaces()
        #expect(model.document.stressTests.count == 1)
        #expect(model.activeStressTest?.held.count == 2)
        #expect(model.stressMessage == nil)
    }

    @Test func pushingNeedsPickedFaces() async throws {
        let model = DocumentModel(document: boxes(1))
        try await settle(model)
        // Hold and Push wait for a face: the buttons are off and say why.
        #expect(!model.hasPickedFaces)
        model.pushOnSelectedFaces(amount: 1, unit: .kilograms, direction: .down)
        #expect(model.document.stressTests.isEmpty)
        #expect(model.stressMessage == "Click a face of the part first.")
    }

    @Test func aNewTestTakesTheNextFreeName() async throws {
        let model = DocumentModel(document: boxes(1))
        try await settle(model)
        model.newStressTest()
        model.newStressTest()
        #expect(model.document.stressTests.map(\.name) == ["Test 1", "Test 2"])
        #expect(model.activeStressTest?.name == "Test 2", "a new test is the one worked on")
        model.deleteStressTest(model.document.stressTests[0].id)
        model.newStressTest()
        #expect(model.document.stressTests.map(\.name) == ["Test 2", "Test 1"])
        model.duplicateStressTest(model.document.stressTests[0].id)
        #expect(model.activeStressTest?.name == "Test 2 copy")
        model.renameStressTest(model.activeStressTest!.id, to: "Sideways")
        #expect(model.activeStressTest?.name == "Sideways")
    }

    @Test func holdAndPushGoToTheActiveTest() async throws {
        let model = DocumentModel(document: boxes(1))
        try await settle(model)
        model.newStressTest()
        model.newStressTest()
        model.click(PickID(body: 0, face: 0), additive: false)
        model.holdSelectedFaces()
        #expect(model.document.stressTests[0].held.isEmpty)
        #expect(model.document.stressTests[1].held.count == 1)
    }

    @Test func runAllFindsTheWeakest() async throws {
        let model = try await setUpBox()
        let light = try #require(model.activeStressTest).id
        model.duplicateStressTest(light)
        let heavy = try #require(model.activeStressTest).id
        let index = try #require(model.document.stressTests.firstIndex { $0.id == heavy })
        model.mutate("Heavier") { $0.stressTests[index].pushes[0].amount = 5 }
        model.runAllStressTests()
        await model.stressTask?.value
        #expect(model.stressOutcomes[light] != nil && model.stressOutcomes[heavy] != nil)
        #expect(model.weakestStressTest == heavy)
    }

    @Test func deletingTheRunningTestStopsIt() async throws {
        let model = try await setUpBox()
        let id = try #require(model.activeStressTest).id
        model.runStressTest()
        model.deleteStressTest(id)
        await model.stressTask?.value
        #expect(model.stressOutcomes[id] == nil)
        #expect(!model.stressRunning)
    }

    @Test func undoBringsADeletedTestBack() async throws {
        let model = try await setUpBox()
        let undo = UndoManager()
        model.undoManager = undo
        let test = try #require(model.activeStressTest)
        model.runStressTest()
        await model.stressTask?.value
        model.deleteStressTest(test.id)
        #expect(model.document.stressTests.isEmpty)
        undo.undo()
        #expect(model.document.stressTests == [test])
        #expect(model.stressOutcomes[test.id] == nil, "its result went with it: it shows as not run")
    }

    @Test func theRunHappensOffTheMainThread() async throws {
        let model = try await setUpBox()
        model.runStressTest()
        #expect(model.stressRunning, "it returns at once, still running")
        await model.stressTask?.value
        #expect(model.stressOutcome != nil)
        #expect(!model.stressRunning)
        #expect(!model.stressStale)
    }

    @Test func stopCancels() async throws {
        let model = try await setUpBox()
        model.runStressTest()
        model.cancelStressTest()
        await model.stressTask?.value
        #expect(model.stressOutcome == nil)
        #expect(!model.stressRunning)
    }

    @Test func anErrorBecomesItsMessage() async throws {
        let model = DocumentModel(document: boxes(1))
        try await settle(model)
        model.click(PickID(body: 0, face: 0), additive: false)
        model.holdSelectedFaces()
        model.runStressTest()
        await model.stressTask?.value
        #expect(model.stressMessage == StressPanel.message(for: StressError.noLoad))
        #expect(model.stressOutcome == nil)
    }

    @Test func eachErrorHasAPlainMessage() {
        #expect(StressPanel.message(for: StressError.unstable) == "The part can still move. Fix another face.")
        #expect(StressPanel.message(for: StressError.pushOnHeld) == "A face is both fixed and pushed. Push on a face that is free to move.")
        #expect(StressPanel.message(for: StressError.noLoad) == "Nothing pushes on it yet. Click where the weight goes, then Push.")
        #expect(StressPanel.message(for: StressError.tooDetailed(estimated: 400_000))
            == "Too detailed for this size. Under More options, set Detail to Coarse.")
        #expect(StressPanel.message(for: StressError.unsupportedMaterial("TPU 95A")) == "TPU 95A is too soft to simulate this way.")
        #expect(StressPanel.message(for: StressError.meshFailed("x"))
            == "This shape couldn't be worked out. Under More options, set Detail to Coarse, or take out very small details.")
    }

    /// With 33 bodies in the test, "this shape" could have been any of them.
    @Test func aBodyThatCannotBeMeshedIsNamed() {
        #expect(StressPanel.message(for: StressRun.meshError("lost its place on the surface", "Rack", pinched: false)).hasPrefix("Rack couldn't be worked out."))
        #expect(StressRun.meshError("x", "Rack", pinched: true) == .touchesItself("Rack"))
    }

    @Test func theInfillLineSaysWhatWasTested() {
        func fill(_ infill: Double, walls: Int = 2) -> PrintFill { PrintFill(wallLoops: walls, lineWidth: 0.42, top: 1, bottom: 0.6, infill: infill) }
        #expect(StressPanel.infillLine(fill(0.15)).hasPrefix("Tested with Bambu Studio's print settings: 2 walls, 15 % infill. "))
        #expect(StressPanel.infillLine(fill(0.15, walls: 1)).contains("1 wall,"))
        #expect(StressPanel.infillLine(fill(1)) == "Tested with Bambu Studio's print settings: solid (100 % infill).")
        #expect(StressPanel.infillLine(fill(0.15), known: false).contains("couldn't be read"))
        // Bambu Studio not there: the usual settings.
        var usual = PrintFill(wallLoops: 2, lineWidth: 0.42, top: 1, bottom: 0.6, infill: 0.15)
        usual.uprightInfill = true  // a grid
        #expect(PrintFill(nil) == usual)
    }

    /// The spike at the hold is left out of the margin, but said when it stands well above the rest.
    @Test func theHeldSpotIsSaidWhenItReadsHigher() {
        #expect(StressPanel.heldLine(heldStress: 9.3, awayStress: 5.9)
                == "Right where it is fixed the stress reads higher, about 9 MPa. That reading is rough (a real clamp gives a little), so the margin goes by the rest of the part.")
        #expect(StressPanel.heldLine(heldStress: 6.2, awayStress: 5.9) == nil)
        #expect(StressPanel.heldLine(heldStress: 0, awayStress: 5.9) == nil)
    }

    // MARK: a weight left on (DIM-14)

    private static let pla = PrintMaterial.forFilament(line: "PLA Basic")!
    private static let petg = PrintMaterial.forFilament(line: "PETG Basic")!

    /// A wall hook holding a bag for good at 1.8× in a short test: under a weight that stays, PLA creeps and gives way at a
    /// fraction of its short-test strength, so it must not read as holding.
    @Test func aWeightLeftOnIsJudgedAgainstCreep() {
        let hook = StressPanel.marginLines(margin: 1.8, layerMargin: .infinity, bendsTooFar: false, longTerm: true, material: Self.pla)
        #expect(hook.verdict == "May break")
        #expect(hook.sentence == "Safety margin 0.5× with the weight left on (1.8× in a short test)")
        #expect(hook.notes.contains("A weight left on for months makes PLA slowly sag and give way at a fraction of its "
            + "short-test strength, so the margin counts 30 % of it."))
        func left(_ layers: Double) -> String {
            StressPanel.marginLines(margin: 12, layerMargin: layers, bendsTooFar: false, longTerm: true, material: Self.pla).verdict
        }
        #expect(left(9) == "Tight" && left(11) == "Comfortable")
    }

    /// A short push (a button, a knock) is judged against the short-test strength, and says so.
    @Test func aShortPushIsJudgedAgainstTheShortTest() {
        let push = StressPanel.marginLines(margin: 1.8, layerMargin: .infinity, bendsTooFar: false, longTerm: false, material: Self.petg)
        #expect(push.verdict == "Tight")
        #expect(push.sentence == "Safety margin 1.8× (about 1.8 times the weight before it reaches its strength in a short test)")
        #expect(push.notes.isEmpty, "PETG gets no heat note")
    }

    /// Across the layers, with the weight left on: both numbers count the creep.
    @Test func theLayersUnderAWeightLeftOn() {
        let hook = StressPanel.marginLines(margin: 20, layerMargin: 8, bendsTooFar: false, longTerm: true, material: Self.petg)
        #expect(hook.verdict == "Tight", "8 × 0.3 = 2.4")
        #expect(hook.sentence == "Across the layers 2.4× with the weight left on (8.0× in a short test)")
        #expect(hook.notes.first == "In the solid 6.0×: printed parts split along layer lines first.")
    }

    /// PLA softens not far above room temperature, whatever the load.
    @Test func plaGetsAHeatNote() {
        let lines = StressPanel.marginLines(margin: 5, layerMargin: .infinity, bendsTooFar: false, longTerm: false, material: Self.pla)
        #expect(StressPanel.plaHeatLine == "PLA softens from about 55 °C: keep it out of a hot car or a sunny window.")
        #expect(lines.notes == [StressPanel.plaHeatLine])
    }

    /// Most parts are hooks, stands and holders, so a new test counts the weight as staying on.
    @Test func aNewTestCountsTheWeightAsLeftOn() async throws {
        let model = try await setUpBox()
        #expect(try #require(model.activeStressTest).longTerm)
    }

    /// Whether the weight stays on changes only how the margin is judged: the result stands without a new run, and the
    /// margin follows at once.
    @Test func switchingToAShortPushNeedsNoNewRun() async throws {
        let model = try await setUpBox()
        let id = try #require(model.activeStressTest).id
        model.runStressTest()
        await model.stressTask?.value
        let before = StrengthToolbar.statusText(model)
        model.mutate("Short Push") { $0.stressTests[0].longTerm = false }
        #expect(!model.stressStale(id))
        #expect(StrengthToolbar.statusText(model) != before)
    }

    /// 1 kg left on counts for more than 2 kg pushed briefly.
    @Test func aWeightLeftOnCanMakeATestTheWeakest() async throws {
        let model = try await setUpBox()
        let left = try #require(model.activeStressTest).id
        model.mutate("Left On") { $0.stressTests[0].longTerm = true }
        model.duplicateStressTest(left)
        let pushed = try #require(model.activeStressTest).id
        let index = try #require(model.document.stressTests.firstIndex { $0.id == pushed })
        model.mutate("Short Push") { $0.stressTests[index].longTerm = false; $0.stressTests[index].pushes[0].amount = 2 }
        model.runAllStressTests()
        await model.stressTask?.value
        #expect(model.weakestStressTest == left)
    }
}
