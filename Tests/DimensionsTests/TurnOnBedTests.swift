// Turn on bed (Print ▸ Arrange): the part turned about the vertical on the bed, for printing only. The model and its
// timeline stay as they are; the bed drawing, the print check and the export follow the turn.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@Suite struct BedTurnFitTests {
    let a1mini = SIMD3<Double>(180, 180, 180)

    @Test func aTurnedBoxTakesTheFootprintOfItsTurnedCorners() {
        let f = BedFit.footprint(of: SIMD3(100, 20, 10), turnedBy: 30)
        #expect(abs(f.x - (100 * cos(Double.pi / 6) + 20 * 0.5)) < 1e-9)
        #expect(abs(f.y - (100 * 0.5 + 20 * cos(Double.pi / 6))) < 1e-9)
        #expect(f.z == 10)
    }

    @Test func fitsGoesByTheTurnedFootprint() {
        // 220 mm is too long for the A1 mini's 174 mm inside the margin, either way round; corner to corner it fits.
        #expect(!BedFit(size: SIMD3(220, 20, 10), volume: a1mini).fits)
        #expect(BedFit(size: SIMD3(220, 20, 10), volume: a1mini, turn: 45).fits)
    }

    @Test func fitDiagonallyFindsTheSmallestTurnThatFits() throws {
        let angle = try #require(BedFit.fittingTurn(size: SIMD3(220, 20, 10), volume: a1mini))
        #expect(angle > 30 && angle < 60, "\(angle)")
        #expect(BedFit(size: SIMD3(220, 20, 10), volume: a1mini, turn: angle).fits)
        #expect(!BedFit(size: SIMD3(220, 20, 10), volume: a1mini, turn: angle - 1).fits, "no smaller turn fits")
    }

    @Test func fitDiagonallyKeepsAPartThatFitsAndSaysNoneForOneThatNeverFits() {
        #expect(BedFit.fittingTurn(size: SIMD3(100, 60, 40), volume: a1mini) == 0)
        #expect(BedFit.fittingTurn(size: SIMD3(240, 40, 10), volume: a1mini) == nil, "too wide to go corner to corner")
        #expect(BedFit.fittingTurn(size: SIMD3(100, 60, 200), volume: a1mini) == nil, "too tall, whatever the turn")
    }
}

@Suite struct PrintTurnFileTests {
    @Test func theTurnIsSavedWithThePartAndOldFilesHaveNone() throws {
        var d = CADDocument()
        d.printTurn = 37.5
        let back = try JSONDecoder().decode(CADDocument.self, from: try JSONEncoder().encode(d))
        #expect(back.printTurn == 37.5)
        let old = try JSONDecoder().decode(CADDocument.self, from: Data(#"{"version":1,"parameters":[],"features":[]}"#.utf8))
        #expect(old.printTurn == 0)
        #expect(d.ignoringPresentation == CADDocument().ignoringPresentation, "turning needs no rebuild")
    }
}

@Suite(.serialized) @MainActor struct TurnOnBedModelTests {
    /// A bar a third longer than the printer's room inside the margin, and thin: it fits only corner to corner.
    private func bar() async throws -> DocumentModel {
        let room = BedFit.usable(Preferences.printerVolume)
        let long = (1.3 * min(room.x, room.y)).rounded()
        var d = CADDocument()
        d.features = [Feature(id: "bar", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "\(Int(long)) mm",
                                                                                      length: "8 mm", height: "6 mm")))]
        let model = DocumentModel(document: d)
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        return model
    }

    @Test func fitDiagonallySaysWhatItDid() {
        #expect(DocumentModel.fitDiagonallyNote(nil).contains("Split"), "points to Split when no turn fits")
        #expect(DocumentModel.fitDiagonallyNote(0).contains("no turn needed"))
        #expect(DocumentModel.fitDiagonallyNote(43.5).contains("43.5°"))
    }

    @Test func turningChangesOnlyThePlacement() async throws {
        let model = try await bar()
        let undo = UndoManager()
        model.undoManager = undo
        let features = model.document.features
        model.setPrintTurn(30)
        #expect(model.document.printTurn == 30)
        #expect(model.document.features == features, "no timeline step, the model unchanged")
        #expect(!model.isRegenerating, "nothing to rebuild")
        undo.undo()
        #expect(model.document.printTurn == 0, "one undo puts it back")
    }

    @Test func fitDiagonallyTurnsItAndThePrintCheckAgrees() async throws {
        let model = try await bar()
        #expect(model.printFindings().contains { $0.code == "TOO_BIG" })
        #expect(model.fitDiagonally() != nil)
        #expect(model.document.printTurn > 0)
        #expect(!model.printFindings().contains { $0.code == "TOO_BIG" }, "the check uses the turned footprint")
    }

    @Test func theBedIsDrawnTurnedTheOtherWayRoundThePart() async throws {
        let model = try await bar()
        model.showPrinterBed = true
        model.setPrintTurn(30)
        let o = model.sketchOverlay()
        let edge = try #require(o.bed.first)
        let angle = atan2(Double(edge.by - edge.ay), Double(edge.bx - edge.ax)) * 180 / .pi
        #expect([-30.0, 150, 60, -120].contains { abs(angle - $0) < 0.1 }, "the bed's edge is at \(angle)°")
    }

    @Test func exportForPrintingUsesTheTurn() async throws {
        let model = try await bar()
        let angle = try #require(model.fitDiagonally())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("turn-\(UUID()).stl")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(model.write(model.result?.bodies ?? [], format: .stl, to: url, layOut: true))
        let b = try #require(try KBody.importSTL(try Data(contentsOf: url), featureID: "p").bounds)
        let size = b.max - b.min
        let scene = try #require(model.sceneBounds)
        let modelled = SIMD3<Double>(Double(scene.max.x - scene.min.x), Double(scene.max.y - scene.min.y), Double(scene.max.z - scene.min.z))
        let expected = BedFit.footprint(of: modelled, turnedBy: angle)
        #expect(abs(size.x - expected.x) < 1 && abs(size.y - expected.y) < 1, "\(size) against \(expected)")
    }
}
