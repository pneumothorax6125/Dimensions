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
        model.pushOnSelectedFaces(amount: 1, unit: .kilograms, direction: .down)
        #expect(model.document.stressTests.isEmpty)
        #expect(model.stressMessage == "Pick the faces first.")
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
        model.click(PickID(body: 0, face: 1), additive: false)
        model.pushOnSelectedFaces(amount: 1, unit: .kilograms, direction: .down)
        model.runStressTest()
        await model.stressTask?.value
        #expect(model.stressMessage == StressPanel.message(for: StressError.notHeld))
        #expect(model.stressMessage?.hasPrefix("Nothing is held yet.") == true)
        #expect(model.stressOutcome == nil)
    }

    @Test func eachErrorHasAPlainMessage() {
        #expect(StressPanel.message(for: StressError.unstable) == "The part can still move. Hold another face.")
        #expect(StressPanel.message(for: StressError.noLoad) == "Nothing pushes on it yet. Click where the weight goes, then Push.")
        #expect(StressPanel.message(for: StressError.tooDetailed(estimated: 400_000)) == "Too detailed for this size. Try Coarse.")
        #expect(StressPanel.message(for: StressError.unsupportedMaterial("TPU 95A")) == "TPU 95A is too soft to simulate this way.")
        #expect(StressPanel.message(for: StressError.meshFailed("x")) == "Couldn't fill this shape with elements: x")
    }

    @Test func theInfillLineShowsBelowFull() {
        #expect(StressPanel.infillLine(0.15) == "Assumes a solid part. Printed at 15 % infill it is weaker.")
        #expect(StressPanel.infillLine(1) == nil)
        #expect(StressPanel.infillLine(nil) == nil)
    }

    /// The spike at the hold is left out of the margin, but said when it stands well above the rest.
    @Test func theHeldSpotIsSaidWhenItReadsHigher() {
        #expect(StressPanel.heldLine(heldStress: 9.3, awayStress: 5.9)
                == "Right where it is held the stress reads higher, about 9 MPa. That reading is rough (a real clamp gives a little), so the margin goes by the rest of the part.")
        #expect(StressPanel.heldLine(heldStress: 6.2, awayStress: 5.9) == nil)
        #expect(StressPanel.heldLine(heldStress: 0, awayStress: 5.9) == nil)
    }
}
