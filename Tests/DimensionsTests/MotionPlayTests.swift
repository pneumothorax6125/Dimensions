// Test ▸ Motion's animation: the part goes in and back out once for every press, smoothly between the steps that were checked.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import Dimensions

@MainActor @Suite struct MotionPlayTests {
    /// A 10 mm button that ButtonPressed lifts towards a pencil 5 mm above it, pressed `presses` times.
    private func model(presses: Int) async throws -> DocumentModel {
        func block(_ id: String, _ name: String) -> Feature {
            Feature(id: id, name: name, .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "10 mm", length: "10 mm", height: "10 mm", operation: .newBody)))
        }
        var d = CADDocument()
        d.parameters = [Parameter("ButtonPressed", "0 mm")]
        d.features = [block("button", "Button"), block("pencil", "Pencil"),
                      Feature(id: "up", name: "Move1", .move(MoveFeature(bodies: ["pencil"], dz: "15 mm"))),
                      Feature(id: "press", name: "Move2", .move(MoveFeature(bodies: ["button"], dz: "ButtonPressed")))]
        d.motion.parameter = "ButtonPressed"
        d.motion.to = "8"
        d.motion.steps = 5
        d.motion.track.cycles = presses
        let model = DocumentModel(document: d)
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        model.openTest(.motion)
        return model
    }

    private func bottom(_ model: DocumentModel, _ id: FeatureID) -> Double? {
        guard let m = model.visibleMeshes.first(where: { $0.id == id })?.mesh else { return nil }
        return stride(from: 2, to: m.positions.count, by: 3).map { Double(m.positions[$0]) }.min()
    }

    /// Ten presses are ten times all the way in and ten times back out.
    @Test func everyPressGoesInAndOut() {
        let play = MotionPlay(presses: 10, end: 0)
        var ins = 0, outs = 0, wasIn = false, biggest = 0.0, last = 0.0
        for t in stride(from: 0, through: play.seconds, by: 1.0 / 120) {
            let f = play.fraction(at: t)
            biggest = max(biggest, abs(f - last)); last = f
            if !wasIn, f > 0.99 { ins += 1; wasIn = true }
            if wasIn, f < 0.01 { outs += 1; wasIn = false }
        }
        #expect(ins == 10 && outs == 10)
        #expect(biggest < 0.05, "no jumps")
        #expect(play.press(at: 0) == 1 && play.press(at: play.seconds) == 10)
        #expect(play.fraction(at: play.seconds + 1) == 0)
    }

    /// To end where something clashes, it goes there from the outside, and does not jump.
    @Test func itEndsWhereItIsAsked() {
        let play = MotionPlay(presses: 1, end: 0.6)
        #expect(abs(play.fraction(at: play.seconds) - 0.6) < 1e-9)
        #expect(play.seconds > MotionPlay(presses: 1, end: 0).seconds)
    }

    /// Between two steps the button is drawn in between, and what stands still stays.
    @Test func theButtonIsDrawnBetweenTheSteps() async throws {
        let model = try await model(presses: 1)
        model.motion.outcome = try MotionCheck.run(model.document, parameter: "ButtonPressed", from: "0", to: "8", steps: 5, pairs: [])
        let before = model.sceneRevision
        model.showMotionFrame(0.3)
        #expect(abs((bottom(model, "button") ?? -1) - 2.4) < 1e-4)
        #expect(abs((bottom(model, "pencil") ?? -1) - 15) < 1e-4)
        #expect(model.sceneRevision > before)
    }

    /// Running the check plays the presses by itself; Stop goes to where it would have ended, the deepest clash.
    @Test func aRunPlaysThePresses() async throws {
        let model = try await model(presses: 10)
        model.runMotionCheck()
        for _ in 0..<2000 where model.motion.running { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.motion.playing?.presses == 10)
        var seen: Set<Int> = []
        for _ in 0..<40 { try await Task.sleep(for: .milliseconds(20)); if let z = bottom(model, "button") { seen.insert(Int(z * 100)) } }
        #expect(seen.count > 5, "it moves")
        model.stopMotionPlay()
        #expect(model.motion.playing == nil && model.motion.step == model.motion.outcome?.hits.first?.worst)
        #expect(abs((bottom(model, "button") ?? -1) - 8) < 1e-4)
    }

    /// Touching the slider, or changing the part, ends it.
    @Test func theSliderTakesOver() async throws {
        let model = try await model(presses: 3)
        model.motion.outcome = try MotionCheck.run(model.document, parameter: "ButtonPressed", from: "0", to: "8", steps: 5, pairs: [])
        model.playMotion()
        #expect(model.motion.playing != nil)
        model.showMotionStep(1)
        #expect(model.motion.playing == nil && model.motion.step == 1)
        #expect(abs((bottom(model, "button") ?? -1) - 1.6) < 1e-4)
        model.playMotion()
        model.editMotion("Motion Range") { $0.to = "6" }
        #expect(model.motion.playing == nil && model.motion.step == nil)
    }
}
