// Show Printer Bed: whether the part fits the printer, as it stands or turned a quarter on the bed, and what the label says.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import Dimensions

/// The bed as the viewport draws it round a part.
@Suite @MainActor struct PrinterBedOverlayTests {
    private func box(_ side: String) async throws -> DocumentModel {
        var d = CADDocument()
        d.features = [Feature(id: "block", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: side, length: side, height: side)))]
        let model = DocumentModel(document: d)
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        return model
    }

    @Test func nothingIsDrawnUntilItIsTurnedOn() async throws {
        let model = try await box("20 mm")
        #expect(model.sketchOverlay().bed.isEmpty)
        #expect(!model.dimensionLabels().contains { $0.id == "printer-bed" })
    }

    @Test func aSmallPartStandsInTheMiddleOfTheBed() async throws {
        let model = try await box("20 mm")
        model.showPrinterBed = true
        let o = model.sketchOverlay()
        #expect(o.bed.count == 12, "the bed's outline, the top's and the four uprights")
        #expect(!o.bedTooBig)
        let b = try #require(model.sceneBounds)
        let xs = o.bed.flatMap { [$0.ax, $0.bx] }, zs = o.bed.flatMap { [$0.az, $0.bz] }
        #expect(abs((xs.min()! + xs.max()!) / 2 - (b.min.x + b.max.x) / 2) < 0.01, "centred under the part")
        #expect(abs(zs.min()! - b.min.z) < 0.01, "the part stands on the bed")
        let label = try #require(model.dimensionLabels().first { $0.id == "printer-bed" })
        #expect(label.text.hasPrefix("Fits the "))
    }

    @Test func aPartTooBigIsDrawnAsNotFitting() async throws {
        let model = try await box("1000 mm")
        model.showPrinterBed = true
        #expect(model.sketchOverlay().bedTooBig)
        let label = try #require(model.dimensionLabels().first { $0.id == "printer-bed" })
        #expect(label.text.hasPrefix("Too big for the "))
    }
}

struct PrinterBedTests {
    let a1mini = SIMD3<Double>(180, 180, 180)

    @Test func aPartWellInsideFitsWithRoomToSpare() {
        let fit = BedFit(size: SIMD3(100, 60, 40), volume: a1mini)
        #expect(fit.fits && !fit.turned)
        #expect(fit.spare == SIMD3(80, 120, 140))
        #expect(fit.text(printer: "A1 mini") == "Fits the A1 mini · 80 × 120 × 140 mm to spare")
    }

    @Test func aPartTooWideSaysByHowMuch() {
        let fit = BedFit(size: SIMD3(215, 60, 40), volume: a1mini)
        #expect(!fit.fits)
        #expect(fit.over == SIMD3(35, 0, 0))
        #expect(fit.text(printer: "A1 mini") == "Too big for the A1 mini · 35 mm too wide")
    }

    @Test func aPartTooTallAndTooDeepSaysBoth() {
        let fit = BedFit(size: SIMD3(150, 200, 190), volume: SIMD3(256, 180, 180))
        #expect(!fit.fits)
        #expect(fit.text(printer: "P1S") == "Too big for the P1S · 20 mm too deep, 10 mm too tall")
    }

    @Test func aLongPartThatFitsOnlyTurnedSaysSo() {
        let fit = BedFit(size: SIMD3(100, 240, 20), volume: SIMD3(256, 200, 250))
        #expect(fit.fits && fit.turned)
        #expect(fit.text(printer: "X1C") == "Fits the X1C turned a quarter · 16 × 100 × 230 mm to spare")
    }

    @Test func exactlyTheBedSizeFits() {
        #expect(BedFit(size: a1mini, volume: a1mini).fits)
    }
}
