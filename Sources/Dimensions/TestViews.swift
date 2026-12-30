// The Test workspace's two columns. Left: the part's strength tests and its bodies. Right: the answer first, then what the test is, with
// Run always at the bottom. The words are in StressPanel.swift; the Motion side's own controls are in MotionPanel.swift.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import CADCore
import CADStress
import simd
import SwiftUI

struct TestSidebar: View {
    @Bindable var model: DocumentModel

    var body: some View {
        WorkspaceSidebar(model: model, title: model.testMode == .strength && !model.bodies.isEmpty ? "Tests" : nil,
                         detail: { model.isReference($0.id) ? "Only a reference" : model.filamentLine(of: $0.id) ?? "PLA, unless you choose another" }) {
            HeaderIconButton(systemImage: "plus", help: "Add a test") { model.newStressTest() }
        } items: {
            StrengthTestList(model: model)
        }
    }
}

/// The part's tests, each with how it stands; click one to work on it.
private struct StrengthTestList: View {
    @Bindable var model: DocumentModel
    @State private var renaming: StressSetup?
    @State private var newName = ""
    /// The list has the keyboard: ⌫ deletes the chosen test, the arrows go to the next. A click alone doesn't give it to a list here.
    @FocusState private var focused: Bool

    var body: some View {
        if model.document.stressTests.isEmpty {
            PanelEmpty(title: "No tests yet", text: "Each weight you try is kept here, with its result.")
        } else {
            let weakest = model.weakestStressTest
            List(selection: Binding(get: { model.activeStressTest?.id }, set: { if let id = $0 { model.chooseStressTest(id) } })) {
                ForEach(model.document.stressTests) { test in
                    HStack(spacing: DS.Spacing.space3) {
                        Icon("test", size: 14)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(test.name).lineLimit(1)
                            Text(StressPanel.verdict(of: test.id, model)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if model.stressRunningIDs.contains(test.id) { ProgressView().controlSize(.small) }
                        else if test.id == weakest { Text("Weakest").font(.subheadline.weight(.medium)) }
                    }
                    .contentShape(.rect)
                    .simultaneousGesture(TapGesture().onEnded {
                        model.chooseStressTest(test.id)
                        focused = true
                    })
                    .tag(test.id)
                    .contextMenu {
                        Button("Duplicate") { model.duplicateStressTest(test.id) }
                        Button("Rename…") { newName = test.name; renaming = test }
                        Divider()
                        Button("Delete", role: .destructive) { model.deleteStressTest(test.id) }
                    }
                }
            }
            .listStyle(.sidebar)
            .focused($focused)
            .onDeleteCommand { if let id = model.activeStressTest?.id { model.deleteStressTest(id) } }
            .alert("Rename Test", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { test in
                TextField("Name", text: $newName)
                Button("Rename") { model.renameStressTest(test.id, to: newName) }
                Button("Cancel", role: .cancel) {}
            }
        }
    }
}

struct TestColumn: View {
    @Bindable var model: DocumentModel

    var body: some View {
        WorkspaceColumn(model: model, title: "Test") {
            if model.offersMotion {
                TestModeSwitch(model: model)
                    .padding(.horizontal, DS.Spacing.space6)
                    .padding(.bottom, DS.Spacing.space4)
            }
            if model.bodies.isEmpty {
                PanelEmpty(title: "Nothing to test yet", text: "Make a body first, then see whether it holds.", button: "Go to Design") { model.setWorkspace(.design) }
            } else if model.testMode == .motion {
                MotionPanel(model: model)
            } else {
                StrengthForm(model: model)
                StrengthFooter(model: model)
            }
        }
    }
}

/// The answer, then the test it is the answer to.
private struct StrengthForm: View {
    @Bindable var model: DocumentModel

    var body: some View {
        let test = model.activeStressTest
        let desk = test.map { model.deskFaces(for: $0) } ?? []
        Form {
            if let test, model.stressTurn(test) != nil {
                Section { turned(test) }
            } else if let why = test.flatMap({ model.stressFailure($0.id) }) {
                let gone = DocumentModel.goneFaces(of: test ?? StressSetup(body: ""), from: model.bodies)
                Section { PanelMessage(why, tone: .bad) { if !gone.isEmpty { TakeOutGone(model: model, gone: gone) } } }
            } else if let o = model.stressOutcome, let test {
                Section {
                    if model.stressStale {
                        PanelMessage("The part, the test or the print settings changed since the last run.", tone: .plain)
                    } else {
                        StrengthResult(model: model, outcome: o, test: test)
                    }
                }
            }
            // A reason already given above, or beside Run, isn't given twice.
            if let message = model.stressNote {
                Section { PanelMessage(message) }
            }
            if let test {
                setup(test, desk: desk)
            } else {
                Section { PanelMessage(StressPanel.nextStep(nil) ?? "", tone: .plain) }
            }
            if model.hasBolts { Section { PanelMessage(StressPanel.boltLine, tone: .plain) } }
        }
        .formStyle(.grouped)
    }

    /// The part was turned in the design: the same down is another way for it now, and only the user knows which one they mean.
    private func turned(_ test: StressSetup) -> some View {
        let follows = model.stressTurn(test).flatMap { StressTurn.turned(test, by: $0) } != nil
        return PanelMessage(StressPanel.turnedLine) {
            VStack(alignment: .leading, spacing: DS.Spacing.space3) {
                Button("Turn the Test Too") { model.turnStressTestWithPart(test) }
                    .disabled(!follows)
                    .help(follows ? "The weight pulls on the part the way it did before" : "The part was turned to a slant: choose Down when in use yourself")
                Button("Keep Down as It Is") { model.keepStressDirections(test) }
                    .help("The part is used the way it lies now")
                if !follows {
                    Text("It was turned to a slant, so the test can't follow it.").font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func setup(_ test: StressSetup, desk: [FaceRef]) -> some View {
        Section("Weight") {
            if test.pushes.isEmpty {
                Text("Click where the weight goes, then Push.").foregroundStyle(.secondary)
            }
            let pushes = model.workedOut(test).pushes
            ForEach(Array(pushes.enumerated()), id: \.offset) { _, push in
                facesRow(icon: StrengthWeight.icon(of: push.direction), color: StrengthMarkView.pushColor,
                         text: StrengthWeight.words(push.amount, push.unit),
                         value: StressPanel.title(of: push.direction)
                             + (push.turns || push.direction == .squeeze ? "" : ", \(StrengthWeight.title(of: push.spread).lowercased())"), faces: push.faces)
            }
            if let total = StressPanel.totalLine(pushes) { Text(total).foregroundStyle(.secondary) }
            Toggle("Stays on for a long time", isOn: bind(test, \.longTerm, "Weight Stays On", "Short Push"))
                .help("On for hooks, shelves, stands and holders: plastic under a weight that stays slowly sags and can give "
                    + "way, so the margin is judged more strictly. Off for a short push, like pressing a button.")
        }
        Section("Fixed") {
            if !test.held.isEmpty {
                facesRow(icon: "lock.fill", color: StrengthMarkView.heldColor, text: "Fixed here",
                         value: test.held.count == 1 ? "1 face" : "\(test.held.count) faces", faces: test.held)
            } else if !desk.isEmpty {
                facesRow(icon: "lock.fill", color: StrengthMarkView.heldColor, text: "Stands on the desk", value: "", faces: desk)
            }
            if test.held.isEmpty {
                Text(StressPanel.fixedLine(test, onDesk: !desk.isEmpty || model.standsOnEdges(test))).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !test.held.isEmpty || test.tape {
                Toggle("With double-sided tape (VHB)", isOn: bind(test, \.tape, "Held by Tape", "Held Fast"))
                    .help("On when the fixed faces are stuck to the wall or desk with foam tape: the result says whether the tape "
                        + "holds, using 3M's ratings for VHB tape (much less for a weight that stays on).")
            }
        }
        Section {
            LabeledContent("Down when in use") {  // the words give way, not the choice: "Toward t…" was all four of them
                Picker("Down when in use", selection: Binding(get: { test.down }, set: { model.setStressDown($0) })) {
                    ForEach(StressSetup.Down.allCases, id: \.self) { Text(StressPanel.title(of: $0)).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            .help("Which way is down once the part is in use, as the front view shows it. A key holder drawn lying flat "
                + "but hung on a wall has its down toward the front. Weights pushing Down hang this way.")
            FoldedRows("More options") {
                Toggle("Count the part's own weight", isOn: bind(test, \.ownWeight, "Count Own Weight", "Leave Out Own Weight"))
                    .help("It matters for a long arm or a big shelf; for most small parts it is tiny next to what they carry.")
                if model.bodies.count > 1 || !test.glueTouching {
                    Toggle("Join bodies where they touch", isOn: bind(test, \.glueTouching, "Join Touching Bodies", "Keep Bodies Apart"))
                        .help("Faces of two bodies that touch are joined there, as tape, glue or a tight screw would, so force passes from one to the other")
                }
                if model.bodies.count > 1 {
                    Picker("Grip between parts", selection: bind(test, \.friction, "Grip Between Parts", "Grip Between Parts")) {
                        ForEach(StressPanel.grips(with: test.friction), id: \.friction) { Text($0.name).tag($0.friction) }
                    }
                    .help("How much friction may hold parts that only press on each other. The result is judged at half of it too: a joint that would slip then is said to.")
                }
                Picker("Detail", selection: bind(test, \.size, "Test Detail", "Test Detail")) {
                    Text("Coarse, quick").tag(MeshSizeChoice.coarse)
                    Text("Normal").tag(MeshSizeChoice.normal)
                    Text("Fine, slow").tag(MeshSizeChoice.fine)
                }
            }
        }
    }

    private func bind<V: Equatable>(_ test: StressSetup, _ path: WritableKeyPath<StressSetup, V>, _ on: String, _ off: String) -> Binding<V> {
        Binding(get: { test[keyPath: path] }, set: { v in model.changeStressTest(test.id, v as? Bool == false ? off : on) { $0[keyPath: path] = v } })
    }

    /// Faces the test holds or pushes; pointing at the row lights them in the view, clicking it picks them, where the bar can change them.
    private func facesRow(icon: String, color: Color, text: String, value: String, faces: [FaceRef]) -> some View {
        Button { model.selectFaces(faces) } label: {
            LabeledContent {
                Text(value).multilineTextAlignment(.trailing)
            } label: {
                Label { Text(text) } icon: { Image(systemName: icon).foregroundStyle(color) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { inside in model.peekStrengthFaces(inside ? faces : nil, ifShowing: inside ? nil : faces) }
        .onDisappear { model.peekStrengthFaces(nil, ifShowing: faces) }
        .help("Point here to see these faces in the view; click to pick them and change them")
    }
}

/// Run, always in the same place, with the reason when it can't.
private struct StrengthFooter: View {
    let model: DocumentModel

    var body: some View {
        PanelFooter {
            if model.stressRunning {
                // Meshing reports nothing until it is done, so it gets a moving bar and the seconds instead of a still one.
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let elapsed = context.date.timeIntervalSince(model.stressStartedAt ?? context.date)
                    let line = Text(StressPanel.progressLine(progress: model.stressProgress, elapsed: elapsed)).font(.callout).monospacedDigit()
                    if model.stressProgress < 0.2 {
                        ProgressView { line }.progressViewStyle(.linear)
                    } else {
                        ProgressView(value: model.stressProgress) { line }
                    }
                }
                Button { model.cancelStressTest() } label: { Text("Stop").frame(maxWidth: .infinity) }.controlSize(.large)
            } else {
                let missing = model.stressTestMissing
                if let missing { Text(missing).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                HStack {
                    Button { model.runStressTest() } label: { Text("Run").frame(maxWidth: .infinity) }
                        .buttonStyle(.borderedProminent)
                        // While a weight is being set over the picked faces, Return adds it.
                        .keyboardShortcut(model.settingStressPush ? nil : .defaultAction)
                        .disabled(missing != nil)
                    if model.document.stressTests.count > 1 {
                        Button("Run All") { model.runAllStressTests() }
                            .help("Run every test, and see which is the weakest")
                    }
                }
                .controlSize(.large)
            }
        }
    }
}

/// Faces that are gone can't be clicked to take them out of the test, so this does it.
private struct TakeOutGone: View {
    let model: DocumentModel
    let gone: [FaceRef]

    var body: some View {
        Button("Take Out What Is Gone") { model.takeOutGoneFaces(gone) }
            .help("Take the weights and fixed faces that are gone out of this test, and run it again")
    }
}

/// What was tried to make it hold, best first.
private struct FixRows: View {
    let model: DocumentModel
    let fixes: StressFixes

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space4) {
            ForEach(fixes.tried) { fix in
                let helps = fix.margin.map { StressFix.helps($0, over: fixes.now) } ?? false
                VStack(alignment: .leading, spacing: DS.Spacing.space1) {
                    Text(fix.title).fontWeight(helps ? .semibold : .regular)
                    Text(StressPanel.fixWords(fix, now: fixes.now)).foregroundStyle(.secondary)
                    if helps {
                        if let how = StressPanel.fixHow(fix) { Text(how).foregroundStyle(.secondary) }
                        if case .side = fix.kind {
                            Button("Use This Side") { model.useStressFix(fix) }
                                .controlSize(.small)
                                .help("Put that side on the bed in Print. The design doesn't change")
                        }
                        if case .solidSpot = fix.kind {
                            Button("Print It Solid There") { model.useStressFix(fix) }
                                .controlSize(.small)
                                .help("Kept with the part under Print settings, where you can take it off again. The design doesn't change")
                        }
                    }
                }
            }
            if !fixes.tried.contains(where: { $0.margin.map { StressFix.helps($0, over: fixes.now) } ?? false }) {
                Text(StressPanel.nothingHelpsLine(inCorner: model.stressOutcome?.weakestInCorner == true))
            }
            Text(StressPanel.fixEstimateLine).font(.caption).foregroundStyle(.secondary)
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// What the run found: the answer, what to do about it, the colours' meaning, and the rest for who wants it.
private struct StrengthResult: View {
    let model: DocumentModel
    let outcome: StressOutcome
    let test: StressSetup

    var body: some View {
        let o = outcome, answer = StressPanel.answer(o, longTerm: test.longTerm, tape: test.tape)
        let lines = StressPanel.marginLines(margin: o.margin, layerMargin: o.layerMargin, bendsTooFar: o.bendsTooFar,
                                            longTerm: test.longTerm, material: o.material)
        VStack(alignment: .leading, spacing: DS.Spacing.space5) {
            PanelVerdict(words: answer.verdict, value: answer.value, tone: answer.tone, line: answer.line)
            if !o.missing.isEmpty {
                PanelMessage(model.lostLines(test, o.missing).joined(separator: "\n")) { TakeOutGone(model: model, gone: o.missing) }
            }
            ForEach(warnings(o), id: \.self) { PanelMessage($0) }
            VStack(alignment: .leading, spacing: DS.Spacing.space3) {
                Text(answer.advice).fixedSize(horizontal: false, vertical: true)
                HStack {
                    if answer.tone != .good {
                        Button("Change It in Design") { model.setWorkspace(.design) }.help("The test runs again by itself when you come back")
                    }
                    // A tight part may be good enough for its owner; one that may break isn't sent on.
                    if answer.tone != .bad {
                        Button("Next: Print") { model.setWorkspace(.print) }.help("See how it lies on the bed and what may go wrong when printing it")
                    }
                }
            }
            .font(.callout)
            // One above the other where they don't fit side by side: they were cut to "Show Weakest…" and "What Would Fi…".
            SideBySideOrStacked {
                Button("Show Weakest Spot") { model.showWeakestSpot() }
                    .disabled(o.weakestNode == nil)
                    .help("Turn the view to where the part gives way first")
                // Not for tape alone, which no filament or wall helps; and a TPU part's margin and a stiff one's don't compare.
                if o.safeMargin(longTerm: test.longTerm) < StressPanel.comfortable, !o.material.soft {
                    Button("What Would Fix It") { model.tryStressFixes() }
                        .disabled(model.stressRunning)
                        .help("Try another filament, more walls and another side down, and compare. The part isn't changed")
                }
            }
            if let fixes = model.activeStressFixes { FixRows(model: model, fixes: fixes) }
            legend
            Text(StressPanel.estimateLine(o)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        FoldedRows("Details") {
            VStack(alignment: .leading, spacing: DS.Spacing.space3) {
                if o.parts.count > 1 { parts(o) }
                ForEach(details(o, lines), id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// What could make the answer wrong in use: never folded away.
    private func warnings(_ o: StressOutcome) -> [String] {
        var out: [String] = []
        if let line = StressPanel.onlyJustStandsLine(o) { out.append(line) }
        if test.tape { out += StressPanel.tapeLines(o, longTerm: test.longTerm).filter { !$0.ok }.map(\.text) }
        out += o.pulledApart.map { StressPanel.pulledApartLine($0.a, $0.b) }
        if let line = StressPanel.unsteadyLine(o, longTerm: test.longTerm, face: o.check?.face.map { model.faceName($0) }) { out.append(line) }
        if let line = StressPanel.frictionLine(o, allowed: test.friction) { out.append(line) }
        out += StressPanel.untoldLines(o, longTerm: test.longTerm)
        if let line = StressPanel.farBendLine(o, longTerm: test.longTerm) { out.append(line) }
        if let line = StressPanel.neededLine(o, model.workedOut(test)) { out.append(line) }
        return out
    }

    private func details(_ o: StressOutcome, _ lines: (verdict: String, sentence: String, notes: [String])) -> [String] {
        var out = [lines.sentence + "."] + lines.notes.filter { $0 != StressPanel.bendsTooFarLine }
        if test.tape { out += StressPanel.tapeLines(o, longTerm: test.longTerm).filter(\.ok).map(\.text) }
        out.append(StressPanel.checkLine(o))
        if let line = StressPanel.foldingLine(o, longTerm: test.longTerm) { out.append(line) }
        out.append(StressPanel.bendLine(maxBend: o.result.maxDisplacement))
        if let w = o.weakest {
            if let line = StressPanel.stretchLine(w.material, margin: w.margin) { out.append(line) }
            out.append(StressPanel.printWayLine(up: w.layersUp))
            if let line = StressPanel.heldLine(heldStress: w.heldStress, awayStress: w.material.strength / w.margin) { out.append(line) }
            if let line = StressPanel.cornerLine(cornerStress: w.cornerStress, awayStress: w.material.strength / w.margin) { out.append(line) }
            out += StressPanel.nearLines(w)
        }
        out += StressPanel.forceLines(o)
        if let line = StressPanel.touchingLine(o, name: { model.faceName($0) }) { out.append(line) }
        out += StressPanel.jointLines(o)
        if o.threadsStraight { out.append(StressPanel.straightThreadsLine) }
        if let fill = o.fill { out.append(StressPanel.infillLine(fill, known: o.fillKnown)) }
        return out
    }

    /// Each body of the test: its margin in its own filament, and the share of the weight it carries to its holds.
    private func parts(_ o: StressOutcome) -> some View {
        let weakest = o.weakest?.id
        return VStack(alignment: .leading, spacing: DS.Spacing.space1) {
            ForEach(o.parts, id: \.id) { part in
                HStack(alignment: .firstTextBaseline) {
                    Text(part.name).fontWeight(part.id == weakest ? .semibold : .regular).lineLimit(1)
                    Spacer()
                    if let carried = part.carried, simd_length(carried) > 1e-6 {
                        Text("carries \(StressPanel.newtons(simd_length(carried)))")
                    }
                    Text("\(StressPanel.times(part.margin(longTerm: test.longTerm)))×").monospacedDigit().foregroundStyle(.primary)
                }
                .help("\(part.name), in \(part.material.name)")
            }
            if o.glued > 0 { Text(o.glued == 1 ? "Joined where 2 faces touch." : "Joined at \(o.glued) touching faces.") }
        }
    }

    /// The colours the part is drawn in, from barely worked to the filament's strength, and how much its bend is blown up.
    private var legend: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space1) {
            LinearGradient(colors: StressView.ramp.map { Color(red: Double($0.x), green: Double($0.y), blue: Double($0.z)) },
                           startPoint: .leading, endPoint: .trailing)
                .frame(height: 8)
                .clipShape(.capsule)
            HStack {
                Text("Hardly loaded")
                Spacer()
                Text("At its limit")
            }
            if model.showStressBend { Text(StressPanel.bendTitle(scale: StressView.bendScale(outcome))) }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }
}
#endif
