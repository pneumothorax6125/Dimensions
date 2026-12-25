// The size-5 bugs from the review of 22 December 2026, one test or more each (the Linear issue is named above each).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import CADKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@Suite(.serialized) @MainActor struct BigFixTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func box(_ id: String, _ name: String, u: String = "0", size: String = "20 mm", height: String = "10 mm") -> Feature {
        Feature(id: id, name: name, .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: u, width: size, length: size, height: height)))
    }

    private func sketch(_ id: String, _ name: String, at x: Double = 0, on plane: PlaneRef = .xy) -> Feature {
        var s = Sketch()
        s.addRectangle(x, 0, x + 10, 5)
        return Feature(id: id, name: name, .sketch(SketchFeature(plane: plane, sketch: s)))
    }

    private func open(_ features: [Feature]) async throws -> DocumentModel {
        var d = CADDocument()
        d.features = features
        let model = DocumentModel(document: d)
        try await settle(model)
        return model
    }

    /// DIM-53: a pick is a place in a list, so deleting the first body moved it to the next one.
    @Test func theSelectionStaysOnItsBodyWhenAnotherIsDeleted() async throws {
        let model = try await open([box("a", "Box1"), box("b", "Box2", u: "50 mm"), box("c", "Box3", u: "100 mm")])
        let second = try #require(model.meshes.firstIndex { $0.id == "b" })
        let face = try #require(model.meshes[second].mesh.faceNames.first)
        model.selection = [PickID(body: second, face: 0), PickID(wholeBody: second)]
        model.deleteFeature("a")
        try await settle(model)
        try #require(model.meshes.map(\.id) == ["b", "c"])
        #expect(model.selection == [PickID(body: 0, face: 0), PickID(wholeBody: 0)], "still Box2, now the first in the list")
        #expect(model.meshes[0].mesh.faceNames[0] == face)
        model.deleteFeature("b")
        try await settle(model)
        #expect(model.selection.isEmpty, "gone with the body, not on Box3")
    }

    /// DIM-53: the same for a plane.
    @Test func theSelectionStaysOnItsPlane() async throws {
        let model = try await open([
            Feature(id: "p", name: "Plane1", .plane(PlaneFeature(base: .xy, offset: "10 mm"))),
            Feature(id: "q", name: "Plane2", .plane(PlaneFeature(base: .xy, offset: "30 mm"))),
        ])
        let second = PickID(plane: OriginPlane.allCases.count + 1)
        try #require(model.name(of: second) == "Plane2")
        model.selection = [second]
        model.deleteFeature("p")
        try await settle(model)
        #expect(model.selection.map { model.name(of: $0) } == ["Plane2"])
    }

    /// DIM-63: Project on a sketch with no closed shape did nothing.
    @Test func projectingASketchWithNoShapeSaysWhy() async throws {
        let model = try await open([Feature(id: "s", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: Sketch())))])
        model.projectSketch("s")
        #expect(model.alert?.title.contains("Sketch1") == true)
    }

    /// DIM-63: a plane shown again on purpose was hidden every time its sketch was closed.
    @Test func aPlaneIsHiddenOnlyTheFirstTimeItsSketchIsDone() async throws {
        let model = try await open([
            Feature(id: "p", name: "Plane1", .plane(PlaneFeature(base: .xy, offset: "10 mm"))),
            sketch("s", "Sketch1", on: .plane("p")),
        ])
        model.editSketch("s")
        try await settle(model)
        try #require(model.sketchSession != nil)
        model.finishSketch()
        try await settle(model)
        #expect(model.document.hidden.contains("p"), "it has done its job")
        model.setHidden(["p"], false)
        model.editSketch("s")
        try await settle(model)
        model.finishSketch()
        try await settle(model)
        #expect(!model.document.hidden.contains("p"), "shown again on purpose, it stays")
    }

    /// DIM-63: Delete on a pattern's copies did nothing.
    @Test func deletingAPatternsCopySaysWhereToDeleteIt() async throws {
        var s = Sketch()
        let lines = s.addRectangle(0, 0, 10, 5).lines
        s.patterns = [SketchPatternDef(id: "p", sources: lines, countX: "2", spacingX: "20 mm", countY: "1")]
        let model = try await open([Feature(id: "s", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: s)))])
        model.editSketch("s")
        let session = try #require(model.sketchSession)
        let copy = try #require(session.sketch.curves.map(\.id).first { Sketch.isGenerated($0) })
        session.selection = [copy]
        _ = session.deleteSelection()
        #expect(session.message?.contains("pattern") == true)
    }

    /// DIM-85: in a photographed room the presets left the light where it was, and the chosen one never showed as chosen.
    @Test func aPresetTurnsAPhotographedRoom() throws {
        var s = RenderSettings()
        s.physicalLight = true
        s.environment = try #require(RenderSettings.Environment.allCases.first { $0.hdri != nil })
        s.apply(RenderSettings.Preset.studio)
        let studio = s.environmentRotation
        s.apply(RenderSettings.Preset.dramatic)
        #expect(s.environmentRotation != studio, "the light comes from the preset's side")
        #expect(s.matchingPreset == .dramatic)
        s.environmentRotation += 40
        #expect(s.matchingPreset == nil, "turned away, it is the user's own")
    }

    /// DIM-85: settings a traced picture doesn't use made it start again.
    @Test func aTracedPictureIgnoresWhatItDoesNotUse() {
        var a = RenderSettings()
        a.apply(.rayTraced)
        var b = a
        b.shadows.toggle(); b.softness = 0.9; b.noise = 0.7; b.occlusion = 0.1; b.contactShadows = 0.13
        #expect(a.traced == b.traced)
        b.brightness += 0.3
        #expect(a.traced != b.traced)
    }

    /// DIM-89: one body that can't be sliced left the others without their printed look.
    @Test func aBodyThatFailsLeavesTheOthersPrinted() async throws {
        struct Broken: Error {}
        actor First { var used = false; func take() -> Bool { defer { used = true }; return !used } }
        let first = First()
        let good = PrintedModelTests.fakeSlicer(PrintedModelTests.Calls())
        let printed = PrintedModel(slicer: { stl, presets in
            if await first.take() { throw Broken() }
            return try await good(stl, presets)
        }, presets: { .init(machine: "M", process: "P", filaments: ["F"]) }, debounce: .milliseconds(10))
        let bodies = [PrintedModelTests.body("a", SIMD3(-30, 5, 3), SIMD3(-10, 15, 3.4)),
                      PrintedModelTests.body("b", SIMD3(10, 5, 3), SIMD3(30, 15, 3.6))]
        printed.request(bodies, revision: 1, active: true)
        let end = Date().addingTimeInterval(30)
        while printed.beads(for: bodies).allSatisfy({ $0 == nil }), Date() < end {
            if case .failed = printed.status { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(printed.beads(for: bodies).compactMap { $0 }.count == 1)
    }

    /// DIM-76: a part from a newer version failed with a message about its data.
    @Test func aNewerFileSaysSo() throws {
        let json = Data(#"{"version": 9999, "parameters": [], "features": [{"id": "x", "name": "X", "kind": {"somethingNew": {}}}]}"#.utf8)
        do {
            _ = try CADDocument.decode(json)
            Issue.record("it opened")
        } catch {
            #expect(error.localizedDescription.contains("newer version"), "\(error.localizedDescription)")
        }
    }

    /// DIM-76: a printer side the field shows is the one the checks use.
    @Test func aPrinterSideOutsideTheRangeGoesToItsEnd() async throws {
        try await withOwnPrinterSettings { settings in
            settings.set(6000.0, forKey: Preferences.printerCustomX)
            settings.set(10.0, forKey: Preferences.printerCustomY)
            #expect(Preferences.printerCustomVolume.x == 5000)
            #expect(Preferences.printerCustomVolume.y == 10)
        }
    }

    /// DIM-63: a copied body lost its filament and the looks of its faces.
    @Test func aCopyKeepsItsFilamentAndFaceLooks() async throws {
        let plain = try await open([box("a", "Box1")])
        let face = try #require(plain.meshes[0].mesh.faceNames.last)
        let look = FaceAppearance(color: BodyColor(red: UInt8(10), green: UInt8(200), blue: UInt8(30)))
        var d = plain.document
        d.bodyFilaments["a"] = "PETG"
        d.faceAppearance["a"] = [face: look]
        let model = DocumentModel(document: d)
        try await settle(model)
        let board = NSPasteboard(name: NSPasteboard.Name("dimensions.test.\(UUID().uuidString)"))
        model.selection = [PickID(wholeBody: 0)]
        try #require(model.copyBodies(to: board))
        try #require(model.pasteBodies(from: board))
        try await settle(model)
        let copy = try #require(model.bodies.last)
        try #require(copy.id != "a")
        #expect(model.document.bodyFilaments[copy.id] == "PETG")
        let looks = model.document.faceAppearance[copy.id] ?? [:]
        #expect(looks.values.first == look && looks.count == 1)
        // The same face of the box: the pasted body lies where the first one does.
        let original = try #require(model.result?.body("a")).faceCenter(face)
        if let name = looks.keys.first { #expect(simd_distance(try copy.body.faceCenter(name), original) < 0.01) }
    }

    /// DIM-76: the planes had one name in the view and another in the menus and the Inspector.
    @Test func thePlanesHaveOneName() async throws {
        let model = try await open([box("a", "Box1")])
        let titles = model.paletteItems().map(\.title)
        for plane in OriginPlane.allCases {
            #expect(titles.contains("New Sketch on \(plane.label)"))
            #expect(model.planeName(plane.planeRef) == plane.label)
        }
    }

    /// DIM-63: what the sketch toolbar has was missing from the palette.
    @Test func thePaletteHasTheSketchTools() async throws {
        let model = try await open([sketch("s", "Sketch1")])
        model.editSketch("s")
        let titles = Set(model.paletteItems().map(\.title))
        for tool in ConstraintTool.allCases { #expect(titles.contains(tool.rawValue)) }
        #expect(titles.contains("Offset"))
    }
}
