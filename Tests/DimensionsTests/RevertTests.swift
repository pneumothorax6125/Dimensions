// File ▸ Revert To gives the window a new copy of the part. The view, Undo and the rest were tied to the part once, when the
// window opened: after a revert clicks went to the old copy while the panels showed the new one.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import AppKit
import CADCore
import SwiftUI
import Testing
@testable import Dimensions

@Suite(.serialized) @MainActor struct RevertTests {
    private func views(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    @Test func aRevertedPartIsTheOneInTheView() async throws {
        var d = CADDocument()
        d.features = [Feature(id: "b", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "60 mm", length: "40 mm", height: "12 mm")))]
        let opened = CADFile(document: d), reverted = CADFile(document: d)
        let url = URL(fileURLWithPath: "/nonexistent/part.dimensions")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: ContentView(file: opened, fileURL: url))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        OpenTabs.shared.wake(window)  // the window is never shown, and one that wasn't has no view yet
        try await Task.sleep(for: .milliseconds(300))
        #expect(views(in: host).compactMap { $0 as? ViewportMTKView }.map { $0.model === opened.model } == [true])

        host.rootView = ContentView(file: reverted, fileURL: url)
        host.layoutSubtreeIfNeeded()
        OpenTabs.shared.wake(window)
        try await Task.sleep(for: .milliseconds(300))
        #expect(views(in: host).compactMap { $0 as? ViewportMTKView }.map { $0.model === reverted.model } == [true])
        #expect(reverted.model.fileURL == url && reverted.model.hostDocument != nil, "and it knows its file and its window")
    }
}
#endif
