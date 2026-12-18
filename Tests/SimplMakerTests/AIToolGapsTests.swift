// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Testing
@testable import SimplMaker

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
        let error = await #expect(throws: AIError.self) { _ = try await t.service.saveDocument(documentID: t.id, path: "/tmp/x.simplmaker") }
        #expect(error?.code == .internalError, "a part with no window cannot be saved from here")
        #expect(throws: AIError.self) { _ = try CADService.savePath("relative/part.simplmaker") }
        #expect(throws: AIError.self) { _ = try CADService.savePath("/no/such/folder/part.simplmaker") }
        #expect(try CADService.savePath("/tmp/part.simplmaker").path.hasSuffix("part.simplmaker"))
    }

    @Test func aBatchCanHaveAHundredSteps() {
        #expect(AITools.batchStepLimit == 100)
    }
}
