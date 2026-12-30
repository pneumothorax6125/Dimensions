// The timeline: every feature in build order, as a horizontal bar along the bottom of the window,
// with a marker that rolls the model back to any point (like the timeline in other CAD tools).
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import SwiftUI

extension Feature {
    /// The glyph for a feature, the same as the tool that makes it.
    var iconName: String {
        switch kind {
        case .sketch: return "pen-tool"
        case .extrude: return DesignTool.extrude.symbol
        case .fillet: return DesignTool.fillet.symbol
        case .chamfer: return DesignTool.chamfer.symbol
        case .revolve: return DesignTool.revolve.symbol
        case .sweep: return DesignTool.sweep.symbol
        case .loft: return DesignTool.loft.symbol
        case .twistSweep: return DesignTool.twistSweep.symbol
        case .rib: return DesignTool.rib.symbol
        case .hole: return DesignTool.hole.symbol
        case .bolt: return DesignTool.bolt.symbol
        case .snapLid: return DesignTool.snapLid.symbol
        case .hinge: return DesignTool.hinge.symbol
        case .screwPost: return DesignTool.screwPost.symbol
        case .printShape(let p): return p.style.symbol
        case .thread: return DesignTool.thread.symbol
        case .pipe: return DesignTool.pipe.symbol
        case .move: return DesignTool.move.symbol
        case .rotate: return "rotate-cw"  // from older files
        case .scale: return DesignTool.scale.symbol
        case .combine: return DesignTool.combine.symbol
        case .plane: return DesignTool.plane.symbol
        case .mirror: return DesignTool.mirror.symbol
        case .pattern: return DesignTool.pattern.symbol
        case .shell: return DesignTool.shell.symbol
        case .draft: return DesignTool.draft.symbol
        case .split: return DesignTool.split.symbol
        case .layOnFloor: return DesignTool.layOnFloor.symbol
        case .project: return DesignTool.project.symbol
        case .importBody: return "file-box"
        case .image: return DesignTool.canvas.symbol
        case .primitive(let p):
            switch p.kind {
            case .box: return DesignTool.box.symbol
            case .cylinder: return DesignTool.cylinder.symbol
            case .sphere: return DesignTool.sphere.symbol
            case .torus: return DesignTool.torus.symbol
            case .coil: return DesignTool.coil.symbol
            }
        }
    }
}

/// A timeline item's right-click menu. A view of its own, so working out which moves are allowed (not cheap on a
/// long timeline) happens when the menu is built, not each time the bar is drawn.
private struct TimelineItemMenu: View {
    let model: DocumentModel
    let feature: Feature
    let index: Int

    var body: some View {
        let f = feature
        let locked = model.isLocked(f.id)  // the model refuses these for a locked step: say so by greying them
        Button("Edit \(f.name)\(locked ? " (locked)" : "")") { model.editFeature(f.id) }.disabled(locked)
        if model.isSketch(f.id) {
            Button(DocumentModel.otherFaceTitle) { model.putOnAnotherFace(f.id) }.disabled(!model.canPutOnAnotherFace(f.id))
        }
        if model.profileSource(f.id) != nil {
            Button("Reselect Profiles…") { model.reselectProfiles(f.id) }.disabled(locked)
        }
        Button(f.suppressed ? "Turn On" : "Turn Off") {
            model.updateFeature(f.id, f.suppressed ? "Turn On" : "Turn Off") { $0.suppressed.toggle() }
        }
        .disabled(locked)
        Button("Roll Back to Here") { model.setMarker(index) }
        if model.canRepeat(f.id) {
            Button("Repeat in a Circle…") { model.repeatFeature(f.id, .circular) }
            Button("Repeat in a Row…") { model.repeatFeature(f.id, .linear) }
        }
        Divider()
        Button("Move Earlier") { model.moveFeature(f.id, to: index - 1) }
            .disabled(index == 0 || model.reorderProblem(f.id, to: index - 1) != nil)
        Button("Move Later") { model.moveFeature(f.id, to: index + 1) }
            .disabled(index + 1 >= model.document.features.count || model.reorderProblem(f.id, to: index + 1) != nil)
        Divider()
        Button("Delete \(f.name)", role: .destructive) { model.askThenDeleteFeature(f.id) }.disabled(locked)
    }
}

struct TimelineBar: View {
    @Environment(\.accent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let model: DocumentModel
    /// Where the marker is while it's being dragged.
    @State private var dragPosition: Int?
    /// A feature being dragged to another place in the timeline, and how far it has moved.
    @State private var moving: (id: FeatureID, dx: CGFloat)?

    nonisolated static let height: CGFloat = 44
    private static let item: CGFloat = 30
    private static let spacing: CGFloat = 4
    private static var step: CGFloat { item + spacing }

    private var marker: Int { dragPosition ?? model.markerPosition }

    private static let endID = "timeline-end"

    /// Brings the marker into view: all the way right when it is at the end, else the feature it sits after.
    private func scrollToMarker(_ proxy: ScrollViewProxy, animated: Bool) {
        let features = model.document.features
        let position = model.markerPosition
        let scroll = {
            if position >= features.count { proxy.scrollTo(Self.endID, anchor: .trailing) }
            else if position > 0 { proxy.scrollTo(features[position - 1].id) }
            else if let first = features.first?.id { proxy.scrollTo(first, anchor: .leading) }
        }
        if animated && !reduceMotion { withAnimation { scroll() } } else { scroll() }
    }

    var body: some View {
        let marks = model.timelineMarks
        return HStack(spacing: DS.Spacing.space4) {
            playback
            Divider().frame(height: 22)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Self.spacing) {
                        ForEach(Array(model.document.features.enumerated()), id: \.element.id) { i, f in
                            item(f, index: i, marks: marks)
                        }
                        // Room after the last feature for the marker, and something to scroll to that shows it.
                        Color.clear.frame(width: 12, height: 1).id(Self.endID)
                    }
                    .padding(.horizontal, DS.Spacing.space2)
                    .frame(height: Self.height)
                    // One marker view that is moved, not rebuilt at each position: a drag that
                    // swapped it between list slots would be cancelled after a single step.
                    .overlay(alignment: .leading) {
                        markerView
                            .offset(x: DS.Spacing.space2 + CGFloat(min(marker, model.document.features.count)) * Self.step - 6)
                    }
                }
                .onChange(of: model.document.features.count) { scrollToMarker(proxy, animated: true) }
                // A document opens with the marker in view: at the end, unless it was saved rolled back. The bar's
                // width settles a moment after it appears, so it is scrolled again then.
                .onAppear {
                    scrollToMarker(proxy, animated: false)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { scrollToMarker(proxy, animated: false) }
                }
                .task(id: model.document.features.first?.id) { scrollToMarker(proxy, animated: false) }
                // A click brings its feature into view on the timeline.
                .onChange(of: marks) {
                    if let id = marks.first { withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(id) } }
                }
            }
            if model.document.features.isEmpty {
                Text("The steps you take appear here, in the order they're built.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, DS.Spacing.space4)
        .frame(height: Self.height)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panelMaterial(in: .rect(cornerRadius: DS.Radius.xl3))
    }

    /// Start · back one · forward one · end, for the marker. (Named here: the symbols' own names
    /// have start and end the wrong way round for a timeline.)
    private var playback: some View {
        let count = model.document.features.count, at = model.markerPosition
        func button(_ symbol: String, to position: Int) -> some View {
            Button { model.setMarker(position) } label: { Image(systemName: symbol) }
                .hoverFill(in: Circle(), diameter: DS.ControlHeight.regular)
        }
        return HStack(spacing: DS.Spacing.space3) {
            button("backward.end.fill", to: 0)
                .help("Roll back to the start").accessibilityLabel("Start").disabled(at == 0)
            button("backward.frame.fill", to: at - 1)
                .help("Go back one step").accessibilityLabel("Back one").disabled(at == 0)
            button("forward.frame.fill", to: at + 1)
                .help("Go forward one step").accessibilityLabel("Forward one").disabled(at >= count)
            button("forward.end.fill", to: count)
                .help("Roll forward to the end").accessibilityLabel("End").disabled(at >= count)
        }
        .buttonStyle(.borderless)
        .labelStyle(.iconOnly)
        .frame(height: Self.item)
    }

    /// What resting the pointer on a step says: why it could not be built, or what can be done with it.
    static func tip(_ f: Feature, in model: DocumentModel) -> String {
        if let problem = model.errorText(of: f.id) ?? model.warningText(of: f.id) { return "\(f.name): \(problem)" }
        return "\(f.name)\(f.suppressed ? " (turned off)" : "") · double-click to edit · drag to reorder"
    }

    private func item(_ f: Feature, index: Int, marks: [FeatureID]) -> some View {
        let selected = marks.contains(f.id)
        // What's picked in the viewport comes from this body or sketch: a fainter mark.
        let related = !selected && model.browserHighlights.contains(f.id)
        let error = model.result?.errors[f.id]
        let rolledBack = index >= marker
        let dx = moving?.id == f.id ? moving?.dx ?? 0 : 0
        return Icon(f.iconName, size: 17)
            .frame(width: Self.item, height: Self.item)
            .background(selected ? accent.opacity(0.28) : related ? accent.opacity(0.12) : Color.primary.opacity(0.05),
                        in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                if error != nil {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.red)
                        .offset(x: 2, y: 2)
                } else if model.flaws.values.contains(f.id) || model.result?.idleCuts.contains(f.id) == true {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.orange)
                        .offset(x: 2, y: 2)
                }
            }
            .hoverFill(in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
            .opacity(rolledBack ? 0.35 : f.suppressed ? 0.5 : 1)
            .contentShape(Rectangle())
            .offset(x: dx)
            .zIndex(dx == 0 ? 0 : 1)
            .shadow(color: .black.opacity(dx == 0 ? 0 : 0.25), radius: 4, y: 2)
            .help(Self.tip(f, in: model))
            // The keyboard reaches it too (Tab, with keyboard navigation on): Space selects it, as a click does, and Return edits it.
            .focusable()
            .onKeyPress(.space) { select(f); return .handled }
            .onKeyPress(.return) { model.editFeature(f.id); return .handled }
            .onTapGesture(count: 2) { model.editFeature(f.id) }
            .onTapGesture { select(f) }
            // Drag sideways to move it earlier or later in the timeline.
            .gesture(DragGesture(minimumDistance: 6)
                .onChanged { g in moving = (f.id, g.translation.width) }
                .onEnded { g in
                    // The lifted item settles into its new slot instead of cutting there (no slide with Reduce Motion).
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                        moving = nil
                        let steps = Int((g.translation.width / Self.step).rounded())
                        if steps != 0 { model.moveFeature(f.id, to: index + steps) }
                    }
                })
            .contextMenu { TimelineItemMenu(model: model, feature: f, index: index) }
            .id(f.id)
            // Its own element: the icon hides itself from VoiceOver, which took the name with it. Pressing selects, as a click does.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(f.name)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { select(f) }
            .accessibilityAction(named: "Edit") { model.editFeature(f.id) }
    }

    /// Selects a feature, as a click on its item does.
    private func select(_ f: Feature) {
        model.selection = []
        model.dismissedSketchBar = nil
        model.bringIntoModel(f.id)
        model.selectedFeature = f.id
    }

    /// The marker: drag it left or right to roll the model back or forward.
    private var markerView: some View {
        Capsule()
            .fill(accent)
            .frame(width: 4, height: Self.item + 6)
            .padding(.horizontal, 2)
            .contentShape(Rectangle().inset(by: -6))
            .help("Drag to roll the model back to an earlier point")
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { g in
                        let start = model.markerPosition
                        let p = min(max(start + Int((g.translation.width / Self.step).rounded()), 0), model.document.features.count)
                        if p != dragPosition {
                            dragPosition = p
                            model.previewMarker(p)
                        }
                    }
                    .onEnded { _ in
                        if let p = dragPosition { model.setMarker(p) }
                        dragPosition = nil
                    }
            )
            .accessibilityLabel("Timeline marker")
            .accessibilityValue(markerDescription)
            // VoiceOver's increment and decrement step it, as the forward and back buttons do.
            .accessibilityAdjustableAction { direction in
                let at = model.markerPosition, count = model.document.features.count
                switch direction {
                case .increment: if at < count { model.setMarker(at + 1) }
                case .decrement: if at > 0 { model.setMarker(at - 1) }
                @unknown default: break
                }
            }
    }

    /// Where the marker is, for VoiceOver.
    private var markerDescription: String {
        let features = model.document.features, at = min(marker, features.count)
        if at >= features.count { return "At the end, after all \(features.count) steps" }
        if at == 0 { return "At the start, before \(features.first?.name ?? "the first step")" }
        return "After \(features[at - 1].name), \(at) of \(features.count)"
    }
}
