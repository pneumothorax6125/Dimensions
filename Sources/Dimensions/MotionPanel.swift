// Test ▸ Motion's panel and tools: what the check found, trying the move by hand, what moves and how far, and Check for Bumps always at
// the bottom. Built from the same parts as the Strength side (TestViews.swift). Mac only, like it.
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

extension DocumentModel {
    /// Whether Test offers its Motion side: the part has something that moves, or several pieces one of which can be made to, or the user
    /// went there from the View menu.
    var offersMotion: Bool { testMode == .motion || !motionSetup.parameter.isEmpty || !movingParameters.isEmpty || ownBodies.count > 1 }

    /// Why the move can't be checked yet; nil when it can.
    var motionMissing: String? {
        if motionSetup.parameter.isEmpty { return "Choose what moves first." }
        if let o = motionPositions, o.moved.isEmpty { return "\(o.parameter) doesn't move any piece. Choose another under What moves." }
        return motion.rideMessage
    }
}

/// The Motion side of the Test panel.
struct MotionPanel: View {
    @Bindable var model: DocumentModel

    var body: some View {
        Group {
            if model.makingMove != nil {
                MakeItMoveForm(model: model)
            } else if model.document.parameters.isEmpty {
                PanelEmpty(title: "Nothing moves in this part yet", text: "Click a piece, say which way it goes and how far, then press it here.",
                           button: "Make It Move") { model.startMakingMove() }
            } else {
                MotionForm(model: model)
                MotionFooter(model: model)
            }
        }
        .onChange(of: model.motionKey, initial: true) { model.prepareMotion() }
    }
}

/// Make It Move: which piece, which way, how far.
private struct MakeItMoveForm: View {
    @Bindable var model: DocumentModel

    var body: some View {
        let making = model.makingMove ?? MoveInMaking()
        let piece = model.bodies.first { $0.id == making.body }.map { DocumentModel.shortName($0.name) }
        Form {
            Section("Make It Move") {
                LabeledContent("Piece") { Text(piece ?? "Click it in the view").foregroundStyle(piece == nil ? .secondary : .primary) }
                Picker("Goes", selection: Binding(get: { making.way }, set: { model.makingMove?.way = $0 })) {
                    ForEach(MoveInMaking.Way.allCases) { Text($0.rawValue).tag($0) }
                }
                LabeledContent("How far") {
                    HStack(spacing: DS.Spacing.space2) {
                        TextField("How far", text: Binding(get: { making.distance }, set: { model.makingMove?.distance = $0 }))
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .onSubmit { model.makeItMove() }
                        if Double(making.distance) != nil { Text("mm").foregroundStyle(.secondary) }
                    }
                }
                Text("The piece stays where it is in your design. This adds a Move step and a size for it, which Undo takes out again.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        PanelFooter {
            let missing = model.makingMoveMissing
            if let missing { Text(missing).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            Button { model.makeItMove() } label: { Text("Make It Move").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(missing != nil)
            Button { model.endMakingMove() } label: { Text("Cancel").frame(maxWidth: .infinity) }.controlSize(.large)
        }
    }
}

/// What the check found, then the move itself.
private struct MotionForm: View {
    @Bindable var model: DocumentModel

    /// The piece the words are about.
    private var lead: String { model.motionLeadName ?? "the piece" }

    var body: some View {
        let setup = model.motionSetup
        Form {
            if let message = model.motion.message { Section { PanelMessage(message) } }
            if !model.motion.running, let o = model.motion.outcome {
                Section {
                    if model.motionStale {
                        PanelMessage("The part or the move changed since the last check.", tone: .plain)
                    } else {
                        MotionResult(model: model, outcome: o)
                    }
                }
            }
            Section("Move") {
                if setup.parameter.isEmpty, model.movingParameters.isEmpty {
                    PanelMessage("Nothing moves in this part yet.", tone: .plain) {
                        Button("Make It Move") { model.startMakingMove() }.help("Click a piece, and say which way it goes and how far")
                    }
                }
                whatMoves(setup)
                if !setup.parameter.isEmpty {
                    number("Moves by", setup.to) { t in model.editMotion("Travel") { $0.to = t } }
                        .help("The distance of one press. A number, or a parameter like PlugTravel.")
                    if let differs = model.motionTravelDiffers {
                        PanelMessage("Your design moves \(differs.travel) (\(differs.parameter)), not \(differs.typed).") {
                            Button("Use \(differs.travel)") { model.editMotion("Travel") { $0.to = differs.parameter } }
                        }
                    }
                }
            }
            if !setup.parameter.isEmpty, model.motion.rideMessage == nil {
                if let o = model.motionPositions {
                    if !o.moved.isEmpty { Section("Try It") { tryIt(setup) } }
                } else if !model.motion.running {  // the check's own progress is at the bottom
                    Section { HStack { ProgressView().controlSize(.small); Text("Getting the pieces ready to move…").foregroundStyle(.secondary) } }
                }
            }
            if !setup.parameter.isEmpty {
                Section { FoldedRows("More options") { options(setup) } }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: trying it

    @ViewBuilder private func tryIt(_ setup: MotionSetup) -> some View {
        let presses = min(max(setup.presses, 1), MotionPlay.mostPresses)
        Text(model.motion.pressedIn ? "Click \(lead) in the view again to let it out." : "Click \(lead) in the view to press it.")
            .foregroundStyle(.secondary)
            .lineLimit(2, reservesSpace: true)  // the longer sentence pushed the slider away from under the pointer dragging it
            .fixedSize(horizontal: false, vertical: true)
        MotionSlider(model: model)
        LabeledContent("Presses") {
            HStack(spacing: DS.Spacing.space3) {
                CommitField(title: "Presses", text: "\(presses)") { t in
                    if let n = Int(t) { model.editMotion("Presses") { $0.presses = min(max(n, 1), MotionPlay.mostPresses) } }
                }
                .labelsHidden()
                .frame(width: 44)
                if let playing = model.motion.playing, playing.presses > 0 {
                    Button("Stop") { model.stopMotionPlay() }
                        .help("Press \(model.motion.press) of \(playing.presses)")
                } else {
                    Button("Play") { model.playMotion() }
                        .help("Watch \(lead) go in and out \(presses) time\(presses == 1 ? "" : "s"), up to \(MotionPlay.mostPresses). Your design doesn't change.")
                }
            }
        }
    }

    // MARK: the move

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

    /// A distance along the move, with its unit when it is a plain number.
    private func number(_ title: String, _ text: String, commit: @escaping (String) -> Void) -> some View {
        LabeledContent(title) {
            HStack(spacing: DS.Spacing.space2) {
                CommitField(title: title, text: text, commit: commit).labelsHidden()
                if Double(text) != nil { Text(model.motionUnitName).foregroundStyle(.secondary) }
            }
        }
    }

    @ViewBuilder private func options(_ setup: MotionSetup) -> some View {
        number("Starts at", setup.from) { t in model.editMotion("Motion Start") { $0.from = t } }
        Stepper("Positions to check: \(setup.steps)", value: Binding(get: { setup.steps }, set: { n in model.editMotion("Motion Steps") { $0.steps = n } }),
                in: 5...MotionSetup.mostSteps, step: 5)
            .help("More positions find where a hit starts more exactly, and take longer")
        pairs(setup)
    }

    /// The pairs whose gap is watched.
    @ViewBuilder private func pairs(_ setup: MotionSetup) -> some View {
        ForEach(setup.pairs, id: \.self) { pair in
            HStack {
                Text("Gap: \(name(pair.a)) – \(name(pair.b))").lineLimit(1)
                Spacer()
                Button { model.editMotion("Remove Gap") { $0.pairs.removeAll { $0 == pair } } } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help("Stop measuring this gap")
                    .accessibilityLabel("Stop measuring this gap")
            }
        }
        let picked = pickedBodies
        if picked.count == 2, !setup.pairs.contains(where: { $0.joins(picked[0], picked[1]) }) {
            Button("Measure the Gap: \(name(picked[0])) – \(name(picked[1]))") {
                model.editMotion("Watch Gap") { $0.pairs.append(.init(picked[0], picked[1])) }
            }
            .help("The next check also says how close these two come")
        } else if setup.pairs.isEmpty {
            Text("To measure how close two bodies come, click one and ⌘-click the other.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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
}

/// Check for Bumps, always in the same place, with the reason when it can't.
private struct MotionFooter: View {
    let model: DocumentModel

    var body: some View {
        PanelFooter {
            if model.motion.running {
                ProgressView(value: model.motion.progress) { Text("Checking \(model.motionLeadName ?? "the piece")…").font(.callout) }
                Button { model.cancelMotionCheck() } label: { Text("Stop").frame(maxWidth: .infinity) }.controlSize(.large)
            } else {
                let missing = model.motionMissing
                if let missing { Text(missing).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                Button { model.runMotionCheck() } label: { Text("Check for Bumps").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(missing != nil)
                    .help("Moves \(model.motionLeadName ?? "the piece") from start to end and looks for pieces that hit")
            }
        }
    }
}

/// What the check found: the answer, each place to look at, what to do next, and how far the answer goes.
private struct MotionResult: View {
    let model: DocumentModel
    let outcome: MotionOutcome

    var body: some View {
        let o = outcome, answer = MotionCheck.answer(o)
        VStack(alignment: .leading, spacing: DS.Spacing.space5) {
            PanelVerdict(words: answer.words, tone: answer.tone, line: MotionCheck.headline(o))
            ForEach(o.hits, id: \.pair) { hit in
                row(MotionCheck.line(hit, o), tone: .bad) { model.selectClash(hit.pair, step: hit.worst) }
                    .help("Click to see these two where they overlap most, with the rest drawn faint. Click empty space to see the rest again.")
            }
            if let line = MotionCheck.problemLine(o) { PanelMessage(line) }
            ForEach(Array(zip(o.tight, MotionCheck.tightLines(o))), id: \.0.pair) { tight, line in
                row(line, tone: .caution) { model.selectClash(tight.pair) }.help("Click to pick these two")
            }
            if let line = MotionCheck.skippedLine(o) {
                PanelMessage(line) {
                    Button("Show Them and Check Again") { model.showSkippedAndCheck() }.help("Hidden pieces are left out, as they are often leftovers")
                }
            }
            ForEach(Array(o.closest.enumerated()), id: \.offset) { _, c in
                row(MotionCheck.gapLine(c.gap, at: o.steps[c.step].value, o), tone: .plain) { model.selectClash(c.gap.pair, step: c.step) }
                    .help("Click to pick both bodies and see them at their closest")
            }
            HStack {
                if answer.tone != .good {
                    Button("Change It in Design") { model.setWorkspace(.design) }
                }
                if answer.tone != .bad {
                    Button("Next: Print") { model.setWorkspace(.print) }.help("See how it lies on the bed and what may go wrong when printing it")
                }
            }
            .font(.callout)
            Text(MotionCheck.assumedLine(o)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// A finding that shows itself in the view when clicked.
    private func row(_ text: String, tone: PanelTone, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline) {
                PanelMessage(text, tone: tone)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

extension MotionCheck {
    /// The answer in a word or two, with what it means. Only a check that saw everything and found room everywhere is good.
    static func answer(_ o: MotionOutcome) -> (words: String, tone: PanelTone) {
        if o.moved.isEmpty { return ("Nothing moved", .caution) }
        if o.clashes { return ("It hits", .bad) }
        if !o.compared { return ("Not checked", .caution) }
        if !o.tight.isEmpty { return ("Too close", .caution) }  // what was found comes before what was left out
        return o.problems || !o.skipped.isEmpty ? ("Partly checked", .caution) : ("Moves freely", .good)
    }

    /// What the answer rests on: positions are looked at one by one, and a print is never exactly what was drawn.
    static func assumedLine(_ o: MotionOutcome) -> String {
        "Checked at \(o.steps.count) positions, with the pieces exactly as drawn. Printed pieces come out a little different."
    }
}

/// How far in the piece is drawn. A view of its own, as it follows every frame of the animation.
private struct MotionSlider: View {
    let model: DocumentModel

    var body: some View {
        if let o = model.motionPositions, let first = o.steps.first, let last = o.steps.last {
            VStack(alignment: .leading, spacing: DS.Spacing.space1) {
                Slider(value: Binding(get: { model.motion.at }, set: { model.restMotion(at: $0) }), in: 0...1) { Text("How far in") }
                    minimumValueLabel: { Text("Out").font(.subheadline).foregroundStyle(Color.secondary) }
                    maximumValueLabel: { Text("In").font(.subheadline).foregroundStyle(Color.secondary) }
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
                .font(.subheadline)
            }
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
        if t.isEmpty || t == text { draft = text } else { commit(t); draft = text }
    }
}

/// The Test workspace's tools on its Motion side.
struct MotionToolbar {
    let model: DocumentModel

    @MainActor var sections: [ToolSection] {
        [ToolSection("make", systemBackground: true) {
            MoldGroup(title: "Move") {
                ToolButton(title: "Make It Move", icon: "make-it-move", active: model.makingMove != nil,
                           help: "Click a piece, and say which way it goes and how far") {
                    if model.makingMove == nil { model.startMakingMove() } else { model.endMakingMove() }
                }
                .disabled(model.bodies.isEmpty || model.motion.running)
            }
        }, ToolSection("run", systemBackground: true) {
            MoldGroup(title: "Press") {
                if model.motion.playing?.presses ?? 0 > 0 {
                    ToolButton(title: "Stop", icon: "stop", help: "Stop pressing") { model.stopMotionPlay() }
                } else {
                    ToolButton(title: "Play", icon: "play",
                               help: model.motionSetup.parameter.isEmpty ? "Choose what moves in the panel first" : "Watch \(model.motionLeadName ?? "the piece") go in and out") {
                        model.playMotion()
                    }
                    .disabled(model.motionPositions?.moved.isEmpty ?? true)
                }
            }
        }, ToolSection("section") {
            MoldGroup(title: "Section Analysis") {
                ToolButton(title: "Section Analysis", icon: DesignTool.sectionAnalysis.symbol,
                           active: model.sectionActive || model.pendingTool == .sectionAnalysis,
                           help: model.sectionActive ? "Show the pieces whole again"
                               : "Cut the pieces open to see inside, where they catch or clash; the design stays as it is") {
                    model.setSectionAnalysis(!model.sectionActive)
                }
                .disabled(model.bodies.isEmpty)
            }
        }]
    }

    /// The status bar's words on the Motion side.
    @MainActor static func statusText(_ model: DocumentModel) -> String {
        if model.document.parameters.isEmpty { return "" }  // the panel says what is missing
        let lead = model.motionLeadName ?? "the piece"
        if model.motion.running { return "Checking \(lead)…" }
        if let playing = model.motion.playing, playing.presses > 0 { return "Press \(model.motion.press) of \(playing.presses)" }
        if let o = model.motion.outcome, !model.motionStale { return MotionCheck.answer(o).words }
        if model.motionSetup.parameter.isEmpty { return "Choose what moves" }
        guard let o = model.motionPositions else { return model.motion.rideMessage ?? "Getting the pieces ready to move…" }
        return o.moved.isEmpty ? MotionCheck.verdict(o) : model.motion.pressedIn ? "Click \(lead) to let it out" : "Click \(lead) to press it"
    }
}
