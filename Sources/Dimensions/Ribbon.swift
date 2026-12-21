// Pieces of the window's top bar: the area that drags the window, and undo and redo. The workspaces are switched with the floating
// button (WorkspaceFab.swift), whose tooltips say what each workspace is for and holds.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import AppKit
import SwiftUI

/// Drags the window from the empty parts of the ribbon, and zooms it on a double click, as a titlebar does (the ribbon is drawn in the
/// titlebar's place).
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ view: NSView, context: Context) {}

    final class DragView: NSView {
        // AppKit drags the window itself from a view that says so; calling `performDrag` as well made it log "Window move completed
        // without beginning". A double click zooms, as on a titlebar.
        override var mouseDownCanMoveWindow: Bool { true }

        override init(frame: NSRect) {
            super.init(frame: frame)
            let doubleClick = NSClickGestureRecognizer(target: self, action: #selector(zoom))
            doubleClick.numberOfClicksRequired = 2
            addGestureRecognizer(doubleClick)
        }

        required init?(coder: NSCoder) { nil }

        @objc private func zoom() { window?.performZoom(nil) }
    }
}

// MARK: Undo and redo

/// Undo and redo, at the far right of the ribbon.
struct UndoRedoButtons: View {
    @Bindable var model: DocumentModel
    /// The ink the buttons draw in on the tinted sketch band; nil on the plain view.
    let ink: Color?
    static let buttonWidth: CGFloat = 34
    @Environment(\.undoManager) private var undoManager
    /// Bumped when the undo history changes, so the buttons are read again.
    @State private var undoTick = 0

    var body: some View {
        _ = undoTick  // read, so a change to the history draws the buttons again
        let manager = undoManager ?? model.undoManager
        return HStack(spacing: 0) {
            PanelToggle(title: "Undo", systemImage: "arrow.uturn.backward", ink: ink, help: "Undo the last change (⌘Z)") { manager?.undo() }
                .disabled(!(manager?.canUndo ?? false))
            PanelToggle(title: "Redo", systemImage: "arrow.uturn.forward", ink: ink, help: "Redo what was undone (⇧⌘Z)") { manager?.redo() }
                .disabled(!(manager?.canRedo ?? false))
        }
        // Not the checkpoint notification: reading `canUndo` posts it, which would draw the buttons again, and so on.
        .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidCloseUndoGroup)) { _ in undoTick += 1 }
        .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidUndoChange)) { _ in undoTick += 1 }
        .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidRedoChange)) { _ in undoTick += 1 }
    }
}
#endif
