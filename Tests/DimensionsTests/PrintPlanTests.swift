// Copies on the plate, where the user put them, and what is printed already.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@MainActor @Suite struct PrintPlanTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// Two boxes, 40 and 20 mm wide, in Print.
    private func boxes() async throws -> DocumentModel {
        var d = CADDocument()
        d.features = [Feature(id: "a", name: "A", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "40 mm", length: "40 mm", height: "10 mm"))),
                      Feature(id: "b", name: "B", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "100 mm", width: "20 mm", length: "20 mm", height: "10 mm")))]
        let model = DocumentModel(document: d)
        try await settle(model)
        model.setWorkspace(.print)
        return model
    }

    private func overlap(_ scene: PrintScene) -> Bool {
        let boxes = scene.plates.bodies.indices.compactMap { scene.box($0) }
        return boxes.indices.contains { i in boxes.indices.contains { j in
            j > i && min(boxes[i].max.x, boxes[j].max.x) - max(boxes[i].min.x, boxes[j].min.x) > 0.1
                && min(boxes[i].max.y, boxes[j].max.y) - max(boxes[i].min.y, boxes[j].min.y) > 0.1
        } }
    }

    @Test func copiesLieBesideEachOtherAndCountEverywhere() async throws {
        let model = try await boxes()
        let undo = UndoManager()
        model.undoManager = undo
        let one = try #require(model.filamentGrams())
        model.setPrintCount(4, of: "b")
        let scene = try #require(model.printScene)
        #expect(scene.placedIDs == ["a", "b", "b", "b", "b"] && scene.ids == ["a", "b"])
        #expect(!overlap(scene))
        #expect(model.printShownMeshes.map(\.id) == ["a", "b", "b", "b", "b"])
        #expect(try #require(model.filamentGrams()) > one * 1.2)
        #expect(model.orderSummary()?.text.contains("- Body2 × 4:") == true, "\(model.orderSummary()?.text ?? "")")
        #expect(model.orderSummary()?.text.contains("Pieces in the file: 5") == true)
        undo.undo()
        #expect(model.printScene?.placedIDs == ["a", "b"])
    }

    @Test func theFileHoldsTheCopies() async throws {
        let model = try await boxes()
        model.setPrintCount(3, of: "b")
        let folder = FileManager.default.temporaryDirectory.appending(path: "plan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "all.3mf")
        #expect(model.write(model.printBodies, format: .threeMF, to: file, layOut: true))
        let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        #expect(text.contains("name=\"Body2\"") && text.contains("name=\"Body2 2\"") && text.contains("name=\"Body2 3\"") && !text.contains("Body1 2"))
        let apart = model.writeIndividually(model.printBodies, format: .stl, into: folder, layOut: true)
        #expect(apart.map(\.lastPathComponent) == ["Body1.stl", "Body2 x3.stl"])
    }

    @Test func aDraggedBodyStaysWhereItWasPut() async throws {
        let model = try await boxes()
        let before = try #require(model.printScene)
        let a = try #require(before.box(0)), b = try #require(before.box(1))
        let top = SIMD3((b.min.x + b.max.x) / 2, (b.min.y + b.max.y) / 2, 200.0), down = SIMD3(0.0, 0, -1)
        #expect(!model.beginPlateDrag(origin: SIMD3(-50, -50, 200), direction: down, body: nil))
        #expect(model.beginPlateDrag(origin: top, direction: down, body: nil))
        model.dragOnPlate(origin: top + SIMD3(0, 40, 0), direction: down)
        #expect(model.explodeOffsets == [.zero, SIMD3(0, 40, 0)], "it follows the mouse")
        model.endPlateDrag()
        let after = try #require(model.printScene)
        #expect(simd_length(try #require(after.box(1)).min - (b.min + SIMD3(0, 40, 0))) < 0.11)
        #expect(simd_length(try #require(after.box(0)).min - a.min) < 0.11, "the other one stays")
        #expect(model.plateArrangedByHand && model.plateTrouble == nil)
        // It is in the file, and comes back.
        let back = try JSONDecoder().decode(CADDocument.self, from: JSONEncoder().encode(model.document))
        #expect(back.printPlan == model.document.printPlan && back.printPlan.places["b"]?.count == 1)
        model.arrangePlateAgain()
        #expect(!model.plateArrangedByHand)
        #expect(simd_length(try #require(model.printScene?.box(1)).min - b.min) < 0.01)
    }

    @Test func draggedPastTheEdgeItGoesOnTheNextPlate() async throws {
        let model = try await boxes()
        let bed = Preferences.printerVolume
        let b = try #require(model.printScene?.box(1)), top = SIMD3((b.min.x + b.max.x) / 2, (b.min.y + b.max.y) / 2, 200.0), down = SIMD3(0.0, 0, -1)
        #expect(model.beginPlateDrag(origin: top, direction: down, body: "b"))
        model.dragOnPlate(origin: top + SIMD3(bed.x + 2 * PrintLayout.gap, 0, 0), direction: down)
        model.endPlateDrag()
        #expect(model.printScene?.plates.count == 2 && model.printScene?.plates.plate == [0, 1])
        #expect(model.plateTrouble == nil)
    }

    @Test func twoInEachOthersWayAreNamed() async throws {
        let model = try await boxes()
        model.mutate("test") { doc in
            doc.printPlan.places = ["a": [PrintPlace(x: 60, y: 60)], "b": [PrintPlace(x: 65, y: 65)]]
        }
        #expect(model.plateTrouble == "Body1 and Body2 may be in each other's way on the plate.")
        model.mutate("test") { $0.printPlan.places["b"] = [PrintPlace(x: 2, y: 100)] }
        #expect(model.plateTrouble == "Body2 sticks out over the edge of the plate.")
    }

    @Test func whatIsPrintedIsKeptUntilTheBodyChanges() async throws {
        let model = try await boxes()
        model.setPrintCount(2, of: "b")
        model.markPrint(.printedOne, of: ["b"])
        model.markPrint(.failedOne, of: ["b"])
        let b = try #require(model.bodies.last)
        #expect(model.progressWords(of: b) == "1 of 2 printed, 1 failed" && !model.isPrinted(b))
        model.markPrint(.printedOne, of: ["b"])
        #expect(model.isPrinted(b))
        model.hidePrinted()
        #expect(model.printBodies.map(\.id) == ["a"])
        model.mutate("test") { doc in
            if case .primitive(var p) = doc.features[1].kind { p.height = "15 mm"; doc.features[1].kind = .primitive(p) }
        }
        try await settle(model)
        let changed = try #require(model.bodies.last)
        #expect(model.progressWords(of: changed) == "Changed since it was printed" && !model.isPrinted(changed))
    }

    // MARK: colours and painting

    private func click(_ model: DocumentModel, _ body: Int, _ face: String) throws {
        let n = try #require(model.meshes[body].mesh.faceNames.firstIndex(of: face))
        model.click(PickID(body: model.meshes[body].index, face: n), additive: false)
    }

    @Test func aColourChangeShowsOnThePlateAndGoesInTheFile() async throws {
        let model = try await boxes()
        model.addColorChange(to: "a")
        let change = try #require(model.document.printChoices.colorChanges(of: "a").first)
        #expect(change.height == 5 || abs(change.height - 5) < 0.11, "\(change)")
        #expect(model.document.bodyColors["a"] != nil && model.document.bodyColors["a"] != change.color, "what is under it needs a colour as well")
        #expect(model.printShownMeshes.map(\.id) == ["a", "a", "b"] && model.shownColors == [model.document.bodyColors["a"], change.color, nil])
        let zs = model.printShownMeshes[1].mesh.positions.enumerated().filter { $0.offset % 3 == 2 }.map(\.element)
        #expect(abs((zs.min() ?? 0) - Float(change.height)) < 1e-3 && abs((zs.max() ?? 0) - 10) < 1e-3)
        #expect(model.printSlots.count == 2 && model.colorCost.changes > 15, "B beside it stays on the first filament, so they swap in every layer from there")
        model.mutate("Hide") { $0.hidden.insert("b") }
        #expect(model.printShownMeshes.count == 2 && model.colorCost.changes == 1, "\(model.colorCost)")
        // The two swap places.
        model.setSlot(1, of: change.color)
        #expect(model.printSlots.first == change.color && model.printSlots.count == 2)
        model.replace(change, with: ColorChange(body: "a", height: 50, color: change.color))
        #expect(model.printShownMeshes.count == 1 && model.colorCost.changes == 0, "over the top of it")
    }

    @Test func paintedFacesAreKeptAndTakenOffAgain() async throws {
        let model = try await boxes()
        model.startPainting(.fuzzy)
        try click(model, 0, "a.right")
        #expect(model.facePaint == [FacePaint(body: "a", face: "a.right", fuzzy: true)])
        #expect(model.paintLooks(for: model.visibleMeshes)?.first?.count == 1)
        model.startPainting(.ironed)
        try click(model, 0, "a.right")
        #expect(model.paintNote?.contains("straight up") == true && model.facePaint.first?.ironed == false)
        try click(model, 0, "a.top")
        #expect(model.facePaint.count == 2)
        model.startPainting(.plain)
        try click(model, 0, "a.right")
        try click(model, 0, "a.top")
        #expect(model.facePaint.isEmpty && model.document.printChoices.isEmpty)
        let blue = BodyColor(hex: "#0000FF")!
        model.startPainting(.color(blue))
        try click(model, 0, "a.top")
        #expect(model.faceColors(of: "a") == ["a.top": blue])
        model.setWorkspace(.design)
        #expect(model.paintBrush == nil)
    }

    @Test func finerLayersAndVases() async throws {
        let model = try await boxes()
        model.addLayerRange(to: "a")
        let range = try #require(model.document.printChoices.layerRanges(of: "a").first)
        #expect(range.to == 10 && abs(range.from - 5) < 0.11 && range.layer < model.printLayerHeight)
        model.replace(range, with: LayerRange(body: "a", from: 9, to: 8, layer: 0.1))
        #expect(model.document.printChoices.layerRanges(of: "a") == [range], "the wrong way round")
        #expect(model.vaseProblem?.contains("one vase on a plate") == true)
        model.mutate("Hide") { $0.hidden.insert("b") }
        #expect(model.vaseProblem == nil, "\(model.vaseProblem ?? "")")
        model.startPainting(.open)
        try click(model, 0, "a.right")
        #expect(model.paintNote?.contains("lying down") == true && model.facePaint.isEmpty)
        try click(model, 0, "a.top")
        #expect(model.facePaint.first?.open == true)

        // A tube is hollow: only its outside would be printed.
        var d = CADDocument()
        d.features = [Feature(id: "a", name: "A", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "40 mm", length: "40 mm", height: "10 mm"))),
                      Feature(id: "s", name: "S", .shell(ShellFeature(body: "a", faces: [FaceRef(body: "a", face: "a.top")], thickness: "2 mm")))]
        let cup = DocumentModel(document: d)
        try await settle(cup)
        cup.setWorkspace(.print)
        #expect(cup.vaseProblem?.contains("hollow") == true)
    }

    @Test func anInlayPrintsInsideItsBody() async throws {
        let model = try await boxes()
        var s = Sketch()
        s.addRectangle(5, 5, 15, 15)
        model.mutate("Sketch") { $0.addFeature(Feature(id: "s", name: "S", .sketch(SketchFeature(plane: .face(FaceRef(body: "a", face: "a.top")), sketch: s)))) }
        try await settle(model)
        model.selectedFeature = "s"
        #expect(model.inlaySketch?.sketch == "s")
        let before = try #require(model.bodies.first?.body.volume)
        model.makeInlay()
        try await settle(model)
        try #require(model.result?.errors.isEmpty == true && model.bodies.count == 3, "\(model.result?.errors ?? [:])")
        let inlay = try #require(model.bodies.first { model.isInlay($0.id) })
        #expect(abs(inlay.body.volume + model.bodies[0].body.volume - before) < 0.01, "it fills the pocket exactly")
        let b = try #require(inlay.body.bounds), a = try #require(model.bodies[0].body.bounds)
        #expect(abs(b.max.z - a.max.z) < 1e-6, "flush with the face")
        let scene = try #require(model.printScene)
        #expect(scene.groups.count == 2)
        #expect(model.printSlots.count == 2 && model.colorCost.changes >= 2)
        let url = FileManager.default.temporaryDirectory.appending(path: "inlay-\(UUID().uuidString).3mf")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(model.write(model.printBodies, format: .threeMF, to: url, layOut: true))
        let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        #expect(text.components(separatedBy: "<item ").count - 1 == 2, "the inlay is no object of its own")
    }

    @Test func aBoltLiftsOffOverItsHead() {
        let boxes: [(min: SIMD3<Float>, max: SIMD3<Float>)] = [(SIMD3(0, 0, 0), SIMD3(40, 40, 20)), (SIMD3(0, 0, 20), SIMD3(40, 40, 24)), (SIMD3(17, 17, 12), SIMD3(23, 23, 27))]
        let out = ExplodedView.offsets(boxes: boxes, amount: 0.6, fasteners: [nil, nil, SIMD3(0, 0, 1)])
        #expect(out[0] == .zero && out[1].z > 0)
        #expect(boxes[2].min.z + out[2].z > boxes[1].max.z + out[1].z, "its tip is over the lid: \(out)")
    }
}
