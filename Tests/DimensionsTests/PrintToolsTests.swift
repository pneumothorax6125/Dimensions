// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import simd
import Testing
@testable import Dimensions

/// Check for Printing and exporting laid out for printing, on an upside-down cup with walls too thin to print.
@Suite(.serialized) @MainActor struct PrintToolsTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// A 40 mm square cup 25 mm tall, open at the bottom (its ceiling hangs in the air as modelled), with 0.8 mm walls.
    private func cup() async throws -> DocumentModel {
        var d = CADDocument()
        d.features = [
            Feature(id: "outer", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "40 mm", length: "40 mm", height: "25 mm"))),
            Feature(id: "inner", name: "Box2", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "38.4 mm", length: "38.4 mm", height: "20 mm",
                                                                           operation: .cut, target: "outer"))),
        ]
        let model = DocumentModel(document: d)
        try await settle(model)
        return model
    }

    // MARK: what goes to the printer (DIM-21)

    /// Open in Bambu Studio sent every body, hidden ones too: a hidden reference (the towel holder's paper roll) or the
    /// unsplit original landed on the plate. It sends the shown ones, as the check and the gram estimate count.
    @Test func bambuStudioGetsOnlyTheShownBodies() async throws {
        let model = try await model([cylinder("peg", "10 mm"),
                                     Feature(id: "roll", name: "Paper roll (reference)",
                                             .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "40 mm", width: "10 mm",
                                                                         length: "10 mm", height: "10 mm")))])
        model.setHidden(["roll"], true)
        #expect(model.printBodies.map(\.id) == ["peg"])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PrintToolsTests-\(UUID().uuidString).3mf")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(model.write(model.printBodies, format: .threeMF, to: url, layOut: true))
        // The model inside the 3MF (a zip): one <object> per body.
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-p", url.path, "3D/3dmodel.model"]
        let pipe = Pipe()
        unzip.standardOutput = pipe
        try unzip.run()
        let xml = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        unzip.waitUntilExit()
        let objects = xml.components(separatedBy: "<object ").count - 1
        print("VERIFY Bambu Studio file: \(objects) objects")
        #expect(objects == 1)
    }

    // MARK: round faces (DIM-20)

    private func model(_ features: [Feature]) async throws -> DocumentModel {
        var d = CADDocument()
        d.features = features
        let model = DocumentModel(document: d)
        try await settle(model)
        return model
    }

    private func cylinder(_ id: String, _ diameter: String, cut target: FeatureID? = nil) -> Feature {
        Feature(id: id, name: id, .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, height: "20 mm", diameter: diameter,
                                                               operation: target == nil ? .newBody : .cut, target: target)))
    }

    /// A 10 mm peg in a 10.1 mm hole: 0.05 mm all round, which fuses. Only flat faces were looked at, and it passed.
    @Test func aPegTooTightInItsHoleIsFound() async throws {
        let model = try await model([cylinder("sleeve", "20 mm"), cylinder("bore", "10.1 mm", cut: "sleeve"), cylinder("peg", "10 mm")])
        let findings = model.printFindings()
        let fit = try #require(findings.first { $0.code == "CLEARANCE" }, "\(findings.map(\.code))")
        #expect(fit.severity == "warning")
        #expect(fit.message.contains("0.05 mm"), "\(fit.message)")
        #expect(fit.about.count == 2)
    }

    /// A tube with a 0.6 mm wall: too thin for a 0.4 mm nozzle to make well.
    @Test func aThinTubeWallIsFound() async throws {
        let model = try await model([cylinder("tube", "11.2 mm"), cylinder("bore", "10 mm", cut: "tube")])
        let wall = try #require(model.printFindings().first { $0.code == "THIN_WALL" })
        #expect(wall.message.contains("0.6 mm"), "\(wall.message)")
    }

    /// A plain round peg in a 10.6 mm hole: 0.3 mm all round is a snug fit, said as a note.
    @Test func aRoundFitWithRoomIsANote() async throws {
        let model = try await model([cylinder("sleeve", "20 mm"), cylinder("bore", "10.6 mm", cut: "sleeve"), cylinder("peg", "10 mm")])
        let fit = try #require(model.printFindings().first { $0.code == "CLEARANCE" })
        #expect(fit.severity == "note")
        #expect(fit.message.contains("0.3 mm"), "\(fit.message)")
    }

    /// The fit verdict went by fixed numbers (under 0.1 mm too tight); now by the clearance the fit test found. A 0.15 mm
    /// gap is a tight press fit at 0.2 and too tight for a printer that needs 0.4 to slide.
    @Test(arguments: [(0.2, "note"), (0.4, "warning")])
    func theFitVerdictGoesByTheFoundClearance(fit: Double, severity: String) {
        func round(_ body: String, _ r: Double, hole: Bool) -> DesignChecker.BodyData {
            DesignChecker.BodyData(id: body, valid: true, min: [-10, -10, 0], max: [10, 10, 20], faces: [],
                                   rounds: [DesignChecker.Round(id: "face:\(body)/r", body: body, start: .zero, axis: SIMD3(0, 0, 1),
                                                                radius: r, length: 20, isHole: hole)])
        }
        let findings = DesignChecker.check(bodies: [round("sleeve", 5.15, hole: true), round("peg", 5, hole: false)], errors: [],
                                           parameterCount: 1, fixedSizes: [], featureCount: 2, bed: [180, 180, 180], minWall: 1.2,
                                           fit: fit)
        let found = findings.first { $0.code == "CLEARANCE" }
        #expect(found?.severity == severity, "\(found?.message ?? "none")")
    }

    /// The guide taught a hole 0.2 mm over the pin (0.1 a side) and a nut 3 % over: now the fit clearance on each side.
    @Test func theGuideSizesHolesAndNutsByTheFit() {
        let text = AIDesignGuide.topics.map(\.body).joined()
        #expect(text.contains("2 × fit_clearance"))
        #expect(!text.contains("a nut gets +3 %"))
    }

    @Test func checkMessagesAreInPlainWords() async throws {
        let model = try await cup()
        let body = try #require(model.bodies.first)
        // The cup is turned over for printing, and checked that way: nothing hangs in the air, and there is nothing to turn.
        #expect(model.printScene?.way(of: body.id) == .upsideDown)
        #expect(!model.printFindings().contains { ["PRINT_ORIENTATION", "OVERHANG", "SHORT_BRIDGES"].contains($0.code) })
        #expect(DesignChecker.sizeWords(400) == "a coin" && DesignChecker.sizeWords(900) == "a stamp" && DesignChecker.sizeWords(4000) == "a bank card")
        #expect(PrintCheckPanel.printerLine(title: "Bambu Lab A1 mini", volume: SIMD3(180, 180, 180))
                == "Checked against Bambu Lab A1 mini, 180 × 180 × 180 mm. Change the printer with Printer at the left of the toolbar.")
    }

    /// Nothing found no longer reads as if every face had been checked.
    @Test func nothingFoundSaysWhatIsNotChecked() {
        #expect(PrintCheckPanel.nothingFound.contains("not checked"))
    }

    @Test func theCheckNamesTheBodyAndSelectsTheThinWalls() async throws {
        let model = try await cup()
        let findings = model.printFindings()
        let thin = try #require(findings.first { $0.code == "THIN_WALL" })
        let body = try #require(model.bodies.first)
        #expect(thin.message.hasPrefix(body.name), "named as the browser names it: \(thin.message)")
        #expect(!findings.contains { $0.code == "NO_PARAMETERS" }, "advice for an assistant is left out")
        model.showFinding(thin)
        #expect(model.selection.count == 2 && model.selection.allSatisfy(\.isFace), "the two faces either side of the wall")
    }

    @Test func exportingLaidOutTurnsTheCupOverOntoTheBed() async throws {
        let model = try await cup()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PrintToolsTests-\(UUID().uuidString).stl")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(model.write(model.result?.bodies ?? [], format: .stl, to: url, layOut: true))
        let printed = try KBody.importSTL(try Data(contentsOf: url), featureID: "p")
        let b = try #require(printed.bounds)
        #expect(abs(b.min.z) < 0.05 && abs(b.max.z - 25) < 0.05)
        let bed = Preferences.printerVolume
        #expect(abs((b.min.x + b.max.x) / 2 - bed.x / 2) < 0.1 && abs((b.min.y + b.max.y) / 2 - bed.y / 2) < 0.1, "in the middle of the bed")
        let onBed = PrintLayout.flats(of: printed).filter { $0.normal.z < -0.999 && abs($0.hi.z) < 0.05 }.reduce(0) { $0 + $1.area }
        #expect(abs(onBed - 1600) < 1, "the cup's closed top is on the bed: \(onBed) mm²")
    }

    @Test func theCupsFilamentIsEstimatedFromItsVolumeAndSurface() async throws {
        let model = try await cup()
        let built = try #require(model.result?.bodies.first)
        let body = built.body
        let area = try body.measure(.body).size
        let grams = try #require(model.filamentGrams())
        #expect(abs(grams - FilamentEstimate.grams(volume: body.volume, area: area)) < 1e-9)
        #expect(grams > 1 && grams < body.volume / 1000 * 1.24 + 1e-9, "\(grams) g")
        model.setHidden([built.id], true)
        #expect(model.filamentGrams() == nil, "a hidden body is not printed")
    }

    @Test func exportingAsModelledLeavesThePartWhereItIs() async throws {
        let model = try await cup()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PrintToolsTests-\(UUID().uuidString).stl")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(model.write(model.result?.bodies ?? [], format: .stl, to: url))
        let b = try #require(try KBody.importSTL(try Data(contentsOf: url), featureID: "p").bounds)
        #expect(abs((b.min.x + b.max.x) / 2) < 0.1, "still centred on the origin")
    }
}
