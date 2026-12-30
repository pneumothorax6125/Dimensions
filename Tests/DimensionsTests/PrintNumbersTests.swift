// What the app says a print takes: the same in every workspace, about the part as it is now, and about how it will really be printed.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import CADKernel
@testable import Dimensions

@MainActor @Suite struct PrintNumbersTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// A box, hollow on request, with a slicer that says 120 g and 30 g of supports.
    private func part(hollow: Bool = false) async throws -> DocumentModel {
        var d = CADDocument(features: [Feature(id: "a", name: "A", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "40 mm", length: "40 mm", height: "10 mm")))])
        if hollow { d.features.append(Feature(id: "s", name: "S", .shell(ShellFeature(body: "a", faces: [FaceRef(body: "a", face: "a.top")], thickness: "2 mm")))) }
        let model = DocumentModel(document: d)
        try await settle(model)
        model.printEstimator.pause = .zero
        model.printEstimator.presets = { .init(machine: "Bambu Lab P2S 0.4 nozzle", process: "0.20mm Standard @BBL P2S", filaments: ["Bambu PLA Basic @BBL P2S"]) }
        model.printEstimator.filamentPreset = { line, _ in line == "PETG HF" ? "Bambu PETG HF @BBL P2S" : nil }
        model.printEstimator.slicer = { _, _, _ in
            var e = PrintEstimate(seconds: 7200, grams: 120, supportGrams: 30)
            let line = GCodeToolpaths.parse("M83\n; CHANGE_LAYER\n; LAYER_HEIGHT: 0.2\n; LINE_WIDTH: 0.4\n; FEATURE: Support\nG1 X0 Y0 Z0.2\nG1 X10 E1")
            e.supports = [PrintSupports(object: "Body 1", corner: .zero, paths: line)]
            return e
        }
        return model
    }

    /// Design said 42 g and Print 120 of the same part.
    @Test func designSaysTheWeightPrintSays() async throws {
        let model = try await part()
        model.setWorkspace(.design)
        #expect(PrintToolbar.statusText(model).hasSuffix("parts only"), "nothing is sliced yet, and it says so")
        model.setWorkspace(.print)
        await model.estimatePrint()
        let inPrint = PrintToolbar.statusText(model)
        #expect(inPrint.hasPrefix("About 120 g"))
        model.setWorkspace(.design)
        #expect(PrintToolbar.statusText(model) == inPrint)
        #expect(model.printGrams == 120)
    }

    /// A number about how the part was before a change is not shown any more.
    @Test func anOldAnswerIsNotShown() async throws {
        let model = try await part()
        model.setWorkspace(.print)
        await model.estimatePrint()
        #expect(model.currentEstimate?.grams == 120 && model.shownSupports != nil)
        model.setPrintChoice("Walls") { $0.walls = 6 }
        #expect(model.currentEstimate == nil && model.estimateStatus == .working && model.shownSupports == nil)
        #expect(!PrintToolbar.statusText(model).contains("120"))
        await model.estimatePrint()
        #expect(model.currentEstimate?.grams == 120)
        model.mutate("Colour") { $0.bodyFilaments["a"] = "PETG HF" }
        #expect(model.currentEstimate == nil, "another filament weighs something else")
        await model.estimatePrint()
        #expect(model.printEstimator.slicedFilament == "Bambu PETG HF" && model.weighedFilament == "PETG HF")
        model.mutate("Colour") { $0.bodyFilaments["a"] = "PAHT-CF" }
        await model.estimatePrint()
        #expect(model.weighedFilament == "Bambu PLA Basic" && model.estimateNote?.contains("PAHT-CF") == true, "it was sliced as something else, and says so")
    }

    /// The filament box showed PETG over a part that was weighed as PLA.
    @Test func theFilamentBoxSaysWhatThePartIsIn() async throws {
        let model = try await part()
        #expect(AppearancePanel.filament(of: [], model) == nil)
        #expect(AppearancePanel.filamentNote(showing: "PETG Basic", of: [], model)?.contains("counts as PLA") == true)
        model.mutate("Colour") { $0.bodyFilaments["a"] = "PETG HF" }
        #expect(AppearancePanel.filament(of: [], model) == "PETG HF" && AppearancePanel.filament(of: ["a"], model) == "PETG HF")
        #expect(AppearancePanel.filamentNote(showing: "PETG HF", of: ["a"], model) == nil)
        #expect(AppearancePanel.filamentNote(showing: "PLA Basic", of: ["a"], model)?.contains("in PETG HF now") == true)
    }

    /// "Sliced for the P2S. Here X1C · P1S · P2S · A1 is chosen": that is the same printer.
    @Test func aPrinterOfTheChosenRowIsTheChosenPrinter() throws {
        let row = try #require(PrinterPreset.preset("bambu-256")), mini = try #require(PrinterPreset.preset("bambu-a1-mini"))
        for name in ["Bambu Lab P2S", "Bambu Lab A1", "Bambu Lab X1 Carbon", "Bambu Lab P1S"] { #expect(row.includes(name) && !mini.includes(name), "\(name)") }
        #expect(!row.includes("Bambu Lab A1 mini") && mini.includes("Bambu Lab A1 mini") && !row.includes("Bambu Lab H2D"))
    }

    /// "It seems object Body 3 has floating regions" of a part that has no Body 3 in it.
    @Test func bambuStudiosWarningsNameTheBodiesAsTheyAreCalledHere() async throws {
        let model = try await part()
        model.setWorkspace(.print)
        model.printEstimator.slicer = { _, _, _ in
            var e = PrintEstimate(seconds: 60, grams: 1, supportGrams: 0)
            e.warnings = ["It seems object Body 1 has floating regions.", "Body 12 is not here."]
            return e
        }
        await model.estimatePrint()
        let name = model.bodyName("a")
        #expect(model.slicerWarnings == ["It seems object \(name) has floating regions.", "Body 12 is not here."])
    }

    @Test func leavingPrintStopsTheSlicing() async throws {
        let model = try await part()
        model.setWorkspace(.print)
        model.printEstimator.pause = .seconds(30)
        let task = Task { await model.estimatePrint() }
        for _ in 0..<200 where model.printEstimator.status != .working { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.printEstimator.status == .working)
        task.cancel()
        await task.value
        #expect(model.printEstimator.status == .idle)
    }

    @Test func supportsAreOnlyShownInPrintAndWhenWanted() async throws {
        let model = try await part()
        model.setWorkspace(.print)
        await model.estimatePrint()
        #expect(model.shownSupports != nil)
        model.showSupports = false
        #expect(model.shownSupports == nil)
        model.showSupports = true
        model.setWorkspace(.design)
        #expect(model.shownSupports == nil)
    }

    /// 1 h 47 min and 28 g were said of a part that takes 7 hours: Vase was on, but the part can't be one.
    @Test func vaseCountsOnlyForWhatCanBeOne() async throws {
        let cup = try await part(hollow: true)
        cup.setWorkspace(.print)
        cup.setPrintChoice("Vase") { $0.vase = true; $0.walls = 4 }
        #expect(cup.vaseProblem != nil)
        #expect(cup.printedChoices.vase == nil && cup.printedChoices.walls == 4 && cup.printProcess?.wallLoops == 4)
        #expect(cup.document.printChoices.vase == true, "the switch stays as it was put")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vase-\(UUID().uuidString).3mf")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(cup.write(cup.printBodies, format: .threeMF, to: url, layOut: true))
        #expect(!String(decoding: try Data(contentsOf: url), as: UTF8.self).contains("spiral_mode"))

        let solid = try await part()
        solid.setWorkspace(.print)
        solid.setPrintChoice("Vase") { $0.vase = true }
        #expect(solid.printedChoices.vase == true && solid.printProcess?.wallLoops == 1)
    }
}
