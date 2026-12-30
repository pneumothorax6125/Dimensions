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

    @Test func thePlaceOfAWeightIsSaved() throws {
        var test = Self.setup
        test.pushes[0].spread = .spot
        test.pushes[0].at = SIMD3(100, 0, 90)
        test.pushes[0].width = 6
        #expect(try JSONDecoder().decode(StressSetup.self, from: JSONEncoder().encode(test)) == test)
    }

    /// "10 mm from the end of the arm" has to stay that when the arm gets longer, and a force can depend on where a lift stands.
    @Test func aWeightFollowsTheParameters() throws {
        func values(_ reach: Double) -> ParameterValues {
            ParameterEvaluator.evaluate([Parameter("ArmReach", "\(reach) mm"), Parameter("Load", "ArmReach / 26 mm", unit: .none)])
        }
        var doc = CADDocument()
        doc.parameters = [Parameter("ArmReach", "130 mm")]
        var test = Self.setup
        test.pushes[0].spread = .spot
        try test.pushes[0].write("ArmReach - 10 mm", to: .x, with: values(130))
        try test.pushes[0].write("7,5", to: .width, with: values(130))
        try test.pushes[0].write("Load", to: .amount, with: values(130))
        #expect(test.pushes[0].at?.x == 120)
        #expect(test.pushes[0].width == 7.5)
        #expect(test.pushes[0].says == ["x": "ArmReach - 10 mm", "amount": "Load"], "a plain number stays a number")
        #expect(try JSONDecoder().decode(StressSetup.self, from: JSONEncoder().encode(test)) == test)
        let later = try test.workedOut(values(156))
        #expect(later.pushes[0].at?.x == 146)
        #expect(abs(later.pushes[0].amount - 6) < 1e-9)
        #expect(throws: (any Error).self) { try test.pushes[0].write("Nothing + 1", to: .y, with: values(130)) }
        // In newtons it is still that many kilograms.
        test.pushes[0].say(in: .newtons)
        #expect(abs(try test.workedOut(values(156)).pushes[0].amount - 6 * 9.81) < 1e-9)
        // Another name for the parameter reaches the weight, and the weight counts as using it.
        doc.stressTests = [test]
        #expect(doc.users(ofParameter: "ArmReach") == ["Test 1"])
        try doc.renameParameter("ArmReach", to: "Reach")
        #expect(doc.stressTests[0].pushes[0].says["x"] == "Reach - 10 mm")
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
