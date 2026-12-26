// Clicks in the Parameters panel, with real mouse events through a window.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import AppKit
import CADCore
import SwiftUI
import Testing
@testable import Dimensions

@Suite(.serialized) @MainActor struct ParameterClickTests {
    private func allSubviews(of view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + allSubviews(of: $0) } }

    /// Esc with a toolbar list open ended the sketch's tool and left the list standing.
    @Test func escapeClosesTheOpenListBeforeTheSketchsTool() throws {
        let model = DocumentModel(document: CADDocument())
        model.beginSketch(on: OriginPlane.xy.planeRef)
        model.setSketchTool(.line)
        let view = ViewportMTKView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), device: nil)
        view.model = model
        func escape() {
            view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                                characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!)
        }
        var closed: [String] = []
        OpenToolLists.opened(UUID()) { closed.append("Create") }
        OpenToolLists.opened(UUID()) { closed.append("References") }
        escape()
        #expect(closed == ["References"] && model.sketchSession?.tool == .line)
        escape()
        #expect(closed == ["References", "Create"] && model.sketchSession?.tool == .line)
        escape()
        #expect(model.sketchSession?.tool != .line, "with no list open it is the sketch's again")
        while OpenToolLists.closeLast() {}
    }

    /// A click anywhere in a parameter's box starts typing there. In a list only the digits took it, not the empty rest of the box.
    @Test func aClickAnywhereInAValueStartsTyping() async throws {
        var document = CADDocument()
        document.parameters = [Parameter("Width", "31 mm"), Parameter("Height", "20 mm")]
        let model = DocumentModel(document: document)
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: ParametersList(model: model).frame(width: 260, height: 400))
        window.contentView = host
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(400))
        // No waiting from here on: the clicks are answered at once.
        let field = try #require(allSubviews(of: host).compactMap { $0 as? NSTextField }.first { $0.stringValue.hasPrefix("31") })
        for across in [0.1, 0.5, 0.9] {
            window.makeFirstResponder(nil)
            #expect(field.currentEditor() == nil)
            let at = field.convert(NSPoint(x: field.bounds.width * across, y: field.bounds.midY), to: nil)
            func event(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            NSApplication.shared.postEvent(event(.leftMouseUp), atStart: false)  // for the field's own tracking of the press
            window.sendEvent(event(.leftMouseDown))
            #expect(field.currentEditor() != nil, "a click \(across) of the way across")
        }
        window.orderOut(nil)
    }
}
#endif
