// What went wrong when an assistant built eight real objects (a hook, a jar, a gearbox, a lamp...) with the tools.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@Suite @MainActor struct AILevelFindingsTests {
    private func open(_ doc: CADDocument = CADDocument()) async -> (rig: AIServiceTests.Rig, service: CADService, id: String, model: DocumentModel) {
        let rig = AIServiceTests.Rig()
        let (id, model) = await rig.open(doc)
        model.undoManager = UndoManager()
        return (rig, rig.service, id, model)
    }

    private func pt(_ x: String, _ y: String) -> SketchPoint2 { SketchPoint2(x: x, y: y) }
    private func op(_ tool: String, _ arguments: [String: JSONValue]) throws -> any AIOperation {
        try AIOperationParser.parse(tool: tool, arguments: .object(arguments.merging(["document_id": "d"]) { a, _ in a }))
    }

    /// Every arc came out as the rest of its circle, on the side its middle point is not. (A half disc looks right either way.)
    @Test(arguments: [false, true]) func anArcGoesThroughItsMiddlePoint(backwards: Bool) async throws {
        let t = await open()
        let ends = [pt("10 mm", "0 mm"), pt("-10 mm", "0 mm")]
        let r = try await t.service.batch(documentID: t.id, expectedRevision: nil, label: nil, [
            CreateSketchOperation(plane: "xy", name: nil, id: "s"),
            EditSketchOperation(sketchID: "s", add: [.arc(id: "top", from: ends[backwards ? 1 : 0], through: pt("0 mm", "4 mm"), to: ends[backwards ? 0 : 1]),
                                                    .line(id: "base", from: ends[1], to: ends[0])]),
        ])
        let bounds = try #require(r.steps[1].sketch?.profiles.first?.bounds)
        #expect(abs(bounds[1]) < 0.01 && abs(bounds[3] - 4) < 0.05, "4 mm above the line and nothing below: \(bounds)")
    }

    @Test func arcsAndLinesWrittenWithParametersFollowThem() async throws {
        let t = await open()
        _ = try await t.service.batch(documentID: t.id, expectedRevision: nil, label: nil, [
            SetParameterOperation(name: "Half", value: "10 mm", unit: nil, comment: nil), SetParameterOperation(name: "Rise", value: "4 mm", unit: nil, comment: nil),
            CreateSketchOperation(plane: "xy", name: nil, id: "s"),
            EditSketchOperation(sketchID: "s", add: [.arc(id: "top", from: pt("Half", "0 mm"), through: pt("0 mm", "Rise"), to: pt("-Half", "0 mm")),
                                                    .line(id: "base", from: pt("-Half", "0 mm"), to: pt("Half", "0 mm"))]),
        ])
        _ = try await t.service.setParameter(documentID: t.id, name: "Half", value: "15 mm", unit: nil, comment: nil)
        _ = try await t.service.setParameter(documentID: t.id, name: "Rise", value: "6 mm", unit: nil, comment: nil)
        await t.model.rebuilt()
        let built = try #require(t.model.result?.sketches["s"])
        #expect(built.regions.count == 1)
        let b = CADService.bounds(ofRegion: 0, in: built)
        #expect(b.count == 4 && abs(b[0] + 15) < 0.01 && abs(b[2] - 15) < 0.01 && abs(b[3] - 6) < 0.05, "\(b)")
    }

    /// A list of steps built the whole part again after each one: the gearbox's bolts took over a minute.
    @Test func aStepOfAListBuildsOnlyWhatItChanges() async throws {
        let t = await open(try SizeChangeTests.mouse())
        let clock = ContinuousClock()
        // The best of three: other tests on the same Mac can hold up one go, not all of them.
        var best = Double.infinity
        for go in 0..<3 where best >= 5 {
            let whole = clock.measure { _ = Regenerator.regenerate(t.model.document) }
            let steps = (1...20).map { CreatePlaneOperation(base: "xy", offset: "\($0) mm", angle: "0 deg", vertical: false, name: nil, id: "extra\(go)_\($0)") }
            var r: BatchResult?
            let taken = try await clock.measure { r = try await t.service.batch(documentID: t.id, expectedRevision: nil, label: nil, steps) }
            #expect(r?.steps.count == 20 && t.model.result?.errors.isEmpty == true)
            best = min(best, taken / whole)
        }
        #expect(best < 5, "20 small steps took \(best) times as long as the whole part")
    }

    /// A round pocket over the edge of a square one left a loose lump where they overlap.
    @Test func solidTakesOverlappingShapesWhole() async throws {
        let t = await open()
        _ = try await t.service.batch(documentID: t.id, expectedRevision: nil, label: nil, [
            CreateSketchOperation(plane: "xy", name: nil, id: "s"),
            EditSketchOperation(sketchID: "s", add: [.rectangle(id: "r", center: pt("0 mm", "0 mm"), corner: nil, width: "40 mm", height: "30 mm", cornerRadius: nil),
                                                    .circle(id: "c", center: pt("20 mm", "0 mm"), diameter: "10 mm", radius: nil),
                                                    .circle(id: "hole", center: pt("-10 mm", "0 mm"), diameter: "6 mm", radius: nil)]),
            CreateExtrudeOperation(sketchID: "s", profiles: [.solid], distance: "2", direction: .forward, operation: .newBody, target: nil, startFace: nil, name: nil, id: "e"),
        ])
        let volume = t.model.result?.body("e")?.volume ?? 0
        #expect(abs(volume - 2 * (1200 + .pi * 25 / 2 - .pi * 9)) < 0.05, "\(volume)")
    }

    /// The battery box was an extrude called "Box", and its body "Body1": Box is also the name of a tool, only not of this one.
    @Test(arguments: [("Box", "Box"), ("Extrude", "Body1"), ("Extrude2", "Body1")]) func aBodyIsCalledWhatItsStepWasCalled(step: String, body: String) async throws {
        let t = await open()
        _ = try await t.service.batch(documentID: t.id, expectedRevision: nil, label: nil, [
            CreateSketchOperation(plane: "xy", name: nil, id: "s"),
            EditSketchOperation(sketchID: "s", add: [.circle(id: "c", center: pt("0 mm", "0 mm"), diameter: "10 mm", radius: nil)]),
            CreateExtrudeOperation(sketchID: "s", profiles: [.solid], distance: "2", direction: .forward, operation: .newBody, target: nil, startFace: nil, name: step, id: "e"),
        ])
        #expect(t.model.result?.bodies.map(\.name) == [body])
    }

    @Test func anExtrudeCanCutAPieceMadeBySplit() async throws {
        let t = await open()
        _ = try await t.service.batch(documentID: t.id, expectedRevision: nil, label: nil, [
            try op("create_box", ["width": 40, "length": 20, "height": 10, "id": "box"]),
            try op("create_split", ["bodies": ["box"], "plane": "yz", "id": "halves"]),
        ])
        let piece = try #require(t.model.bodies.first { $0.id != "box" }?.id)
        let before = t.model.result?.body(piece)?.volume ?? 0
        let x = t.model.result?.body(piece)?.bounds.map { ($0.min.x + $0.max.x) / 2 } ?? 0
        _ = try await t.service.batch(documentID: t.id, expectedRevision: nil, label: nil, [
            CreateSketchOperation(plane: "xy", name: nil, id: "s"),
            EditSketchOperation(sketchID: "s", add: [.circle(id: "c", center: pt("\(x) mm", "0 mm"), diameter: "4 mm", radius: nil)]),
            CreateExtrudeOperation(sketchID: "s", profiles: [.solid], distance: "10", direction: .forward, operation: .cut, target: piece, startFace: nil, name: nil, id: "e"),
        ])
        #expect(abs(before - (t.model.result?.body(piece)?.volume ?? 0) - .pi * 40) < 0.05)
    }
}
