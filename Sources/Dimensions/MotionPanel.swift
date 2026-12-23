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
            Divider()
            DisclosureGroup("Push-push latch (pin in a groove)") { TrackSection(model: model).padding(.top, DS.Spacing.space2) }
        }
        .onChange(of: model.motionKey, initial: true) { model.prepareMotion() }
        .padding(DS.Spacing.space6)
        .frame(width: StressPanel.width)
        .panelMaterial(in: .rect(cornerRadius: DS.Radius.window))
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

/// The track check: the groove, the pin and what happens to it.
private struct TrackSection: View {
    @Bindable var model: DocumentModel
    /// What was typed that is no length.
    @State private var notANumber: String?

    var body: some View {
        let setup = model.document.motion.track
        VStack(alignment: .leading, spacing: DS.Spacing.space3) {
            Text("Pushes a pin through a groove and lets it back, to see whether it catches and lets go.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text(setup.groove.map { "Groove: \(model.grooveName($0))" } ?? "Click the groove's flat floor, or pick its sketch")
                    .font(.callout).foregroundStyle(setup.groove == nil ? .secondary : .primary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                let picked = model.pickedGroove
                Button("Use Picked") { if let picked { edit("Groove") { $0.groove = picked } } }
                    .disabled(picked == nil)
                    .help(picked == nil ? "Click the groove's flat floor, or pick its sketch, first" : "Run the pin in what is picked")
            }
            length("Pin thickness", setup.pinDiameter, help: "How thick the pin or wire in the groove is") { v in edit("Pin") { $0.pinDiameter = v } }
            length("Push distance", setup.travel, help: "How far one press goes") { v in edit("Travel") { $0.travel = v } }
            if let notANumber {
                Text("“\(notANumber)” isn't a length above 0, so the old value was kept. Type a number like 1.3, or a parameter's name.").font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Picker("Pin moves",selection: Binding(get: { setup.direction }, set: { d in edit("Pin Direction") { $0.direction = d } })) {
                ForEach(StressSetup.Down.allCases, id: \.self) { Text(Self.title(of: $0)).tag($0) }
            }
            .help("The way the pin goes through the groove when pressed. If the groove moves and the pin stands still, it is the other way round.")
            Stepper("Pressed \(setup.cycles) time\(setup.cycles == 1 ? "" : "s")",value: Binding(get: { setup.cycles }, set: { n in edit("Presses") { $0.cycles = n } }), in: 1...10)
            Button("Run Track Check") { model.runTrackCheck() }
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
            let good = TrackCheck.works(o) && model.motion.trackNote == nil && TrackCheck.riskyLine(o) == nil && !o.strokes.contains { $0.end == .grooveEnd }
            Label(TrackCheck.verdict(o), systemImage: good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(o.jammed ? .red : good ? .green : .orange)
                .font(.callout.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            if let note = model.motion.trackNote {
                Text(note).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let line = TrackCheck.riskyLine(o) {
                Text(line).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(o.strokes.enumerated()), id: \.offset) { _, s in
                Text(TrackCheck.line(s)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func edit(_ action: String, _ change: @escaping (inout TrackSetup) -> Void) {
        model.motion.trackMessage = nil
        model.mutate(action) { change(&$0.motion.track) }
    }

    private func length(_ title: String, _ value: Double, help: String, _ use: @escaping (Double) -> Void) -> some View {
        HStack(spacing: DS.Spacing.space2) {
            Text(title)
            Spacer()
            CommitField(title: title, text: MotionCheck.number(value), unchanged: { notANumber = nil }) { t in
                let v = model.lengthTyped(t)
                notANumber = v == nil ? t : nil
                if let v { use(v) }
            }
            .frame(width: 80)
            Text("mm")
        }
        .font(.callout)
        .help(help + ". A number, or a parameter's name to take its value now.")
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
