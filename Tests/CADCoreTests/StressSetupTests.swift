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

    @Test func severalTestsAreSavedWithTheDocument() throws {
        var doc = CADDocument()
        var second = Self.setup
        second.id = "sideways"
        second.name = "Pushed sideways"
        second.pushes[0].direction = .plusY
        doc.stressTests = [Self.setup, second]
        let back = try JSONDecoder().decode(CADDocument.self, from: JSONEncoder().encode(doc))
        #expect(back.stressTests == [Self.setup, second])
        #expect(back.stressTests.map(\.name) == ["Test 1", "Pushed sideways"])
    }

    /// A file saved before tests took several bodies: every weight spread evenly, and touching bodies glued (it had one).
    @Test func anOlderTestReadsWithTheDefaults() throws {
        let old = #"{"id":"t","name":"Test 1","body":"box","held":[],"pushes":[{"faces":[],"amount":2,"unit":"kilograms","direction":"down"}],"size":"normal"}"#
        let test = try JSONDecoder().decode(StressSetup.self, from: Data(old.utf8))
        #expect(test.pushes[0].spread == .even)
        #expect(test.glueTouching)
        #expect(test.longTerm, "most saved parts are hooks and stands: the weight stays on")
    }

    @Test func whetherTheWeightStaysOnIsSaved() throws {
        var test = Self.setup
        test.longTerm = false
        #expect(try JSONDecoder().decode(StressSetup.self, from: JSONEncoder().encode(test)).longTerm == false)
        test.longTerm = true
        #expect(try JSONDecoder().decode(StressSetup.self, from: JSONEncoder().encode(test)).longTerm)
    }

    @Test func aTestNamesTheBodiesItsFacesAreOn() {
        let test = StressSetup(body: "a", held: [FaceRef(body: "a", face: "a.bottom"), FaceRef(body: "b", face: "b.bottom")],
                               pushes: [StressPush(faces: [FaceRef(body: "c", face: "c.top"), FaceRef(body: "a", face: "a.top")],
                                                   amount: 1, unit: .kilograms, direction: .down, spread: .stiff)])
        #expect(test.bodies == ["a", "b", "c"])
    }

    @Test func aDocumentWithoutTestsWritesNoKey() throws {
        let json = String(decoding: try JSONEncoder().encode(CADDocument()), as: UTF8.self)
        #expect(!json.contains("stressTests"))
        let back = try JSONDecoder().decode(CADDocument.self, from: JSONEncoder().encode(CADDocument()))
        #expect(back.stressTests.isEmpty)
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

    /// A ring of eight equal facets, all facing its middle, sums to nothing; half of one (a channel) and a flat face don't.
    @Test func aFaceAllTheWayRoundIsToldApart() {
        let ring = (0..<8).map { k in SIMD3(cos(Double(k) * .pi / 4), sin(Double(k) * .pi / 4), 0) }
        let half = Array(ring[0...4])
        func sum(_ n: [SIMD3<Double>]) -> SIMD3<Double> { n.reduce(.zero, +) }
        #expect(StressPush.goesAllRound(inward: sum(ring) + SIMD3(0, 0, 0.01), normals: 8))
        #expect(!StressPush.goesAllRound(inward: sum(half), normals: 5))
        #expect(!StressPush.goesAllRound(inward: SIMD3(0, 0, 4), normals: 4))
    }

    @Test func changingTheSetupNeedsNoRebuild() {
        var a = CADDocument(), b = CADDocument()
        b.stressTests = [Self.setup]
        #expect(a.ignoringPresentation == b.ignoringPresentation)
        a.stressTests = []
    }
}
