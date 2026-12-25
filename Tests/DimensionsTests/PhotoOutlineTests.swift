// Outline From Photo, on photos drawn by DrawnPhoto.swift.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
@testable import CADCore
import CADKernel
import Foundation
import simd
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import Dimensions

/// One at a time: all at once they keep every core busy, and tests that watch something move fail for it.
@MainActor @Suite(.serialized) struct PhotoOutlineTests {
    private static let black = SIMD3(38.0, 38, 42), grey = SIMD3(120.0, 124, 130), yellow = SIMD3(230.0, 180, 40)

    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// The photo taken in, and everything worked out.
    private func session(_ data: Data, sheet: PaperSheet = .a4, clearance: Double = 0) async -> PhotoOutlineSession {
        let s = PhotoOutlineSession(sheet: sheet, clearance: clearance)
        #expect(await s.load(data))
        await done(s)
        return s
    }

    private func done(_ s: PhotoOutlineSession) async { while s.working { await s.task?.value; await Task.yield() } }

    /// How far the outline is from the shape's real edge, at worst, and how much larger what it encloses is than the shape.
    private func off(_ s: PhotoOutlineSession, _ shape: DrawnShape, grown: Double = 0) throws -> (worst: Double, area: Double) {
        let curves = try #require(s.outcome?.curves)
        let points = try #require(curves.polylines().first)
        #expect(curves.runs.count == 1)
        let area = PhotoOutline.Loop(points: points, isHole: false).area
        return (points.map { abs(shape.distance($0) - grown) }.max()!, area - shape.area)
    }

    // MARK: size

    /// Three shapes from straight above and at a slant to every side, near and far.
    @Test(arguments: [(0.0, 0.0), (12, 90), (25, 0), (25, 200), (35, 135), (45, 90)]) func theSizeIsRightWithinAMillimetre(tilt: Double, towards: Double) async throws {
        let shapes: [(String, DrawnShape, SIMD3<Double>)] = [
            ("rectangle", .box(SIMD2(140, 100), SIMD2(160, 45), turn: 7), Self.black),
            ("remote", .box(SIMD2(150, 110), SIMD2(150, 42), corner: 12, turn: -20), Self.grey),
            ("wrench", .wrench(at: SIMD2(135, 105), turn: 14), Self.grey),
        ]
        for (name, shape, colour) in shapes {
            var photo = DrawnPhoto.tilted(tilt, towards: towards)
            photo.objects = [(shape, colour)]
            let s = await session(photo.file())
            #expect(s.sheetFound && s.problem == nil, "\(name): \(String(describing: s.problem))")
            #expect(s.view?.size == SIMD2(297, 210), "\(name): the sheet lies the wrong way round")
            let o = try off(s, shape)
            // The whole promise is 1 mm; on a photo as kind as a drawn one it has to do much better.
            #expect(o.worst < 0.5 && abs(o.area) < 40, "\(name) at \(tilt)°: \(o.worst) mm off, \(o.area) mm² too much")
            #expect(s.outcome!.curves.count < 20, "\(name): \(s.outcome!.curves.count) lines and curves")
        }
    }

    @Test func anUprightSheetAndALetterSheet() async throws {
        let shape = DrawnShape.box(SIMD2(100, 150), SIMD2(120, 30), corner: 6, turn: 60)
        var photo = DrawnPhoto.tilted(20, towards: 60, distance: 800, sheet: SIMD2(210, 297))
        photo.objects = [(shape, Self.black)]
        let a4 = await session(photo.file())
        #expect(a4.view?.size == SIMD2(210, 297))
        #expect(try off(a4, shape).worst < 0.5)
        let size = try #require(a4.outcome?.sizes.first)
        #expect(simd_distance(size, SIMD2(120, 30)) < 0.5, "measured as a ruler would: \(size)")
        // Letter: told so, it is right.
        photo.sheet = SIMD2(215.9, 279.4)
        photo.target = SIMD2(108, 140)
        let letter = await session(photo.file(), sheet: .letter)
        #expect(letter.view?.size == SIMD2(215.9, 279.4))
        #expect(try off(letter, shape).worst < 0.5)
    }

    /// Paler than the shadow beside a dark one, coloured, and a round one: that becomes one circle.
    @Test func paleAndColouredObjects() async throws {
        let disc = DrawnShape.disc(SIMD2(150, 100), 40)
        for colour in [SIMD3(178.0, 180, 184), Self.yellow] {
            var photo = DrawnPhoto.tilted(15, towards: 30)
            photo.objects = [(disc, colour)]
            photo.shadow = 0.12
            let s = await session(photo.file())
            let curves = try #require(s.outcome?.curves)
            guard curves.runs.count == 1, case .circle(let centre, let radius)? = curves.runs[0].first else { Issue.record("not a circle: \(curves.runs)"); continue }
            #expect(simd_distance(centre, SIMD2(150, 100)) < 0.4 && abs(radius - 20) < 0.3, "\(centre) \(radius)")
        }
    }

    /// A pale object can't always be told from its shadow: then the window says so, and Less puts it right.
    /// (A shadow as dark as the object itself can't be told from it at any setting. The window says to take the photo again.)
    @Test func aShadowTakenAlongIsWarnedOf() async throws {
        let shape = DrawnShape.box(SIMD2(148, 105), SIMD2(130, 44), corner: 12, turn: 20)
        var photo = DrawnPhoto.tilted(19, towards: 81)
        photo.objects = [(shape, Self.black)]
        #expect(await session(photo.file()).outcome?.soft == false)
        photo.objects = [(shape, SIMD3(150, 150, 150))]
        photo.shadow = 0.4
        let s = await session(photo.file())
        let taken = try off(s, shape).worst
        #expect(taken > 1 && s.outcome?.soft == true, "\(taken) mm off")
        s.settings.level = 0.34
        await done(s)
        let less = try off(s, shape).worst
        #expect(less < 1, "\(less) mm off")
    }

    // MARK: the sheet

    /// White paper on a white table: the corners are put by hand, and then it is as good.
    @Test func cornersPutByHand() async throws {
        let shape = DrawnShape.box(SIMD2(140, 100), SIMD2(160, 45), turn: 7)
        var photo = DrawnPhoto.tilted(25, towards: 60)
        photo.table = photo.paper
        photo.objects = [(shape, Self.black)]
        let s = await session(photo.file(), clearance: 0)
        #expect(!s.sheetFound && s.problem == .noSheet(cornersToGo: 4) && s.outcome == nil)
        let real = [SIMD2(0.0, 0.0), SIMD2(297, 0), SIMD2(297, 210), SIMD2(0, 210)].map { photo.pixel($0) }
        for k in 0..<3 { s.setCorner(k, to: real[k]) }
        #expect(s.problem == .noSheet(cornersToGo: 1) && s.outcome == nil, "nothing is offered before all four are there")
        s.setCorner(3, to: real[3])
        await done(s)
        #expect(s.problem == nil)
        #expect(try off(s, shape).worst < 0.5)
    }

    @Test func aCornerCanBeMovedAndFoundAgain() async throws {
        let shape = DrawnShape.box(SIMD2(140, 100), SIMD2(160, 45), turn: 7)
        var photo = DrawnPhoto.tilted(12)
        photo.objects = [(shape, Self.black)]
        let s = await session(photo.file())
        for (corner, mm) in zip(s.corners, [SIMD2(0.0, 0.0), SIMD2(297, 0), SIMD2(297, 210), SIMD2(0, 210)]) {
            #expect(simd_distance(corner, photo.pixel(mm)) < 1, "found within a pixel")
        }
        let found = s.corners[1]
        s.setCorner(1, to: found + SIMD2(60, -40))
        await done(s)
        #expect(s.cornersChanged)
        #expect(try off(s, shape).worst > 2, "a wrong corner shows in the outline")
        // Crossed over, no sheet looks like that.
        s.setCorner(1, to: s.corners[3] + SIMD2(-50, 50))
        #expect(s.problem == .badCorners && s.outcome == nil && !s.working)
        await s.lookForSheet()
        #expect(!s.cornersChanged && simd_distance(s.corners[1], found) < 1e-9)
        #expect(try off(s, shape).worst < 0.5)
        // The other way round it is a different size, and back again.
        s.turnSheet()
        await done(s)
        #expect(s.view?.size == SIMD2(210, 297))
        s.turnSheet()
        await done(s)
        #expect(try off(s, shape).worst < 0.5)
    }

    @Test func noSheetNoObjectAndOverTheEdge() async throws {
        var bare = DrawnPhoto()
        bare.sheet = nil
        #expect(await session(bare.file()).problem == .noSheet(cornersToGo: 4))
        // An object on the table without a sheet isn't taken for one.
        bare.objects = [(.box(SIMD2(140, 100), SIMD2(160, 80)), Self.black)]
        #expect(await session(bare.file()).problem == .noSheet(cornersToGo: 4))

        let empty = await session(DrawnPhoto.tilted(20).file())
        #expect(empty.sheetFound && empty.problem == .noObject)

        // Over the edge by a little, and by a lot, and the same with a second one that is all there.
        for x in [60.0, 30] {
            var over = DrawnPhoto.tilted(10)
            over.objects = [(.box(SIMD2(x, 100), SIMD2(130, 30)), Self.black)]
            let s = await session(over.file())
            #expect(s.sheetFound && s.problem == .overEdge, "\(x): \(String(describing: s.problem))")
            over.objects.append((.disc(SIMD2(220, 100), 50), Self.grey))
            let both = await session(over.file())
            #expect(both.problem == nil && both.outcome?.found.overEdge == 1 && both.outcome?.curves.runs.count == 1)
        }
        for p in [PhotoOutlineSession.Problem.noSheet(cornersToGo: 4), .badCorners, .noObject, .overEdge, .allLeftOut, .tooThick] { #expect(p.words.count > 30) }
        #expect(await PhotoOutlineSession(sheet: .a4, clearance: 0).load(Data("no picture".utf8)) == false)
    }

    @Test func severalObjectsAreTakenAndOneCanBeLeftOut() async throws {
        var photo = DrawnPhoto.tilted(15, towards: 30)
        let disc = SIMD2(220.0, 60)
        photo.objects = [(.box(SIMD2(90, 70), SIMD2(120, 40), corner: 10, turn: 5), Self.black), (.disc(disc, 40), Self.yellow)]
        let s = await session(photo.file())
        #expect(s.outcome?.curves.runs.count == 2 && s.outcome?.taken == [true, true])
        s.toggleObject(at: photo.pixel(SIMD2(20, 190)))  // bare paper: nothing
        #expect(!s.working)
        s.toggleObject(at: photo.pixel(disc))
        await done(s)
        #expect(s.outcome?.curves.runs.count == 1 && s.outcome?.taken == [true, false])
        s.toggleObject(at: photo.pixel(SIMD2(90, 70)))
        await done(s)
        #expect(s.problem == .allLeftOut)
        s.toggleObject(at: photo.pixel(disc))
        await done(s)
        #expect(s.problem == nil && s.outcome?.taken == [false, true])
    }

    // MARK: the photo's own notes

    /// A phone held any way round, and an iPhone's HEIC: the picture is turned as it is seen, and never mirrored.
    @Test func thePhotoIsTurnedAsTheCameraWasHeld() async throws {
        let shape = DrawnShape.wrench(at: SIMD2(135, 105), turn: 14)
        var photo = DrawnPhoto.tilted(20, towards: 40)
        photo.objects = [(shape, Self.grey)]
        for (type, orientation) in [(UTType.heic, CGImagePropertyOrientation.right), (.heic, .up), (.jpeg, .left), (.jpeg, .down)] {
            let s = await session(photo.file(type, orientation: orientation))
            #expect(s.photo?.width == 1600 && s.photo?.height == 1200, "\(type) \(orientation.rawValue)")
            #expect(simd_distance(s.corners[0], photo.pixel(.zero)) < 2)
            #expect(try off(s, shape).worst < 0.5)
        }
        // In the sketch the jaw is where it was in the photo: to the right, and lower than the handle's end.
        let s = await session(photo.file(.heic, orientation: .right))
        let sketch = try #require(s.outcome).curves.sketch().sketch
        let jaw = shape.edge.map { p in SIMD2(p.x, -p.y) }
        let middle = ((jaw.map(\.x).min()! + jaw.map(\.x).max()!) / 2, (jaw.map(\.y).min()! + jaw.map(\.y).max()!) / 2)
        for c in sketch.curves {
            guard case .line(let a, _) = c.geometry, let p = sketch.position(a) else { continue }
            #expect(abs(shape.distance(SIMD2(p.x + middle.0, -(p.y + middle.1)))) < 0.7, "\(p)")
        }
    }

    /// 25 mm thick and seen from one side, it comes out much too large; with its thickness it is right. The camera's place is found on the way.
    @Test func aThickObjectIsCorrected() async throws {
        for (tilt, towards) in [(0.0, 0.0), (20, 60)] {
            let shape = DrawnShape.box(SIMD2(110, 90), SIMD2(120, 60), corner: 8, turn: 10)
            var photo = DrawnPhoto.tilted(tilt, towards: towards)
            photo.objects = [(shape, Self.grey)]
            photo.thickness = 25
            photo.shadow = 0.2
            let s = await session(photo.file())
            let camera = try #require(s.camera)
            #expect(simd_distance(camera.foot, SIMD2(photo.camera.x, photo.camera.y)) < 6 && abs(camera.height - photo.camera.z) < 6, "\(camera)")
            let before = try off(s, shape).worst
            #expect(before > 2)
            #expect(try #require(s.excess(thickness: 25)) >= before - 0.6, "what the window warns of is no less than what it is")
            s.settings.thickness = 25
            await done(s)
            let after = try off(s, shape).worst
            #expect(after < 0.8, "\(before) became \(after)")
            s.settings.thickness = 500
            await done(s)
            #expect(s.problem == .tooThick)
        }
        // Without the camera's notes there is nothing to work it out from.
        #expect(await session(DrawnPhoto.tilted(20).file(saysLens: false)).camera == nil)
    }

    // MARK: the sketch

    private func body(_ model: DocumentModel, _ id: FeatureID) async throws -> KBody {
        try await settle(model)
        let sk = try #require(model.result?.sketches[id])
        // The profiles that hold material: the largest, or with holes the one round them.
        let region = try #require(sk.regions.max { $0.area < $1.area })
        model.mutate("Extrude") { doc in
            doc.features.append(Feature(id: "ex", name: "Extrude1", .extrude(ExtrudeFeature(
                sketch: id, profiles: [ProfileRef(curves: region.tags.split(separator: ",").map(String.init), hintU: region.sample.x, hintV: region.sample.y)],
                extent: .distance("10 mm")))))
        }
        try await settle(model)
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        return try #require(model.result?.bodies.first).body
    }

    /// Room all round, also in the inward corners, and still a closed outline that makes a sound body of the right volume.
    @Test(arguments: [0.0, 0.7, 3, 8]) func theClearanceGoesAllRoundAndTheOutlineExtrudes(clearance: Double) async throws {
        let shape = DrawnShape.wrench(at: SIMD2(135, 105), turn: 14)
        var photo = DrawnPhoto.tilted(20, towards: 40)
        photo.objects = [(shape, Self.grey)]
        let model = DocumentModel()
        try await settle(model)
        let s = await session(photo.file(), clearance: clearance)
        // Where the jaw closes up there is more room than asked for, never less.
        let points = try #require(s.outcome?.curves.polylines().first)
        #expect(points.map(shape.distance).min()! > clearance - 0.6)
        if clearance < 5 { #expect(try off(s, shape, grown: clearance).worst < 0.6) }
        model.photoOutline = s
        #expect(model.insertPhotoOutline())
        let f = try #require(model.document.features.last)
        #expect(f.name == "Outline1" && model.selectedFeature == f.id)
        let made = try await body(model, f.id)
        let area = PhotoOutline.Loop(points: points, isHole: false).area
        #expect(made.isValid && abs(made.volume - area * 10) < area * 0.05, "\(made.volume) for \(area)")
        #expect(area > shape.area)
        // Saved and opened again it is the same.
        let reopened = DocumentModel(document: try CADDocument.decode(model.document.encoded()))
        try await settle(reopened)
        #expect(reopened.result?.errors.isEmpty == true && abs((reopened.result?.bodies.first?.body.volume ?? 0) - made.volume) < 1e-6)
    }

    @Test func holesAreTakenWhenAskedFor() async throws {
        let ring = DrawnShape.disc(SIMD2(150, 100), 60)
        var photo = DrawnPhoto.tilted(10)
        photo.objects = [(ring, Self.black), (.disc(SIMD2(150, 100), 30), photo.paper)]
        photo.shadow = 0
        let s = await session(photo.file(), clearance: 1)
        #expect(s.outcome?.curves.runs.count == 1, "a holder needs the outside only")
        s.settings.takesHoles = true
        await done(s)
        let radii = try #require(s.outcome).curves.runs.compactMap { run -> Double? in if case .circle(_, let r)? = run.first { r } else { nil } }.sorted()
        #expect(radii.count == 2 && abs(radii[0] - 14) < 0.3 && abs(radii[1] - 31) < 0.3, "the hole gets smaller by the clearance: \(radii)")
        let model = DocumentModel()
        try await settle(model)
        model.photoOutline = s
        #expect(model.insertPhotoOutline())
        let made = try await body(model, try #require(model.document.features.last).id)
        #expect(made.isValid && abs(made.volume - .pi * (31 * 31 - 14 * 14) * 10) < 700, "\(made.volume)")
    }

    @Test func insertingIsOneStepAndLeavesTheRestAlone() async throws {
        var old = CADDocument()
        old.features = [Feature(id: "a", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "60 mm", length: "40 mm", height: "20 mm")))]
        let model = DocumentModel(document: old)
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        try await settle(model)
        let before = try model.document.encoded()
        model.openPhotoOutline()
        let session = try #require(model.photoOutline)
        #expect(model.showPhotoOutline && abs(session.settings.clearance - Preferences.fitClearance(filament: nil) - 0.5) < 1e-9)
        #expect(!model.insertPhotoOutline(), "nothing to insert yet")
        var photo = DrawnPhoto()
        photo.objects = [(.box(SIMD2(140, 100), SIMD2(160, 45), corner: 8), Self.black)]
        #expect(await session.load(photo.file()))
        await done(session)
        #expect(try model.document.encoded() == before, "looking at a photo changes nothing in the part")
        undo.beginUndoGrouping()
        #expect(model.insertPhotoOutline())
        undo.endUndoGrouping()
        #expect(model.document.features.count == 2)
        undo.undo()
        #expect(try model.document.encoded() == before)
        #expect(!undo.canUndo)

        // Opened again, the photo is still there; into a sketch being edited it goes as part of that sketch.
        model.undoManager = nil
        model.openPhotoOutline()
        #expect(model.photoOutline === session && session.photo != nil)
        model.beginSketch(on: .xz)
        #expect(model.insertPhotoOutline())
        #expect(model.document.features.count == 2 && model.sketchSession?.sketch.curves.count == session.outcome?.curves.count)
    }

    @Test func itIsInThePalette() async throws {
        let model = DocumentModel()
        try #require(model.paletteItems().first { $0.title == "Import Outline From Photo…" }).perform()
        #expect(model.showPhotoOutline && model.photoOutline != nil)
    }

    /// 12 megapixels, as a phone takes them.
    @Test func aLargePhoto() async throws {
        let shape = DrawnShape.wrench(at: SIMD2(135, 105), turn: 14)
        var photo = DrawnPhoto.tilted(15)
        (photo.width, photo.height) = (4032, 3024)
        photo.objects = [(shape, Self.grey)]
        let data = await photo.file()
        let s = await session(data)
        #expect(try off(s, shape).worst < 0.5)
    }

    /// Only for looking at (PHOTO_DIR=folder): the photos with their outlines, and the window.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PHOTO_DIR"] != nil)) func theWindowToLookAt() async throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PHOTO_DIR"]!)
        var wrench = DrawnPhoto.tilted(30, towards: 120)
        wrench.objects = [(.wrench(at: SIMD2(135, 105), turn: 14), Self.grey)]
        var several = DrawnPhoto.tilted(15, towards: 30)
        several.objects = [(.box(SIMD2(90, 70), SIMD2(120, 40), corner: 10, turn: 5), Self.black), (.disc(SIMD2(220, 60), 40), Self.yellow),
                           (.wrench(at: SIMD2(130, 150), turn: -4), Self.grey)]
        var bare = DrawnPhoto()
        bare.sheet = nil
        for (name, photo, clearance) in [("wrench", wrench, 3.0), ("several", several, 0.7), ("nosheet", bare, 0.7)] {
            let s = await session(photo.file(), clearance: clearance)
            try picture(PhotoOutlineDialog(model: DocumentModel(), session: s), dir.appendingPathComponent("\(name).png"))
        }
        try picture(PhotoOutlineDialog(model: DocumentModel(), session: PhotoOutlineSession(sheet: .a4, clearance: 0.7)), dir.appendingPathComponent("start.png"))
    }

    private func picture(_ view: some View, _ url: URL) throws {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try #require(rep.representation(using: .png, properties: [:])).write(to: url)
        withExtendedLifetime(window) {}
    }
}
