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
        return model
    }

    @Test func holdTakesTheSelectedFaces() async throws {
        let model = DocumentModel(document: boxes(1))
        try await settle(model)
        model.click(PickID(body: 0, face: 0), additive: false)
        model.click(PickID(body: 0, face: 2), additive: true)
        model.holdSelectedFaces()
        #expect(model.document.stress?.body == "a")
        #expect(model.document.stress?.held == [model.faceRef(PickID(body: 0, face: 0))!, model.faceRef(PickID(body: 0, face: 2))!])
    }

    @Test func aFaceOfAnotherBodyIsNotAdded() async throws {
        let model = DocumentModel(document: boxes(2))
        try await settle(model)
        model.click(PickID(body: 0, face: 0), additive: false)
        model.click(PickID(body: 1, face: 0), additive: true)
        model.holdSelectedFaces()
        #expect(model.document.stress == nil)
        #expect(model.stressMessage == "Pick faces of one body.")
    }

    @Test func pushingNeedsPickedFaces() async throws {
        let model = DocumentModel(document: boxes(1))
        try await settle(model)
        model.pushOnSelectedFaces(amount: 1, unit: .kilograms, direction: .down)
        #expect(model.document.stress == nil)
        #expect(model.stressMessage == "Pick the faces first.")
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
        #expect(model.stressMessage == "Hold at least one face.")
        #expect(model.stressOutcome == nil)
    }

    @Test func eachErrorHasAPlainMessage() {
        #expect(StressPanel.message(for: StressError.unstable) == "The part can still move. Hold another face.")
        #expect(StressPanel.message(for: StressError.noLoad) == "Push on at least one face.")
        #expect(StressPanel.message(for: StressError.tooDetailed(estimated: 400_000)) == "Too detailed for this size. Try Coarse.")
        #expect(StressPanel.message(for: StressError.unsupportedMaterial("TPU 95A")) == "TPU 95A is too soft to simulate this way.")
        #expect(StressPanel.message(for: StressError.meshFailed("x")) == "Couldn't fill this shape with elements: x")
    }

    @Test func theInfillLineShowsBelowFull() {
        #expect(StressPanel.infillLine(0.15) == "Assumes a solid part. Printed at 15 % infill it is weaker.")
        #expect(StressPanel.infillLine(1) == nil)
        #expect(StressPanel.infillLine(nil) == nil)
    }
}
