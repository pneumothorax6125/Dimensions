// Print's buttons: This Side Down (and everything that must follow it), Fit, Order Summary and the way from a finding to Design.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@MainActor @Suite struct PrintToolsTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// 60 × 40 × 20 mm, lying as it prints best.
    private func box(_ extra: [Feature] = []) async throws -> DocumentModel {
        var d = CADDocument()
        d.features = [Feature(id: "a", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "60 mm", length: "40 mm", height: "20 mm")))] + extra
        let model = DocumentModel(document: d)
        try await settle(model)
        return model
    }

    /// The flat face of body `b` looking along `way`.
    private func face(_ model: DocumentModel, _ way: SIMD3<Double>, body b: Int = 0) throws -> PickID {
        let body = try #require(model.result?.bodies[b]).body
        let names = model.meshes[b].mesh.faceNames
        let i = try #require(names.indices.first { ((try? body.faceFrame(names[$0]))?.normal).map { simd_dot($0, way) > 0.99 } ?? false })
        return PickID(body: b, face: i)
    }

    private func size(_ model: DocumentModel) throws -> SIMD3<Double> { try #require(model.printScene?.placedSizes.first) }

    @Test func theSideClickedLiesOnTheBedAndTheDesignStays() async throws {
        let model = try await box()
        let undo = UndoManager()
        model.undoManager = undo
        model.setWorkspace(.print)
        #expect(abs(try size(model).z - 20) < 0.01)
        let features = model.document.features
        model.toggleSideDownPick()
        #expect(model.pickingSideDown && model.cursorPrompt == DocumentModel.sideDownPrompt)
        model.click(try face(model, SIMD3(1, 0, 0)), additive: false)
        #expect(!model.pickingSideDown)
        #expect(abs(try size(model).z - 60) < 0.01, "it stands on the end that was clicked")
        #expect(try #require(model.printScene?.pose(of: "a")).turn.act(SIMD3(1, 0, 0)).z < -0.999, "that end, not the other")
        #expect(model.document.features == features && !model.isRegenerating)
        #expect(model.pickedSides == ["a"])
        undo.undo()
        #expect(model.pickedSides.isEmpty)
        #expect(abs(try size(model).z - 20) < 0.01)
    }

    /// With a face selected, This Side Down dropped it and asked for one.
    @Test func aSelectedFaceIsTheSideThatGoesDown() async throws {
        let model = try await box()
        model.setWorkspace(.print)
        model.click(try face(model, SIMD3(1, 0, 0)), additive: false, whole: true)
        model.toggleSideDownPick()
        #expect(model.pickingSideDown && model.sideDownNote == nil, "with the whole part picked the side is still asked for, with no complaint")
        model.endSideDownPick()
        model.click(try face(model, SIMD3(1, 0, 0)), additive: false)
        model.toggleSideDownPick()
        #expect(!model.pickingSideDown && model.selection.isEmpty)
        #expect(abs(try size(model).z - 60) < 0.01, "it stands on the end that was selected")
        model.click(try face(model, SIMD3(0, 1, 0)), additive: false)
        model.pickGoodFace()
        #expect(model.pickingGoodFace && model.document.printGoodFaces.isEmpty, "the good face is still asked for")
        #expect(abs(try size(model).z - 60) < 0.01)
    }

    /// A tall part stood on its end reached out of the picture.
    @Test func aPartPutOnAnotherSideStaysInView() async throws {
        let model = try await box()
        model.setWorkspace(.print)
        model.pickSideDown(try face(model, SIMD3(1, 0, 0)))
        guard case .reveal(let lo, let hi, let whole, let all)? = model.cameraCommand?.command else { Issue.record("the camera was not told"); return }
        #expect(abs(hi.z - lo.z - 60) < 0.1, "as it stands now")
        // Framed lying down, its foot can be seen and its top can't: that is not enough.
        let size = CGSize(width: 1200, height: 700)
        var camera = Camera()
        camera.visibleFraction = SIMD2(0.7, 0.85)
        camera.fit(min: lo, max: SIMD3(hi.x, hi.y, lo.z + 5), aspect: Float(size.width / size.height))
        #expect(camera.shows(min: lo, max: hi, viewSize: size) && !camera.shows(min: lo, max: hi, viewSize: size, all: all))
        camera.fit(min: whole.min, max: whole.max, aspect: Float(size.width / size.height))
        #expect(camera.shows(min: lo, max: hi, viewSize: size, all: all), "framed it is all there")
    }

    @Test func automaticGoesBackToTheBestSide() async throws {
        let model = try await box()
        model.setWorkspace(.print)
        model.pickSideDown(try face(model, SIMD3(0, 1, 0)))
        #expect(abs(try size(model).z - 40) < 0.01)
        model.clearPickedSides()
        #expect(model.document.printDown.isEmpty)
        #expect(abs(try size(model).z - 20) < 0.01)
    }

    @Test func aSlantedFaceLiesFlatOnTheBed() async throws {
        let turned = Feature(id: "r", name: "Rotate1", .rotate(RotateFeature(bodies: ["a"], axis: .y, angle: "30 deg")))
        let model = try await box([turned])
        model.setWorkspace(.print)
        let slant = SIMD3<Double>(sin(.pi / 6), 0, cos(.pi / 6))
        let pick = try (try? face(model, slant)) ?? face(model, SIMD3(-slant.x, 0, slant.z))
        model.pickSideDown(pick)
        #expect(abs(try size(model).z - 20) < 0.01)
    }

    @Test func aRoundFaceKeepsAsking() async throws {
        var d = CADDocument()
        d.features = [Feature(id: "c", name: "Cylinder1", .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, height: "30 mm", diameter: "20 mm")))]
        let model = DocumentModel(document: d)
        try await settle(model)
        model.setWorkspace(.print)
        model.toggleSideDownPick()
        let body = try #require(model.result?.bodies.first).body
        let names = model.meshes[0].mesh.faceNames
        let round = try #require(names.indices.first { (try? body.faceFrame(names[$0])) == nil })
        model.click(PickID(body: 0, face: round), additive: false)
        #expect(model.pickingSideDown && model.document.printDown.isEmpty)
        #expect(model.sideDownPrompt.contains("flat"))
        model.setWorkspace(.design)
        #expect(!model.pickingSideDown, "leaving Print stops the asking")
    }

    /// The export, the file and the strength test all take the side that was picked.
    @Test func everythingFollowsThePickedSide() async throws {
        let model = try await box()
        model.setWorkspace(.print)
        model.pickSideDown(try face(model, SIMD3(1, 0, 0)))
        #expect(model.pickedLayersUp["a"].map { simd_distance($0, SIMD3(-1, 0, 0)) < 1e-6 } == true)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("side-\(UUID()).stl")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(model.write(model.printBodies, format: .stl, to: url, layOut: true))
        let written = try #require(try KBody.importSTL(try Data(contentsOf: url), featureID: "p").bounds)
        #expect(abs(written.min.z) < 0.01 && abs(written.max.z - 60) < 0.01, "written standing on its end")

        let saved = try JSONEncoder().encode(model.document)
        #expect(try JSONDecoder().decode(CADDocument.self, from: saved).printDown == model.document.printDown)
        #expect(!String(decoding: try JSONEncoder().encode(CADDocument()), as: UTF8.self).contains("printDown"), "an untouched part's file stays as it was")
    }

    @Test func aFaceThatIsGoneMeansAutomatic() async throws {
        let model = try await box()
        model.setWorkspace(.print)
        model.mutate("Test") { $0.printDown["a"] = "no such face" }
        #expect(model.pickedSides.isEmpty)
        #expect(abs(try size(model).z - 20) < 0.01)
    }

    @Test func theOrderSaysWhatAPrintServiceNeeds() async throws {
        let model = try await box()
        model.setWorkspace(.print)
        model.applyFilament(.init(name: "Test Orange", color: BodyColor(hex: "#F5A623")!, code: "x"), line: "PETG", finish: .basic, to: ["a"])
        let order = try #require(model.orderSummary(quantity: 3))
        #expect(order.text.contains("Quantity: 3"))
        #expect(order.text.contains("Size: 60 × 40 × 20 mm") || order.text.contains("Size: 40 × 60 × 20 mm"), "\(order.text)")
        #expect(order.text.contains("Material: PETG, #F5A623"), "\(order.text)")
        #expect(order.text.contains("mm layers") && order.text.contains("% infill"))
        #expect(order.text.contains("each time the file is printed)"), "the weight of all three, and of one")
        // It said 17 g of a part Bambu Studio had sliced at 40.
        let sliced = PrintEstimator.Status.ready(PrintEstimate(seconds: 60, grams: 40))
        #expect(model.orderSummary(estimate: sliced)?.weight == "about 40 g")
        model.setPrintCount(2, of: "a")
        #expect(model.orderSummary(estimate: sliced)?.weight == "about 40 g", "the slice is of both, and so is the file")
        model.setPrintCount(1, of: "a")
        let top = try face(model, SIMD3(0, 0, 1)), name = model.meshes[0].mesh.faceNames[Int(top.raw & 0xFFFFF)]
        model.mutate("Paint") { $0.faceAppearance["a"] = [name: FaceAppearance(color: BodyColor(hex: "#0A7AFF")!)] }
        let painted = try #require(model.orderSummary())
        #expect(painted.text.contains("Material: PETG, #F5A623 and #0A7AFF"), "a painted face is another filament to load: \(painted.text)")
        model.setHidden(["a"], true)
        #expect(model.orderSummary() == nil)
    }

    @Test func theFitPanelNamesTheHolesByTheirDots() {
        #expect(FitPanel.holeWords(dots: 1, clearance: 0.1) == "1 dot: 0.1 mm each side")
        #expect(FitPanel.holeWords(dots: 3, clearance: 0.2) == "3 dots: 0.2 mm each side")
    }

    /// A finding about faces has a button that goes to them in Design.
    @Test func aThinWallIsShownInDesign() async throws {
        var d = CADDocument()
        d.features = [Feature(id: "w", name: "Wall", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "40 mm", length: "0.8 mm", height: "20 mm")))]
        let model = DocumentModel(document: d)
        try await settle(model)
        model.setWorkspace(.print)
        let thin = try #require(model.printFindings().first { $0.code == "THIN_WALL" })
        let before = model.cameraCommand?.revision ?? 0
        let remedy = try #require(PrintCheckPanel.remedy(thin, model))
        #expect(remedy.title == "Show in Design")
        remedy.action()
        #expect(model.workspace == .design)
        #expect(model.selection.count == 2 && model.selection.allSatisfy(\.isFace))
        #expect((model.cameraCommand?.revision ?? 0) > before)
    }
}
