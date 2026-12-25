// What the Bolt Fit Test found, as it is used: new holes and bolts take it, what is in the part already doesn't, and it can be taken back.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@Suite(.serialized) @MainActor struct BoltFitUseTests {
    private let face = FaceRef(body: "b", face: "b.top")

    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func open(_ more: [Feature] = []) async throws -> DocumentModel {
        var d = CADDocument()
        d.features = [Feature(id: "b", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "40 mm", length: "40 mm", height: "10 mm")))] + more
        let model = DocumentModel(document: d)
        try await settle(model)
        return model
    }

    private func found(_ results: BoltTestResult...) -> String {
        var all = BoltTestResults()
        for r in results { all[r.size] = r }
        return all.rawValue
    }

    private var m3: BoltTestResult { BoltTestResult(size: "M3", bites: 2.7, slides: 3.6, pressPocket: 5.7, slipPocket: 6.1) }

    @Test func aNewBoltTakesWhatWasFoundAndAnOldOneStays() async throws {
        try await withOwnPrinterSettings { settings in
            let model = try await open()
            #expect(model.faceBolt(face, u: "0 mm", v: "0 mm") == BoltFeature(face: face), "no result: as it always was")
            model.add(Feature(id: "old", name: "Bolt1", .bolt(model.faceBolt(face, u: "10 mm", v: "10 mm"))))
            try await settle(model)
            let before = try #require(model.result?.body("b")).volume

            settings.set(found(m3), forKey: Preferences.boltTests)
            model.regenerate()
            try await settle(model)
            #expect(model.result?.body("b")?.volume == before, "a rebuild doesn't look at the settings")
            let new = model.faceBolt(face, u: "30 mm", v: "30 mm")
            #expect(new.tuned == BoltTuning(clearance: 3.6, pilot: 2.7, insert: 4.1, pressGap: 0.1) && new.slipGap == "0.3 mm")
            #expect(new.tunedWords == "hole 3.6 mm")
            model.add(Feature(id: "new", name: "Bolt2", .bolt(new)))
            try await settle(model)
            #expect(abs(before - (try #require(model.result?.body("b")).volume) - 10 * .pi * 1.8 * 1.8) < 0.01, "a 3.6 mm hole")

            // Saved and opened where nothing was tested, it is the same part.
            settings.removeObject(forKey: Preferences.boltTests)
            let copy = DocumentModel(document: try CADDocument.decode(try model.document.encoded()))
            try await settle(copy)
            #expect(copy.result?.body("b")?.volume == model.result?.body("b")?.volume)
        }
    }

    @Test func anotherSizeTakesItsOwnResultAndATypedGapStays() async throws {
        try await withOwnPrinterSettings { settings in
            settings.set(0.25, forKey: Preferences.fitClearance)
            settings.set(found(m3, BoltTestResult(size: "M4", slides: 4.6)), forKey: Preferences.boltTests)
            var bolt = BoltFeature(face: face)
            bolt.useTestedSizes()
            let m4 = try #require(BoltSize.named("M4")), m5 = try #require(BoltSize.named("M5"))
            bolt.changeSize(m4)
            #expect(bolt.tuned == BoltTuning(clearance: 4.6) && bolt.slipGap == "0.25 mm")
            bolt.changeSize(m5)
            #expect(bolt.tuned == nil && bolt.slipGap == "0.25 mm", "M5 was not tested")
            bolt.slipGap = "0.4 mm"
            bolt.changeSize(try #require(BoltSize.named("M3")))
            #expect(bolt.tuned == m3.tuning && bolt.slipGap == "0.4 mm")
            bolt.useStandardSizes()
            #expect(bolt == BoltFeature(face: face, slipGap: "0.25 mm"))
        }
    }

    @Test func theHoleToolAndTheAssistantUseIt() async throws {
        try await withOwnPrinterSettings { settings in
            #expect(Preferences.holePresets == HolePreset.all && CADService.printingInfo.testedBoltHoles == nil)
            settings.set(found(m3), forKey: Preferences.boltTests)
            #expect(Preferences.holePresets.first { $0.id == "m3-clearance" }?.diameter == "3.6 mm")
            let hole = try #require(try AIOperationParser.parse(tool: "create_hole", arguments: ["document_id": "d", "face": "face:b/b.top", "preset": "m3-insert"]) as? CreateHoleOperation)
            #expect(hole.diameter == "4.1 mm" && hole.screw == "M3")
            #expect(CADService.printingInfo.testedBoltHoles == [TestedBoltHoles(size: "M3", clearance: 3.6, intoPlastic: 2.7, insert: 4.1)])
            settings.set("not json", forKey: Preferences.boltTests)
            #expect(Preferences.holePresets == HolePreset.all, "damaged settings are no result")
        }
    }

    /// Ø3.6 is an M2.5 insert's hole, and nearly an M4's to cut into: the hole says which screw it was picked for.
    @Test func addBoltPutsAnM3InATestedM3Hole() async throws {
        try await withOwnPrinterSettings { settings in
            settings.set(found(m3), forKey: Preferences.boltTests)
            var hole = HoleFeature(face: face, u: "20 mm", v: "20 mm")
            try #require(Preferences.holePresets.first { $0.id == "m3-clearance" }).apply(to: &hole)
            let model = try await open([Feature(id: "h", name: "Hole1", .hole(hole))])
            model.run(.bolt)
            model.clickRay = (SIMD3(0, 0, 100), SIMD3(0, 0, -1))
            #expect(model.placeBolt(nil))
            try await settle(model)
            guard case .bolt(let bolt)? = model.document.features.last?.kind else { Issue.record("no bolt"); return }
            #expect(bolt.size == "M3" && bolt.inHole && bolt.tuned == m3.tuning)
            #expect(await model.boltFits().allSatisfy(\.issues.isEmpty))
        }
    }

    @Test func thePanelSaysWhichSizeIsInUse() throws {
        let size = try #require(BoltSize.named("M3")), rows = BoltFitPanel.rows(size, fit: 0.2)
        #expect(rows.map { $0.inUse(nil) } == ["2.6 mm, the standard size", "3.4 mm, the standard size", "5.6 mm, the standard size", "5.9 mm, the standard size"])
        #expect(rows[1].inUse(m3) == "3.6 mm, from your test (standard: 3.4 mm)")
        #expect(rows.allSatisfy { row in row.steps.contains { abs($0 - row.standard) < 1e-9 } })
    }

    @Test func thePaletteOpensTheTests() async throws {
        let model = try await open()
        var opened: [CADDocument] = []
        let items = model.paletteItems { opened.append($0) }
        #expect(items.filter { $0.title.contains("Fit Test") }.count == 1 + BoltSize.all.count)
        try #require(items.first { $0.title == "New Bolt Fit Test M4" }).perform()
        #expect(opened.map(\.bodyNames) == [["board": "M4 bolt fit test"]])
        #expect(!model.paletteItems().contains { $0.title.contains("Fit Test") })
    }

    @Test func theBoardLiesFlatAndPrintsWithoutSupports() async throws {
        let model = DocumentModel(document: .boltFitTest(try #require(BoltSize.named("M3"))))
        try await settle(model)
        let scene = try #require(model.printScene)
        #expect(abs(try #require(scene.flat.first).size.z - 4) < 0.01)
        let found = model.printFindings()
        #expect(!found.contains { ["OVERHANG", "TOO_BIG", "FEATURE_ERROR", "INVALID_BODY"].contains($0.code) }, "\(found)")
    }
}
