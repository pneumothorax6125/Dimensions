// Small things found by trying every button by hand: each one worked, but not the way it looked like it would.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import CADKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@MainActor @Suite struct SmallOdditiesTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func open(_ features: [Feature]) async throws -> DocumentModel {
        let model = DocumentModel(document: CADDocument(features: features))
        try await settle(model)
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        return model
    }

    private var box: Feature {
        Feature(id: "a", name: "Box", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "40", length: "20", height: "10")))
    }

    private func line(at y: Double = 0) -> Feature {
        var s = Sketch()
        let a = s.addPoint(-10, y), b = s.addPoint(10, y)
        _ = s.addLine(a, b)
        return Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: s)))
    }

    private func view(of model: DocumentModel) -> ViewportMTKView {
        let view = ViewportMTKView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), device: nil)
        view.model = model
        return view
    }

    private func press(_ code: UInt16, _ characters: String, in view: ViewportMTKView) {
        view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
    }

    /// Split and Mold drew the sketches and planes the part was made from over the pieces.
    @Test func splitAndMoldLeaveOutSketchesAndPlanes() async throws {
        let model = try await open([box, line(), Feature(id: "p", name: "Plane1", .plane(PlaneFeature(base: .xz, offset: "5 mm")))])
        #expect(!model.sketchOverlay().inactive.isEmpty && !model.sketchOverlay().planeIndices.isEmpty, "Design shows them")
        for workspace in [Workspace.split, .mold] {
            model.setWorkspace(workspace)
            let o = model.sketchOverlay()
            #expect(o.inactive.isEmpty && o.planeIndices.isEmpty && o.planeOutline.isEmpty, "\(workspace)")
        }
        model.setWorkspace(.design)
        #expect(!model.sketchOverlay().inactive.isEmpty, "and they are back in Design")
    }

    /// With a sketch of one line selected, Rib and Pipe still asked for a curve.
    @Test(arguments: [DesignTool.rib, .pipe]) func aSelectedSketchOfOneLineIsThePath(_ tool: DesignTool) async throws {
        let model = try await open([box, line()])
        model.selectedFeature = "sk"
        model.run(tool)
        #expect(model.pendingTool == nil, "nothing left to ask")
        #expect(model.document.features.count == 3)
    }

    /// Two separate lines are a choice, so it asks.
    @Test func aSelectedSketchOfTwoLinesStillAsks() async throws {
        var s = Sketch()
        for y in [0.0, 5] { _ = s.addLine(s.addPoint(-10, y), s.addPoint(10, y)) }
        let model = try await open([box, Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: s)))])
        model.selectedFeature = "sk"
        model.run(.rib)
        #expect(model.pendingTool == .rib && model.document.features.count == 2)
    }

    /// Extrude takes the sketch just drawn, which could lie out of view: something grew and nothing was seen.
    @Test func extrudeBringsTheSketchItTakesIntoView() async throws {
        var s = Sketch()
        _ = s.addRectangle(500, 500, 520, 510)
        let model = try await open([box, Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: s)))])
        model.run(.extrude)
        #expect(model.document.features.count == 3)
        guard case .reveal(let lo, let hi, _, _)? = model.cameraCommand?.command else { Issue.record("the camera was not told"); return }
        #expect(lo.x == 500 && hi.x == 520 && lo.y == 500 && hi.y == 510)

        var camera = Camera()
        camera.target = .zero
        #expect(camera.shows(min: SIMD3(-10, -10, 0), max: SIMD3(10, 10, 5), viewSize: CGSize(width: 800, height: 600)))
        #expect(!camera.shows(min: lo, max: hi, viewSize: CGSize(width: 800, height: 600)))
    }

    /// A pattern turned from Circular to Linear went on along Z, up into the air.
    @Test func aPatternsAxisSuitsItsKind() {
        var p = PatternFeature(kind: .linear, bodies: ["a"], axis: .x)
        p.change(to: .circular)
        #expect(p.axis == .z && p.spacing == "360 deg", "around the upright axis")
        p.change(to: .linear)
        #expect(p.axis == .x && p.spacing == "20 mm", "along the bed")
        p.axis = .y
        p.change(to: .circular)
        #expect(p.axis == .y, "one that was chosen stays")
    }

    /// On a front face the fields said X for the height and Y for sideways.
    @Test func theFieldsOfAPlaceOnAFaceAreNamedByTheWayTheyGo() {
        #expect(FaceAxisNames(.xy) == FaceAxisNames(u: "X", v: "Y"))
        #expect(FaceAxisNames(.xz) == FaceAxisNames(u: "X", v: "Z"))
        #expect(FaceAxisNames(.yz) == FaceAxisNames(u: "Y", v: "Z"))
        // Turned: up along u.
        let turned = FaceAxisNames(Frame(origin: .zero, normal: SIMD3(0, -1, 0), xAxis: SIMD3(0, 0, 1)))
        #expect(turned.u == "Z" && turned.v == "−X" && turned.upFirst, "\(turned)")
        let slope = 0.5.squareRoot()
        let tilted = FaceAxisNames(Frame(origin: .zero, normal: SIMD3(0, -slope, slope), xAxis: SIMD3(1, 0, 0)))
        #expect(tilted.u == "X" && tilted.v == "Up the slope", "\(tilted)")
    }

    /// Edit ▸ Select All did nothing outside a sketch.
    @Test func selectAllPicksEveryShownBody() async throws {
        var other = box, hidden = box
        other.id = "b"; hidden.id = "c"
        if case .primitive(var p) = other.kind { p.u = "100"; other.kind = .primitive(p); p.u = "200"; hidden.kind = .primitive(p) }
        let model = try await open([box, other, hidden])
        model.setHidden(["c"], true)
        view(of: model).selectAll(nil)
        #expect(model.selection.count == 2 && model.selection.allSatisfy(\.isWholeBody))
    }

    /// The arrows of a Move stayed at the old spot while a typed distance was already shown on the body.
    @Test func theArrowsGoWithATypedMove() async throws {
        let model = try await open([box])
        model.click(PickID(body: 0, face: 0), additive: false)
        model.run(.move)
        try await settle(model)
        let before = try #require(model.manipulatorMiddle)
        #expect(model.previewHandle("15"))
        #expect(abs(try #require(model.manipulatorMiddle).x - before.x - 15) < 1e-9, "with what is typed")
        model.cancelHandleEdit()
        #expect(abs(try #require(model.manipulatorMiddle).x - before.x) < 1e-9, "and back when it is dropped")
    }

    /// A new step opens with its size being typed into. Esc there only left the field, so the step stayed after all.
    @Test(arguments: [false, true]) func escInANewStepsSizeCancelsIt(typed: Bool) async throws {
        var s = Sketch()
        _ = s.addRectangle(30, 0, 50, 10)
        let model = try await open([box, Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: s)))])
        model.run(.extrude)
        try await settle(model)
        #expect(model.newFeature != nil && model.document.features.count == 3)
        let view = view(of: model), field = ValueField(frame: .zero)
        field.handleSlot = model.activeHandleSlot
        field.stringValue = try #require(model.handleFieldText)
        func esc() { _ = view.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:))) }
        if typed {
            field.stringValue = "7 mm"
            #expect(model.previewHandle("7 mm"))
            esc()
            #expect(model.document.features.count == 3 && field.stringValue == model.handleFieldText, "first what was typed goes")
        }
        esc()
        #expect(model.document.features.count == 2 && model.newFeature == nil, "then the step")
    }

    /// Esc closes every other panel of a tool; Section Analysis stayed.
    @Test func escEndsTheSectionAnalysis() async throws {
        let model = try await open([box])
        model.section = SectionCut(source: .origin(.xy), title: "Floor", frame: .xy, offset: 5)
        press(53, "\u{1b}", in: view(of: model))
        #expect(model.section == nil)
    }

    /// Bevelling from Print put the new step's size field in the window's corner, over nothing.
    @Test func bevellingFromPrintIsDoneAtOnce() async throws {
        let model = try await open([box])
        model.setWorkspace(.print)
        #expect(model.bevelBedEdge())
        try await settle(model)
        #expect(model.document.features.count == 2 && model.workspace == .print)
        #expect(model.dragHandles.isEmpty && model.featureWithoutHandle == nil && model.newFeature == nil)
    }
}
