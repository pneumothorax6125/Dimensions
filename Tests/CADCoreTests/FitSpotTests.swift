// The answers about test pieces: the gap that comes next, what is remembered for a filament, and how both are kept.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import CADCore

@Suite struct FitSpotTests {
    private func t(_ gap: Double?, _ answer: FitAnswer, _ filament: String = "PLA") -> FitTry { FitTry(gap: gap, filament: filament, answer: answer) }

    @Test func anAnswerMovesTheGapOneStep() {
        #expect(FitTry.next(after: [t(0.2, .tooTight)]) == 0.25)
        #expect(FitTry.next(after: [t(0.2, .loose)]) == 0.15)
        #expect(FitTry.next(after: [t(0.2, .good)]) == nil && FitTry.next(after: []) == nil && FitTry.next(after: [t(nil, .loose)]) == nil)
        #expect(FitTry.next(after: [t(0.03, .loose)]) == 0, "not into each other")
    }

    /// 0.2 too tight and 0.25 loose must not send the user back to 0.2.
    @Test func itNeverGoesBackAndForth() {
        #expect(FitTry.next(after: [t(0.2, .tooTight), t(0.25, .loose)]) == 0.225)
        #expect(FitTry.next(after: [t(0.2, .tooTight), t(0.25, .loose), t(0.225, .tooTight)]) == 0.238)
        #expect(FitTry.next(after: [t(0.2, .tooTight, "PETG HF"), t(0.25, .loose)]) == 0.2, "another filament says nothing about this one")
    }

    @Test func anAnswerSaidAgainTakesThePlaceOfTheFirst() {
        var spot = FitSpot(face: FaceRef(body: "a", face: "f"))
        spot.say(.good)
        #expect(spot.tries.isEmpty, "nothing was printed yet")
        spot.piece = .init(gap: 0.2, filament: "PLA")
        spot.say(.good); spot.say(.tooTight)
        #expect(spot.tries == [t(0.2, .tooTight)] && spot.answer == .tooTight)
        spot.piece = .init(gap: 0.25, filament: "PLA")
        #expect(spot.answer == nil)
        spot.say(.good)
        #expect(spot.tries.count == 2)
    }

    @Test func aFilamentKeepsTheClearanceItNeeds() {
        var fits = FilamentFits()
        fits.learn(t(0.2, .tooTight), next: 0.25)
        fits.learn(t(0.3, .good, "PETG HF"), next: nil)
        #expect(fits["PLA"]?.clearance == 0.25 && fits["PETG HF"]?.clearance == 0.3 && fits["ABS"] == nil)
        fits.learn(t(0.25, .good), next: nil)
        fits.learn(t(0.15, .tooTight), next: 0.2)
        #expect(fits["PLA"] == FilamentFit(filament: "PLA", clearance: 0.25, tried: 0.25, answer: .good), "that agrees with what was good")
        fits.learn(t(0.25, .tooTight), next: 0.3)
        #expect(fits["PLA"]?.clearance == 0.3, "that doesn't")
        // A press fit, and a wide gap, say nothing about sliding.
        fits.learn(t(0, .good), next: nil); fits.learn(t(1, .good), next: nil); fits.learn(t(nil, .good), next: nil)
        #expect(fits["PLA"]?.clearance == 0.3)

        let read = FilamentFits(rawValue: fits.rawValue)
        #expect(read == fits)
        fits.forget("PLA")
        #expect(fits.found.map(\.filament) == ["PETG HF"])
        #expect(FilamentFits(rawValue: "not json") == nil)
        #expect(FilamentFits(rawValue: #"[{"filament":"PLA","clearance":40,"tried":0.2,"answer":"good"}]"#)?.isEmpty == true, "damage is no result")
    }

    @Test func spotsAreSavedAndOldFilesStayAsTheyWere() throws {
        var doc = CADDocument.fitTest()
        let old = try doc.encoded()
        #expect(!String(decoding: old, as: UTF8.self).contains("fitSpots"))
        #expect(try CADDocument.decode(old).fitSpots.isEmpty)
        var spot = FitSpot(face: FaceRef(body: "plate", face: "f"), at: SIMD3(0.1, 0.2, 0.3))
        spot.piece = .init(gap: 0.2, filament: "PLA")
        spot.say(.loose)
        doc.fitSpots = [spot]
        #expect(try CADDocument.decode(try doc.encoded()).fitSpots == [spot])
        #expect(doc.ignoringPresentation == (try CADDocument.decode(old)).ignoringPresentation, "nothing to rebuild")
    }
}
