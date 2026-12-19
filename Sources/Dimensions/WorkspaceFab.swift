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
    @Namespace private var glass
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
        var items = Workspace.available.filter { $0 != .start }.map { workspace in
            Item(id: workspace.rawValue, title: workspace.rawValue, icon: workspace.symbol,
                 help: Self.withKey(workspace.help, .workspace(workspace)),
                 current: model.workspace == workspace && !sketching) { model.setWorkspace(workspace) }
        }
        let sketch = Item(id: "Sketch", title: "Sketch", icon: "pen-tool",
                          help: Self.withKey("Create a sketch: then click an origin plane or a flat face in the viewport", .newSketch),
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

    var body: some View {
        container {
            // Right-aligned, so a circle that opens into a pill under the pointer grows to the left; the small circles are kept
            // centred over the big one.
            VStack(alignment: .trailing, spacing: DS.Spacing.space4) {
                if open {
                    ForEach(items) { item in
                        circle(icon: item.icon, title: item.title, size: Self.itemSize, highlighted: item.current) {
                            item.action()
                            open = false
                        }
                        .padding(.trailing, (Self.size - Self.itemSize) / 2)
                        .help(item.help)
                        .accessibilityLabel(item.title)
                        .accessibilityAddTraits(item.current ? .isSelected : [])
                        .glassID(item.id, in: glass)
                        .transition(reduceMotion ? AnyTransition.opacity : AnyTransition.opacity.combined(with: .scale(scale: 0.6, anchor: .bottom)))
                    }
                }
                circle(icon: open ? "x" : currentIcon, title: open ? nil : currentTitle, size: Self.size, highlighted: false) { open.toggle() }
                    .help(open ? "Close" : "Workspace: \(currentTitle). Click to change.")
                    .accessibilityLabel("Workspace: \(currentTitle)")
                    .accessibilityValue(open ? "expanded" : "collapsed")
                    .glassID("fab", in: glass)
            }
        }
        .animation(motion, value: open)
        .onExitCommand { open = false }
        .onChange(of: model.workspace) { open = false }
    }

    /// One glass circle with a glyph, which opens into a pill with its name under the pointer. The current workspace is filled with
    /// the accent.
    private func circle(icon: String, title: String?, size: CGFloat, highlighted: Bool, action: @escaping () -> Void) -> some View {
        FabCircle(icon: icon, title: title, size: size, highlighted: highlighted, action: action)
    }

    /// One glass layer for the whole fan, so the circles can morph into and out of the button (macOS 26).
    @ViewBuilder private func container<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: DS.Spacing.space4) { content() }
        } else {
            content()
        }
    }
}

/// A circle that, under the pointer, opens into a pill to its left with its name before the glyph ("Render ◐"). The glyph stays put
/// at the right end; a capsule as tall as it is wide is the circle, so the one shape covers both.
private struct FabCircle: View {
    let icon: String
    let title: String?
    let size: CGFloat
    let highlighted: Bool
    let action: () -> Void
    @Environment(\.accent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    private var expanded: Bool { hovering && title != nil }

    var body: some View {
        let label = HStack(spacing: 0) {
            if expanded, let title {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.leading, size * 0.4)
                    .transition(.opacity)
            }
            Icon(icon, size: size * 0.42, renderedStroke: Icon.toolStroke)
                .frame(width: size, height: size)
        }
        .foregroundStyle(highlighted ? Color.white : Color.primary)
        .frame(height: size)
        .contentShape(Capsule())
        Group {
            if #available(macOS 26.0, *) {
                Button(action: action) { label }
                    .buttonStyle(.plain)
                    .glassEffect(highlighted ? .regular.tint(accent).interactive() : .regular.interactive(), in: .capsule)
            } else {
                Button(action: action) { label }
                    .buttonStyle(.plain)
                    .background(highlighted ? AnyShapeStyle(accent) : AnyShapeStyle(.regularMaterial), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12)))
                    .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
            }
        }
        .onHover { hovering = $0 }
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .spring(duration: 0.28, bounce: 0.12), value: expanded)
    }
}

private extension View {
    /// Ties a circle to its place in the fan's glass, so it morphs out of the button (macOS 26; nothing before).
    @ViewBuilder func glassID(_ id: String, in namespace: Namespace.ID) -> some View {
        if #available(macOS 26.0, *) {
            glassEffectID(id, in: namespace)
        } else {
            self
        }
    }
}
#endif
