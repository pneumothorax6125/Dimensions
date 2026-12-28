// The floating workspace button: a glass pill at the bottom right of the view that fans out the workspaces and Sketch.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import SwiftUI

/// The workspaces (Design, Test, Print, Render, Mold) and Sketch, out of the toolbar: one glass pill saying where the part is, which fans
/// a column of them out above it when clicked, each with its name. Picking one goes there and folds the fan back into the button.
struct WorkspaceFab: View {
    @Bindable var model: DocumentModel
    @State private var open = false
    @Namespace private var glass

    /// The pills' frames as they are laid out, each time one changes: for the tests.
    var onFrames: (([String: CGRect]) -> Void)?
    @State private var frames: [String: CGRect] = [:]

    init(model: DocumentModel, open: Bool = false, onFrames: (([String: CGRect]) -> Void)? = nil) {
        self.onFrames = onFrames
        _model = Bindable(model)
        _open = State(initialValue: open)
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let size: CGFloat = 48
    static let itemSize: CGFloat = 40

    private struct Item: Identifiable {
        let id: String
        let title: String
        let icon: String
        let help: String
        let current: Bool
        let action: () -> Void
    }

    private var sketching: Bool { model.sketchSession != nil }
    /// Split is entered from Print and belongs to it: while it is open, Print is the one lit.
    private var shown: Workspace { model.workspace == .split ? .print : model.workspace }

    /// Top to bottom, as the fan stands over the button.
    private var items: [Item] {
        var items = Workspace.switchable.map { workspace in
            Item(id: workspace.rawValue, title: workspace.rawValue, icon: workspace.symbol,
                 help: Self.withKey(workspace.switcherHelp, .workspace(workspace)),
                 current: shown == workspace && !sketching) {
                model.setWorkspace(workspace)
            }
        }
        let sketch = Item(id: "Sketch", title: "Sketch", icon: "pen-tool",
                          help: Self.withKey("Draw a sketch: then click the floor, front or side plane, or a flat face", .newSketch),
                          current: sketching) {
            if model.workspace != .design { model.setWorkspace(.design) }
            if model.sketchSession == nil { model.startSketch() }
        }
        items.insert(sketch, at: min(1, items.count))  // under Design: a sketch is made in Design
        return items
    }

    /// A tooltip with the command's key after it: "… (⌘3)".
    private static func withKey(_ help: String, _ command: ShortcutCommand) -> String {
        Shortcuts.label(command).map { "\(help) (\($0))" } ?? help
    }

    private var currentIcon: String { sketching ? "pen-tool" : shown.symbol }
    private var currentTitle: String { sketching ? "Sketch" : model.workspace == .split ? "Print: Split" : shown.rawValue }

    private var motion: Animation { reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.35, bounce: 0.15) }

    var body: some View {
        container {
            VStack(alignment: .trailing, spacing: DS.Spacing.space4) {
                if open {
                    ForEach(items) { item in
                        pill(icon: item.icon, title: item.title, size: Self.itemSize, highlighted: item.current, glassID: item.id) {
                            item.action()
                            open = false
                        }
                        .padding(.trailing, (Self.size - Self.itemSize) / 2)
                        .help(item.help)
                        .accessibilityLabel(item.title)
                        .accessibilityAddTraits(item.current ? .isSelected : [])
                        .transition(reduceMotion ? AnyTransition.opacity : AnyTransition.opacity.combined(with: .scale(scale: 0.6, anchor: .bottom)))
                    }
                }
                pill(icon: open ? "x" : currentIcon, title: open ? "Close" : currentTitle, size: Self.size, highlighted: false,
                     glassID: "fab") { open.toggle() }
                    .help(open ? "Close" : "Go to another workspace")
                    .accessibilityLabel("Workspace: \(currentTitle)")
                    .accessibilityValue(open ? "expanded" : "collapsed")
            }
        }
        .animation(motion, value: open)
        .onExitCommand { open = false }
        .onChange(of: model.workspace) { open = false }
    }

    /// A name and its glyph on one glass capsule, the glyphs under each other at the right. The current workspace is filled with the accent.
    private func pill(icon: String, title: String, size: CGFloat, highlighted: Bool, glassID: String, action: @escaping () -> Void) -> some View {
        FabPill(icon: icon, title: title, size: size, highlighted: highlighted, glassID: glassID, namespace: glass, action: action)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                guard let onFrames else { return }
                frames[glassID] = $0
                onFrames(frames)
            }
    }

    /// One glass layer for the whole fan, so the pills can morph into and out of the button (macOS 26). Its spacing (how near two
    /// shapes must be to melt into one) is kept under the gap between them.
    @ViewBuilder private func container<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 2) { content() }
        } else {
            content()
        }
    }
}

private struct FabPill: View {
    let icon: String
    let title: String
    let size: CGFloat
    let highlighted: Bool
    let glassID: String
    let namespace: Namespace.ID
    let action: () -> Void
    @Environment(\.accent) private var accent
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            FabPillLabel(icon: icon, title: title, size: size, highlighted: highlighted)
                .contentShape(Capsule())
                .background(Capsule().fill(highlighted ? .clear : DS.floatingBacking(colorScheme)))
                .fabGlass(highlighted: highlighted, accent: accent, id: glassID, in: namespace)
        }
        .buttonStyle(.plain)
    }
}

/// What a pill says: its name and its glyph.
struct FabPillLabel: View {
    let icon: String
    let title: String
    let size: CGFloat
    let highlighted: Bool

    var body: some View {
        HStack(spacing: 0) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
                .padding(.leading, size * 0.35)
            Icon(icon, size: size * 0.42, renderedStroke: Icon.toolStroke)
                .frame(width: size, height: size)
                // The toolbar icons' ink. In plain `primary` the glass washes a glyph's solid shapes out to a faint grey, hard to see on black.
                .foregroundStyle(highlighted ? Color.white : Color.primary.opacity(0.8))
        }
        .foregroundStyle(highlighted ? Color.white : Color.primary)
        .hoverFill(in: Capsule().inset(by: DS.Chrome.inset), ink: highlighted ? .white : .primary)
        // The glyph's accent parts would vanish on the accent-filled pill: they take its ink, faded, as on Sketch's toolbar.
        .environment(\.toolsOnTint, highlighted)
        .environment(\.toolsInk, .white)
    }
}

private extension View {
    /// The pill's glass capsule (the accent's when it is the current workspace), tied to its place in the fan's glass so it
    /// morphs out of the button (macOS 26); before, the system's material.
    @ViewBuilder func fabGlass(highlighted: Bool, accent: Color, id: String, in namespace: Namespace.ID) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(highlighted ? .regular.tint(accent).interactive() : .regular.interactive(), in: Capsule())
                .glassEffectID(id, in: namespace)
        } else {
            background(highlighted ? AnyShapeStyle(accent) : AnyShapeStyle(.regularMaterial), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12)))
                .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        }
    }
}
#endif
