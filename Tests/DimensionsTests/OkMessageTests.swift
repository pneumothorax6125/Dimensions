// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI
import Testing
@testable import Dimensions

extension KeyWindowTests {
    @Suite(.serialized) @MainActor struct OkMessageTests {
        @Observable final class Box { var message: String? }

        private struct Host: View {
            let box: Box
            var body: some View { Color.clear.okMessage("Rib1 could not be made", box.message) { box.message = nil } }
        }

        /// Return answered a message and Esc did not; made to answer Esc, it no longer answered Return.
        @Test(arguments: [(UInt16(36), "\r"), (76, "\u{3}"), (53, "\u{1b}")]) func returnAndEscBothCloseIt(code: UInt16, characters: String) async throws {
            _ = NSApplication.shared
            let box = Box()
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: Host(box: box))
            window.makeKeyAndOrderFront(nil)
            defer { window.close() }
            box.message = "The line does not reach the body."
            for _ in 0..<200 where window.attachedSheet == nil { try await Task.sleep(for: .milliseconds(20)) }
            let sheet = try #require(window.attachedSheet)
            try await Task.sleep(for: .milliseconds(300))  // it slides in
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                NSApp.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: sheet.windowNumber,
                                                 context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
            }
            for _ in 0..<50 where box.message != nil || window.attachedSheet != nil { try await Task.sleep(for: .milliseconds(20)) }
            #expect(box.message == nil && window.attachedSheet == nil)
            if let left = window.attachedSheet { window.endSheet(left) }
        }
    }
}
