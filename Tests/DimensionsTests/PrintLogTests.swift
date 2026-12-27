// The print log, the spools and what Print says about a filament.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
@testable import CADCore
import Foundation
import Testing
@testable import Dimensions

@MainActor @Suite struct PrintLogTests {
    private func block(_ filament: String?) async throws -> DocumentModel {
        let model = DocumentModel(document: CADDocument(features: [
            Feature(id: "a", name: "Block", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "40 mm", length: "40 mm", height: "20 mm")))]))
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        model.printSettings = { BambuStudioProcess(name: "Usual", layerHeight: 0.2, lineWidth: 0.42, wallLoops: 2, infill: 0.15) }
        if let filament { model.applyFilament(.init(name: "Black", color: BodyColor(hex: "#000000")!, code: "x"), line: filament, finish: .basic, to: ["a"]) }
        return model
    }

    private func entry(_ grams: Double, spool: String?) -> PrintLogEntry {
        PrintLogEntry(part: "Hook", printer: "P2S", filament: "PLA", grams: grams, settings: "2 walls", spool: spool)
    }

    @Test func aPrintComesOffItsSpoolAndGoesBack() throws {
        var log = PrintLog()
        log.add(Spool(id: "s", filament: "PLA Basic", name: "Black", grams: 200))
        log.add(Spool(id: "t", filament: "PLA Basic", name: "White", grams: 1000))
        let e = entry(50, spool: "s")
        log.add(e)
        #expect(log.spools[0].grams == 150 && log.entries.map(\.id) == [e.id])
        log.change(e.id) { $0.outcome = .problem; $0.note = "Came off the bed" }
        #expect(log.spools[0].grams == 150, "a note uses no plastic")
        log.change(e.id) { $0.spool = "t" }
        #expect(log.spools.map(\.grams) == [200, 950])
        let back = try #require(PrintLog(text: log.text))
        #expect(back == log && back.entries[0].note == "Came off the bed")
        log.remove(e.id)
        #expect(log.spools.map(\.grams) == [200, 1000] && log.entries.isEmpty)
        #expect(PrintLog(text: "nonsense") == nil)
    }

    @Test func theEmptiestSpoolWithEnoughGoesFirst() {
        var log = PrintLog()
        for (id, line, g) in [("a", "PLA Basic", 900.0), ("b", "PLA Matte", 120), ("c", "PETG HF", 40), ("d", "PLA Basic", 20)] { log.add(Spool(id: id, filament: line, grams: g)) }
        #expect(log.spools(of: "PLA", for: 100).map(\.id) == ["b", "a", "d"])
        #expect(log.spools(of: "PLA", for: 2000).first?.id == "a", "none has enough: the fullest")
        #expect(log.spools(of: "PLA Matte", for: 1).map(\.id) == ["b"])
        #expect(log.spools(of: "PETG", for: 1).map(\.id) == ["c"] && log.spools(of: "TPU", for: 1).isEmpty)
    }

    @Test func printSaysWhetherTheSpoolHasEnough() async throws {
        let model = try await block("PLA Basic")
        let grams = try #require(model.printGrams)
        var log = PrintLog()
        #expect(model.spoolLine(log) == nil)
        log.add(Spool(id: "s", filament: "PLA Basic", name: "Black", grams: grams - 1))
        let short = try #require(model.spoolLine(log))
        #expect(!short.enough && short.text.contains("Not enough left"), "\(short)")
        log.change(spool: "s") { $0.grams = grams + 1 }
        #expect(model.spoolLine(log)?.enough == true)
        let e = try #require(model.logEntry(spool: "s"))
        #expect(e.filament == "PLA Basic" && e.settings == "15 % infill and 2 walls, 0.2 mm layers" && e.seconds == nil && e.grams == grams, "\(e)")
        #expect(PrintLogPanel.words(e).contains("PLA Basic"))
    }

    @Test func theLogIsKeptInTheAppsSettings() async throws {
        try await withOwnPrinterSettings { _ in
            #expect(Preferences.printLog == PrintLog())
            Preferences.printLog.add(Spool(id: "s", filament: "PLA", grams: 10))
            #expect(Preferences.printLog.spools.count == 1)
        }
    }

    /// The log knows which sizes were printed, and can bring them back.
    @Test func aPrintKnowsTheDesignItWasMadeFrom() async throws {
        let model = DocumentModel(document: CADDocument(parameters: [Parameter("Wall", "2 mm"), Parameter("Height", "20 mm")], features: [
            Feature(id: "a", name: "Block", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "40 mm", length: "Wall", height: "Height")))]))
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        let undo = UndoManager()
        let e = try #require(model.logEntry(spool: nil)), printed = try #require(e.design)
        #expect(printed.sizes == ["Wall": "2 mm", "Height": "20 mm"] && printed.words(against: model.document) == nil)
        model.setParameter("Wall", expression: "3 mm")
        #expect(printed.words(against: model.document) == "Changed since: Wall was 2 mm, now 3 mm.")
        model.undoManager = undo  // from here on: without an event loop everything is one undo step
        model.bringBackSizes(of: printed)
        #expect(model.document.parameters.map(\.expression) == ["2 mm", "20 mm"] && printed.words(against: model.document) == nil)
        undo.undo()
        #expect(model.document.parameters[0].expression == "3 mm")
        model.mutate("Rename") { $0.features[0].name = "Slab" }
        #expect(printed.words(against: model.document)?.contains("the steps in the timeline") == true)

        // What the printer reports is known by what was sent.
        var log = PrintLog()
        log.sent(e)
        log.note(FinishedPrint(id: "j", name: e.part, date: Date(), seconds: 60, stoppedAt: nil, trays: []), printer: "P2S")
        #expect(log.entries.first?.design == printed)
        // A log from before has neither.
        let old = #"{"spools":[],"entries":[{"id":"x","date":0,"part":"Hook","printer":"P2S","filament":"PLA","grams":5,"settings":"","outcome":"problem","note":""}]}"#
        #expect(try #require(PrintLog(text: old)).entries.first?.fault == nil)
    }

    /// Each thing that goes wrong has something to do about it.
    @Test func aProblemOffersItsFix() async throws {
        let model = try await block(nil)
        try #require(model.fix(for: .lifted)).act()
        #expect(model.document.printChoices.brim == .outside && model.fix(for: .lifted) == nil, "done, so not offered again")
        try #require(model.fix(for: .sagged)).act()
        #expect(model.document.printChoices.supports == true && model.fix(for: .sagged) == nil)
        for f in PrintLogEntry.Fault.allCases { #expect(!DocumentModel.hint(for: f, fixed: model.fix(for: f) == nil).isEmpty) }
    }

    @Test func eachFilamentHasItsOwnAdvice() async throws {
        #expect(FilamentAdvice.about(nil, ownFit: false).contains { $0.text.contains("car") })
        #expect(FilamentAdvice.about("PETG HF", ownFit: false).contains { $0.text.contains("more room") })
        #expect(!FilamentAdvice.about("PETG HF", ownFit: true).contains { $0.text.contains("more room") }, "its fit is known")
        #expect(FilamentAdvice.about("Unknown stuff", ownFit: false).isEmpty)
        #expect(FilamentAdvice.about("PAHT-CF", ownFit: false).contains { $0.text.contains("water") })

        let model = try await block("TPU 95A")
        let advice = try #require(model.filamentAdvice.first)
        #expect(advice.advice.first?.remedy == .walls(3))
        model.follow(.walls(3))
        #expect(model.document.printChoices.walls == 3 && model.filamentAdvice.first?.advice.first?.remedy == nil, "done, so not offered again")
        model.applyFilament(.init(name: "Black", color: BodyColor(hex: "#000000")!, code: "x"), line: "ABS", finish: .basic, to: ["a"])
        #expect(model.filamentAdvice.first?.advice.contains { $0.remedy == .brim } == true)
        model.follow(.brim)
        #expect(model.document.printChoices.brim == .outside)
    }
}
