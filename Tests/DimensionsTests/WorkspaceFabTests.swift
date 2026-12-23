// The workspace button says where you are and where you can go in words, without waiting for the pointer.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import SwiftUI
import Testing
@testable import Dimensions

@Suite(.serialized) @MainActor struct WorkspaceFabTests {
    @Test func everyWorkspaceIsNamedWithoutPointingAtIt() async throws {
        let model = DocumentModel(document: CADDocument())
        var latest: [String: CGRect] = [:]
        let fab = WorkspaceFab(model: model, open: true) { latest = $0 }
            .frame(width: 300, height: 420, alignment: .bottomTrailing)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 420), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: fab)
        window.orderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(300))
        #expect(Set(latest.keys) == Set(Workspace.switchable.map(\.rawValue) + ["Sketch", "fab"]))
        for (id, frame) in latest { #expect(frame.width > frame.height + 20, "\(id) has room for its name: \(frame.width)") }
        let ends = latest.filter { $0.key != "fab" }.map(\.value.maxX)
        #expect((ends.max() ?? 0) - (ends.min() ?? 0) < 0.5, "their glyphs stand under each other")
    }

    /// ⌘3 and ⌘4 were shown on the button but belonged to no menu item, so they did nothing.
    @Test func everyWorkspaceOnTheButtonIsInTheWindowMenu() {
        let listed = Workspace.inWindowMenu
        #expect(listed.contains(.test) && listed.contains(.print) && Set(listed).isSuperset(of: Workspace.switchable))
    }
}
