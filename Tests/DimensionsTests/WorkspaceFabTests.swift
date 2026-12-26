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

    /// The current workspace's pill is filled with the accent, where the accent half of Render's glyph could not be seen.
    @Test func theGlyphShowsWholeOnTheCurrentWorkspacesPill() throws {
        let accent = Color(red: 0.3, green: 0.46, blue: 0.93)
        func draw(_ workspace: Workspace) throws -> NSBitmapImageRep {
            let pill = FabPillLabel(icon: workspace.symbol, title: workspace.rawValue, size: 40, highlighted: true)
                .background(accent, in: Capsule())
                .environment(\.accent, accent)
            let renderer = ImageRenderer(content: pill)
            renderer.scale = 4
            return NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        }
        let image = try draw(.render)
        // The glyph is centred in the 40 pt square at the pill's right end; its halves are either side of the middle.
        let middle = CGPoint(x: CGFloat(image.pixelsWide) - 80, y: 80)
        func red(_ dx: CGFloat, _ dy: CGFloat = 0) throws -> CGFloat {
            try #require(image.colorAt(x: Int(middle.x + dx), y: Int(middle.y + dy))?.usingColorSpace(.sRGB)).redComponent
        }
        let paper = try red(0, 60), ink = try red(-14), accentHalf = try red(14)
        #expect(ink > 0.95, "the ink half is white: \(ink)")
        #expect(accentHalf > paper + 0.25, "the accent half stands out from the pill: \(accentHalf) on \(paper)")
        #expect(accentHalf < ink - 0.1, "and is still told from the ink half: \(accentHalf)")

        guard let dir = ProcessInfo.processInfo.environment["RENDER_DUMP_DIR"] else { return }
        for workspace in Workspace.switchable {
            let png = try #require(try draw(workspace).representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: dir + "/pill-\(workspace.rawValue).png"))
        }
    }

    /// ⌘3 and ⌘4 were shown on the button but belonged to no menu item, so they did nothing.
    @Test func everyWorkspaceOnTheButtonIsInTheWindowMenu() {
        let listed = Workspace.inWindowMenu
        #expect(listed.contains(.test) && listed.contains(.print) && Set(listed).isSuperset(of: Workspace.switchable))
    }
}
