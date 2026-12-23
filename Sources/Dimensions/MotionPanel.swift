// Test ▸ Motion's panel and tools: the parameter that moves the part and its range, Run, what clashes and when, a slider to go
// back and forth through the steps. Mac only, like the Strength side.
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
            press
            if !model.motionSetup.parameter.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 2) {
                    Text("Does anything bump?").font(.headline)
                    caption("Optional. Moves \(lead) slowly and looks for pieces that hit.")
                }
                run
                if let message = model.motion.message { warning(message) }
                result
                DisclosureGroup("More options") { options.padding(.top, DS.Spacing.space2) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: model.motionKey, initial: true) { model.prepareMotion() }
    }

    private func warning(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    /// The piece the words are about.
    private var lead: String { model.motionLeadName ?? "the piece" }

    // MARK: pressing it

    @ViewBuilder private var press: some View {
        let setup = model.motionSetup
        VStack(alignment: .leading, spacing: 2) {
            Text("Press it").font(.headline)
            if model.document.parameters.isEmpty {
                caption("Nothing can move yet. Add a parameter, like ButtonPressed, and use it in a Move.")
            } else if setup.parameter.isEmpty {
                caption(model.movingParameters.isEmpty ? "None of your parameters moves a piece. Use one in a Move, then come back."
                        : "Choose what moves, then click that piece in the 3D view to press it.")
            } else if let message = model.motion.rideMessage {
                warning(message)
            } else if let o = model.motionPositions {
                caption(o.moved.isEmpty ? "\(o.parameter) doesn't move any piece. Choose another under What moves."
                        : model.motion.pressedIn ? "\(lead) is pressed in. Click it to let it out." : "Click \(lead) in the 3D view to press it. Click again to let it out.")
            } else {
                HStack(spacing: DS.Spacing.space2) {
                    ProgressView().controlSize(.mini)
                    caption("Getting the pieces ready to move…")
                }
            }
        }
        if !model.document.parameters.isEmpty { whatMoves(setup) }
        if !setup.parameter.isEmpty {
            let presses = min(max(setup.presses, 1), MotionPlay.mostPresses), ready = model.motionPositions.map { !$0.moved.isEmpty } ?? false
            HStack(spacing: DS.Spacing.space2) {
                Text("Press it")
                CommitField(title: "Presses", text: "\(presses)") { t in
                    if let n = Int(t) { model.editMotion("Presses") { $0.presses = min(max(n, 1), MotionPlay.mostPresses) } }
                }
                .frame(width: 44)
                Text(presses == 1 ? "time" : "times")
                Spacer()
                if model.motion.playing?.presses ?? 0 > 0 {
                    Button("Stop", systemImage: "stop.fill") { model.stopMotionPlay() }
                } else {
                    Button("Play", systemImage: "play.fill") { model.playMotion() }
                        .disabled(!ready)
                        .help("Watch \(lead) go in and out \(presses) time\(presses == 1 ? "" : "s"), up to \(MotionPlay.mostPresses). Your design doesn't change.")
                }
            }
            if let playing = model.motion.playing, playing.presses > 0 {
                Text("Press \(model.motion.press) of \(playing.presses)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            HStack(spacing: DS.Spacing.space2) {
                Text("How far it goes in")
                CommitField(title: "How far it goes in", text: setup.to) { t in model.editMotion("Travel") { $0.to = t } }
                if Double(setup.to) != nil { Text(model.motionUnitName) }
            }
            .help("The distance of one press, not the number of presses. A number, or a parameter like PlugTravel.")
            if let differs = model.motionTravelDiffers {
                warning("Your design moves \(differs.travel) (\(differs.parameter)), not \(differs.typed).")
                Button("Use \(differs.travel)") { model.editMotion("Travel") { $0.to = differs.parameter } }.buttonStyle(.link)
            }
            if ready { MotionSlider(model: model) }
        }
    }

    /// The menu of what can move: the parameters that move pieces, by the pieces they move; the plain sizes are a menu further.
    private func whatMoves(_ setup: MotionSetup) -> some View {
        let movers = model.movingParameters, others = model.document.parameters.filter { p in !movers.contains { $0.name == p.name } }
        let gone = !setup.parameter.isEmpty && !model.document.parameters.contains { $0.name == setup.parameter }
        let picked = Binding(get: { setup.parameter }, set: { p in
            model.editMotion("What Moves") { $0.parameter = p; $0.to = model.motionTravel(of: p) ?? $0.to }
        })
        return LabeledContent("What moves") {
            Menu(gone ? "\(setup.parameter) (gone)" : setup.parameter.isEmpty ? "Choose" : model.moverTitle(setup.parameter)) {
                Picker("What moves", selection: picked) { ForEach(movers) { Text(model.moverTitle($0.name)).tag($0.name) } }
                    .pickerStyle(.inline).labelsHidden()
                if !others.isEmpty {
                    Menu("Other sizes") {
                        Picker("Other sizes", selection: picked) { ForEach(others) { Text($0.name).tag($0.name) } }.pickerStyle(.inline).labelsHidden()
                    }
                }
            }
        }
        .help(model.motionParameterLine(setup.parameter) ?? "The pieces that can move in your design")
    }

    // MARK: the move check

    @ViewBuilder private var options: some View {
        let setup = model.motionSetup
        VStack(alignment: .leading, spacing: DS.Spacing.space3) {
            HStack(spacing: DS.Spacing.space2) {
                Text("Starts at")
                CommitField(title: "Starts at", text: setup.from) { t in model.editMotion("Motion Start") { $0.from = t } }
                if Double(setup.from) != nil { Text(model.motionUnitName) }
            }
            Stepper("Positions to check: \(setup.steps)", value: Binding(get: { setup.steps }, set: { n in model.editMotion("Motion Steps") { $0.steps = n } }),
                    in: 5...MotionSetup.mostSteps, step: 5)
                .help("More positions find where a hit starts more exactly, and take longer")
            pairs(setup)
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
        if picked.count == 2, !setup.pairs.contains(where: { $0.joins(picked[0], picked[1]) }) {
            Button("Also Measure the Gap: \(name(picked[0])) – \(name(picked[1]))") {
                model.editMotion("Watch Gap") { $0.pairs.append(.init(picked[0], picked[1])) }
            }
            .buttonStyle(.link)
            .help("The next check also says how close these two come")
        } else if setup.pairs.isEmpty {
            caption("To also measure how close two pieces come, click one and ⇧-click the other.")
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
            ProgressView(value: model.motion.progress) { Text("Checking \(lead)…").font(.caption) }
            Button("Stop") { model.cancelMotionCheck() }
        } else {
            Button("Check for Bumps") { model.runMotionCheck() }
                .help("Moves \(lead) from start to end and looks for pieces that hit")
        }
    }

    @ViewBuilder private var result: some View {
        if !model.motion.running, let o = model.motion.outcome {
            if model.motionStale {
                Text("You changed the design. Check again.").font(.callout).foregroundStyle(.secondary)
            } else {
                let ok = MotionCheck.isClear(o), hits = o.hits
                Label(MotionCheck.headline(o), systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(o.clashes ? .red : ok ? .green : .orange)
                    .font(.callout.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(hits, id: \.pair) { hit in
                    row(MotionCheck.line(hit, o), icon: "burst.fill", color: .red) { model.selectClash(hit.pair, step: hit.worst) }
                        .help("Click to see these two where they overlap most, with the rest drawn faint. Click empty space to see the rest again.")
                }
                if let line = MotionCheck.problemLine(o) { warning(line) }
                ForEach(Array(zip(o.tight, MotionCheck.tightLines(o))), id: \.0.pair) { tight, line in
                    row(line, icon: "arrow.left.and.right", color: .orange) { model.selectClash(tight.pair) }
                        .help("Click to pick these two")
                }
                if let line = MotionCheck.skippedLine(o) {
                    warning(line)
                    Button("Show Them and Check Again") { model.showSkippedAndCheck() }
                        .buttonStyle(.link)
                        .help("Hidden pieces are left out, as they are often leftovers")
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

    private func row(_ text: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label { Text(text).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading) } icon: { Image(systemName: icon).foregroundStyle(color) }
                .font(.caption)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// How far in the piece is drawn. A view of its own, as it follows every frame of the animation.
private struct MotionSlider: View {
    let model: DocumentModel

    var body: some View {
        if let o = model.motionPositions, let first = o.steps.first, let last = o.steps.last {
            VStack(alignment: .leading, spacing: 2) {
                Slider(value: Binding(get: { model.motion.at }, set: { model.restMotion(at: $0) }), in: 0...1) { Text("How far in") }
                    minimumValueLabel: { Text("Out").font(.caption) } maximumValueLabel: { Text("In").font(.caption) }
                    .labelsHidden()
                    .help("Drag to move it by hand")
                HStack(alignment: .firstTextBaseline) {
                    Text("In \(MotionCheck.words(abs(last.value - first.value) * model.motion.at, o.unit))").monospacedDigit().foregroundStyle(.secondary)
                    if let step = model.shownMotionStep, !step.clashes.isEmpty {
                        Text(step.clashes.count == 1 ? "1 hit here" : "\(step.clashes.count) hits here").foregroundStyle(.red)
                    }
                    Spacer()
                    if model.motion.step != nil || model.motion.at > 0 {
                        Button("Back to How I Drew It") { model.showMotionStep(nil) }
                            .buttonStyle(.link)
                            .help("Pressing only moves the picture; your design never changes")
                    }
                }
                .font(.caption)
            }
        }
    }
}

/// A small text field that hands its text on when Return is pressed or it is left, not on every key.
private struct CommitField: View {
    let title: String
    let text: String
    /// Left as it was.
    var unchanged: () -> Void = {}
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
        if t.isEmpty || t == text { draft = text; unchanged() } else { commit(t); draft = text }
    }
}

/// The Test workspace's tools on its Motion side.
struct MotionToolbar {
    let model: DocumentModel

    @MainActor var sections: [ToolSection] {
        [ToolSection("run", systemBackground: true) {
            MoldGroup(title: "Press") {
                if model.motion.playing?.presses ?? 0 > 0 {
                    ToolButton(title: "Stop", icon: "square", help: "Stop pressing") { model.stopMotionPlay() }
                } else {
                    ToolButton(title: "Play", icon: "play",
                               help: model.motionSetup.parameter.isEmpty ? "Choose what moves in the panel first" : "Watch \(model.motionLeadName ?? "the piece") go in and out") {
                        model.playMotion()
                    }
                    .disabled(model.motionPositions?.moved.isEmpty ?? true)
                }
            }
        }]
    }

    /// The status bar's words on the Motion side.
    @MainActor static func statusText(_ model: DocumentModel) -> String {
        let lead = model.motionLeadName ?? "the piece"
        if model.motion.running { return "Checking \(lead)…" }
        if let playing = model.motion.playing, playing.presses > 0 { return "Press \(model.motion.press) of \(playing.presses)" }
        if let o = model.motion.outcome, !model.motionStale { return MotionCheck.headline(o) }
        if model.motionSetup.parameter.isEmpty { return "Choose what moves" }
        guard let o = model.motionPositions else { return model.motion.rideMessage ?? "Getting the pieces ready to move…" }
        return o.moved.isEmpty ? MotionCheck.verdict(o) : model.motion.pressedIn ? "Click \(lead) to let it out" : "Click \(lead) to press it"
    }
}
