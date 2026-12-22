// Test ▸ Motion's panel and tools: the parameter that moves the part and its range, Run, what clashes and when, a slider to go
// back and forth through the steps, and the track check for a pin in a groove. Mac only, like the Strength side.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import SwiftUI

/// The switch at the top of the Test panel.
struct TestModeSwitch: View {
    let model: DocumentModel

    var body: some View {
        SegmentedPicker(selection: Binding(get: { model.testMode }, set: { model.setTestMode($0) }), label: "Test") { (m: TestMode) in m.rawValue }
            .help("Strength: does it hold the weight? Motion: do the moving pieces run without hitting anything?")
    }
}

struct MotionPanel: View {
    @Bindable var model: DocumentModel

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space4) {
            TestModeSwitch(model: model)
            moveSetup
            run
            if let message = model.motion.message { warning(message) }
            result
            Divider()
            TrackSection(model: model)
        }
        .padding(DS.Spacing.space6)
        .frame(width: StressPanel.width)
        .panelMaterial(in: .rect(cornerRadius: DS.Radius.window))
    }

    private func warning(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: the move check

    @ViewBuilder private var moveSetup: some View {
        let setup = model.document.motion
        Text("Move check").font(.headline)
        if model.document.parameters.isEmpty {
            Text("Add a parameter that moves the part first, like ButtonPressed, and use it in a Move or a size.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
            Picker("Moves", selection: Binding(get: { setup.parameter }, set: { p in model.editMotion("Motion Parameter") { $0.parameter = p } })) {
                Text("Pick a parameter").tag("")
                ForEach(model.document.parameters) { Text($0.name).tag($0.name) }
                // A renamed or deleted one still shows, so it can be seen that it is gone.
                if !setup.parameter.isEmpty, !model.document.parameters.contains(where: { $0.name == setup.parameter }) {
                    Text("\(setup.parameter) (gone)").tag(setup.parameter)
                }
            }
            .help("The parameter that moves the part, for example how far a button is pressed")
            HStack(spacing: DS.Spacing.space2) {
                CommitField(title: "From", text: setup.from) { t in model.editMotion("Motion Range") { $0.from = t } }
                Text("to")
                CommitField(title: "To", text: setup.to) { t in model.editMotion("Motion Range") { $0.to = t } }
            }
            .help("Where it starts and ends: numbers, or the name of a parameter like PlugTravel")
            Stepper("In \(setup.steps) steps", value: Binding(get: { setup.steps }, set: { n in model.editMotion("Motion Steps") { $0.steps = n } }),
                    in: 5...MotionSetup.mostSteps, step: 5)
                .help("More steps find when a clash starts more exactly, and take longer")
            pairs(setup)
            references
        }
    }

    /// The pairs whose gap is watched.
    @ViewBuilder private func pairs(_ setup: MotionSetup) -> some View {
        ForEach(setup.pairs, id: \.self) { pair in
            HStack {
                Text("Gap: \(name(pair.a)) – \(name(pair.b))").font(.callout).lineLimit(1)
                Spacer()
                Button { model.editMotion("Remove Gap") { $0.pairs.removeAll { $0 == pair } } } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Stop watching this gap")
            }
        }
        let picked = pickedBodies
        Button("Watch the Gap Between Two Bodies") {
            model.editMotion("Watch Gap") { $0.pairs.append(.init(picked[0], picked[1])) }
        }
        .buttonStyle(.link)
        .disabled(picked.count != 2 || setup.pairs.contains { $0.joins(picked[0], picked[1]) })
        .help(picked.count == 2 ? "Report how close \(name(picked[0])) and \(name(picked[1])) come" : "Pick two bodies first: click one, then ⇧-click the other")
    }

    /// Bodies that stand for real things.
    @ViewBuilder private var references: some View {
        let names = model.bodies.filter { model.isReference($0.id) }.map(\.name)
        if !names.isEmpty {
            Text("Reference, never printed: \(names.joined(separator: ", "))").font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The bodies the selection touches, whole or by a face.
    private var pickedBodies: [FeatureID] {
        var out: [FeatureID] = []
        for pick in model.selection where pick.isWholeBody || pick.isFace {
            if let id = model.meshes[safe: pick.body]?.id, !out.contains(id) { out.append(id) }
        }
        return out
    }

    private func name(_ id: FeatureID) -> String { model.bodies.first { $0.id == id }?.name ?? "a body that is gone" }

    @ViewBuilder private var run: some View {
        if model.motion.running {
            ProgressView(value: model.motion.progress) { Text("Moving the part…").font(.caption) }
            Button("Stop") { model.cancelMotionCheck() }
        } else {
            Button("Run") { model.runMotionCheck() }
                .keyboardShortcut(.defaultAction)
                .disabled(model.document.motion.parameter.isEmpty)
                .help(model.document.motion.parameter.isEmpty ? "Pick the parameter that moves the part first" : "Step through the range and look for clashes")
        }
    }

    @ViewBuilder private var result: some View {
        if let o = model.motion.outcome {
            if model.motionStale {
                Text("The part or the check changed. Run again.").font(.callout).foregroundStyle(.secondary)
            } else {
                let ok = !o.clashes && !o.problems
                Label(MotionCheck.verdict(o), systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(o.clashes ? .red : ok ? .green : .orange)
                    .font(.callout.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if let line = MotionCheck.problemLine(o) { warning(line) }
                scrub(o)
                ForEach(Array(o.runs.enumerated()), id: \.offset) { _, run in
                    row(MotionCheck.line(run, o), icon: "burst.fill", color: .red) { model.selectClash(run.pair, step: run.worst) }
                        .help("Click to pick both bodies and see it where it is deepest")
                }
                ForEach(Array(o.closest.enumerated()), id: \.offset) { _, c in
                    row(MotionCheck.gapLine(c.gap, at: o.steps[c.step].value, o), icon: "arrow.left.and.right", color: .secondary) {
                        model.selectClash(c.gap.pair, step: c.step)
                    }
                    .help("Click to pick both bodies and see them at their closest")
                }
            }
        }
    }

    private func scrub(_ o: MotionOutcome) -> some View {
        let last = o.steps.count - 1, at = min(model.motion.step ?? 0, last)
        return VStack(alignment: .leading, spacing: 2) {
            Slider(value: Binding(get: { Double(at) }, set: { model.showMotionStep(Int($0.rounded())) }), in: 0...Double(max(last, 1)), step: 1) {
                Text("Position")
            }
            .labelsHidden()
            .help("Drag to move the part through the range")
            HStack {
                Text("\(o.parameter) \(MotionCheck.words(o.steps[at].value, o.unit))").monospacedDigit()
                Spacer()
                let count = o.steps[at].clashes.count
                Text(count == 0 ? "clear" : count == 1 ? "1 clash" : "\(count) clashes").foregroundStyle(count == 0 ? Color.secondary : .red)
            }
            .font(.caption)
        }
    }

    private func row(_ text: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label { Text(text).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading) } icon: { Image(systemName: icon).foregroundStyle(color) }
                .font(.caption)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// The track check: the groove, the pin and what happens to it.
private struct TrackSection: View {
    @Bindable var model: DocumentModel

    var body: some View {
        let setup = model.document.motion.track
        VStack(alignment: .leading, spacing: DS.Spacing.space3) {
            Text("Track check").font(.headline)
                .help("For push-push latches and cams: a pin is pushed through a groove and let back, sliding along the sloped walls")
            HStack {
                Text(setup.groove.map { "Groove: \(model.grooveName($0))" } ?? "Click the groove's flat floor, or pick its sketch")
                    .font(.callout).foregroundStyle(setup.groove == nil ? .secondary : .primary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                let picked = model.pickedGroove
                Button("Use Picked") { if let picked { edit("Groove") { $0.groove = picked } } }
                    .disabled(picked == nil)
                    .help(picked == nil ? "Click the groove's flat floor, or pick its sketch, first" : "Run the pin in what is picked")
            }
            HStack(spacing: DS.Spacing.space2) {
                CommitField(title: "Pin", text: MotionCheck.number(setup.pinDiameter)) { t in number(t) { v in edit("Pin") { $0.pinDiameter = v } } }
                Text("mm pin, pressed")
                CommitField(title: "Travel", text: MotionCheck.number(setup.travel)) { t in number(t) { v in edit("Travel") { $0.travel = v } } }
                Text("mm")
            }
            .font(.callout)
            Picker("Pressed", selection: Binding(get: { setup.direction }, set: { d in edit("Pin Direction") { $0.direction = d } })) {
                ForEach(StressSetup.Down.allCases, id: \.self) { Text(Self.title(of: $0)).tag($0) }
            }
            .help("The way the pin goes through the groove when pressed. If the groove moves and the pin stands still, it is the other way round.")
            Stepper("\(setup.cycles) presses", value: Binding(get: { setup.cycles }, set: { n in edit("Presses") { $0.cycles = n } }), in: 1...10)
            Button("Run Track") { model.runTrackCheck() }
                .disabled(setup.groove == nil)
                .help(setup.groove == nil ? "Pick the groove first" : "Push the pin through the groove and let it back")
            if let message = model.motion.trackMessage {
                Text(message).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let o = model.motion.track { result(o) }
        }
    }

    @ViewBuilder private func result(_ o: TrackOutcome) -> some View {
        if model.trackStale {
            Text("The part or the check changed. Run again.").font(.callout).foregroundStyle(.secondary)
        } else {
            Label(TrackCheck.verdict(o), systemImage: o.jammed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(o.jammed ? .red : .green)
                .font(.callout.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            if let line = TrackCheck.riskyLine(o) {
                Text(line).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(o.strokes.enumerated()), id: \.offset) { _, s in
                Text(TrackCheck.line(s)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func edit(_ action: String, _ change: @escaping (inout TrackSetup) -> Void) { model.mutate(action) { change(&$0.motion.track) } }

    private func number(_ text: String, _ use: (Double) -> Void) {
        if let v = Double(text.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "mm", with: "").trimmingCharacters(in: .whitespaces)), v > 0 { use(v) }
    }

    static func title(of d: StressSetup.Down) -> String {
        switch d {
        case .minusZ: "Down"
        case .plusZ: "Up"
        case .minusY: "Toward the front"
        case .plusY: "Toward the back"
        case .minusX: "Toward the left"
        case .plusX: "Toward the right"
        }
    }
}

/// A small text field that hands its text on when Return is pressed or it is left, not on every key.
private struct CommitField: View {
    let title: String
    let text: String
    let commit: (String) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(title, text: $draft)
            .multilineTextAlignment(.trailing)
            .focused($focused)
            .onAppear { draft = text }
            .onChange(of: text) { draft = text }
            .onChange(of: focused) { if !focused { done() } }
            .onSubmit(done)
            .accessibilityLabel(title)
    }

    private func done() {
        let t = draft.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { draft = text } else if t != text { commit(t); draft = text }
    }
}

/// The Test workspace's tools on its Motion side.
struct MotionToolbar {
    let model: DocumentModel

    @MainActor var sections: [ToolSection] {
        [ToolSection("run", systemBackground: true) {
            MoldGroup(title: "Run") {
                if model.motion.running {
                    ToolButton(title: "Stop", icon: "square", help: "Stop the check") { model.cancelMotionCheck() }
                } else {
                    ToolButton(title: "Run", icon: "play",
                               help: model.document.motion.parameter.isEmpty ? "Pick the parameter that moves the part in the panel first" : "Step through the range and look for clashes") {
                        model.runMotionCheck()
                    }
                    .disabled(model.document.motion.parameter.isEmpty)
                }
            }
        }]
    }

    /// The status bar's words on the Motion side.
    @MainActor static func statusText(_ model: DocumentModel) -> String {
        guard let o = model.motion.outcome else { return "Pick the parameter that moves the part to start" }
        return model.motionStale ? "The part changed, run again" : MotionCheck.verdict(o)
    }
}
