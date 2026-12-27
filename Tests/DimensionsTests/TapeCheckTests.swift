// Tape check (DIM-7): a held face marked as stuck on with double-sided foam tape (3M VHB) is checked against what the tape
// holds: 1.7 kPa for a lasting weight, 85 kPa for a short push (3M's design guidelines, both with a safety factor of 5 or more).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@Suite struct TapeCheckTests {
    /// A 40 × 40 mm square of tape at z = 0, its outward normal down (−z), as two triangles.
    private let square: [[SIMD3<Double>]] = [
        [SIMD3(-20, -20, 0), SIMD3(20, 20, 0), SIMD3(20, -20, 0)],
        [SIMD3(-20, -20, 0), SIMD3(-20, 20, 0), SIMD3(20, 20, 0)],
    ]

    @Test func aStraightPullSpreadsEvenly() throws {
        // 9.81 N pulling the part up off the tape: the tape pulls it back down (−z, along the outward normal).
        let t = try #require(TapeCheck.load(force: SIMD3(0, 0, -9.81), moment: .zero, about: .zero, triangles: square))
        #expect(abs(t.averagePull - 9.81 / 1600) < 1e-9)
        #expect(abs(t.peakPull - 9.81 / 1600) < 1e-9, "no moment: the same everywhere")
        #expect(t.shear < 1e-12)
    }

    @Test func aMomentPeelsOneEdge() throws {
        // The same pull plus a moment tipping the part about y: one edge is pulled harder, the other less (peel).
        let t = try #require(TapeCheck.load(force: SIMD3(0, 0, -9.81), moment: SIMD3(0, 200, 0), about: .zero, triangles: square))
        let i = 40.0 * 40 * 40 * 40 / 12  // the square's second moment about its middle
        #expect(abs(t.peakPull - (9.81 / 1600 + 200 * 20 / i)) < 1e-6, "N/A + M c / I: \(t.peakPull)")
    }

    @Test func aLastingWeightIsJudgedAgainstTheStaticRating() throws {
        let t = try #require(TapeCheck.load(force: SIMD3(0, 0, -9.81), moment: .zero, about: .zero, triangles: square))
        // 6.1 kPa against 1.7 kPa: the tape lets go of a lasting 1 kg; a short push of the same is fine against 85 kPa.
        #expect(t.margin(longTerm: true) < 1)
        #expect(t.margin(longTerm: false) > 10)
        #expect(TapeCheck.verdict(t, longTerm: true).contains("let go"))
    }

    @Test func tapeOnFacesThatDoNotLieFlatIsNotJudged() {
        let bent = [square[0], [SIMD3(-20, -20, 0), SIMD3(-20, -20, 30), SIMD3(-20, 20, 0)]]
        #expect(TapeCheck.load(force: SIMD3(0, 0, -9.81), moment: .zero, about: .zero, triangles: bent) == nil)
    }

    @Test func theTapeChoiceIsSavedAndOldTestsHaveNone() throws {
        var s = StressSetup(body: "b")
        s.tape = true
        let back = try JSONDecoder().decode(StressSetup.self, from: try JSONEncoder().encode(s))
        #expect(back.tape)
        var old = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(StressSetup(body: "b"))) as! [String: Any]
        old.removeValue(forKey: "tape")
        #expect(!(try JSONDecoder().decode(StressSetup.self, from: try JSONSerialization.data(withJSONObject: old))).tape)
    }
}

@Suite(.serialized) struct TapeCheckRunTests {
    /// A 40 × 40 × 5 mm plate taped by its bottom face and pulled straight up by 1 kg, left on.
    @Test func aPlatePulledOffItsTapeReportsThePull() throws {
        let body = try KBody.primitive(.box(width: 40, length: 40, height: 5), on: .xy, featureID: "plate")
        let m = try body.tessellate()
        func face(_ z: Double) -> String {
            let t = (0..<m.triangleFace.count).first { t in
                (0..<3).allSatisfy { k in abs(Double(m.positions[Int(m.indices[3 * t + k]) * 3 + 2]) - z) < 1e-4 }
            }!
            return m.faceNames[Int(m.triangleFace[t])]
        }
        var setup = StressSetup(body: "plate", held: [FaceRef(body: "plate", face: face(0))],
                                pushes: [StressPush(faces: [FaceRef(body: "plate", face: face(5))], amount: 1, unit: .kilograms,
                                                    direction: .up)])
        setup.tape = true
        let o = try StressRun.run(setup, body: body, filament: "PLA Basic")
        let tape = try #require(o.parts[0].tape)
        print("VERIFY taped plate: average \(tape.averagePull * 1000) kPa, peak \(tape.peakPull * 1000) kPa against 6.13")
        #expect(abs(tape.averagePull - 9.80665 / 1600) < 0.02 * 9.80665 / 1600)
        #expect(tape.margin(longTerm: true) < 1, "a kilo hanging on 16 cm² of VHB is too much")
        // The plate itself is strong enough, so the result was green all the same.
        let answer = StressPanel.answer(o, longTerm: true, tape: true)
        #expect(o.margin(longTerm: true) > StressPanel.comfortable)
        #expect(answer.tone == .bad && answer.verdict == "The tape lets go", "\(answer)")
        #expect(answer.value == StressPanel.times(tape.margin(longTerm: true)) + "×", "the tape's number, not the part's")
        // "Strong enough for this weight" right under "The tape may let go" said two things at once.
        #expect(!answer.advice.contains("Strong enough") && answer.advice.contains("tape"))
        #expect(StressPanel.answer(o, longTerm: true, tape: false).tone == .good, "screwed on it is fine")
        #expect(StressPanel.answer(o, longTerm: false, tape: true).tone == .good, "and a short pull holds")
    }
}
