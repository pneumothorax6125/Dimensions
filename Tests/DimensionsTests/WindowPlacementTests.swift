// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Testing
@testable import Dimensions

/// Feedback: "The app always opens in the bottom left of my screen."
@Suite struct WindowPlacementTests {
    private let main = NSRect(x: 0, y: 0, width: 2560, height: 1409)
    private let left = NSRect(x: -1920, y: 0, width: 1920, height: 1055)
    private let size = NSSize(width: 1080, height: 592)

    private func place(_ saved: NSRect?, size: NSSize? = nil, areas: [NSRect]? = nil) -> NSRect? {
        WindowPlacement.frame(saved: saved, size: size ?? self.size, areas: areas ?? [main])
    }

    @Test func nothingSavedIsCentred() {
        #expect(place(nil, size: NSSize(width: 1728, height: 1083)) == NSRect(x: 416, y: 163, width: 1728, height: 1083))
    }

    @Test func savedFrameIsKept() {
        let saved = NSRect(x: 37, y: 120, width: 1200, height: 700)
        #expect(place(saved) == saved)
    }

    @Test func savedFrameOnAnotherScreenIsKept() {
        let saved = NSRect(x: -1500, y: 100, width: 1200, height: 700)
        #expect(place(saved, areas: [main, left]) == saved)
    }

    @Test func partlyOffScreenIsLeftToTheSystemWhileTheTitleBarShows() {
        let saved = NSRect(x: 2000, y: -300, width: 1200, height: 700)
        #expect(place(saved) == saved)
    }

    @Test func screenGoneCentresAtTheSavedSize() {
        let saved = NSRect(x: -1500, y: 100, width: 1200, height: 700)
        #expect(place(saved) == NSRect(x: 680, y: 355, width: 1200, height: 700))
    }

    @Test func tooBigForTheScreenIsShrunkToFit() {
        let small = NSRect(x: 0, y: 0, width: 1440, height: 875)
        #expect(place(NSRect(x: 200, y: 100, width: 1728, height: 1083), areas: [small]) == small)
    }

    @Test func noScreens() {
        #expect(place(nil, areas: []) == nil)
    }
}
