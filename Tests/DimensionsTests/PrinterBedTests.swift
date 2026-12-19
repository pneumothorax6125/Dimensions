// Show Printer Bed: whether the part fits the printer, as it stands or turned a quarter on the bed, and what the label says.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import Foundation
import Metal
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

    /// The bed plate is filled, so it stands out from the grid: two triangles over the bed's whole outline, at the part's foot.
    @Test func theBedPlateIsFilled() async throws {
        let model = try await box("20 mm")
        model.showPrinterBed = true
        let o = model.sketchOverlay()
        #expect(o.bedPlate.count == 6, "two triangles")
        let b = try #require(model.sceneBounds)
        #expect(o.bedPlate.allSatisfy { abs($0.pz - b.min.z) < 0.01 }, "flat, under the part")
        let outline = o.bed.flatMap { [$0.ax, $0.bx] }
        #expect(o.bedPlate.map(\.px).min() == outline.min() && o.bedPlate.map(\.px).max() == outline.max(), "the whole bed")
        #expect(Renderer.bedNear.w == 0.9 && Renderer.bedFar.w == 0.9, "90 % opaque")
        #expect(Renderer.bedNear.x < Renderer.bedFar.x, "dark grey at the front to lighter at the back")
        #expect(Renderer.bedNear.x == Renderer.bedNear.y && Renderer.bedFar.x == Renderer.bedFar.z, "greys, not colours")
    }

    /// As drawn: a spot on the plate beside the part is near black, and the part still shows in front of it.
    @Test func thePlateIsDrawnDarkWithThePartInFront() async throws {
        let model = try await box("20 mm")
        model.showPrinterBed = true
        let overlay = model.sketchOverlay()
        let view = ViewportMTKView(frame: NSRect(x: 0, y: 0, width: 800, height: 560), device: nil)
        let renderer = try #require(Renderer())
        view.device = renderer.device
        view.renderer = renderer
        view.model = model
        view.colorPixelFormat = Renderer.colorFormat
        view.depthStencilPixelFormat = Renderer.depthFormat
        view.framebufferOnly = false
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        renderer.setScene(model.visibleMeshes)
        renderer.setOverlay(overlay)
        renderer.showAxes = false
        let b = try #require(model.sceneBounds)
        renderer.camera.orthographic = true
        renderer.camera.target = (b.min + b.max) / 2
        renderer.camera.distance = 1000
        renderer.camera.pitch = 1.0

        var bytes: [UInt8] = [], width = 0, last: [UInt8] = []
        for _ in 0..<40 {
            view.draw(view.bounds)
            try await Task.sleep(for: .milliseconds(100))
            guard let texture = view.fullSizeTexture else { continue }
            bytes = [UInt8](repeating: 0, count: texture.width * texture.height * 4)
            texture.getBytes(&bytes, bytesPerRow: texture.width * 4, from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
            width = texture.width
            if bytes == last && !ViewportSnapshot.isBlank(bytes) { break }
            last = bytes
        }
        try #require(width > 0)
        let scale = CGFloat(width) / view.bounds.width
        func brightness(_ p: SIMD3<Float>) -> Int {
            let q = renderer.camera.project(p, viewSize: view.bounds.size)!
            let i = (Int(q.y * scale) * width + Int(q.x * scale)) * 4
            return bytes[i..<i + 3].reduce(0) { $0 + Int($1) }
        }
        let xs = overlay.bed.flatMap { [$0.ax, $0.bx] }, ys = overlay.bed.flatMap { [$0.ay, $0.by] }
        let onPlate = SIMD3(xs.min()! + 10, ys.min()! + 10, b.min.z)
        // Beside the bed is the viewport's own floor; the plate is much darker than it, whichever the theme.
        let offBed = SIMD3(xs.min()! - 25, ys.min()! + 10, b.min.z)
        #expect(brightness(onPlate) * 3 < brightness(offBed) * 2,
                "the plate's front is darker than the floor beside it: \(brightness(onPlate)) vs \(brightness(offBed))")
        let back = SIMD3(xs.min()! + 10, ys.max()! - 10, b.min.z)
        #expect(brightness(back) > brightness(onPlate) + 3 * 15,
                "the plate lightens toward the back: \(brightness(onPlate)) → \(brightness(back))")
        #expect(brightness(SIMD3((b.min.x + b.max.x) / 2, (b.min.y + b.max.y) / 2, b.max.z)) > 3 * 100, "the part's top shows in front")
        withExtendedLifetime(window) {}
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
