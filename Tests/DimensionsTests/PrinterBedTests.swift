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
        #expect(model.bedVerdict == nil)
    }

    @Test func aSmallPartStandsInTheMiddleOfTheBed() async throws {
        let model = try await box("20 mm")
        model.showPrinterBed = true
        let o = model.sketchOverlay()
        #expect(o.bed.count == 12, "the plate's edge only, with its two tabs: no uprights, no lines round the top")
        #expect(o.bed.allSatisfy { $0.az == $0.bz && $0.az == o.bed[0].az }, "all on the plate")
        #expect(!o.bedTooBig)
        let b = try #require(model.sceneBounds)
        let xs = o.bed.flatMap { [$0.ax, $0.bx] }, zs = o.bed.flatMap { [$0.az, $0.bz] }
        #expect(abs((xs.min()! + xs.max()!) / 2 - (b.min.x + b.max.x) / 2) < 0.01, "centred under the part")
        #expect(abs(zs.min()! - b.min.z) < 0.01, "the part stands on the bed")
        #expect(model.bedVerdict?.text.hasPrefix("Fits the ") == true && model.bedVerdict?.fits == true)
        #expect(model.dimensionLabels().isEmpty, "said in the status bar, not over the part")
    }

    /// Like the sheet of a real printer: a tab at the front and the back, narrower at its outer edge, outside the area that is printed on.
    @Test func thePlateHasATabAtTheFrontAndTheBack() {
        let size = SIMD2<Float>(256, 256), edge = BedPlate.outline(size)
        for (tab, side) in [(edge.filter { $0.y < 0 }, Float(0)), (edge.filter { $0.y > 256 }, Float(256))] {
            let foot = edge.filter { $0.y == side && $0.x > 0 && $0.x < 256 }
            #expect(tab.count == 2 && foot.count == 2, "a trapezium: \(edge)")
            #expect(abs(tab[0].x - tab[1].x) < abs(foot[0].x - foot[1].x), "narrower further out")
            #expect(abs(tab[0].x + tab[1].x - 256) < 0.01, "in the middle of the side")
        }
        #expect(edge.allSatisfy { $0.x >= 0 && $0.x <= 256 }, "none at the sides, where the next plate is")
    }

    @Test func theGridStaysOnThePlate() async throws {
        let size = SIMD2<Float>(256, 180), grid = BedPlate.grid(size)
        #expect(!grid.faint.isEmpty && grid.strong.count >= 4 + 2, "the border and the lines through the middle at least")
        for (a, b) in grid.faint + grid.strong {
            #expect(min(a.x, b.x) >= 0 && max(a.x, b.x) <= 256 && min(a.y, b.y) >= 0 && max(a.y, b.y) <= 180)
        }
        #expect(BedPlate.grid(SIMD2(5000, 5000)).faint.count < 250, "a huge bed gets bigger squares")
        let model = try await box("20 mm")
        model.setWorkspace(.print)
        let o = model.sketchOverlay()
        #expect(!o.bedGrid.isEmpty && !o.bedGridStrong.isEmpty)
        #expect((o.bedGrid + o.bedGridStrong).allSatisfy { $0.az == 0 && $0.bz == 0 }, "flat on the plate")
    }

    /// The bed plate is filled, so it stands out from the grid: over the plate's whole outline, at the part's foot.
    @Test func theBedPlateIsFilled() async throws {
        let model = try await box("20 mm")
        model.showPrinterBed = true
        let o = model.sketchOverlay()
        #expect(o.bedPlate.count == 18, "two triangles, and two for each tab")
        let b = try #require(model.sceneBounds)
        #expect(o.bedPlate.allSatisfy { abs($0.pz - b.min.z) < 0.01 }, "flat, under the part")
        let outline = o.bed.flatMap { [$0.ax, $0.bx] }
        #expect(o.bedPlate.map(\.px).min() == outline.min() && o.bedPlate.map(\.px).max() == outline.max(), "the whole bed")
        for dark in [true, false] {
            let p = ViewportPalette.make(dark: dark, increaseContrast: false)
            #expect(p.bedNear.w == 0.9 && p.bedFar.w == 0.9, "90 % opaque")
            #expect(p.bedNear.x < p.bedFar.x, "lighter where it catches the light")
            #expect(p.bedNear.x == p.bedNear.y && p.bedFar.x == p.bedFar.z, "greys, not colours")
        }
    }

    /// A black bed on the light background showed through the side panels as a dark smudge behind their text.
    @Test func theBedIsLightOnALightBackground() {
        let p = ViewportPalette.make(dark: false, increaseContrast: false)
        #expect(p.background.x - p.bedNear.x < 0.25, "about as light as the view")
        #expect(p.background.x - p.bedFar.x > 0.05, "but still told apart from it")
    }

    /// The top layer can be turned off on its own: the plate and the outline stay, and the choice is kept between launches.
    @Test func theTopCanBeTurnedOffAlone() async throws {
        let saved = UserDefaults.standard.object(forKey: Preferences.hideBedTop)
        defer { UserDefaults.standard.set(saved, forKey: Preferences.hideBedTop) }
        let model = try await box("20 mm")
        model.showPrinterBed = true
        model.showBedTop = false
        let o = model.sketchOverlay()
        #expect(o.bedTop.isEmpty)
        #expect(o.bedPlate.count == 18 && !o.bed.isEmpty, "the plate and its outline stay")
        #expect(UserDefaults.standard.bool(forKey: Preferences.hideBedTop), "remembered")
        #expect(!DocumentModel(document: CADDocument()).showBedTop, "a new window keeps it off")
        model.showBedTop = true
        #expect(model.sketchOverlay().bedTop.count == 6)
    }

    /// The top of the build volume is a faint grey layer, as high above the plate as the printer prints: grey so it shows
    /// against the light background as well as the dark one.
    @Test func theTopIsAFaintGreyLayer() async throws {
        let model = try await box("20 mm")
        model.showPrinterBed = true
        let o = model.sketchOverlay()
        #expect(o.bedTop.count == 6, "two triangles")
        let plate = try #require(o.bedPlate.first).pz
        #expect(o.bedTop.allSatisfy { abs($0.pz - plate - Float(Preferences.printerVolume.z)) < 0.01 }, "at the printer's height")
        #expect(Set(o.bedTop.map(\.px)) == Set(o.bedPlate.prefix(6).map(\.px)) && Set(o.bedTop.map(\.py)) == Set(o.bedPlate.prefix(6).map(\.py)),
                "over the area that is printed on, not the tabs")
        #expect(Renderer.bedTopFill == SIMD4(0.5, 0.5, 0.5, 0.18), "mid grey at 18 %")
    }

    /// The plate reacts to the camera: looked at from low down it catches more light than from above, as a real plate does.
    @Test func thePlateChangesAsTheCameraTurns() async throws {
        let model = try await box("20 mm")
        model.showPrinterBed = true
        let overlay = model.sketchOverlay()
        let b = try #require(model.sceneBounds)
        let xs = overlay.bed.flatMap { [$0.ax, $0.bx] }, ys = overlay.bed.flatMap { [$0.ay, $0.by] }
        let spot = SIMD3((xs.min()! + xs.max()!) / 2 + 5, ys.min()! + 27, b.min.z)  // on the plate, in front of the part, between the grid's lines
        let above = try await Self.brightness(of: spot, model: model, pitch: 1.4)
        let low = try await Self.brightness(of: spot, model: model, pitch: 0.35)
        #expect(low > above + 3 * 8, "lighter at a low angle: from above \(above), low \(low)")
    }

    /// How bright `spot` comes out with the camera tilted `pitch` over the part (the bed shown, no top layer in the way).
    static func brightness(of spot: SIMD3<Float>, model: DocumentModel, pitch: Float) async throws -> Int {
        var overlay = model.sketchOverlay()
        overlay.bedTop = []
        let view = ViewportMTKView(frame: NSRect(x: 0, y: 0, width: 800, height: 560), device: nil)
        let renderer = try #require(Renderer())
        view.device = renderer.device
        view.renderer = renderer
        view.model = model
        view.colorPixelFormat = Renderer.colorFormat
        view.depthStencilPixelFormat = Renderer.depthFormat
        view.framebufferOnly = false
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)  // the light plate is near white: it has little room to get lighter
        window.contentView = view
        renderer.setScene(model.visibleMeshes)
        renderer.setOverlay(overlay)
        renderer.showAxes = false
        renderer.showGrid = false
        let b = try #require(model.sceneBounds)
        renderer.camera.target = (b.min + b.max) / 2
        renderer.camera.distance = 400
        renderer.camera.pitch = pitch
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
        let q = try #require(renderer.camera.project(spot, viewSize: view.bounds.size))
        let i = (Int(q.y * scale) * width + Int(q.x * scale)) * 4
        withExtendedLifetime(window) {}
        return bytes[i..<i + 3].reduce(0) { $0 + Int($1) }
    }

    /// As drawn: a spot on the plate beside the part is near black, and the part still shows in front of it.
    @Test func thePlateIsDrawnDarkWithThePartInFront() async throws {
        let model = try await box("20 mm")
        model.showPrinterBed = true
        var overlay = model.sketchOverlay()
        overlay.bedTop = []  // the plate itself, not the faint top layer seen through on the way to it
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
        let onPlate = SIMD3(xs.min()! + 13, ys.min()! + 27, b.min.z)
        // Beside the bed is the viewport's own floor; the plate is much darker than it, whichever the theme.
        let offBed = SIMD3(xs.min()! - 25, ys.min()! + 10, b.min.z)
        #expect(brightness(onPlate) + 3 * 5 < brightness(offBed),
                "the plate's front is darker than the floor beside it: \(brightness(onPlate)) vs \(brightness(offBed))")
        #expect(brightness(SIMD3((b.min.x + b.max.x) / 2, (b.min.y + b.max.y) / 2, b.max.z)) > 3 * 100, "the part's top shows in front")
        withExtendedLifetime(window) {}
    }

    /// Show Printer Bed in an empty part did nothing: it has a bed at the origin now, with the size there is to fill.
    @Test func anEmptyPartHasItsBedAtTheOrigin() async throws {
        let model = DocumentModel(document: CADDocument())
        try await Task.sleep(for: .milliseconds(50))
        model.setWorkspace(.design)  // an empty part opens on Start
        model.togglePrinterBed()
        let o = model.sketchOverlay()
        #expect(o.bed.count == 12 && !o.bedTooBig)
        let xs = o.bed.flatMap { [$0.ax, $0.bx] }, ys = o.bed.flatMap { [$0.ay, $0.by] }
        #expect(abs((xs.min() ?? 9) + (xs.max() ?? 9)) < 0.01 && abs((ys.min() ?? 9) + (ys.max() ?? 9)) < 0.01, "round the origin")
        #expect(model.bedVerdict?.text.hasPrefix("Bed of the ") == true)
        model.setWorkspace(.test)
        #expect(model.sketchOverlay().bed.isEmpty)
    }

    /// The bed is far bigger than most parts: turned on with a small part filling the view, nothing of it could be seen.
    @Test func turningItOnBringsItIntoView() async throws {
        let model = try await box("20 mm")
        model.togglePrinterBed()
        guard case .fit(let lo, let hi)? = model.cameraCommand?.command else { Issue.record("expected the view to move"); return }
        let o = model.sketchOverlay()
        #expect(o.bed.allSatisfy { $0.ax >= lo.x - 0.01 && $0.ax <= hi.x + 0.01 && $0.ay >= lo.y - 0.01 && $0.ay <= hi.y + 0.01 })
        let moves = model.cameraCommand?.revision
        model.togglePrinterBed()
        #expect(!model.showPrinterBed && model.cameraCommand?.revision == moves, "the view stays when it is turned off")
    }

    @Test func aPartTooBigIsDrawnAsNotFitting() async throws {
        let model = try await box("1000 mm")
        model.showPrinterBed = true
        #expect(model.sketchOverlay().bedTooBig)
        #expect(model.bedVerdict?.text.hasPrefix("Too big for the ") == true && model.bedVerdict?.fits == false)
    }
}

struct PrinterBedTests {
    let a1mini = SIMD3<Double>(180, 180, 180)

    @Test func aPartWellInsideFitsWithRoomToSpare() {
        // Room is counted inside the 3 mm kept free all round, the same margin Split cuts pieces to.
        let fit = BedFit(size: SIMD3(100, 60, 40), volume: a1mini)
        #expect(fit.fits && !fit.turned)
        #expect(fit.spare == SIMD3(74, 114, 134))
        #expect(fit.text(printer: "A1 mini") == "Fits the A1 mini · 74 × 114 × 134 mm to spare")
    }

    @Test func aPartTooWideSaysByHowMuch() {
        let fit = BedFit(size: SIMD3(215, 60, 40), volume: a1mini)
        #expect(!fit.fits)
        #expect(fit.over == SIMD3(41, 0, 0))
        #expect(fit.text(printer: "A1 mini") == "Too big for the A1 mini · 41 mm too wide")
    }

    @Test func aPartTooTallAndTooDeepSaysBoth() {
        let fit = BedFit(size: SIMD3(150, 200, 190), volume: SIMD3(256, 180, 180))
        #expect(!fit.fits)
        #expect(fit.text(printer: "P1S") == "Too big for the P1S · 26 mm too deep, 16 mm too tall")
    }

    @Test func aLongPartThatFitsOnlyTurnedSaysSo() {
        let fit = BedFit(size: SIMD3(100, 240, 20), volume: SIMD3(256, 200, 250))
        #expect(fit.fits && fit.turned)
        #expect(fit.text(printer: "X1C") == "Fits the X1C turned a quarter · 10 × 94 × 224 mm to spare")
    }

    @Test func aPartUpToTheMarginFitsAndOneOverItDoesNot() {
        #expect(BedFit(size: SIMD3(174, 174, 174), volume: a1mini).fits)
        // 178 on a 180 bed leaves no room for a brim, and Split would cut it: the label agrees.
        #expect(!BedFit(size: SIMD3(178, 100, 50), volume: a1mini).fits)
    }
}
