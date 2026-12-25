// File ▸ Import ▸ Outline From Photo: a flat object photographed on a sheet of paper becomes a sketch at its real size, to cut a holder or
// a tool tray from. This is what the window works with; the window itself is PhotoOutlineDialog.swift, the reading of the photo
// PhotoReader.swift, and the measuring PhotoSheet.swift, PhotoOutline.swift and OutlineCurves.swift in CADCore.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Observation
import simd

/// One photo and what is taken from it. Kept while the part is open, so the window can be opened again to put the outline in with another
/// clearance. Nothing of it is saved: the part gets a plain sketch.
@MainActor @Observable final class PhotoOutlineSession {
    /// What a photo is off by on each side, mm: the whole size comes out within about 1 mm.
    static let photoAllowance = 0.5

    /// Why there is no outline, or not all of it.
    enum Problem: Equatable {
        case noSheet(cornersToGo: Int)
        case badCorners
        case noObject
        case overEdge
        case allLeftOut
        case tooThick

        var words: String {
            switch self {
            case .noSheet(let n):
                "No sheet of paper was found. Drag the four corners onto the corners of the sheet (\(n) to go). It is found by itself when the whole sheet is in the photo, on a table darker than the paper."
            case .badCorners: "These corners don't make a sheet. Drag each one onto its own corner of the paper."
            case .noObject:
                "No object was found on the sheet. If it is pale or shiny, move the slider below towards More, or take the photo again with softer light."
            case .overEdge:
                "The object touches or goes over the edge of the sheet, so its outline isn't all there. Lay it wholly on the paper, about 1 cm from the edges, and take the photo again."
            case .allLeftOut: "Everything is left out. Click an object to take it."
            case .tooThick: "With that thickness nothing is left of the object. Check the number."
            }
        }
    }

    struct Settings: Equatable, Sendable {
        /// How unlike the paper a spot has to be to count as the object; nil: found from the photo.
        var level: Double?
        var takesHoles = false
        /// mm.
        var thickness = 0.0
        var clearance = 0.0
        /// A point in each object that isn't wanted, mm on the sheet.
        var leftOut: [SIMD2<Double>] = []
    }

    /// What came of it.
    struct Outcome: Sendable {
        var level: Double
        var found: PhotoOutline.Found
        /// Which of the found objects are taken.
        var taken: [Bool]
        /// Their own outlines, corrected for the thickness, without the clearance.
        var own: [PhotoOutline.Loop]
        var curves: OutlineCurves
        /// How long and how wide each of those is, without the clearance, however it lies on the sheet, mm.
        var sizes: [SIMD2<Double>]
        /// Part of the edge is soft, as a shadow's is: the outline may be millimetres off there.
        var soft: Bool
    }

    private(set) var photo: ObjectPhoto?
    private(set) var corners: [SIMD2<Double>] = []
    /// The corners were found in the photo. Otherwise the user puts them there, and these are the ones done.
    private(set) var sheetFound = false
    private(set) var placed: Set<Int> = []
    /// The user moved a corner that was found.
    var cornersChanged: Bool { sheetFound && !placed.isEmpty }
    var sheet: PaperSheet { didSet { if sheet != oldValue { restart(rescan: true) } } }
    /// The sheet lies the other way round than it looked.
    private(set) var turned = false
    var settings = Settings() { didSet { if settings != oldValue { restart(rescan: false) } } }

    private(set) var view: SheetView?
    private(set) var outcome: Outcome?
    private(set) var problem: Problem?
    private(set) var working = false
    @ObservationIgnored private var grid: SheetGrid?
    @ObservationIgnored private(set) var task: Task<Void, Never>?

    init(sheet: PaperSheet, clearance: Double) {
        self.sheet = sheet
        settings.clearance = clearance
    }

    // MARK: the photo

    /// Takes another photo; the settings that belong to the old one are forgotten. False when it isn't a picture.
    func load(_ data: Data) async -> Bool {
        task?.cancel()
        working = true
        let read = await Task.detached(priority: .userInitiated) { ObjectPhoto(data) }.value
        guard let read else { working = false; return false }
        photo = read
        corners = []  // nothing is worked out before the new sheet is found
        outcome = nil
        problem = nil
        view = nil
        settings.level = nil
        settings.thickness = 0
        settings.leftOut = []
        await lookForSheet()
        return true
    }

    /// Finds the sheet (again), then what lies on it.
    func lookForSheet() async {
        guard let photo else { return }
        task?.cancel()
        working = true
        let seen = await Task.detached(priority: .userInitiated) { photo.findSheet() }.value
        placed = []
        turned = false
        sheetFound = seen != nil
        // Somewhere to take hold of them.
        corners = seen ?? [SIMD2(0.15, 0.15), SIMD2(0.85, 0.15), SIMD2(0.85, 0.85), SIMD2(0.15, 0.85)].map { $0 * photo.size }
        restart(rescan: true)
        await task?.value
    }

    /// A corner put somewhere by hand, in pixels of the photo.
    func setCorner(_ k: Int, to p: SIMD2<Double>) {
        guard let photo, corners.indices.contains(k) else { return }
        corners[k] = SIMD2(min(max(p.x, 0), photo.size.x), min(max(p.y, 0), photo.size.y))
        placed.insert(k)
        restart(rescan: true)
    }

    /// The other way round: its long side where the short one was taken to be.
    func turnSheet() {
        turned.toggle()
        settings.leftOut = []
        restart(rescan: true)
    }

    /// Takes or leaves out the object at a pixel.
    func toggleObject(at pixel: SIMD2<Double>) {
        guard let view, let outcome else { return }
        let p = view.millimetres(pixel)
        guard let k = outcome.found.objects.firstIndex(where: { $0.contains(p) }) else { return }
        let object = outcome.found.objects[k]
        if outcome.taken[k] { settings.leftOut.append(p) } else { settings.leftOut.removeAll { object.contains($0) } }
    }

    // MARK: the camera

    /// Where the camera was, when the photo says what lens it was taken with.
    var camera: (foot: SIMD2<Double>, height: Double)? {
        guard let view, let photo, let focal = photo.focal else { return nil }
        let c = view.camera(photo: photo.size, focal: focal)
        return c.height > 50 && c.height < 20_000 ? c : nil
    }

    /// How much too large something `thickness` mm thick comes out, at most, where these objects lie.
    func excess(thickness: Double) -> Double? {
        guard let camera, let outcome, !outcome.own.isEmpty, camera.height > thickness * 1.5 else { return nil }
        let far = outcome.own.flatMap(\.points).map { simd_length($0 - camera.foot) }.max() ?? 0
        return far * thickness / (camera.height - thickness)
    }

    // MARK: the work

    private func restart(rescan: Bool) {
        guard let photo, corners.count == 4 else { return }
        task?.cancel()
        if rescan {
            grid = nil
            outcome = nil
            view = nil
            if !sheetFound, placed.count < 4 {
                problem = .noSheet(cornersToGo: 4 - placed.count)
                working = false
                return
            }
            guard var found = SheetView.best(sheet, corners: corners, photo: photo.size, focal: photo.focal) else {
                problem = .badCorners
                working = false
                return
            }
            if turned, let other = SheetView(corners: corners, size: SIMD2(found.size.y, found.size.x)) { found = other }
            view = found
        }
        guard let view else { return }
        working = true
        let settings = settings, ready = grid, camera = camera
        task = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) { () -> (SheetGrid, Outcome, Problem?)? in
                let grid = ready ?? view.unlikePaper(pixels: photo.pixels, width: photo.width, height: photo.height)
                if Task.isCancelled { return nil }
                let (outcome, problem) = Self.outcome(grid, settings, camera: camera)
                return Task.isCancelled ? nil : (grid, outcome, problem)
            }
            let done = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, let self, let done else { return }
            (self.grid, self.outcome, self.problem) = done
            self.working = false
        }
    }

    nonisolated private static func outcome(_ grid: SheetGrid, _ settings: Settings, camera: (foot: SIMD2<Double>, height: Double)?) -> (Outcome, Problem?) {
        let level = settings.level ?? PhotoOutline.level(in: grid)
        let found = PhotoOutline.find(in: grid, level: level)
        let taken = found.objects.map { object in !settings.leftOut.contains(where: object.contains) }
        var own = zip(found.objects, taken).filter(\.1).flatMap { [$0.0.outer] + (settings.takesHoles ? $0.0.holes : []) }
        let any = !own.isEmpty
        if any, settings.thickness > 0, let camera {
            own = camera.height > settings.thickness * 1.5
                ? PhotoOutline.corrected(own, thickness: settings.thickness, foot: camera.foot, height: camera.height) : []
        }
        // Outlines that run together can leave a gap in their middle that is no hole of anything.
        let grown = PhotoOutline.grown(own, by: settings.clearance).filter { settings.takesHoles || !$0.isHole }
        let curves = OutlineCurves(grown)
        let problem: Problem? = found.objects.isEmpty ? (found.overEdge > 0 ? .overEdge : .noObject) : !any ? .allLeftOut : curves.count == 0 ? .tooThick : nil
        return (Outcome(level: level, found: found, taken: taken, own: own, curves: curves, sizes: own.filter { !$0.isHole }.map(\.extent),
                        soft: PhotoOutline.sharpness(in: grid, level: level) < 0.96), problem)
    }
}

extension DocumentModel {
    /// Opens the window, with the photo it had if there was one.
    func openPhotoOutline() {
        guard !importInProgress() else { return }
        if photoOutline == nil {
            photoOutline = PhotoOutlineSession(sheet: Preferences.unitSystemSetting.isUS ? .letter : .a4, clearance: photoOutlineClearance)
        }
        showPhotoOutline = true
    }

    /// The room a holder needs round an object taken from a photo: the user's own fit clearance, and what the photo is off by.
    var photoOutlineClearance: Double { Preferences.fitClearance(filament: nil) + PhotoOutlineSession.photoAllowance }

    /// Puts the outline in the sketch being edited, or else in a new one on the selected face or plane, as an SVG or DXF drawing goes.
    @discardableResult
    func insertPhotoOutline() -> Bool {
        guard let session = photoOutline, session.problem == nil, !session.working, let outcome = session.outcome, outcome.curves.count > 0 else { return false }
        return placeDrawing(outcome.curves.sketch(), named: "Outline", action: "Outline From Photo")
    }
}
