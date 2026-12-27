// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import Dimensions

/// What the Strength panel says, in the cases found by using it.
@Suite @MainActor struct StrengthPanelUseTests {
    /// A new test has no weight yet, so where the part would stand wasn't looked for: that is no reason to say it can't stand.
    @Test func aNewTestDoesNotSayThePartCannotStand() {
        var test = StressSetup(body: "a")
        #expect(StressPanel.fixedLine(test, onDesk: false) != StressPanel.noFlatBottom)
        test.ownWeight = true
        #expect(StressPanel.fixedLine(test, onDesk: false) == StressPanel.noFlatBottom)
        #expect(StressPanel.fixedLine(test, onDesk: true) == StressPanel.onDeskLine)
    }

    /// After one weight was added, every face clicked next was asked for a weight straight away, with no way to fix it.
    @Test func aNewPickStartsAtFixedHereOrPush() async throws {
        let box = Feature(id: "a", name: "Post", .primitive(PrimitiveFeature(kind: .box, plane: .xy, height: "40 mm", operation: .newBody)))
        let model = DocumentModel(document: CADDocument(features: [box]))
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        model.openTest(.strength)
        model.selection = [PickID(body: 0, face: 0)]
        model.stressPushOpen = true  // Push in the bar
        #expect(model.settingStressPush)
        model.pushOnSelectedFaces(amount: 1, unit: .kilograms, direction: .down)
        model.selection = [PickID(body: 0, face: 1)]
        #expect(!model.stressPushOpen)
    }

    /// "Strong enough for this weight" right under "The tape may let go" said two things at once.
    @Test func theAdviceDoesNotForgetTheTape() {
        #expect(StressPanel.advice(6.8, layersFirst: false, tapeHolds: true).contains("Strong enough"))
        let loose = StressPanel.advice(6.8, layersFirst: false, tapeHolds: false)
        #expect(!loose.contains("Strong enough") && loose.contains("tape"))
    }
}
