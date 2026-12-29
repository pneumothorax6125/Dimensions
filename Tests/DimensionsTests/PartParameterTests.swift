// A click on a part lights up its parameters, and a click on a parameter lights up what it shapes.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import CADKernel
import SwiftUI
import Testing
@testable import Dimensions

@Suite(.serialized) @MainActor struct PartParameterTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// A plate with a peg on it, and a loose block that a Move lifts. HalfWidth is worked out from Width; Spare is used by nothing.
    private func part() async throws -> DocumentModel {
        var d = CADDocument()
        d.parameters = [Parameter("Width", "60 mm"), Parameter("HalfWidth", "Width / 2"), Parameter("PegSize", "10 mm"),
                        Parameter("BlockSize", "15 mm"), Parameter("Lift", "5 mm"), Parameter("Spare", "1 mm")]
        d.features = [
            Feature(id: "plate", name: "Plate", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "Width", length: "HalfWidth", height: "8 mm", operation: .newBody))),
            Feature(id: "peg", name: "Peg", .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, height: "30 mm", diameter: "PegSize", operation: .join, target: "plate"))),
            Feature(id: "block", name: "Block", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "100 mm", width: "BlockSize", length: "15 mm", height: "15 mm", operation: .newBody))),
            Feature(id: "lift", name: "Lift", .move(MoveFeature(bodies: ["block"], dz: "Lift"))),
        ]
        let model = DocumentModel(document: d)
        try await settle(model)
        try #require(model.result?.errors.isEmpty == true && model.meshes.map(\.id) == ["plate", "block"])
        return model
    }

    private func face(_ prefix: String, body: Int, in model: DocumentModel) throws -> PickID {
        PickID(body: body, face: try #require(model.meshes[body].mesh.faceNames.firstIndex { $0.hasPrefix(prefix) }))
    }

    @Test func aPickedPartLightsItsParameters() async throws {
        let model = try await part()
        #expect(model.pickedParameters.isEmpty)
        model.selectBody("plate")
        #expect(model.pickedParameters == ["Width", "HalfWidth", "PegSize"])
        model.selectBody("block")
        #expect(model.pickedParameters == ["BlockSize", "Lift"], "the Move that lifts it counts")
        model.selection = [try face("peg.", body: 0, in: model)]
        #expect(model.pickedParameters == ["PegSize"], "a side of the peg: the peg's own size")
        model.selection = []
        model.selectedFeature = "plate"
        #expect(model.pickedParameters == ["Width", "HalfWidth"], "a step in the timeline: its sizes, and what they come from")
    }

    @Test func aParameterLightsWhatItShapes() async throws {
        let model = try await part()
        func lit(_ name: String) -> (steps: Set<FeatureID>, picks: [PickID]) {
            model.focusedParameter = name
            return (model.browserHighlights, model.highlighted.map { PickID(raw: $0) })
        }
        let peg = lit("PegSize")
        #expect(peg.steps == ["peg", "plate"])
        #expect(!peg.picks.isEmpty && peg.picks.allSatisfy { $0.body == 0 && !$0.isWholeBody && model.meshes[0].mesh.faceNames[$0.element].hasPrefix("peg.") },
                "the peg's surfaces, not the plate's")
        #expect(lit("Width").steps == ["plate"] && lit("HalfWidth").steps == ["plate"])
        #expect(lit("Lift").picks == [PickID(wholeBody: 1)] && lit("Lift").steps == ["lift", "block"], "a moved part, whole")
        #expect(lit("Spare").picks.isEmpty && lit("Spare").steps.isEmpty)
        // Done with it, what was picked is lit again.
        model.selectBody("plate")
        model.focusedParameter = nil
        #expect(model.highlighted == [PickID(wholeBody: 0).raw] && model.browserHighlights == ["plate"])
    }

    /// A size in a sketch shapes what is extruded from it.
    @Test func aSketchSizeLightsWhatIsDrawnFromIt() async throws {
        let model = DocumentModel(document: try #require(try? JSONDecoder().decode(CADDocument.self, from: Data(contentsOf: Self.stand))))
        try await settle(model)
        var checked = 0
        for sketch in model.document.features {
            guard case .sketch = sketch.kind else { continue }
            guard let made = model.document.features.first(where: { f in
                if case .extrude = f.kind { return f.references.contains(sketch.id) }
                return false
            }), let name = model.document.parameters.first(where: { p in sketch.kind.expressions.contains { Expressions.uses($0, p.name) } })?.name else { continue }
            model.focusedParameter = name
            #expect(model.browserHighlights.contains(sketch.id) && model.browserHighlights.contains(made.id), "\(name)")
            #expect(!model.highlighted.isEmpty, "\(name)")
            checked += 1
        }
        #expect(checked > 0)
    }

    private static let stand = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("docs/examples/headphone-stand.dimensions")

    /// The real panel: a click into a value tells the model which parameter it is.
    @Test func aClickIntoAValueLightsThePart() async throws {
        let model = try await part()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ParametersList(model: model).frame(width: 260, height: 700))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(300))
        func fields(_ v: NSView) -> [NSTextField] { v.subviews.flatMap { (($0 as? NSTextField).map { [$0] } ?? []) + fields($0) } }
        let panel = try #require(window.contentView)
        let value = try #require(fields(panel).first { $0.stringValue == "10 mm" }, "PegSize's value")
        window.makeFirstResponder(value)
        for _ in 0..<200 where model.focusedParameter == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.focusedParameter == "PegSize")
    }
}
