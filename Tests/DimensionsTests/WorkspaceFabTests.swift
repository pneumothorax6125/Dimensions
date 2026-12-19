// The workspace button's circles grow into pills under the pointer, to the left, the right end staying where it is.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import SwiftUI
import Testing
@testable import Dimensions

@Suite(.serialized) @MainActor struct WorkspaceFabTests {
    /// The circles' frames with the fan open and `hovered` under the pointer (nil: none), as laid out in a window.
    static func frames(hovered: String?) async throws -> [String: CGRect] {
        let model = DocumentModel(document: CADDocument())
        var latest: [String: CGRect] = [:]
        let fab = WorkspaceFab(model: model, open: true, hovered: hovered) { latest = $0 }
            .frame(width: 300, height: 420, alignment: .bottomTrailing)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 420), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: fab)
        window.orderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(300))
        return latest
    }

    @Test func aFannedOutCircleGrowsToTheLeftAndTheOthersStay() async throws {
        let rest = try await Self.frames(hovered: nil), grown = try await Self.frames(hovered: "Render")
        let before = try #require(rest["Render"]), after = try #require(grown["Render"])
        #expect(after.width > before.width + 30, "Render grows into a pill: \(before.width) → \(after.width)")
        #expect(abs(after.maxX - before.maxX) < 0.5, "its right end stays put: \(before.maxX) → \(after.maxX)")
        for id in rest.keys where id != "Render" {
            #expect(grown[id]?.width == rest[id]?.width, "\(id) stays a circle")
            #expect(grown[id]?.maxX == rest[id]?.maxX, "\(id) does not move")
        }
    }

    @Test func theButtonItselfGrowsTheSameWay() async throws {
        let rest = try await Self.frames(hovered: nil), grown = try await Self.frames(hovered: "fab")
        let before = try #require(rest["fab"]), after = try #require(grown["fab"])
        #expect(after.width > before.width + 20)
        #expect(abs(after.maxX - before.maxX) < 0.5)
    }
}
