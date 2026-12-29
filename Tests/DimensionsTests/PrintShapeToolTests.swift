// Print Shape as it is used: press, click, change a parameter, undo, and a refusal that changes nothing. And the print check's own fixes.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@MainActor @Suite struct PrintShapeToolTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func open(_ features: [Feature]) async throws -> (model: DocumentModel, undo: UndoManager) {
        let model = DocumentModel(document: CADDocument(features: features)), undo = UndoManager()
        try await settle(model)
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        model.undoManager = undo
        return (model, undo)
    }

    private func box(_ w: Double, _ l: Double, _ h: Double) -> Feature {
        Feature(id: "a", name: "Box", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "\(w) mm", length: "\(l) mm", height: "\(h) mm")))
    }

    /// A block with a hole through it, from side to side or from top to bottom.
    private func block(_ d: Double, sideways: Bool, _ change: (inout HoleFeature) -> Void = { _ in }) async throws -> [Feature] {
        let b = box(40, 40, 30), name = sideways ? "a.right" : "a.bottom"
        let frame = try #require(try await open([b]).model.result?.body("a")).faceFrame(name)
        let off = (sideways ? SIMD3<Double>(20, 0, 15) : .zero) - frame.origin
        var h = HoleFeature(face: FaceRef(body: "a", face: name), u: "\(simd_dot(off, frame.xAxis)) mm", v: "\(simd_dot(off, frame.yAxis)) mm", diameter: "\(d) mm", depth: nil)
        change(&h)
        return [b, Feature(id: "h", name: "Hole1", .hole(h))]
    }

    /// A click along a ray, on the face of the body it meets first.
    private func click(_ model: DocumentModel, from origin: SIMD3<Double>, _ direction: SIMD3<Double>) async throws {
        model.clickRay = (origin, direction); model.clickRayNext = (origin + SIMD3(0.01, 0.01, 0), direction)
        let body = try #require(model.result?.body("a")), mesh = try #require(model.meshes.first)
        let hits = mesh.mesh.faceNames.enumerated().compactMap { k, name in body.faceHit(name, origin: origin, direction: direction).map { (k, simd_distance($0, origin)) } }
        model.click(PickID(body: 0, face: try #require(hits.min { $0.1 < $1.1 }).0), additive: false)
        try await settle(model)
    }

    private func shapes(_ model: DocumentModel) -> [PrintShapeFeature] {
        model.document.features.compactMap { f in if case .printShape(let s) = f.kind { s } else { nil } }
    }

    /// Cancel took the shape away and left its parameters in the list, so the next one's were called HoneycombHole2.
    @Test func cancelTakesTheParametersAwayToo() async throws {
        let (model, _) = try await open([box(60, 40, 3)])
        model.mutate("Add Parameter") { $0.parameters = [Parameter("Mine", "5 mm")] }
        try await settle(model)
        model.startPrintShape(.honeycomb)
        try await click(model, from: SIMD3(0, 0, 50), SIMD3(0, 0, -1))
        #expect(model.document.parameters.count == 5)
        model.cancelNewFeature()
        try await settle(model)
        #expect(model.document.parameters.map(\.name) == ["Mine"])
    }

    /// A small hole is nearly all rim to the pointer: the tool that wants its wall got the edge, and the click did nothing.
    @Test func aToolThatTakesFacesLooksPastTheEdges() async throws {
        let (model, _) = try await open([box(60, 40, 3)])
        #expect(model.edgesCanBePicked)
        for tool in [DesignTool.printShape, .bolt, .thread, .screwPost] {
            model.run(tool)
            #expect(model.pendingTool == tool && !model.edgesCanBePicked, "\(tool)")
        }
        model.run(.fillet)
        #expect(model.edgesCanBePicked)
    }

    /// The ball's size is shared with its socket, and the socket's other names were numbered as if they were taken.
    @Test func aSocketAfterABallHasPlainNames() async throws {
        let (model, _) = try await open([box(60, 40, 10)])
        model.startPrintShape(.ball)
        try await click(model, from: SIMD3(-20, 0, 50), SIMD3(0, 0, -1))
        model.startPrintShape(.socket)
        try await click(model, from: SIMD3(20, 0, 50), SIMD3(0, 0, -1))
        #expect(shapes(model).count == 2)
        #expect(!model.document.parameters.contains { $0.name.hasSuffix("2") }, "\(model.document.parameters.map(\.name))")
    }

    /// "teardrop" in ⌘K found Print Shape, which then started the shape used last.
    @Test func searchingAShapeByNameStartsThatShape() async throws {
        let (model, _) = try await open([box(60, 40, 3)])
        model.printShapeStyle = .grip
        try #require(PaletteSearch.rank("teardrop", model.paletteItems()).first).perform()
        #expect(model.pendingTool == .printShape && model.printShapeStyle == .teardrop)
    }

    @Test func eachShapeGoesOnWithOneClickAndComesOffWithOneUndo() async throws {
        let down = SIMD3<Double>(0, 0, -1)
        let sideways = try await block(16, sideways: true), upright = try await block(3.4, sideways: false)
        let bored = try await block(3.4, sideways: false) { $0.kind = .counterbore; $0.headDiameter = "6.5 mm"; $0.headDepth = "4 mm" }
        let plate = [box(60, 40, 3)]
        let cases: [(PrintShapeFeature.Style, [Feature], SIMD3<Double>, SIMD3<Double>)] = [
            (.teardrop, sideways, SIMD3(0, 0, 15), SIMD3(0, 1, 0)), (.bridge, bored, SIMD3(0, 0, 2), SIMD3(1, 0, 0)), (.grip, plate, SIMD3(0, 0, 50), down),
            (.honeycomb, plate, SIMD3(0, 0, 50), down), (.lattice, plate, SIMD3(0, 0, 50), down), (.livingHinge, plate, SIMD3(10, 0, 50), down), (.ball, plate, SIMD3(0, 0, 50), down),
            (.socket, plate, SIMD3(0, 0, 50), down), (.nutPocket, upright, SIMD3(0, 0, 15), SIMD3(1, 0, 0)),
        ]
        #expect(Set(cases.map(\.0)) == Set(PrintShapeFeature.Style.shapes))
        let mounts = PrintShapeFeature.Style.mounts.map { ($0, [box(140, 140, 10)], SIMD3<Double>(0, 0, 50), down) }
        for (style, part, from, way) in cases + mounts {
            let (model, undo) = try await open(part)
            // Laid by itself, the block with the big sideways hole stands with the hole upright, which needs no teardrop.
            if style == .teardrop {
                undo.disableUndoRegistration()
                model.mutate("Side") { $0.printDown = ["a": "a.bottom"] }
                undo.enableUndoRegistration()
                try await settle(model)
            }
            let before = model.document
            model.startPrintShape(style)
            #expect(model.pendingTool == .printShape && model.toolPrompt?.hasPrefix(style.title) == true)
            try await click(model, from: from, way)
            #expect(model.alert == nil, "\(style): \(model.alert?.message ?? "")")
            #expect(model.result?.errors.isEmpty == true, "\(style): \(model.result?.errors ?? [:])")
            #expect(shapes(model).map(\.style) == [style] && model.pendingTool == nil)
            let sizes = PrintShapeFeature.sizes(of: style)
            #expect(model.document.parameters.map(\.name) == sizes.map(\.parameter), "\(style)")
            #expect(model.document.parameters.allSatisfy { !$0.comment.isEmpty })
            undo.undo()
            try await settle(model)
            #expect(model.document == before, "\(style)")
        }
    }

    /// Another size of fan changes the numbers of its parameters, in one undo step.
    @Test func anotherKindOfMountChangesItsParameters() async throws {
        let (model, _) = try await open([box(100, 100, 5)])
        model.startPrintShape(.fan)
        try await click(model, from: SIMD3(0, 0, 50), SIMD3(0, 0, -1))
        let before = model.document, id = try #require(before.features.last?.id), undo = UndoManager()
        model.undoManager = undo  // from here on: without an event loop everything is one undo step
        model.chooseVariant("80 mm", of: id)
        try await settle(model)
        #expect(model.result?.errors.isEmpty == true)
        #expect(shapes(model).first?.variant == "80 mm")
        #expect(model.document.parameters.first { $0.name == "FanScrewSpacing" }?.expression == "71.5 mm")
        undo.undo()
        #expect(model.document == before)
    }

    /// The slot for a rail that is there already takes the rail's own sizes, and only its gap is new.
    @Test func aDovetailSlotTakesItsRailsSizes() async throws {
        let (model, _) = try await open([box(120, 60, 10)])
        model.startPrintShape(.dovetailRail)
        try await click(model, from: SIMD3(-30, 0, 50), SIMD3(0, 0, -1))
        model.startPrintShape(.dovetailSlot)
        try await click(model, from: SIMD3(30, 0, 50), SIMD3(0, 0, -1))
        #expect(model.alert == nil && model.result?.errors.isEmpty == true)
        #expect(model.document.parameters.map(\.name) == ["DovetailWidth", "DovetailHeight", "DovetailLength", "DovetailGap"])
        #expect(shapes(model).map(\.size) == ["DovetailWidth", "DovetailWidth"])
    }

    @Test func aWrongFaceSaysWhyAndChangesNothing() async throws {
        let (model, undo) = try await open([box(60, 40, 3)]), before = model.document
        for style in [PrintShapeFeature.Style.teardrop, .bridge, .nutPocket] {
            model.startPrintShape(style)
            try await click(model, from: SIMD3(0, 0, 50), SIMD3(0, 0, -1))
            #expect(model.alert != nil && model.pendingTool == .printShape, "\(style)")
            #expect(model.document == before && !undo.canUndo)
            model.alert = nil
        }
    }

    @Test func aBallAndItsSocketShareOneSize() async throws {
        let (model, _) = try await open([box(80, 40, 5)])
        for (style, x) in [(PrintShapeFeature.Style.ball, -20.0), (.socket, 20)] {
            model.startPrintShape(style)
            try await click(model, from: SIMD3(x, 0, 50), SIMD3(0, 0, -1))
            #expect(model.alert == nil, "\(model.alert?.message ?? "")")
        }
        #expect(shapes(model).map(\.size) == ["BallSize", "BallSize"])
        #expect(model.document.parameters.filter { $0.name.hasPrefix("BallSize") }.count == 1)
    }

    @Test func aNutPocketTakesTheNutOfItsHole() async throws {
        let (model, _) = try await open(try await block(3.4, sideways: false))
        model.startPrintShape(.nutPocket)
        try await click(model, from: SIMD3(0, 0, 15), SIMD3(1, 0, 0))
        #expect(shapes(model).first?.screw == "M3")
    }

    /// A click in the recess for a screw's head means the nut of that screw, not one as big as the recess.
    @Test func aNutPocketClickedInAHeadsRecessIsForTheScrew() async throws {
        let (model, _) = try await open(try await block(3.4, sideways: false) { $0.kind = .counterbore; $0.headDiameter = "6.5 mm"; $0.headDepth = "4 mm" })
        model.startPrintShape(.nutPocket)
        try await click(model, from: SIMD3(0, 0, 2), SIMD3(1, 0, 0))
        #expect(shapes(model).first?.screw == "M3" && model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
    }

    @Test func aHoleWiderThanAnyNutSaysSo() async throws {
        let (model, _) = try await open(try await block(20, sideways: false))
        model.startPrintShape(.nutPocket)
        try await click(model, from: SIMD3(0, 0, 15), SIMD3(1, 0, 0))
        #expect(shapes(model).isEmpty && model.alert?.message.contains("fall through") == true)
    }

    @Test func thePrintCheckMakesTheTeardropItself() async throws {
        let (model, _) = try await open(try await block(16, sideways: true))
        model.mutate("Side") { $0.printDown = ["a": "a.bottom"] }  // by itself it is laid with the hole upright
        model.setWorkspace(.print)
        let found = try #require(model.printFindings().first { $0.code == "SIDEWAYS_HOLE" })
        let remedy = try #require(PrintCheckPanel.remedy(found, model))
        #expect(remedy.title == "Make Teardrop")
        remedy.action()
        try await settle(model)
        #expect(shapes(model).map(\.style) == [.teardrop] && model.result?.errors.isEmpty == true)
        let left = model.printFindings().map(\.code)
        #expect(!left.contains("SIDEWAYS_HOLE") && !left.contains("ROUND_OVERHANG") && !left.contains("OVERHANG"), "\(left)")
    }

    @Test func theBottomEdgeIsBevelledOnce() async throws {
        let (model, undo) = try await open([box(40, 30, 10)]), before = model.document
        #expect(model.canBevelBedEdge)
        #expect(model.bevelBedEdge())
        try await settle(model)
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        let body = try #require(model.result?.body("a"))
        // A 0.4 mm bevel round 140 mm of edge, less the corners.
        #expect(abs(12000 - body.volume - 140 * 0.08) < 0.2, "\(12000 - body.volume)")
        #expect(!model.canBevelBedEdge && !model.bevelBedEdge(), "not twice")
        undo.undo()
        try await settle(model)
        #expect(model.document == before)
    }
}
