// A stress test's setup is saved with the document, and its weights become forces the way a person means them.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
import simd
@testable import CADCore

@Suite struct StressSetupTests {
    static let setup = StressSetup(body: "box", held: [FaceRef(body: "box", face: "box.left")],
                                   pushes: [StressPush(faces: [FaceRef(body: "box", face: "box.right")], amount: 2, unit: .kilograms,
                                                       direction: .down)], size: .fine)

    @Test func aSetupIsSavedWithTheDocument() throws {
        var doc = CADDocument()
        doc.stress = Self.setup
        let back = try JSONDecoder().decode(CADDocument.self, from: JSONEncoder().encode(doc))
        #expect(back.stress == Self.setup)
    }

    @Test func aDocumentWithoutOneReadsAsNone() throws {
        let back = try JSONDecoder().decode(CADDocument.self, from: JSONEncoder().encode(CADDocument()))
        #expect(back.stress == nil)
    }

    @Test func aKilogramDownOnASlopeIsStraightDown() {
        // A 45° face: its inward normal leans; the weight still hangs straight down.
        let push = StressPush(faces: [], amount: 2, unit: .kilograms, direction: .down)
        let f = push.force(inward: simd_normalize(SIMD3(1, 0, -1)))
        #expect(simd_distance(f, SIMD3(0, 0, -19.62)) < 1e-9)
    }

    @Test func intoTheFaceFollowsTheFace() {
        let push = StressPush(faces: [], amount: 10, unit: .newtons, direction: .intoFace)
        #expect(simd_distance(push.force(inward: SIMD3(0, 2, 0)), SIMD3(0, 10, 0)) < 1e-12)
    }

    @Test func changingTheSetupNeedsNoRebuild() {
        var a = CADDocument(), b = CADDocument()
        b.stress = Self.setup
        #expect(a.ignoringPresentation == b.ignoringPresentation)
        a.stress = nil
    }
}
