// A message with only an OK button, which Return and Esc both answer.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import AppKit
import SwiftUI

extension View {
    /// Shows a message over the window while there is one. `close` takes it away.
    ///
    /// A button of an alert has one key: Return as a plain button, Esc as a cancel button. So OK is a plain one, and Esc
    /// is read from the key event.
    func okMessage(_ title: String, _ message: String?, close: @escaping () -> Void) -> some View {
        alert(title, isPresented: Binding(get: { message != nil }, set: { if !$0 { close() } }), presenting: message) { _ in
            Button("OK", action: close)
        } message: { Text($0) }
            .background { EscOnSheet(listening: message != nil, action: close) }
    }
}

/// Runs `action` when Esc is pressed in the sheet over this window.
private struct EscOnSheet: NSViewRepresentable {
    let listening: Bool
    let action: () -> Void

    func makeNSView(context: Context) -> Listener { Listener() }

    func updateNSView(_ view: Listener, context: Context) {
        view.action = action
        view.listen(listening)
    }

    static func dismantleNSView(_ view: Listener, coordinator: ()) { view.listen(false) }

    final class Listener: NSView {
        var action: () -> Void = {}
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func listen(_ on: Bool) {
            guard on != (monitor != nil) else { return }
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = !on ? nil : NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let handled = MainActor.assumeIsolated { () -> Bool in
                    guard let self, let window = self.window, event.keyCode == 53, let sheet = event.window, sheet.sheetParent === window else { return false }
                    self.action()
                    return true
                }
                return handled ? nil : event
            }
        }
    }
}
#endif
