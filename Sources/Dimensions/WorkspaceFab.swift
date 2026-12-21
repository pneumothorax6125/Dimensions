// The floating workspace button: a glass circle at the bottom right of the view that fans out the workspaces and Sketch.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import SwiftUI

/// The workspaces (Design, Split, Mold, Render) and Sketch, out of the toolbar: one glass circle showing where the part is, which fans
/// a column of glass circles out above it when clicked. Picking one goes there and folds the fan back into the button.
struct WorkspaceFab: View {
    @Bindable var model: DocumentModel
    @State private var open = false
    /// The circle under the pointer, which is grown into a pill with its name: found by one hover over the whole column, from the
    /// circles' frames (a hover on each glass circle did not reach the ones fanned out).
    @State private var hovered: String?
    @State private var frames: [String: CGRect] = [:]
    @Namespace private var glass

    /// The circles' frames as they are laid out, each time one changes: for the tests.
    var onFrames: (([String: CGRect]) -> Void)?

    init(model: DocumentModel, open: Bool = false, hovered: String? = nil, onFrames: (([String: CGRect]) -> Void)? = nil) {
        self.onFrames = onFrames
        _model = Bindable(model)
        _open = State(initialValue: open)
        _hovered = State(initialValue: hovered)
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

    /// Top to bottom, as the fan stands over the button.
    private var items: [Item] {
        var items = Workspace.switchable.map { workspace in
            // Split is entered from Print and belongs to it: while it is open, Print is the one lit.
            Item(id: workspace.rawValue, title: workspace.rawValue, icon: workspace.symbol,
                 help: Self.withKey(workspace.switcherHelp, .workspace(workspace)),
                 current: (model.workspace == workspace || workspace == .print && model.workspace == .split) && !sketching) {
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

    private var currentIcon: String { sketching ? "pen-tool" : model.workspace.symbol }
    private var currentTitle: String { sketching ? "Sketch" : model.workspace.rawValue }

    private var motion: Animation { reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.35, bounce: 0.15) }
    private var hoverMotion: Animation { reduceMotion ? .easeOut(duration: 0.12) : .spring(duration: 0.35, bounce: 0.12) }

    var body: some View {
        container {
            // Right-aligned, so a circle that opens into a pill under the pointer grows to the left; the small circles are kept
            // centred over the big one.
            VStack(alignment: .trailing, spacing: DS.Spacing.space4) {
                if open {
                    ForEach(items) { item in
                        circle(icon: item.icon, title: item.title, size: Self.itemSize, highlighted: item.current, glassID: item.id) {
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
                circle(icon: open ? "x" : currentIcon, title: open ? "Close" : currentTitle, size: Self.size, highlighted: false,
                       glassID: "fab") { open.toggle() }
                    .help(open ? "Close" : "Workspace: \(currentTitle). Click to change.")
                    .accessibilityLabel("Workspace: \(currentTitle)")
                    .accessibilityValue(open ? "expanded" : "collapsed")
            }
            // In the window's coordinates, which do not move as the column widens.
            .onContinuousHover(coordinateSpace: .global) { phase in
                var under: String?
                let shown = Set(open ? items.map(\.id) + ["fab"] : ["fab"])
                if case .active(let p) = phase { under = frames.first { shown.contains($0.key) && $0.value.contains(p) }?.key }
                // The whole layout moves in one transaction, so the pill's right end stays put while it grows.
                if under != hovered { withAnimation(hoverMotion) { hovered = under } }
            }
        }
        .animation(motion, value: open)
        .onExitCommand { open = false }
        .onChange(of: model.workspace) { open = false }
        .onChange(of: open) { hovered = nil }
    }

    /// One glass circle with a glyph, which opens into a pill with its name under the pointer. The current workspace is filled with
    /// the accent.
    private func circle(icon: String, title: String, size: CGFloat, highlighted: Bool, glassID: String,
                        action: @escaping () -> Void) -> some View {
        FabCircle(icon: icon, title: title, size: size, highlighted: highlighted, expanded: hovered == glassID, glassID: glassID,
                  namespace: glass, action: action)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                frames[glassID] = $0
                onFrames?(frames)
            }
    }

    /// One glass layer for the whole fan, so the circles can morph into and out of the button (macOS 26). Its spacing (how near two
    /// shapes must be to melt into one) is kept under the gap between the circles, so a growing pill does not pull its neighbours in.
    @ViewBuilder private func container<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 2) { content() }
        } else {
            content()
        }
    }
}

/// A circle that, under the pointer, grows to the left into a pill with its name before the glyph ("Render ◐"), as WATCHER's Ask
/// button does. One glass capsule that widens, the name revealed from under the glyph as it does (always laid out, its shown width
/// going from 0 to its own), so the pill reads as the button growing, its right end and glyph staying where they are.
private struct FabCircle: View {
    let icon: String
    let title: String
    let size: CGFloat
    let highlighted: Bool
    /// Under the pointer (see WorkspaceFab.hovered).
    let expanded: Bool
    let glassID: String
    let namespace: Namespace.ID
    let action: () -> Void
    @Environment(\.accent) private var accent
    @State private var titleWidth: CGFloat = 0

    var body: some View {
        let expanded = expanded && titleWidth > 0
        Button(action: action) {
            HStack(spacing: 0) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.leading, size * 0.35)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { titleWidth = $0 }
                    .frame(width: expanded ? titleWidth : 0, alignment: .trailing)
                    .clipped()
                    .opacity(expanded ? 1 : 0)
                Icon(icon, size: size * 0.42, renderedStroke: Icon.toolStroke)
                    .frame(width: size, height: size)
            }
            .foregroundStyle(highlighted ? Color.white : Color.primary)
            .contentShape(Capsule())
            .fabGlass(highlighted: highlighted, accent: accent, id: glassID, in: namespace)
        }
        .buttonStyle(.plain)
    }
}

private extension View {
    /// The circle's glass capsule (the accent's when it is the current workspace), tied to its place in the fan's glass so it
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
