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

    @Test func aBoltLiftsOffOverItsHead() {
        let boxes: [(min: SIMD3<Float>, max: SIMD3<Float>)] = [(SIMD3(0, 0, 0), SIMD3(40, 40, 20)), (SIMD3(0, 0, 20), SIMD3(40, 40, 24)), (SIMD3(17, 17, 12), SIMD3(23, 23, 27))]
        let out = ExplodedView.offsets(boxes: boxes, amount: 0.6, fasteners: [nil, nil, SIMD3(0, 0, 1)])
        #expect(out[0] == .zero && out[1].z > 0)
        #expect(boxes[2].min.z + out[2].z > boxes[1].max.z + out[1].z, "its tip is over the lid: \(out)")
    }
}
