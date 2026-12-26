// After a strength test: the view goes to the weakest spot, and What Would Fix It compares changes without making them.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import CADStress
import Foundation
import Testing
import simd
@testable import Dimensions

@MainActor @Suite struct StrengthFixTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func pick(_ model: DocumentModel, _ face: String) throws -> PickID {
        PickID(body: 0, face: try #require(model.meshes.first?.mesh.faceNames.firstIndex(of: face)))
    }

    /// A post 60 mm tall, fixed at its foot and pushed sideways at its top, printed standing: its layers are pulled apart at the foot.
    private func post(infill: Double = 0.15) async throws -> DocumentModel {
        var d = CADDocument()
        d.features = [Feature(id: "b", name: "Post", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "10 mm", length: "10 mm", height: "60 mm")))]
        d.printDown = ["b": "b.bottom"]
        let model = DocumentModel(document: d)
        model.printSettings = { BambuStudioProcess(name: "Usual", layerHeight: 0.2, lineWidth: 0.42, wallLoops: 2, infill: infill) }
        try await settle(model)
        model.setWorkspace(.test)
        model.click(try pick(model, "b.bottom"), additive: false)
        model.holdSelectedFaces()
        model.click(try pick(model, "b.top"), additive: false)
        model.pushOnSelectedFaces(amount: 5, unit: .kilograms, direction: .plusX)
        model.mutate("Coarse") { $0.stressTests[0].size = .coarse; $0.stressTests[0].longTerm = false }
        model.runStressTest()
        await model.stressTask?.value
        try #require(model.stressOutcome != nil, "\(model.stressMessage ?? "")")
        return model
    }

    @Test func theViewGoesToTheWeakestSpot() async throws {
        let model = try await post()
        let o = try #require(model.stressOutcome), k = try #require(o.weakestNode)
        #expect(o.mesh.nodes[k].z < 25, "near the foot, where the bending is greatest: \(o.mesh.nodes[k])")
        #expect(abs(o.mesh.nodes[k].x) > 4, "on the side that is stretched or squeezed")
        let before = model.cameraCommand?.revision ?? 0
        model.showWeakestSpot()
        #expect((model.cameraCommand?.revision ?? 0) == before + 1)
        guard case .lookFit(let lo, let hi, _)? = model.cameraCommand?.command else { Issue.record("no view"); return }
        #expect((hi - lo).x < Float(o.diagonal), "closer than the whole part")
        model.mutate("Taller") { $0.features[0].kind = .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "10 mm", length: "10 mm", height: "70 mm")) }
        try await settle(model)
        model.showWeakestSpot()
        #expect(model.cameraCommand?.revision == before + 1, "a result out of date has no spot to show")
    }

    @Test func whatWouldFixItComparesWithoutChangingAnything() async throws {
        let model = try await post()
        let document = model.document, outcome = try #require(model.stressOutcome)
        model.tryStressFixes()
        #expect(model.stressRunning)
        await model.stressTask?.value
        #expect(!model.stressRunning)
        #expect(model.document == document, "nothing is changed by trying")
        #expect(model.stressOutcome?.margin == outcome.margin, "the result on screen stays")
        let fixes = try #require(model.activeStressFixes)
        #expect(fixes.tried.count == 4 && fixes.tried.allSatisfy { $0.margin != nil }, "\(fixes.tried)")
        #expect(fixes.tried.map { $0.margin ?? 0 } == fixes.tried.map { $0.margin ?? 0 }.sorted(by: >), "best first")
        let walls = try #require(fixes.tried.first { if case .walls = $0.kind { true } else { false } })
        #expect(walls.title == "4 walls instead of 2")
        #expect(StressFix.helps(walls.margin ?? 0, over: fixes.now), "\(walls) against \(fixes.now)")
        // Lying down its layers aren't pulled apart, but with little infill the thin top and bottom carry less: no gain is said to be one.
        let side = try #require(fixes.tried.first { if case .side = $0.kind { true } else { false } })
        #expect(!StressFix.helps(side.margin ?? 0, over: fixes.now), "\(side) against \(fixes.now)")
    }

    /// Printed solid there is only the layers' direction left, and lying down is stronger.
    @Test func usingAnotherSideKeepsItsPromise() async throws {
        let model = try await post(infill: 1)
        model.tryStressFixes()
        await model.stressTask?.value
        let fixes = try #require(model.activeStressFixes)
        #expect(!fixes.tried.contains { if case .walls = $0.kind { true } else { false } }, "more walls change nothing in a solid print")
        let side = try #require(fixes.tried.first { if case .side = $0.kind { true } else { false } })
        #expect(StressFix.helps(side.margin ?? 0, over: fixes.now), "lying down its layers run along it: \(side) against \(fixes.now)")

        // Using the side puts it down in Print, and the test is run again with it.
        model.useStressFix(side)
        await model.stressTask?.value
        #expect(model.pickedDown(of: try #require(model.bodies.first)).map { abs($0.z) < 0.01 } == true)
        let after = try #require(model.stressOutcome).margin(longTerm: false)
        #expect(abs(after - (side.margin ?? 0)) < 0.02 * after, "the margin is the one that was promised: \(after) against \(side)")
        #expect(model.activeStressFixes == nil, "the comparison was about the run before")
    }

    /// Only the foot, where it is worked hardest, printed solid: it helps, and the next run gives the margin that was promised.
    @Test func theWeakestSpotPrintedSolidKeepsItsPromise() async throws {
        let model = try await post()
        model.tryStressFixes()
        await model.stressTask?.value
        let fixes = try #require(model.activeStressFixes)
        let fix = try #require(fixes.tried.first { if case .solidSpot = $0.kind { true } else { false } })
        #expect(StressFix.helps(fix.margin ?? 0, over: fixes.now), "\(fix) against \(fixes.now)")
        model.useStressFix(fix)
        await model.stressTask?.value
        let spot = try #require(model.solidSpots.first)
        #expect(model.solidSpots.count == 1 && spot.z < 25 && spot.walls == 4, "\(spot)")
        let after = try #require(model.stressOutcome).margin(longTerm: false)
        #expect(!model.stressStale && abs(after - (fix.margin ?? 0)) < 0.02 * after, "\(after) against \(fix)")
        model.removeSolidSpot(spot)
        #expect(model.stressStale && model.document.printChoices.isEmpty)
    }

    @Test func aSideChosenInPrintMakesTheResultOutOfDate() async throws {
        let model = try await post()
        #expect(!model.stressStale)
        model.mutate("Side") { $0.printDown["b"] = "b.top" }
        #expect(model.stressStale)
    }

    @Test func theWordsSayWhetherItHelps() {
        let fix = StressFix(kind: .walls(4), title: "4 walls instead of 2", margin: 2.1)
        #expect(StressPanel.fixWords(fix, now: 1.4) == "2.1×, now 1.4×")
        #expect(StressPanel.fixWords(fix, now: 2.1).hasPrefix("No real difference"))
        #expect(StressPanel.fixWords(fix, now: 3).hasPrefix("Weaker"))
        #expect(StressPanel.fixWords(StressFix(kind: .walls(4), title: "", margin: nil), now: 3) == "Couldn't be worked out.")
    }
}
