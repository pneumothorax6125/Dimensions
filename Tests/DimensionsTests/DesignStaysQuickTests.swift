// The Design window must not lay the print out each time the part changes: that measures every body many times on the main thread, and
// Undo after a hole stood still for seconds on a part with free-form faces.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import AppKit
import CADCore
import SwiftUI
import Testing
import simd
@testable import Dimensions

@Suite(.serialized) @MainActor struct DesignStaysQuickTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(20))
        for _ in 0..<2000 where !model.isRebuildIdle || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(200))  // the window draws what came out of it
    }

    @Test(arguments: [DesignTool.hole, .bolt])
    func addingAndUndoingAHoleLaysNoPrintOut(_ tool: DesignTool) async throws {
        var d = CADDocument()
        d.features = [Feature(id: "b", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "60 mm", length: "40 mm", height: "12 mm")))]
        let model = DocumentModel(document: d)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: DocumentWindow(model: model, guide: TutorialGuide(), fileURL: nil))
        window.contentView?.layoutSubtreeIfNeeded()
        OpenTabs.shared.wake(window)  // the window is never shown, and one that wasn't has no view and no panels yet
        try await settle(model)
        #expect(model.viewportView != nil)
        model.setWorkspace(.design)
        let undo = UndoManager()
        model.undoManager = undo
        try await settle(model)

        model.run(tool)
        let body = try #require(model.meshes.firstIndex { $0.id == "b" })
        model.click(PickID(body: body, face: try #require(model.meshes[body].mesh.faceNames.firstIndex(of: "b.top"))), additive: false)
        try await settle(model)
        #expect(model.document.features.count == 2)
        while undo.canUndo { undo.undo() }
        try await settle(model)
        #expect(model.document.features.map(\.id) == ["b"])
        #expect(model.printSceneCache == nil, "something in the Design window laid the print out")
        #expect(model.mayBevelBedEdge, "and Bed Edge Bevel can still be clicked")
    }
}
#endif
