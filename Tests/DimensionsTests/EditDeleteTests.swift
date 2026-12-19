// Edit ▸ Delete does what ⌫ does in the viewport while sketching.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import Dimensions

@MainActor
@Suite struct EditDeleteTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func committed(_ model: DocumentModel) -> Sketch? {
        if case .sketch(let sf)? = model.document.features.first?.kind { return sf.sketch }
        return nil
    }

    @Test func deleteRemovesTheSketchSelectionAndDoesNothingOutsideASketch() async throws {
        var s = Sketch()
        let (lines, _) = s.addRectangle(20, 20, 30, 24)
        var d = CADDocument()
        d.features = [Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: s)))]
        let model = DocumentModel(document: d)
        try await settle(model)
        #expect(!model.deleteInSketch(), "no sketch open: nothing for Delete to do here")

        model.editSketch("sk")
        let session = try #require(model.sketchSession)
        session.select(lines[0], additive: false)
        #expect(model.deleteInSketch())
        #expect(committed(model)?.curves.contains { $0.id == lines[0] } == false, "the selected line is gone")
        model.finishSketch()
        try await settle(model)
    }
}
