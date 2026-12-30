// A body marked For Reference Only stands for a real thing: every workspace leaves it out of what gets made and worked out.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import CADKernel
import Foundation
import Testing
@testable import Dimensions

@Suite(.serialized) @MainActor struct ReferencePartTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil || model.moldBuilding || model.splitBuilding { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// A pencil, made first, and the stand beside it; the pencil is marked unless `marked` is false.
    private func desk(marked: Bool = true) async throws -> DocumentModel {
        func box(_ id: String, at u: String) -> Feature {
            Feature(id: id, name: id, .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: u, width: "20 mm", length: "20 mm", height: "20 mm", operation: .newBody)))
        }
        let model = DocumentModel(document: CADDocument(features: [box("pencil", at: "0 mm"), box("stand", at: "60 mm")]))
        try await settle(model)
        #expect(model.bodies.map(\.id) == ["pencil", "stand"])
        if marked {
            model.setReference(["pencil"], true)
            try await settle(model)
        }
        return model
    }

    private func face(of body: FeatureID, in model: DocumentModel) throws -> PickID {
        PickID(body: try #require(model.meshes.firstIndex { $0.id == body }), face: 0)
    }

    private func item(_ title: String, _ items: [ContextItem]) -> (enabled: Bool, run: @MainActor () -> Void)? {
        for item in items { if case .action(let t, _, let enabled, let run) = item, t == title { return (enabled, run) } }
        return nil
    }

    @Test func printLaysOutAndCountsOnlyWhatIsMade() async throws {
        let model = try await desk(marked: false)
        model.setWorkspace(.print)
        #expect(Set(model.visibleMeshes.map(\.id)) == ["pencil", "stand"])
        model.setReference(["pencil"], true)
        try await settle(model)
        #expect(model.printBodies.map(\.id) == ["stand"])
        #expect(model.visibleMeshes.map(\.id) == ["stand"], "off the bed")
        #expect(model.estimateQuestion.scene?.ids == ["stand"], "and out of the time and filament")
        #expect(model.bodiesToExport(nil).map(\.id) == ["stand"])
    }

    /// A silicone ring that is cast was laid on the bed and weighed as plastic without a word.
    @Test func aCastBodyIsAskedAboutBeforeItIsPrinted() async throws {
        let model = try await desk(marked: false)
        #expect(model.castAndPrinted.isEmpty)
        model.mutate("Mold") { $0.molds.append(MoldSetup(id: "m", name: "Mold", body: "pencil")) }
        try await settle(model)
        #expect(model.castAndPrinted.map(\.id) == ["pencil"])
        model.setReference(["pencil"], true)
        try await settle(model)
        #expect(model.castAndPrinted.isEmpty && model.document.molds.count == 1 && model.printBodies.map(\.id) == ["stand"])
    }

    @Test func splitAndMoldOfferOnlyWhatIsMade() async throws {
        for workspace in [Workspace.split, .mold] {
            let model = try await desk()
            model.setWorkspace(workspace)
            #expect(model.choosingWorkspaceBody && model.visibleMeshes.map(\.id) == ["stand"], "\(workspace)")
            try await settle(model)
        }
        // With one body left to make there is nothing to choose.
        let split = try await desk()
        split.startSplit()
        #expect(split.document.printSplits.map(\.body) == ["stand"])
        try await settle(split)
        let mold = try await desk()
        mold.startMold()
        #expect(mold.document.molds.map(\.body) == ["stand"])
        try await settle(mold)
        try await Task.sleep(for: .milliseconds(150))
    }

    @Test func aNewStrengthTestIsOfABodyThatIsMade() async throws {
        let model = try await desk()
        model.newStressTest()
        #expect(model.document.stressTests.map(\.body) == ["stand"])
        // One marked after its test was made: the next test isn't of it.
        model.setReference(["pencil"], false)
        model.setReference(["stand"], true)
        try await settle(model)
        model.newStressTest()
        #expect(model.document.stressTests.map(\.body) == ["stand", "pencil"])
        model.setReference(["pencil"], true)
        try await settle(model)
        model.newStressTest()
        #expect(model.document.stressTests.count == 2 && model.stressMessage?.contains("reference") == true)
    }

    @Test func theCanvasMenuMarksABodyAndTakesTheMarkOff() async throws {
        let model = try await desk(marked: false)
        let pencil = try face(of: "pencil", in: model)
        #expect(item("Split to Print…", model.contextItems(for: pencil))?.enabled == true)
        try #require(item("Make Reference Only", model.contextItems(for: pencil))).run()
        try await settle(model)
        #expect(model.isReference("pencil") && !model.isReference("stand"))
        let marked = model.contextItems(for: pencil)
        #expect(item("Split to Print…", marked)?.enabled == false && item("Make a Mold…", marked)?.enabled == false)
        try #require(item("Make Part of the Print", marked)).run()
        try await settle(model)
        #expect(!model.isReference("pencil"))
    }

    @Test func thePaletteMarksThePickedBodies() async throws {
        let model = try await desk(marked: false)
        #expect(!model.paletteItems().contains { $0.title == "For Reference Only" }, "nothing picked")
        model.selectBodies(["pencil", "stand"], replacing: [])
        try #require(model.paletteItems().first { $0.title == "For Reference Only" }).perform()
        try await settle(model)
        #expect(model.isReference("pencil") && model.isReference("stand"))
    }

    /// The print look draws layer lines on what is printed, and none on a reference.
    @Test func aReferenceIsDrawnWithoutLayerLines() async throws {
        var d = CADDocument()
        d.features = [Feature(id: "a", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "60 mm", length: "40 mm", height: "30 mm")))]
        let model = DocumentModel(document: d)
        try await settle(model)
        var look = RenderSettings()
        look.noise = 0
        look.printedLook = true
        for settings in [nil, look] {
            /// How much the colour changes from row to row down the middle of the picture, where the box's side is.
            func ripple(_ notPrinted: Bool) async throws -> Float {
                let (p, _, _) = try await RenderViewTests().render(model, name: "reference", settings: settings, grid: false, print: settings == nil, pitch: 0.1,
                                                                   distance: 90, target: SIMD3(0, 0, 15), notPrinted: [notPrinted])
                let x = p.width / 2, middle = p.height / 2
                var sum: Float = 0
                for y in (middle - 60)..<(middle + 60) { sum += abs(p.color(x, y + 1).x - p.color(x, y).x) }
                return sum
            }
            let printed = try await ripple(false), plain = try await ripple(true)
            #expect(printed > 0.5, "layer lines: \(printed)")
            #expect(plain < printed / 5, "none on a reference: \(plain) against \(printed)")
        }
    }
}
