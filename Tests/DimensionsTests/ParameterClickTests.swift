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

    /// + made a parameter that wasn't ready for its name: what was typed next ran as tool shortcuts. And Tab after the name stayed in
    /// the name, so the size typed next replaced it.
    @Test func aNewParameterTakesItsNameAndThenItsSize() async throws {
        let model = DocumentModel(document: CADDocument())
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ParametersList(model: model).frame(width: 260, height: 400))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(300))

        /// The words being edited, once a field holding `text` has the keyboard.
        func editor(holding text: String) async throws -> NSTextView? {
            for _ in 0..<200 {
                if let e = window.firstResponder as? NSTextView, e.string == text { return e }
                try await Task.sleep(for: .milliseconds(10))
            }
            return nil
        }
        func key(_ characters: String, _ code: UInt16) {
            window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, characters: characters,
                                              charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
        }
        model.addParameterToName()
        let name = try #require(try await editor(holding: "p1"), "its name has the keyboard")
        name.selectAll(nil)
        name.insertText("Depth", replacementRange: name.selectedRange())
        try await Task.sleep(for: .milliseconds(50))
        key("\t", 48)
        let size = try #require(try await editor(holding: "10 mm"), "Tab goes on to its size")
        #expect(model.document.parameters.map(\.name) == ["Depth"])
        size.selectAll(nil)
        size.insertText("12", replacementRange: size.selectedRange())
        try await Task.sleep(for: .milliseconds(50))
        key("\r", 36)
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.document.parameters.first?.expression.hasPrefix("12") == true)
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
        keepTheMainRunLoopGoing()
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

    /// A field following a press makes AppKit listen for the window server's events, and from then on each real one (the mouse moving, say)
    /// stops the main run loop, long after the test. An app starts its loop again; the tests' process ends when its loop stops, as if all
    /// were well, and the tests still to come are left out. So the rest of the run goes on in a loop that is started again. The process
    /// ends when the tests are done, as always: they call `exit`.
    private func keepTheMainRunLoopGoing() {
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) { while true { CFRunLoopRun() } }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
}
#endif
