// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Testing
@testable import Dimensions

/// What an assistant could not do before: paths that follow parameters, hiding planes and sketches, long batches.
@Suite @MainActor struct AIToolGapsTests {
    private func open(_ doc: CADDocument = CADDocument()) async -> (rig: AIServiceTests.Rig, service: CADService, id: String, model: DocumentModel) {
        let rig = AIServiceTests.Rig()
        let (id, model) = await rig.open(doc)
        model.undoManager = UndoManager()
        return (rig, rig.service, id, model)
    }

    @Test func aPathDrawnWithAParameterFollowsIt() async throws {
        let t = await open()
        let r = try await t.service.batch(documentID: t.id, expectedRevision: nil, label: nil, [
            SetParameterOperation(name: "Base", value: "20 mm", unit: nil, comment: nil),
            CreateSketchOperation(plane: "xy", name: nil, id: "s"),
            EditSketchOperation(sketchID: "s", add: [.polyline(id: "tri", points: [SketchPoint2(x: "0 mm", y: "0 mm"), SketchPoint2(x: "Base", y: "0 mm"),
                                                                                     SketchPoint2(x: "0 mm", y: "6 mm")], closed: true)]),
        ])
        #expect(abs((r.steps[2].sketch?.profiles.first?.area ?? 0) - 60) < 1e-6)
        _ = try await t.service.setParameter(documentID: t.id, name: "Base", value: "30 mm", unit: nil, comment: nil)
        await t.model.rebuilt()
        let area = t.model.result?.sketches["s"]?.regions.first.map { abs($0.area) } ?? 0
        #expect(abs(area - 90) < 1e-6, "the triangle's base grew with the parameter: \(area)")
    }

    @Test func planesAndSketchesCanBeHidden() async throws {
        let t = await open()
        _ = try await t.service.batch(documentID: t.id, expectedRevision: nil, label: nil, [
            CreatePlaneOperation(base: "xy", offset: "10 mm", angle: "0", vertical: false, name: nil, id: "helper"),
            CreateSketchOperation(plane: "plane:helper", name: nil, id: "s"),
        ])
        _ = try await t.service.change(documentID: t.id, expectedRevision: nil, SetVisibilityOperation(items: ["helper", "s"], visible: false))
        #expect(t.model.isHidden("helper") && t.model.isHidden("s"))
        await #expect(throws: AIError.self) {
            _ = try await t.service.change(documentID: t.id, expectedRevision: nil, SetVisibilityOperation(items: ["nothing"], visible: false))
        }
    }

    @Test func savingWithoutAWindowSaysSoAndBadPathsAreRefused() async throws {
        let t = await open()
        let error = await #expect(throws: AIError.self) { _ = try await t.service.saveDocument(documentID: t.id, path: "/tmp/x.dimensions") }
        #expect(error?.code == .internalError, "a part with no window cannot be saved from here")
        #expect(throws: AIError.self) { _ = try CADService.savePath("relative/part.dimensions") }
        #expect(throws: AIError.self) { _ = try CADService.savePath("/no/such/folder/part.dimensions") }
        #expect(try CADService.savePath("/tmp/part.dimensions").path.hasSuffix("part.dimensions"))
    }

    @Test func aHolePresetFillsInTheSizesAndSentSizesWin() throws {
        let insert = try #require(try AIOperationParser.parse(tool: "create_hole", arguments: ["document_id": "d", "face": "face:b/b.end", "preset": "m3-insert"]) as? CreateHoleOperation)
        #expect(insert.diameter == "4 mm" && insert.depth == "6.7 mm" && insert.tipAngle == "0 deg")
        let bolt = try #require(try AIOperationParser.parse(tool: "create_hole", arguments: ["document_id": "d", "face": "face:b/b.end", "preset": "m4-socket-head",
                                                                                              "diameter": 4.8]) as? CreateHoleOperation)
        #expect(bolt.kind == .counterbore && bolt.depth == nil && bolt.headDiameter == "8 mm" && bolt.diameter != "4.5 mm")
        #expect(throws: AIError.self) { _ = try AIOperationParser.parse(tool: "create_hole", arguments: ["document_id": "d", "face": "face:b/b.end", "preset": "m9-mystery"]) }
    }

    /// The presets that go right through (screw clearances, socket and flat heads, bearings) were all refused: "tip_angle only applies to a
    /// blind hole", which nobody had sent.
    @Test func everyHolePresetDrills() async throws {
        let t = await open()
        _ = try await t.service.batch(documentID: t.id, expectedRevision: nil, label: nil, [
            try AIOperationParser.parse(tool: "create_box", arguments: ["document_id": .string(t.id), "width": 60, "length": 60, "height": 20, "id": "box"]),
        ])
        for preset in HolePreset.all {
            let made = try await t.service.batch(documentID: t.id, expectedRevision: nil, label: nil, [
                try AIOperationParser.parse(tool: "create_hole", arguments: ["document_id": .string(t.id), "face": "face:box/box.top", "preset": .string(preset.id)]),
            ])
            #expect(made.bodies.first.map { $0.volume < 71_995 } == true, "\(preset.id)")
            _ = try await t.service.undo(documentID: t.id, expectedRevision: nil)
        }
    }

    @Test func versionsSwitchTheSizesAndRebuild() async throws {
        let t = await open()
        _ = try await t.service.batch(documentID: t.id, expectedRevision: nil, label: nil, [
            SetParameterOperation(name: "Width", value: "20 mm", unit: nil, comment: nil),
            try AIOperationParser.parse(tool: "create_box", arguments: ["document_id": .string(t.id), "width": "Width", "length": 10, "height": 10, "id": "box"]),
            SetVersionOperation(action: .save, name: "Small"),
        ])
        _ = try await t.service.setParameter(documentID: t.id, name: "Width", value: "50 mm", unit: nil, comment: nil)
        _ = try await t.service.change(documentID: t.id, expectedRevision: nil, SetVersionOperation(action: .save, name: "Large"))
        _ = try await t.service.change(documentID: t.id, expectedRevision: nil, SetVersionOperation(action: .use, name: "Small"))
        await t.model.rebuilt()
        #expect(abs((t.model.result?.bodies.first?.body.volume ?? 0) - 2000) < 1e-6, "back to 20 × 10 × 10")
        let d = try await t.service.getDocument(id: t.id)
        #expect(d.versions.map(\.name) == ["Small", "Large"] && d.activeVersion == "Small")
        await #expect(throws: AIError.self) {
            _ = try await t.service.change(documentID: t.id, expectedRevision: nil, SetVersionOperation(action: .use, name: "Huge"))
        }
    }

    @Test func aBatchCanHaveAHundredSteps() {
        #expect(AITools.batchStepLimit == 100)
    }
}
