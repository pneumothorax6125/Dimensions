// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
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
        #expect(findings.contains { $0.code == "PRINT_ORIENTATION" }, "it prints better upside down")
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
