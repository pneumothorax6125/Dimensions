// What the strength test must not get wrong: a part on the desk is not glued to it, and a stack pressed together is not pulled
// apart just because it is printed with infill.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import CADStress
import Foundation
import Testing
import simd
@testable import Dimensions

@MainActor @Suite struct StrengthHonestyTests {
    private func open(_ features: [Feature]) async throws -> DocumentModel {
        var d = CADDocument()
        d.features = features
        let model = DocumentModel(document: d)
        model.printSettings = { BambuStudioProcess(name: "Solid", layerHeight: 0.2, lineWidth: 0.42, infill: 1) }
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        model.setWorkspace(.test)
        return model
    }

    private func block(_ id: String, u: String = "0 mm", _ w: String, _ l: String, _ h: String, _ op: BodyOperation = .newBody) -> Feature {
        Feature(id: id, name: id, .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: u, width: w, length: l, height: h, operation: op)))
    }

    /// The flat face of the first body all of whose points are at z.
    private func face(_ model: DocumentModel, z: Float) -> PickID {
        let m = model.meshes[0].mesh
        let t = (0..<m.triangleFace.count).first { t in (0..<3).allSatisfy { k in abs(m.positions[Int(m.indices[3 * t + k]) * 3 + 2] - z) < 1e-3 } }!
        return PickID(body: 0, face: Int(m.triangleFace[t]))
    }

    private func run(_ model: DocumentModel) async {
        model.mutate("Coarse") { $0.stressTests[0].size = .coarse }
        model.runStressTest()
        await model.stressTask?.value
    }

    /// A stand whose arm reaches far past its foot falls over: said instead of a margin.
    @Test func aLoadPastTheFootTipsItOver() async throws {
        let arm = try await open([block("a", "100 mm", "20 mm", "60 mm"), block("c", u: "12.5 mm", "75 mm", "30 mm", "50 mm", .cut)])
        arm.click(face(arm, z: 60), additive: false)
        arm.pushOnSelectedFaces(amount: 2, unit: .kilograms, direction: .down)
        #expect(!arm.deskFaces(for: try #require(arm.activeStressTest)).isEmpty)
        await run(arm)
        #expect(arm.stressOutcome == nil)
        #expect(arm.stressMessage?.contains("tip over") == true, "\(arm.stressMessage ?? "no message")")
    }

    /// Why a test couldn't run stayed on screen after its cause was gone: undone, or changed in the design.
    @Test func aFailureGoesWithItsCause() async throws {
        let pair = try await open([block("a", "20 mm", "20 mm", "20 mm"), block("c", u: "20 mm", "20 mm", "20 mm", "20 mm")])
        pair.click(face(pair, z: 0), additive: false)
        pair.holdSelectedFaces()
        pair.click(PickID(body: 1, face: try #require(pair.meshes[1].mesh.faceNames.firstIndex(of: "c.top"))), additive: false)
        pair.pushOnSelectedFaces(amount: 1, unit: .kilograms, direction: .down)
        let id = try #require(pair.activeStressTest).id
        pair.changeStressTest(id, "Coarse") { $0.size = .coarse }
        func failsApart() async {
            pair.changeStressTest(id, "Keep Bodies Apart") { $0.glueTouching = false }
            pair.runStressTest()
            await pair.stressTask?.value
            #expect(StressPanel.verdict(of: id, pair) == "Couldn't be tested")
        }
        await failsApart()
        pair.renameStressTest(id, to: "Shelf")
        #expect(StressPanel.verdict(of: id, pair) == "Couldn't be tested", "a new name changes nothing")
        // As Undo leaves it: the document is back, and nobody told the test.
        pair.mutate("Undone") { $0.stressTests[0].glueTouching = true }
        #expect(StressPanel.verdict(of: id, pair) == "Not run yet", "joined again")
        #expect(pair.stressNote == nil, "nor does the reason come back below")
        pair.runStressTest()
        await pair.stressTask?.value
        #expect(pair.stressOutcomes[id] != nil && !pair.stressStale(id), "\(pair.stressMessage ?? "")")
        pair.renameStressTest(id, to: "Shelf 2")
        #expect(!pair.stressStale(id), "a new name changes no result either")

        await failsApart()
        pair.mutate("Taller") { d in
            guard case .primitive(var p) = d.features[1].kind else { return }
            p.height = "30 mm"
            d.features[1].kind = .primitive(p)
        }
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where pair.isRegenerating { try await Task.sleep(for: .milliseconds(5)) }
        #expect(StressPanel.verdict(of: id, pair) == "Not run yet", "another part")
    }

    /// A stand whose own weight tips it, pushed lightly right over its foot, with its own weight not ticked: it falls all the same.
    @Test func aStandThatFallsByItselfTipsOver() async throws {
        let arm = try await open([block("a", "100 mm", "20 mm", "60 mm"), block("c", u: "12.5 mm", "75 mm", "30 mm", "50 mm", .cut),
                                  block("s", u: "-40 mm", "10 mm", "20 mm", "65 mm", .join)])
        arm.click(face(arm, z: 65), additive: false)
        arm.pushOnSelectedFaces(amount: 0.001, unit: .kilograms, direction: .down)
        arm.mutate("No own weight") { $0.stressTests[0].ownWeight = false }
        await run(arm)
        #expect(arm.stressOutcome == nil && arm.stressMessage?.contains("tip over") == true, "\(arm.stressMessage ?? "no message")")
    }

    /// Two bodies side by side each stand on their own feet: one pushed over is not kept up by the other's.
    @Test func eachBodyStandsOnItsOwnFeet() throws {
        let post = try StressRunTests.block("post", SIMD3(10, 10, 60), at: .zero), slab = try StressRunTests.block("slab", SIMD3(60, 60, 10), at: SIMD3(100, 0, 0))
        var setup = StressSetup(body: "post", held: [try StressRunTests.face(post) { $0.z < 1e-4 }, try StressRunTests.face(slab) { $0.z < 1e-4 }], pushes: [
            StressPush(faces: [try StressRunTests.face(post) { $0.x < -5 + 1e-4 }], amount: 5, unit: .newtons, direction: .intoFace),
            StressPush(faces: [try StressRunTests.face(post) { $0.z > 60 - 1e-4 }], amount: 5, unit: .newtons, direction: .down),
            StressPush(faces: [try StressRunTests.face(slab) { $0.z > 10 - 1e-4 }], amount: 50, unit: .newtons, direction: .down)])
        setup.size = .coarse
        #expect(throws: StressError.tipsOver) { try StressRun.run(setup, bodies: [(post, nil), (slab, nil)], onDesk: true) }
    }

    /// A weight over the very edge of the foot: it stands, but only just, and that is said; in the middle nothing is.
    @Test func aLoadAtTheEdgeOfTheFootOnlyJustStands() throws {
        for (x, just) in [(19.0, true), (0.0, false)] {
            let base = try StressRunTests.block("base", SIMD3(40, 20, 10), at: .zero), peg = try StressRunTests.block("peg", SIMD3(1, 10, 5), at: SIMD3(x, 0, 10))
            var setup = StressSetup(body: "base", held: [try StressRunTests.face(base) { $0.z < 1e-4 }], pushes: [
                StressPush(faces: [try StressRunTests.face(peg) { $0.z > 15 - 1e-4 }], amount: 200, unit: .newtons, direction: .down)])
            setup.size = .coarse
            let o = try StressRun.run(setup, bodies: [(base, nil), (peg, nil)], onDesk: true)
            #expect((StressPanel.onlyJustStandsLine(o) != nil) == just, "\(x): \(o.deskRoom ?? -1)")
        }
    }

    /// Pulled up harder than it weighs, nothing keeps it on the desk; by less than that, it stays.
    @Test func pulledUpItLiftsOff() async throws {
        let model = try await open([block("a", "20 mm", "20 mm", "20 mm")])
        model.click(face(model, z: 20), additive: false)
        model.pushOnSelectedFaces(amount: 1, unit: .kilograms, direction: .up)
        await run(model)
        #expect(model.stressOutcome == nil)
        #expect(model.stressMessage?.contains("lift") == true, "\(model.stressMessage ?? "no message")")
        model.mutate("Light") { $0.stressTests[0].pushes[0].amount = 0.001 }
        await run(model)
        #expect(model.stressOutcome != nil, "\(model.stressMessage ?? "")")
    }

    /// A desk only pushes up: a bridge's feet turn and slide a little, so its middle bends more than with the feet glued down.
    @Test func feetOnTheDeskAreNotGluedDown() async throws {
        let bridge = [block("a", "110 mm", "20 mm", "46 mm"), block("c", "98 mm", "30 mm", "40 mm", .cut)]
        var bends: [Double] = []
        for glued in [false, true] {
            let model = try await open(bridge)
            model.click(face(model, z: 46), additive: false)
            model.pushOnSelectedFaces(amount: 2, unit: .kilograms, direction: .down)
            if glued {
                let feet = model.deskFaces(for: try #require(model.activeStressTest))
                model.mutate("Glue") { $0.stressTests[0].held = feet }
            }
            await run(model)
            let o = try #require(model.stressOutcome, "\(model.stressMessage ?? "")")
            #expect(abs(o.result.reaction.z - 19.62) < 0.05, "\(o.result.reaction)")
            bends.append(o.result.maxDisplacement)
        }
        print("DESK bridge: standing \(bends[0]) mm, glued \(bends[1]) mm")
        #expect(bends[0] > 1.4 * bends[1], "\(bends)")
    }

    /// Printed with infill and pressed together evenly, a stack is not pulled apart anywhere, however fine the mesh.
    @Test(arguments: [MeshSizeChoice.coarse, .normal]) func aSqueezedStackWithInfillIsNotPulledApart(size: MeshSizeChoice) throws {
        let lower = try StressRunTests.block("lower", SIMD3(40, 40, 20), at: .zero)
        let upper = try StressRunTests.block("upper", SIMD3(40, 40, 20), at: SIMD3(0, 0, 20))
        func pulled(_ direction: StressPush.Direction) throws -> [(a: String, b: String, newtons: Double)] {
            var setup = StressSetup(body: "lower", held: [try StressRunTests.face(lower) { $0.z < 1e-4 }],
                                    pushes: [StressPush(faces: [try StressRunTests.face(upper) { $0.z > 40 - 1e-4 }], amount: 20,
                                                        unit: .newtons, direction: direction)])
            setup.size = size
            return try StressRun.run(setup, bodies: [(lower, nil), (upper, nil)],
                                     fill: PrintFill(wallLoops: 2, lineWidth: 0.42, top: 1, bottom: 0.6, infill: 0.15)).pulledApart
        }
        let squeezed = try pulled(.down)
        #expect(squeezed.isEmpty, "\(squeezed)")
        let lifted = try #require(try pulled(.up).first)
        #expect(abs(lifted.newtons - 20) < 1, "the whole pull and no more: \(lifted.newtons)")
    }
}
