// What the workspaces about the finished part (Test, Print) are built from: one frame with what you have at the left and the job at the
// right, one way to give a result, one message, one empty state and one place for the main button. The part stays clear between them.
// The messages and the footer are the iPad's too (Split and Mold use them there); the two columns are the Mac's.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import AppKit
#endif
import CADCore
import CADKernel
import SwiftUI

/// Rows folded away under a title. A click anywhere on the title opens them: a plain DisclosureGroup only takes one on its small arrow.
struct FoldedRows<Content: View>: View {
    let title: String
    let content: () -> Content
    @State private var open = false

    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            content()
        } label: {
            Text(title)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
                .onTapGesture { withAnimation { open.toggle() } }
        }
    }
}

/// Buttons side by side where all their words fit, else one above the other.
struct SideBySideOrStacked<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack { content }
            VStack(alignment: .leading, spacing: DS.Spacing.space3) { content }
        }
    }
}

/// What a result means. A colour is never used for anything else, and never without the words beside it.
enum PanelTone {
    case good, caution, bad, plain

    var color: Color {
        switch self {
        case .good: .green
        case .caution: .orange
        case .bad: .red
        case .plain: .secondary
        }
    }

    var symbol: String {
        switch self {
        case .good: "checkmark.circle.fill"
        case .caution: "exclamationmark.triangle.fill"
        case .bad: "xmark.octagon.fill"
        case .plain: "info.circle"
        }
    }
}

/// The answer, first and largest: a word or two, the number that goes with it, and what that means in a sentence.
struct PanelVerdict: View {
    let words: String
    var value: String?
    let tone: PanelTone
    var line: String?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space2) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.space3) {
                Image(systemName: tone.symbol).foregroundStyle(tone.color)
                Text(words)
                Spacer(minLength: 0)
                if let value { Text(value).monospacedDigit() }
            }
            .font(.title3.weight(.semibold))
            if let line { Text(line).font(.callout).fixedSize(horizontal: false, vertical: true) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Something to know or to decide, with the buttons that act on it under it.
struct PanelMessage<Actions: View>: View {
    let text: String
    let tone: PanelTone
    @ViewBuilder let actions: () -> Actions

    init(_ text: String, tone: PanelTone = .caution, @ViewBuilder actions: @escaping () -> Actions) {
        self.text = text
        self.tone = tone
        self.actions = actions
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.space3) {
            Image(systemName: tone.symbol).foregroundStyle(tone.color)
            VStack(alignment: .leading, spacing: DS.Spacing.space3) {
                Text(text).fixedSize(horizontal: false, vertical: true)
                actions().controlSize(.small)
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension PanelMessage where Actions == EmptyView {
    init(_ text: String, tone: PanelTone = .caution) { self.init(text, tone: tone) { EmptyView() } }
}

/// A panel with nothing in it yet: what is missing, and the button that goes and gets it.
struct PanelEmpty: View {
    let title: String
    let text: String
    var button: String?
    var action: () -> Void = {}

    var body: some View {
        VStack(spacing: DS.Spacing.space3) {
            Text(title).font(.body.weight(.medium))
            Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let button { Button(button, action: action) }
        }
        .padding(Panel.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// The bottom of the job's panel: the main button, which stays there however far the rest is scrolled.
struct PanelFooter<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space4) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(DS.Spacing.space5)
            .overlay(alignment: .top) { Divider() }
    }
}

/// Split's, Mold's and Render's footer: Export in the same place as in Print, the reason when it can't, and where the files went.
struct ExportFooter: View {
    let model: DocumentModel
    let title: String
    let help: String
    /// Why there is nothing to export yet; nil when there is.
    let missing: String?
    let action: () -> Void
    var body: some View {
        PanelFooter {
            #if os(macOS)
            if let saved = model.savedFiles { SavedFilesNote(model: model, files: saved) }
            #endif
            if let missing { Text(missing).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            Button(action: action) { Text(title).frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(missing != nil)
                .help(help)
            #if os(macOS)
            Button { model.openPiecesInBambuStudio() } label: { Text("Open in \(DocumentModel.usualSlicer.name)").frame(maxWidth: .infinity) }
                .controlSize(.large)
                .disabled(missing != nil)
                .help("Hand the pieces, laid out for printing, to \(DocumentModel.usualSlicer.name) to slice and print")
            #endif
        }
    }
}

#if os(macOS)
/// Where an export went, and the way there.
struct SavedFilesNote: View {
    let model: DocumentModel
    let files: [URL]

    var body: some View {
        PanelMessage(model.savedFilesWords(files), tone: .good) {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(files) }
        }
    }
}

/// The left column: the workspace's own list, when it has one, over the part's bodies.
struct WorkspaceSidebar<Accessory: View, Items: View>: View {
    let model: DocumentModel
    /// The list's title; nil leaves the bodies alone in the column.
    let title: String?
    /// The design's parameters under the bodies, to change a size here.
    var parameters = false
    /// A line under a body's name.
    let detail: (BodyResult) -> String?
    @ViewBuilder let accessory: () -> Accessory
    @ViewBuilder let items: () -> Items
    @State private var listOpen = true
    @State private var bodiesOpen = true

    var body: some View {
        VStack(spacing: Panel.inset) {
            if let title {
                SidebarPanel(title: title, open: $listOpen, accessory: accessory, content: items)
                    .frame(maxHeight: listOpen ? .infinity : PanelTouch.headerHeight)
            }
            SidebarPanel(title: "Bodies", open: $bodiesOpen, accessory: { EmptyView() }) {
                WorkspaceBodies(model: model, detail: detail)
            }
            .frame(maxHeight: bodiesOpen ? .infinity : PanelTouch.headerHeight)
            if parameters {
                ParametersPanel(model: model)
                    .frame(maxHeight: model.parametersOpen ? .infinity : PanelTouch.headerHeight)
            }
        }
        .frame(width: Panel.sidebarWidth)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// The part's bodies: click one to pick it, the eye shows or hides it.
private struct WorkspaceBodies: View {
    let model: DocumentModel
    let detail: (BodyResult) -> String?

    var body: some View {
        if model.bodies.isEmpty {
            PanelEmpty(title: "No bodies yet", text: "Draw a sketch and extrude it, or add a box.", button: "Go to Design") { model.setWorkspace(.design) }
        } else {
            List(model.bodies) { body in
                let hidden = model.isHidden(body.id)
                HStack(spacing: DS.Spacing.space3) {
                    Button { model.selectBody(body.id) } label: {
                        HStack(spacing: DS.Spacing.space3) {
                            Icon("cuboid", size: 14)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(body.name).lineLimit(1)
                                if let line = detail(body) { Text(line).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .opacity(hidden ? 0.5 : 1)
                    .help("Pick \(body.name) in the view")
                    HeaderIconButton(systemImage: hidden ? "eye.slash" : "eye", help: hidden ? "Show \(body.name)" : "Hide \(body.name)") {
                        model.setHidden([body.id], !hidden)
                    }
                }
                .contextMenu {
                    Toggle("For Reference Only", isOn: Binding(get: { model.isReference(body.id) }, set: { model.setReference([body.id], $0) }))
                        .disabled(model.document.isBoltPart(body.id))
                }
            }
            .listStyle(.sidebar)
        }
    }
}

/// Render's right column: its options, with Colour & Filament over them while that is open. Each can be there without the other.
struct RenderColumn: View {
    @Bindable var model: DocumentModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: Panel.inset) {
            if model.showInspector, model.canColour {
                SidebarPanel(title: "Colour & Filament", open: $model.showAppearance, accessory: { EmptyView() }) {
                    AppearancePanel(model: model)
                }
                .frame(maxHeight: model.showAppearance ? .infinity : PanelTouch.headerHeight)
            }
            if model.bodies.isEmpty {
                SidebarPanel(title: "Render", open: .constant(true), accessory: { EmptyView() }) {
                    PanelEmpty(title: "Nothing to render yet", text: "Make a body first, then see how it looks.", button: "Go to Design") { model.setWorkspace(.design) }
                }
            } else if model.showRenderOptions {
                RenderPanel(model: model)
            }
        }
        .frame(width: Panel.inspectorWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .environment(\.overStudioFloor, true)
        // On dark glass the system's grey comes out too dim for the small labels: a brighter one stands in for `.secondary`.
        .foregroundStyle(Color.primary, colorScheme == .dark ? AnyShapeStyle(Color.primary.opacity(0.65)) : AnyShapeStyle(.secondary))
    }
}

/// The right column: the job, with Colour & Filament over it while that is open.
struct WorkspaceColumn<Content: View>: View {
    @Bindable var model: DocumentModel
    let title: String
    @ViewBuilder let content: () -> Content
    @State private var open = true

    var body: some View {
        VStack(spacing: Panel.inset) {
            if model.showAppearance {
                SidebarPanel(title: "Colour & Filament", open: $model.showAppearance, accessory: { EmptyView() }) {
                    AppearancePanel(model: model)
                }
            }
            SidebarPanel(title: title, open: $open, accessory: { EmptyView() }) {
                VStack(spacing: 0) { content() }
            }
            .frame(maxHeight: open ? .infinity : PanelTouch.headerHeight, alignment: .top)
        }
        .frame(width: Panel.inspectorWidth)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}
#endif
