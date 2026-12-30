// What Test must not call safe or free: a test that lost a weight or a hold, a joint that only holds if glued, a part that folds under a
// weight that stays on, and a move with places nobody looked at.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import CADStress
import Foundation
import Testing
import simd
@testable import Dimensions

@MainActor @Suite struct WrongSafeTests {
    typealias Help = StressRunTests

    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func block(_ id: String, _ name: String, u: String = "0 mm", w: String = "20 mm", l: String = "20 mm", height: String = "20 mm") -> Feature {
        Feature(id: id, name: name, .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: u, width: w, length: l, height: height, operation: .newBody)))
    }

    // MARK: a weight or a hold that is gone

    /// Two blocks side by side: the post is fixed at its foot, and each carries a weight on top.
    private func twoWeights() async throws -> DocumentModel {
        let model = DocumentModel(document: CADDocument(features: [block("post", "Post"), block("shelf", "Shelf", u: "20 mm")]))
        try await settle(model)
        model.openTest(.strength)
        func pick(_ body: Int, _ face: String) throws -> PickID {
            PickID(body: body, face: try #require(model.meshes[body].mesh.faceNames.firstIndex(of: face)))
        }
        model.click(try pick(0, "post.bottom"), additive: false)
        model.holdSelectedFaces()
        model.click(try pick(0, "post.top"), additive: false)
        model.pushOnSelectedFaces(amount: 1, unit: .kilograms, direction: .down)
        model.click(try pick(1, "shelf.top"), additive: false)
        model.pushOnSelectedFaces(amount: 3, unit: .kilograms, direction: .down)
        model.mutate("Coarse") { $0.stressTests[0].size = .coarse }
        return model
    }

    /// The shelf is deleted, and the 3 kg on it with it: the post alone holds, but that is not what was asked.
    @Test func aWeightWhoseBodyIsGoneIsNoGoodAnswer() async throws {
        let model = try await twoWeights(), id = try #require(model.activeStressTest).id
        model.runStressTest()
        await model.stressTask?.value
        // (It hangs on the post's side, which only glue does.)
        #expect(StressPanel.verdict(of: id, model) == "Only if glued", "\(model.stressMessage ?? "")")
        #expect(StrengthToolbar.statusText(model).hasPrefix("Test 1: Only if glued, safety margin"), "\(StrengthToolbar.statusText(model))")
        model.mutate("Delete Shelf") { $0.features.removeAll { $0.id == "shelf" } }
        try await settle(model)
        model.runStressTest()
        await model.stressTask?.value
        let o = try #require(model.stressOutcome, "\(model.stressMessage ?? "")")
        #expect(o.missingFaces == 1)
        #expect(StressPanel.verdict(of: id, model) == "Can't tell yet")
        let answer = StressPanel.answer(o, longTerm: true)
        #expect(answer.tone == .caution && answer.value == nil, "no number of a test that wasn't asked for: \(answer)")
        #expect(StrengthToolbar.statusText(model) == "Test 1: can't tell yet")
        // It stays, whatever is clicked.
        model.chooseStressTest(id)
        #expect(StressPanel.verdict(of: id, model) == "Can't tell yet")
        #expect(model.lostLines(try #require(model.activeStressTest), o.missing) == ["The 3 kg is left out: what it was on is gone."])
        // What is gone can't be clicked, so a button takes it out, and the rest is tested again.
        model.takeOutGoneFaces(o.missing)
        await model.stressTask?.value
        #expect(model.activeStressTest?.pushes.count == 1 && StressPanel.verdict(of: id, model) == "Comfortable", "\(model.stressMessage ?? "")")
    }

    /// With nothing left that pushes, the reason it can't run names what is gone.
    @Test func aTestThatLostItsOnlyWeightSaysSo() async throws {
        let model = try await twoWeights(), id = try #require(model.activeStressTest).id
        model.mutate("Only the shelf's") { $0.stressTests[0].pushes.remove(at: 0) }
        model.mutate("Delete Shelf") { $0.features.removeAll { $0.id == "shelf" } }
        try await settle(model)
        model.runStressTest()
        await model.stressTask?.value
        model.chooseStressTest(id)
        #expect(StressPanel.verdict(of: id, model) == "Couldn't be tested")
        #expect(model.stressFailure(id)?.hasPrefix("The 3 kg is left out: what it was on is gone.") == true, "\(model.stressFailure(id) ?? "nil")")
    }

    /// The same when only the face is gone, for a weight and for a hold.
    @Test func aFaceThatIsGoneIsNoGoodAnswer() throws {
        let (body, held, pushed) = try Help.bar(100, 10, 10)
        for hold in [true, false] {
            var setup = Help.setup(held, pushed, kg: 0.1)
            if hold { setup.held.append(FaceRef(body: "bar", face: "bar.gone")) }
            else { setup.pushes.append(StressPush(faces: [FaceRef(body: "bar", face: "bar.gone")], amount: 5, unit: .kilograms, direction: .down)) }
            let o = try StressRun.run(setup, body: body, filament: nil)
            #expect(o.missingFaces == 1)
            #expect(StressPanel.answer(o, longTerm: false).verdict == "Can't tell yet", "\(StressPanel.answer(o, longTerm: false))")
        }
    }

    // MARK: a joint that only holds if glued

    @Test(arguments: [(StressPush.Direction.up, "Only if glued", PanelTone.caution), (.down, "Comfortable", .good)])
    func aJointPulledApartIsNoGoodAnswer(_ way: StressPush.Direction, _ verdict: String, _ tone: PanelTone) throws {
        let lower = try Help.block("lower", SIMD3(20, 20, 20), at: .zero), upper = try Help.block("upper", SIMD3(20, 20, 10), at: SIMD3(0, 0, 20))
        let setup = StressSetup(body: "lower", held: [try Help.face(lower) { $0.z < 1e-4 }],
                                pushes: [StressPush(faces: [try Help.face(upper) { $0.z > 30 - 1e-4 }], amount: 1, unit: .kilograms, direction: way)])
        let answer = StressPanel.answer(try StressRun.run(setup, bodies: [(lower, nil), (upper, nil)]), longTerm: false)
        #expect(answer.verdict == verdict && answer.tone == tone, "\(answer)")
    }

    // MARK: folding under a weight that stays on

    /// A strip 60 × 10 × 2 folds at 11.79 N. Under a weight that stays on, folding is cut to 0.3 of that: 30 times the load is 9 times.
    @Test func foldingFarOffIsStillCounted() throws {
        let (body, held, pushed) = try Help.bar(60, 10, 2)
        func run(_ newtons: Double) throws -> StressOutcome {
            var setup = Help.setup(held, pushed, kg: 1)
            setup.pushes = [StressPush(faces: setup.pushes[0].faces, amount: newtons, unit: .newtons, direction: .minusX)]
            return try StressRun.run(setup, body: body, filament: "PLA Basic")
        }
        let folds = try #require(try run(11.79 / 30).folds)
        #expect(abs(folds - 30) < 0.04 * 30, "\(folds)")
        // The margin of a part that bending works to 3.2 times, on either side of where folding used to be forgotten.
        func margin(_ times: Double) throws -> Double {
            var o = try run(11.79 / times)
            o.parts[0].margin = 3.2 / o.material.heldFraction
            o.parts[0].layerMargin = .infinity
            return o.margin(longTerm: true)
        }
        let near = try margin(19), far = try margin(22)
        #expect(far > near && far < 1.1 * near, "no jump: \(near) and \(far)")
        #expect(StressPanel.verdict(far) == "Tight")
        // And where it stops being told, nothing jumps either.
        let last = try margin(560), none = try margin(680)
        #expect(abs(last / none - 1) < 0.03, "\(last) and \(none)")
        // A number that folding made smaller says so under Details.
        var o = try run(11.79 / 50)
        o.parts[0].margin = 3.2 / o.material.heldFraction
        o.parts[0].layerMargin = .infinity
        #expect(StressPanel.foldingLine(o, longTerm: true) != nil)
    }

    /// Slim parts under a joint: 15 times the load is 4.5 times once the weight stays on, near enough to warn of.
    @Test func aSlimPartUnderAJointIsWarnedOfByWhatItKeeps() throws {
        let (body, held, pushed) = try Help.bar(100, 10, 10)
        var o = try StressRun.run(Help.setup(held, pushed, kg: 1), body: body, filament: "PLA Basic")
        o.folds = nil
        o.foldingTold = false
        o.parts[0].margin = 12
        o.parts[0].layerMargin = .infinity
        o.foldsPerhaps = 15
        #expect(o.mayFoldUntold(longTerm: true) && StressPanel.answer(o, longTerm: true).verdict == "Can't tell yet")
        #expect(!o.mayFoldUntold(longTerm: false), "for a short push it is far off")
        o.foldsPerhaps = 60
        #expect(!o.mayFoldUntold(longTerm: true))
    }

    // MARK: a move with places nobody looked at

    /// Two 1 mm plates, 20 mm from one position to the next: halved three times that is 2.5 mm, and they pass each other in 2.
    private func plates(at height: String) -> CADDocument {
        var d = CADDocument()
        d.parameters = [Parameter("Up", "0 mm")]
        d.features = [block("a", "Slider", height: "1 mm"), block("b", "Plate", height: "1 mm"),
                      Feature(id: "m", name: "Move1", .move(MoveFeature(bodies: ["b"], dz: height))),
                      Feature(id: "p", name: "Move2", .move(MoveFeature(bodies: ["a"], dz: "Up")))]
        return d
    }

    @Test func aPlaceNobodyLookedAtIsNotFree() throws {
        let o = try MotionCheck.run(plates(at: "101.25 mm"), parameter: "Up", from: "0", to: "400", steps: 20, pairs: [])
        #expect(!o.clashes, "it isn't seen at this many positions")
        #expect(!MotionCheck.isClear(o) && MotionCheck.answer(o).words == "Partly checked", "\(MotionCheck.verdict(o))")
        #expect(MotionCheck.verdict(o).contains("couldn't be checked"))
        #expect(MotionCheck.problemLine(o)?.contains("more positions") == true, "\(MotionCheck.problemLine(o) ?? "nil")")
        // More positions tell.
        #expect(try MotionCheck.run(plates(at: "101.25 mm"), parameter: "Up", from: "0", to: "400", steps: 40, pairs: []).clashes)
    }

    /// A small slider along a wall whose distance has to be looked at twice at every position: it runs out of looks before the end.
    @Test func runningOutOfLooksIsSaid() throws {
        var d = CADDocument()
        d.parameters = [Parameter("Along", "0 mm")]
        d.features = [block("s", "Slider", w: "5 mm", l: "5 mm", height: "5 mm"), block("w", "Wall", u: "200 mm", w: "500 mm", l: "5 mm", height: "5 mm"),
                      Feature(id: "m", name: "Move1", .move(MoveFeature(bodies: ["w"], dy: "5.5 mm"))),
                      Feature(id: "p", name: "Move2", .move(MoveFeature(bodies: ["s"], dx: "Along")))]
        func check(_ steps: Int) throws -> MotionOutcome { try MotionCheck.run(d, parameter: "Along", from: "0", to: "400", steps: steps, pairs: []) }
        #expect(!MotionCheck.isClear(try check(20)))
        #expect(MotionCheck.isClear(try check(50)), "with more positions it is told")
    }

    /// Something that goes a whole turn from one position to the next looks the same at all of them.
    @Test func aWholeTurnAStepIsNotFree() throws {
        var d = CADDocument()
        d.parameters = [Parameter("Turn", "0 deg", unit: .angle)]
        d.features = [block("arm", "Arm", u: "20 mm", w: "40 mm", l: "4 mm", height: "5 mm"), block("post", "Post", w: "4 mm", l: "4 mm", height: "5 mm"),
                      Feature(id: "to", name: "Move1", .move(MoveFeature(bodies: ["post"], dy: "30 mm"))),
                      Feature(id: "swing", name: "Swing", .move(MoveFeature(bodies: ["arm"], rz: "Turn", rotating: true, pivot: ["0 mm", "0 mm", "0 mm"])))]
        let o = try MotionCheck.run(d, parameter: "Turn", from: "0", to: "720", steps: 2, pairs: [])
        #expect(o.moved == ["arm"] && !MotionCheck.isClear(o), "\(MotionCheck.verdict(o))")
    }
}
