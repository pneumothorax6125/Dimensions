// The floating messages and buttons over the viewport while a feature is being made (Mac). The model side is in ContextActions.swift,
// which the iPad app shares.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import SwiftUI

extension View {
    /// A message that wraps at `width` and reports its wrapped height to a hosting view's
    /// `fittingSize`. A `maxWidth` frame doesn't: the fitting size then counts one line, and the
    /// panel around the text comes out too short. Short messages keep their natural width.
    @ViewBuilder fileprivate func errorWrap(_ text: String, width: CGFloat) -> some View {
        if text.count > 40 {
            fixedSize(horizontal: false, vertical: true).frame(width: width, alignment: .leading)
        } else {
            fixedSize()
        }
    }
}

/// The options panel under a feature's size field: how it combines with the body, flip, and
/// OK / Cancel — the choices that matter while sizing it, next to where you're looking.
struct FeatureHUD: View {
    let model: DocumentModel
    /// Two rows instead of one, where one is wider than the room between the panels (the viewport decides).
    var stacked = false

    var body: some View {
        if let id = model.dragHandle?.featureID {
            VStack(alignment: .leading, spacing: DS.Spacing.space2) {
                // First, so the buttons stay under the pointer when a message comes or goes.
                controls(id)
                // Why the typed size can't be used, right where the user is looking.
                if let problem = model.handleProblem ?? model.errorText(of: id) {
                    Text(problem)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .errorWrap(problem, width: 320)
                }
                if model.handleProblem == nil, let warning = model.warningText(of: id) {
                    Text(warning)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .errorWrap(warning, width: 320)
                }
                if let note = model.handleNote, note.feature == id, model.handleProblem == nil {
                    Text(note.text)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .errorWrap(note.text, width: 320)
                }
            }
            .touchControls()
            .padding(DS.Spacing.space3)
            .floatingMaterial(in: .rect(cornerRadius: DS.Radius.xl2))
            .fixedSize()
        }
    }

    /// One row, or two when the room between the panels is too narrow for it: what it does to the body over the rest.
    private func controls(_ id: FeatureID) -> some View {
        let rows = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Spacing.space2)) : AnyLayout(HStackLayout(spacing: DS.Spacing.space3))
        return rows {
            if let op = model.operation(of: id) {
                SegmentedPicker(selection: Binding(get: { op }, set: { model.setOperation($0, of: id) }), options: Array(BodyOperation.allCases), compact: true) { o in
                    o.title
                }
                .fixedSize()
                .help("Join adds to the body, Cut removes from it, New Body makes a separate body, Keep Overlap keeps only where they overlap")
            }
            options(id)
        }
    }

    private func options(_ id: FeatureID) -> some View {
        HStack(spacing: DS.Spacing.space3) {
            if model.isMoveFeature(id) {
                SegmentedPicker(selection: Binding(get: { model.isRotating(id) }, set: { model.setRotating($0, of: id) }), options: [false, true], compact: true) { $0 ? "Rotate" : "Move" }
                .fixedSize()
                .help("What the typed value sets: a distance to move, or an angle to turn")
            }
            if let axis = model.transformAxis(id) {
                SegmentedPicker(selection: Binding(get: { axis }, set: { model.setTransformAxis($0, of: id) }), options: Array(Axis3.allCases), compact: true) { $0.rawValue }
                .fixedSize()
                .help("The axis to move along or turn about")
            }
            if let flipped = model.isFlipped(id) {
                Toggle(isOn: Binding(get: { flipped }, set: { _ in model.toggleFlip(id) })) {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .toggleStyle(.button)
                .help("Flip the direction")
                .accessibilityLabel("Flip Direction")
            }
            let pivots = model.draftPivotOptions(id)
            if !pivots.isEmpty {
                let now = model.draftPivot(id)
                Menu {
                    ForEach(pivots, id: \.face) { option in
                        Button(option.label) { model.setDraftPivot(option.face, of: id) }
                    }
                } label: {
                    Label("Stays put: " + (pivots.first { $0.face == now }?.label ?? "pick"),
                          systemImage: "square.dashed.inset.filled")
                }
                .menuStyle(.button)
                .fixedSize()
                .help("The flat face the drafted faces pivot about: the neutral plane. The body narrows (or widens) away from it")
                if let other = model.oppositeDraftPivot(id) {
                    Button { model.setDraftPivot(other, of: id) } label: { Image(systemName: "arrow.left.arrow.right") }
                        .help("Flip the pull direction: pivot about the face on the other side of the body")
                        .accessibilityLabel("Flip Pull Direction")
                }
            }
            if model.canStartOnFace(id) {
                let start = model.startFace(of: id)
                Menu {
                    Button("Start from the Selected Face") {
                        if let face = model.selectedFlatFace { model.setStartFace(face, of: id) }
                    }
                    .disabled(model.selectedFlatFace == nil)
                    Button("Start on the Profile's Plane") { model.setStartFace(nil, of: id) }
                        .disabled(start == nil)
                } label: {
                    Label(start == nil ? "Start" : "From Face", systemImage: "arrow.up.to.line")
                }
                .menuStyle(.button)
                .fixedSize()
                .help("Extrude from a face of a body instead of from the profile's own plane: select a flat face parallel to the sketch, then choose it here")
            }
            if model.newFeature == id {
                Button("Cancel") { model.cancelNewFeature() }
                    .help("Take this new step out again (Esc; in the field, the first Esc only undoes the typing)")
            }
            // No default-button shortcut: it would take Return from the size field before the
            // field could store what was typed. Return in the field already means OK.
            // A move or a turn makes nothing, so it is never "Create".
            Button(FinishTitle.of(new: model.newFeature == id && model.transformAxis(id) == nil)) { model.finishFeatureEdit() }
                .help(FinishTitle.help(new: model.newFeature == id))
        }
    }
}

/// What the button that ends a step says: it makes a new one, and is done with one that was there. (The iPad says OK, which is
/// what its number pad and its tutorial say.)
enum FinishTitle {
    static func of(new: Bool) -> String {
        #if os(macOS)
        new ? "Create" : "Done"
        #else
        "OK"
        #endif
    }

    static func help(new: Bool) -> String { new ? "Keep it (Return)" : "Done with it (Return)" }
}

/// The Pattern tool's options, under its fields: rectangular or circular, what is wrong with the
/// settings, and OK / Cancel.
struct SketchPatternHUD: View {
    let model: DocumentModel

    var body: some View {
        if let session = model.sketchSession, session.isOffsetting {
            VStack(alignment: .leading, spacing: DS.Spacing.space2) {
                if let problem = session.message ?? session.offsetProblem {
                    Text(problem)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .errorWrap(problem, width: 280)
                }
                HStack(spacing: DS.Spacing.space3) {
                    Text("Offset").font(.caption.weight(.semibold))
                    Button("Cancel") {
                        session.cancelOffset()
                        model.overlayRevision += 1
                    }
                    .help("Take the offset back (Esc)")
                    Button(FinishTitle.of(new: true)) { model.commitSketchTyped() }
                        .help("Keep the offset (Return)")
                }
            }
            .touchControls()
            .padding(DS.Spacing.space3)
            .floatingMaterial(in: .rect(cornerRadius: DS.Radius.xl2))
            .fixedSize()
        } else if let session = model.sketchSession, let setup = session.patternSetup {
            VStack(alignment: .leading, spacing: DS.Spacing.space2) {
                if let problem = session.message ?? session.patternProblem {
                    Text(problem)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .errorWrap(problem, width: 280)
                }
                HStack(spacing: DS.Spacing.space3) {
                    SegmentedPicker(selection: Binding(get: { setup.kind }, set: { kind in
                        session.setPatternKind(kind)
                        model.overlayRevision += 1
                    }), compact: true) { $0.title }
                    .fixedSize()
                    .help("Copy in a grid, or around a point")
                    if !session.patternIsNew {
                        Button("Delete") { model.commitSketch(session.deletePattern()) }
                            .help("Remove the pattern's copies (⌫)")
                    }
                    Button("Cancel") {
                        session.cancelPattern()
                        model.overlayRevision += 1
                    }
                    .help("Take the pattern back (Esc)")
                    Button(FinishTitle.of(new: session.patternIsNew)) { model.commitSketchTyped() }
                        .help("Keep the pattern (Return)")
                }
            }
            .touchControls()
            .padding(DS.Spacing.space3)
            .floatingMaterial(in: .rect(cornerRadius: DS.Radius.xl2))
            .fixedSize()
        }
    }
}

/// The sketch Mirror tool's choices: the line is clicked in the sketch, or an axis is chosen here.
struct SketchMirrorBar: View {
    let model: DocumentModel
    @Environment(\.accent) private var accent

    var body: some View {
        if let session = model.sketchSession, let setup = session.mirrorSetup {
            HStack(spacing: DS.Spacing.space3) {
                if let problem = session.message {
                    Text(problem)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .errorWrap(problem, width: 320)
                } else {
                    Text(session.mirrorLineName.map { "Mirror across \($0)" } ?? "Click the line to mirror across")
                        .font(.callout.weight(.medium))
                }
                axisButton("X Axis", SketchMirrorDef.xAxis, setup, session, help: "Mirror across the sketch's x axis (up and down swap)")
                axisButton("Y Axis", SketchMirrorDef.yAxis, setup, session, help: "Mirror across the sketch's y axis (left and right swap)")
                if !session.mirrorIsNew {
                    Button("Delete") { model.commitSketch(session.deleteMirror()); model.overlayRevision += 1 }
                        .help("Remove the mirror image (⌫)")
                }
                Button("Cancel") {
                    session.cancelMirror()
                    model.overlayRevision += 1
                }
                .help("Take the mirror back (Esc)")
                Button(FinishTitle.of(new: session.mirrorIsNew)) { model.commitSketchTyped() }
                    .disabled(setup.line == "")
                    .help(setup.line == "" ? "Click the line to mirror across first" : "Keep the mirror (Return)")
            }
            .touchControls()
            .padding(.horizontal, DS.Spacing.space4)
            .padding(.vertical, DS.Spacing.space2)
            .floatingMaterial(in: Capsule())
            .fixedSize()
            .transition(.opacity)
        }
    }

    private func axisButton(_ title: String, _ axis: EntityID, _ setup: SketchMirrorDef, _ session: SketchSession, help: String) -> some View {
        Button(title) {
            session.setMirrorLine(axis)
            model.overlayRevision += 1
        }
        .buttonStyle(.bordered)
        .tint(setup.line == axis ? accent : nil)
        .help(help)
        .accessibilityAddTraits(setup.line == axis ? .isSelected : [])
    }
}

/// OK and Cancel for a feature with no drag handle to carry them (see DocumentModel.featureWithoutHandle).
struct FeatureDoneBar: View {
    let model: DocumentModel

    var body: some View {
        if let id = model.featureWithoutHandle {
            HStack(spacing: DS.Spacing.space3) {
                if let problem = model.errorText(of: id) {
                    Text(problem)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .errorWrap(problem, width: 420)
                } else {
                    Text(model.featureName(id))
                        .font(.callout.weight(.medium))
                    Text("Set it up in the inspector")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                // Through all and To face have no size to drag, so no panel with this button; and their message asks for it.
                if let flipped = model.isFlipped(id) {
                    Toggle(isOn: Binding(get: { flipped }, set: { _ in model.toggleFlip(id) })) {
                        Image(systemName: "arrow.up.arrow.down")
                    }
                    .toggleStyle(.button)
                    .help("Flip the direction")
                    .accessibilityLabel("Flip Direction")
                }
                if model.newFeature == id {
                    Button("Cancel") { model.cancelNewFeature() }
                        .help("Take this new step out again")
                }
                Button(FinishTitle.of(new: model.newFeature == id)) { model.finishFeatureEdit() }
                    .help(FinishTitle.help(new: model.newFeature == id))
            }
            .touchControls()
            .padding(.horizontal, DS.Spacing.space4)
            .padding(.vertical, DS.Spacing.space2)
            .floatingMaterial(in: .capsule)
            .fixedSize()
            .transition(.opacity)
        }
    }
}
