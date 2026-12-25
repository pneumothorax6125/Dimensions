// What the size-5 issues added: print settings kept with a part, asking before a delete, notes about what a step left out, picks read
// from the picture already shown, and render settings shared by the open parts.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import CADKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@Suite(.serialized) @MainActor struct BigFeatureTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func box(_ id: String, _ name: String, u: String = "0", size: String = "20 mm") -> Feature {
        Feature(id: id, name: name, .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: u, width: size, length: "20 mm", height: "10 mm")))
    }

    private func sketch(_ id: String, _ name: String, at x: Double = 0) -> Feature {
        var s = Sketch()
        s.addRectangle(x, 0, x + 10, 5)
        return Feature(id: id, name: name, .sketch(SketchFeature(plane: .xy, sketch: s)))
    }

    private func open(_ features: [Feature], parameters: [Parameter] = []) async throws -> DocumentModel {
        var d = CADDocument()
        d.parameters = parameters
        d.features = features
        let model = DocumentModel(document: d)
        try await settle(model)
        return model
    }

    private func width(_ model: DocumentModel) -> String? {
        guard case .primitive(let p)? = model.document.features.first(where: { $0.id == "a" })?.kind else { return nil }
        return p.width
    }

    // MARK: DIM-57

    @Test func deletingAStepInUseAsksFirst() async throws {
        let model = try await open([sketch("s", "Sketch1"), Feature(id: "e", name: "Extrude1", .extrude(ExtrudeFeature(
            sketch: "s", profiles: [ProfileRef(curves: [], hintU: 5, hintV: 2)], extent: .distance("5 mm"))))])
        var asked: [DeleteQuestion] = []
        model.confirmDelete = { asked.append($0); return .cancel }
        model.askThenDeleteFeature("s")
        #expect(model.document.features.count == 2, "Cancel keeps it")
        #expect(asked.first?.title == "Delete Sketch1?" && asked.first?.message.contains("Extrude1") == true)
        #expect(asked.first?.value == nil)
        model.askThenDeleteFeature("e")
        #expect(asked.count == 1 && model.document.features.map(\.id) == ["s"], "nothing uses the extrude: it goes at once")
    }

    @Test func aDeletedParameterCanLeaveItsNumber() async throws {
        let model = try await open([box("a", "Box1", size: "w * 2")], parameters: [Parameter("w", "15 mm"), Parameter("unused", "1 mm")])
        let volume = try #require(model.result?.body("a")?.volume)
        var asked: [DeleteQuestion] = []
        var answer = DeleteQuestion.Answer.cancel
        model.confirmDelete = { asked.append($0); return answer }
        model.askThenRemoveParameter("unused")
        #expect(asked.isEmpty && model.document.parameters.map(\.name) == ["w"])
        model.askThenRemoveParameter("w")
        #expect(asked.last?.value == "15 mm" && model.document.parameters.count == 1)
        answer = .keepValue
        model.askThenRemoveParameter("w")
        try await settle(model)
        #expect(model.document.parameters.isEmpty && width(model) == "(15 mm) * 2", "\(width(model) ?? "")")
        #expect(model.result?.errors.isEmpty == true)
        #expect(abs((model.result?.body("a")?.volume ?? 0) - volume) < 1e-6, "the part is as it was")
    }

    // MARK: DIM-55

    @Test func anExtrudeSaysWhatItLeftOut() async throws {
        let model = try await open([sketch("s", "Sketch1"), sketch("t", "Sketch2", at: 30)])
        model.selection = model.allProfilePicks(of: "s") + model.allProfilePicks(of: "t")
        try #require(model.selection.count == 2)
        model.run(.extrude)
        let id = try #require(model.document.features.last?.id)
        #expect(model.handleNote?.feature == id)
        #expect(model.handleNote?.text.contains("Sketch2") == true, "\(model.handleNote?.text ?? "no note")")
    }

    @Test func aShellSaysWhichFacesItLeftOut() async throws {
        let model = try await open([box("a", "Box1"), box("b", "Box2", u: "50 mm")])
        model.selection = [PickID(body: 0, face: 0), PickID(body: 1, face: 0)]
        model.run(.shell)
        #expect(model.handleNote?.text.contains("1 face of another body") == true, "\(model.handleNote?.text ?? "no note")")
        guard case .shell(let shell)? = model.document.features.last?.kind else { Issue.record("no shell was made"); return }
        #expect(shell.faces.count == 1)
    }

    // MARK: DIM-63

    @Test func aHoleGetsItsDepthBack() async throws {
        let face = try await open([box("a", "Box1")])
        let model = try await open([box("a", "Box1"), Feature(id: "h", name: "Hole1", .hole(HoleFeature(
            face: FaceRef(body: "a", face: try #require(face.meshes[0].mesh.faceNames.first)), u: "0", v: "0", diameter: "4 mm", depth: "6 mm")))])
        func depth() -> String? {
            guard case .hole(let h)? = model.document.features.last?.kind else { return "no hole" }
            return h.depth
        }
        model.setHoleThrough(true, of: "h")
        #expect(depth() == nil)
        model.setHoleThrough(false, of: "h")
        #expect(depth() == "6 mm")
    }

    // MARK: DIM-92

    @Test func printSettingsStayWithThePart() async throws {
        var d = CADDocument()
        d.features = [box("a", "Box1")]
        let plain = try d.encoded()
        #expect(!String(decoding: plain, as: UTF8.self).contains("printChoices"), "a part without any is written as before")
        d.printChoices = PrintChoices(walls: 4, infill: 0.4, layerHeight: 0.28, supports: true)
        #expect(try CADDocument.decode(d.encoded()).printChoices == d.printChoices)
        let model = DocumentModel(document: d)
        model.printSettings = { BambuStudioProcess(name: "Mine", layerHeight: 0.2, lineWidth: 0.42, wallLoops: 2, infill: 0.15) }
        let p = try #require(model.printProcess)
        #expect(p.wallLoops == 4 && p.infill == 0.4 && p.layerHeight == 0.28 && p.lineWidth == 0.42, "its own over the ones picked in Bambu Studio")
        model.setPrintChoice("Change Walls") { $0 = PrintChoices() }
        #expect(model.printProcess?.wallLoops == 2)
    }

    // MARK: DIM-87

    /// Moving the pointer over a still view drew a frame for each pick.
    @Test func pointingAtAStillViewDrawsNothing() async throws {
        let model = try await open([box("a", "Box1")])
        let (_, renderer, view) = try await RenderViewTests().render(model, name: "still", settings: nil, grid: false, target: SIMD3(0, 0, 5))
        var picks: [UInt32] = []
        renderer.onPick = { id, _ in picks.append(id) }
        renderer.edgesPickable = model.edgesCanBePicked
        let middle = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
        func pick(at p: NSPoint) async throws -> UInt32 {
            let before = picks.count
            view.requestPick(at: p)
            for _ in 0..<500 where picks.count == before {
                if renderer.pickRequest != nil { view.draw(view.bounds) }  // it waits for a frame (a busy GPU skips one now and then)
                try await Task.sleep(for: .milliseconds(5))
            }
            return try #require(picks.count > before ? picks.last : nil)
        }
        // The first may need a frame that keeps its IDs; from then on none is drawn.
        let first = try await pick(at: middle)
        view.needsDisplay = false
        let drawn = renderer.gpuFrames
        #expect(try await pick(at: middle) == first && first != 0, "the same face, read from the shown picture")
        #expect(try await pick(at: NSPoint(x: 2, y: 2)) == 0, "and nothing in the corner")
        #expect(renderer.gpuFrames == drawn, "no frame was drawn for them")
        renderer.camera.yaw += 0.3
        #expect(!renderer.pickFromShownPicture(SIMD2(10, 10), in: view), "the view turned: the shown picture won't do")
    }

    // MARK: DIM-89

    @Test func openPartsShareTheRenderSettings() async throws {
        var written: [RenderSettings] = []
        let keeper = RenderSettingsKeeper(pause: .milliseconds(200)) { written.append($0) }
        let a = DocumentModel(), b = DocumentModel(), alone = DocumentModel()
        for m in [a, b, alone] { m.renderKeeper = keeper }
        keeper.join(a)
        keeper.join(b)
        let before = alone.renderSettings
        for i in 1...5 { a.renderSettings.brightness = 0.1 * Double(i) }
        #expect(b.renderSettings == a.renderSettings && alone.renderSettings == before)
        #expect(written.isEmpty, "nothing is written while the slider moves")
        for _ in 0..<400 where written.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(written == [a.renderSettings], "once, when it has stopped")
    }

    @Test func thingsMoveAtTheScreensPace() {
        #expect(FramePace.wait(framesPerSecond: 60) < .milliseconds(16) && FramePace.wait(framesPerSecond: 60) > .milliseconds(12))
        #expect(FramePace.wait(framesPerSecond: 120) < .milliseconds(8.4))
        #expect(FramePace.wait(framesPerSecond: 0) == FramePace.wait(framesPerSecond: 30), "a screen that doesn't say")
    }

    // MARK: DIM-76

    @Test func aSaveDoesNotMakeADarkPictureOld() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("recent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let light = folder.appendingPathComponent("light.png"), dark = folder.appendingPathComponent("dark.png"), file = folder.appendingPathComponent("part")
        let d = CADDocument()
        try Data([1, 2, 3]).write(to: light)
        try Data([9]).write(to: dark)
        try d.encoded(thumbnail: Data([1, 2, 3])).write(to: file)
        #expect(RecentPictures.isCurrent(dark: dark, light: light, file: file))
        try d.encoded(thumbnail: Data([4, 5, 6])).write(to: file)
        #expect(!RecentPictures.isCurrent(dark: dark, light: light, file: file), "changed somewhere else: its picture is another")
    }
}
