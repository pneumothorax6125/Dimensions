// Test ▸ Strength (View menu): fix some faces of a body, push on others with a weight, and see how hard the part is worked,
// how it bends and how much margin it has in its filament. The engine is CADStress (Netgen's mesh, an Accelerate solve).
// Mac only, like Check for Printing.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import CADStress
import simd
import SwiftUI

struct StressPanel: View {
    @Bindable var model: DocumentModel
    static let width: CGFloat = 300

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space4) {
            TestModeSwitch(model: model)
            if !model.document.stressTests.isEmpty { testList }
            setup
            Divider()
            HStack {
                Picker("Detail", selection: sizeBinding) {
                    Text("Coarse").tag(MeshSizeChoice.coarse)
                    Text("Normal").tag(MeshSizeChoice.normal)
                    Text("Fine").tag(MeshSizeChoice.fine)
                }
                .fixedSize()
                Spacer()
                if model.stressRunning {
                    Button("Stop") { model.cancelStressTest() }
                } else {
                    Button("Run") { model.runStressTest() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.activeStressTest == nil)
                }
            }
            if model.stressRunning {
                // Meshing reports nothing until it is done, so it gets a moving bar and the seconds instead of a still one.
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let elapsed = context.date.timeIntervalSince(model.stressStartedAt ?? context.date)
                    let line = Text(Self.progressLine(progress: model.stressProgress, elapsed: elapsed))
                        .font(.caption).monospacedDigit()
                    if model.stressProgress < 0.2 {
                        ProgressView { line }
                            .progressViewStyle(.linear)
                    } else {
                        ProgressView(value: model.stressProgress) { line }
                    }
                }
            }
            if let message = model.stressMessage {
                Text(message).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            StressResultView(model: model)
            if let test = model.activeStressTest {
                Button("Delete \(test.name)", role: .destructive) { model.deleteStressTest(test.id) }
                    .buttonStyle(.link)
            }
        }
        .padding(DS.Spacing.space6)
        .frame(width: Self.width)
        .panelMaterial(in: .rect(cornerRadius: DS.Radius.window))
    }

    /// The part's tests, each with how it stands; click one to work on it.
    private var testList: some View {
        let weakest = model.weakestStressTest
        return VStack(alignment: .leading, spacing: DS.Spacing.space2) {
            ForEach(model.document.stressTests) { test in
                Button { model.chooseStressTest(test.id) } label: {
                    HStack {
                        Text(test.name).fontWeight(test.id == model.activeStressTest?.id ? .semibold : .regular)
                        Spacer()
                        if test.id == weakest { Text("Weakest").font(.caption.bold()).foregroundStyle(.orange) }
                        Text(Self.verdict(of: test.id, model)).font(.caption).foregroundStyle(.secondary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// One test's standing, in a word or two.
    static func verdict(of id: String, _ model: DocumentModel) -> String {
        if let test = model.document.stressTests.first(where: { $0.id == id }), model.stressTurn(test) != nil { return "The part was turned" }
        if model.stressFailures[id] != nil { return "Couldn't be tested" }
        guard let o = model.stressOutcomes[id] else { return "Not run yet" }
        if model.stressStale(id) { return "Changed, run again" }
        let longTerm = model.document.stressTests.first { $0.id == id }?.longTerm ?? true
        return marginLines(margin: o.margin, layerMargin: o.layerMargin, bendsTooFar: o.bendsTooFar,
                           longTerm: longTerm, material: o.material).verdict
    }

    private var sizeBinding: Binding<MeshSizeChoice> {
        Binding(get: { model.activeStressTest?.size ?? .normal },
                set: { size in
                    guard let id = model.activeStressTest?.id else { return }
                    model.mutate("Test Detail") { doc in
                        if let i = doc.stressTests.firstIndex(where: { $0.id == id }) { doc.stressTests[i].size = size }
                    }
                })
    }

    /// How to set a test up (in the view), what it fixes and pushes so far, and whether touching bodies are joined.
    private var setup: some View {
        let test = model.activeStressTest
        let desk = test.map { model.deskFaces(for: $0) } ?? []
        return VStack(alignment: .leading, spacing: DS.Spacing.space2) {
            if let step = Self.nextStep(test, onDesk: !desk.isEmpty) {
                Label {
                    Text(step).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: desk.isEmpty ? "cursorarrow.click" : "info.circle").foregroundStyle(.secondary)
                }
                .font(.callout)
            }
            if let test {
                if !test.held.isEmpty {
                    row(icon: "lock.fill", color: StrengthMarkView.heldColor,
                        text: test.held.count == 1 ? "1 face fixed" : "\(test.held.count) faces fixed", faces: test.held)
                } else if !desk.isEmpty {
                    row(icon: "lock.fill", color: StrengthMarkView.heldColor, text: "Stands on the desk", faces: desk)
                }
                ForEach(Array(test.pushes.enumerated()), id: \.offset) { _, push in
                    row(icon: StrengthWeight.icon(of: push.direction), color: StrengthMarkView.pushColor,
                        text: "\(StrengthWeight.words(push.amount, push.unit)) \(Self.title(of: push.direction).lowercased()), "
                            + "\(StrengthWeight.title(of: push.spread).lowercased())", faces: push.faces)
                }
                if let total = Self.totalLine(test.pushes) {
                    Text(total).font(.caption).foregroundStyle(.secondary)
                }
                Toggle("The weight stays on for a long time", isOn: Binding(get: { test.longTerm }, set: { on in
                    model.mutate(on ? "Weight Stays On" : "Short Push") { doc in
                        if let i = doc.stressTests.firstIndex(where: { $0.id == test.id }) { doc.stressTests[i].longTerm = on }
                    }
                }))
                .font(.callout)
                .help("On for hooks, shelves, stands and holders: plastic under a weight that stays slowly sags and can give "
                    + "way, so the margin is judged more strictly. Off for a short push, like pressing a button.")
                Picker("Down when in use", selection: Binding(get: { test.down }, set: { d in
                    model.mutate("Change Down") { doc in
                        if let i = doc.stressTests.firstIndex(where: { $0.id == test.id }) { doc.stressTests[i].down = d }
                    }
                })) {
                    ForEach(StressSetup.Down.allCases, id: \.self) { Text(Self.title(of: $0)).tag($0) }
                }
                .font(.callout)
                .help("Which way is down once the part is in use, as the front view shows it. A key holder drawn lying flat "
                    + "but hung on a wall has its down toward the front. Weights pushing Down hang this way.")
                Toggle("Count the part's own weight", isOn: Binding(get: { test.ownWeight }, set: { on in
                    model.mutate(on ? "Count Own Weight" : "Leave Out Own Weight") { doc in
                        if let i = doc.stressTests.firstIndex(where: { $0.id == test.id }) { doc.stressTests[i].ownWeight = on }
                    }
                }))
                .font(.callout)
                .help("The part's own weight pulls on it too, from its filament and the print settings' infill. It matters "
                    + "for a long arm or a big shelf; for most small parts it is tiny next to what they carry.")
                Toggle("Held on with double-sided tape (VHB)", isOn: Binding(get: { test.tape }, set: { on in
                    model.mutate(on ? "Held by Tape" : "Held Fast") { doc in
                        if let i = doc.stressTests.firstIndex(where: { $0.id == test.id }) { doc.stressTests[i].tape = on }
                    }
                }))
                .font(.callout)
                .help("On when the fixed faces are stuck to the wall or desk with foam tape: the result says whether the tape "
                    + "holds, using 3M's ratings for VHB tape (much less for a weight that stays on).")
                Toggle("Join bodies where they touch", isOn: Binding(get: { test.glueTouching }, set: { on in
                    model.mutate(on ? "Join Touching Bodies" : "Keep Bodies Apart") { doc in
                        if let i = doc.stressTests.firstIndex(where: { $0.id == test.id }) { doc.stressTests[i].glueTouching = on }
                    }
                }))
                .font(.callout)
                .help("Faces of two bodies that touch are joined there, as tape, glue or a tight screw would, so force passes from one to the other")
            }
        }
    }

    /// A line of the setup; pointing at it lights its faces in the view, clicking it picks them, where the bar can change
    /// them.
    private func row(icon: String, color: Color, text: String, faces: [FaceRef]) -> some View {
        Button { model.selectFaces(faces) } label: {
            Label { Text(text) } icon: { Image(systemName: icon).foregroundStyle(color) }
                .font(.callout)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { inside in model.peekStrengthFaces(inside ? faces : nil, ifShowing: inside ? nil : faces) }
        .onDisappear { model.peekStrengthFaces(nil, ifShowing: faces) }
        .help("Point here to see these faces in the view; click to pick them and change them")
    }

    static func title(of d: StressPush.Direction) -> String {
        switch d {
        case .down: "Down"
        case .up: "Up"
        case .intoFace: "Into the face"
        case .plusX: "To the right (+X)"
        case .minusX: "To the left (−X)"
        case .plusY: "Toward the back (+Y)"
        case .minusY: "Toward the front (−Y)"
        }
    }

    /// What the run is doing and for how long: "Meshing… 12 s", "Solving… 1 min 05 s".
    static func progressLine(progress: Double, elapsed: TimeInterval) -> String {
        let seconds = max(0, Int(elapsed))
        let time = seconds < 60 ? "\(seconds) s" : String(format: "%d min %02d s", seconds / 60, seconds % 60)
        return (progress < 0.2 ? "Preparing the part… " : "Working out the forces… ") + time
    }

    /// What went wrong, as the panel says it.
    static func message(for error: Error) -> String {
        switch error as? StressError {
        case .notHeld: noFlatBottom
        case .unstable: "The part can still move. Fix another face."
        case .noLoad: "Nothing pushes on it yet. Click where the weight goes, then Push."
        case .pushOnHeld: "A face is both fixed and pushed. Push on a face that is free to move."
        case .tooDetailed: "Too detailed for this size. Try Coarse."
        case .unsupportedMaterial(let name): "\(name) is too soft to simulate this way."
        case .looseBody(let name): "\(name) is not fixed, and not joined to anything fixed. Fix one of its faces."
        case .meshFailed: "Couldn't fill this shape with elements. Try Coarse, or take out very small details."
        case .goesAllRound: "This face goes all the way round — pick a direction."
        case .tipsOver: "It would tip over: the load is past the edge of what it stands on. Give it a wider foot, move the weight "
            + "over the foot, or if it is stuck or screwed down, click there, then Fixed here."
        case .barelyStands: "It hardly stands: so little of it would press on the desk that the test can't be trusted. Give it a wider foot, "
            + "move the weight inward, or if it is stuck or screwed down, click there, then Fixed here."
        case .liftsOff: "It would lift off the desk: this pulls up harder than the part weighs. Click where it is held down, then Fixed here."
        case nil: error.localizedDescription
        }
    }

    /// What the part was taken to be inside, and where that came from: Bambu Studio's print settings (`known`), or the usual
    /// ones when those can't be read.
    static func infillLine(_ fill: PrintFill, known: Bool = true) -> String {
        let source = known ? "Tested with Bambu Studio's print settings: " : "Bambu Studio's print settings couldn't be read, so tested with usual ones: "
        if fill.isSolid { return source + "solid (100 % infill)." }
        return source + "\(fill.wallLoops) wall\(fill.wallLoops == 1 ? "" : "s"), \(Int((fill.infill * 100).rounded())) % infill. "
            + "More walls make it stronger than more infill. Not checked: a sharp point pushing through the thin top."
    }
}

extension StressPanel {
    /// Said under any PLA result: it softens not far above room temperature.
    static let plaHeatLine = "PLA softens from about 55 °C: keep it out of a hot car or a sunny window."

    /// The share of the short-test strength a test is judged against: all of it for a short push, less for a weight left
    /// on (the plastic creeps).
    /// The tape's lines under the result, one for each held part (named when there are several); whether each holds.
    static func tapeLines(_ o: StressOutcome, longTerm: Bool) -> [(text: String, ok: Bool)] {
        let held = o.parts.filter { $0.carried != nil }
        return held.map { part in
            let name = held.count > 1 ? "\(part.name): " : ""
            guard let t = part.tape else { return ("\(name)The tape check needs the fixed faces to lie flat, facing one way.", true) }
            return (name + TapeCheck.verdict(t, longTerm: longTerm), t.margin(longTerm: longTerm) >= 1)
        }
    }

    static func heldFraction(longTerm: Bool, material: PrintMaterial?) -> Double {
        longTerm ? material?.heldFraction ?? 0.3 : 1
    }

    /// The margin as the panel words it: a verdict, the sentence, and the warnings that go with it.
    /// The verdict goes by the smaller of the two margins, and the sentence leads with it: a printed part that is strong in
    /// the solid can still split along its layers first. The margins come in against the short-test strength; with the
    /// weight left on (`longTerm`) both are cut to the share the material keeps under a lasting load, and the verdict goes
    /// by those.
    static func marginLines(margin: Double, layerMargin: Double, bendsTooFar: Bool, longTerm: Bool = false,
                            material: PrintMaterial? = nil)
        -> (verdict: String, sentence: String, notes: [String]) {
        let f = heldFraction(longTerm: longTerm, material: material)
        let solid = margin * f, layers = layerMargin * f
        let worst = min(solid, layers)
        let verdict = worst >= 3 ? "Comfortable" : worst >= 1.5 ? "Tight" : "May break"
        var notes: [String] = []
        let sentence: String
        let layersFirst = layerMargin < margin
        if longTerm {
            let lead = layersFirst ? "Across the layers" : "Safety margin"
            sentence = "\(lead) \(times(worst))× with the weight left on (\(times(min(margin, layerMargin)))× in a short test)"
        } else if layersFirst {
            let l = times(layerMargin)
            sentence = "Across the layers \(l)× (about \(l) times the weight before the layers split apart in a short test)"
        } else {
            let m = times(margin)
            sentence = "Safety margin \(m)× (about \(m) times the weight before it reaches its strength in a short test)"
        }
        if layersFirst { notes.append("In the solid \(times(solid))×: printed parts split along layer lines first.") }
        if longTerm {
            let name = (material?.name ?? "PLA").replacingOccurrences(of: " (assumed)", with: "")
            notes.append("A weight left on for months makes \(name) slowly sag and give way at a fraction of its "
                + "short-test strength, so the margin counts \(Int((f * 100).rounded())) % of it.")
        }
        if bendsTooFar { notes.append("It bends a lot; the real part may behave differently.") }
        if material?.name.hasPrefix("PLA") ?? false { notes.append(plaHeatLine) }
        return (verdict, sentence, notes)
    }

    /// Whether the smaller margin is comfortable, the one the verdict goes by (`heldFraction`: 1 for a short push).
    static func isComfortable(margin: Double, layerMargin: Double, heldFraction: Double = 1) -> Bool {
        min(margin, layerMargin) * heldFraction >= 3
    }

    /// The colour a margin is shown in, by the smaller of the two: green when comfortable, orange when tight, red when it
    /// may break.
    static func marginColor(margin: Double, layerMargin: Double, heldFraction: Double = 1) -> Color {
        let worst = min(margin, layerMargin) * heldFraction
        return worst >= 3 ? .green : worst >= 1.5 ? .orange : .red
    }

    /// Said for a touching joint the load pulls apart: the test joined it, which a part only resting there isn't.
    static func pulledApartLine(_ a: String, _ b: String) -> String {
        "The joint between \(a) and \(b) is pulled apart: it only holds if glued or screwed."
    }

    /// Which way the layers were taken to lie, said plainly: on the part's best side, as Open in Bambu Studio and the Export
    /// dialog's Lay Out for Printing turn it. Turned another way in the slicer, the layers' margin is not this one.
    static func printWayLine(up: SIMD3<Double>) -> String {
        if up.z > 0.5 { return "The layers are checked with the part printed standing as modelled. Turned another way, this margin doesn't hold." }
        return "The layers are checked with the part printed \(up.z < -0.5 ? "upside down" : "on its side"), its best side to print on. "
            + "Open in Bambu Studio turns it that way; turned another way, this margin doesn't hold."
    }

    /// Below this a bend can't be seen or felt on a printed part (a layer is 0.2 mm).
    static let unseenBend = 0.05

    /// The largest bend, with enough decimals that a small one doesn't read as "0.00 mm", and a plain word when it is far
    /// too small to see (the view blows it up anyway, so it can't be taken for a real bend that big).
    static func bendLine(maxBend: Double) -> String {
        if maxBend < 0.001 { return "Largest bend under 0.001 mm: far too small to see or feel." }
        let mm = StrengthWeight.number(maxBend, digits: maxBend < 0.1 ? 3...3 : 2...2)
        return maxBend < unseenBend ? "Largest bend \(mm) mm: far too small to see or feel." : "Largest bend \(mm) mm."
    }

    /// The bend button's title while the bend is shown: how much it is blown up.
    static func bendTitle(scale: Double) -> String {
        scale > 1 ? "Bend shown \(StrengthWeight.number(scale, digits: 0...0))× bigger" : "Bend shown at true size"
    }

    /// Where the part is fixed, in words a first-timer knows.
    static let fixedPlaces = "the wall, the tape, a screw"

    /// Said when a part on the desk stands so near to tipping that a nudge does it.
    static func onlyJustStandsLine(_ o: StressOutcome) -> String? {
        o.deskRoom.map {
            "It only just stands: the weight is \($0 < 0.1 ? "right at" : "\(MotionCheck.number($0)) mm from") the edge of what it stands on, "
                + "so a nudge could tip it over. Give it a wider foot, or move the weight inward."
        }
    }

    /// Said when nothing is fixed and there is nothing to stand the part on.
    static let noFlatBottom = "Nothing is fixed yet, and the part has no flat bottom to stand on. "
        + "Click where it is fixed (\(fixedPlaces)), then Fixed here."

    /// Asked when the part was turned in the design after the test was set up.
    static let turnedLine = "The part was turned after this test was set up. Say which way is down now."

    /// Said under a result (and before the run) when nothing was fixed.
    static let onDeskLine = "Nothing is fixed, so the part just stands on the desk (the test assumes it doesn't slide). "
        + "If it is stuck or screwed somewhere, click there, then Fixed here."

    /// What to do next, until the test has a weight and something that keeps the part in place: a fixed face, or (`onDesk`)
    /// its own flat bottom on the desk. Nil when there is nothing left to say.
    static func nextStep(_ test: StressSetup?, onDesk: Bool = false) -> String? {
        // The part's own weight is a weight too: a test can run on it alone.
        let held = !(test?.held.isEmpty ?? true), pushed = !(test?.pushes.isEmpty ?? true) || test?.ownWeight == true
        switch (held, pushed) {
        case (true, true): return nil
        case (false, false):
            return "Click where the weight goes, then Push in the bar over it. The part is taken to stand on the desk; "
                + "if it is fixed somewhere else (the wall, the tape), click there, then Fixed here. ⇧-click picks more faces, on any body."
        case (false, true): return onDesk ? onDeskLine : noFlatBottom
        case (true, false):
            return "Next: click where the weight goes, then Push and say how heavy."
        }
    }

    /// All the weights together, when there are several: two 2 kg weights read "2 kg" twice, but push with 4 kg.
    static func totalLine(_ pushes: [StressPush]) -> String? {
        guard pushes.count > 1 else { return nil }
        let total: String
        if pushes.allSatisfy({ $0.unit == .kilograms }) {
            total = StrengthWeight.words(pushes.reduce(0) { $0 + $1.amount }, .kilograms)
        } else if pushes.allSatisfy({ $0.unit == .newtons }) {
            total = StrengthWeight.words(pushes.reduce(0) { $0 + $1.amount }, .newtons)
        } else {
            total = StressResultView.newtons(pushes.reduce(0) { $0 + $1.newtons })
        }
        return "\(total) in all: the weights add up."
    }

    /// Said when the stress right at the hold reads well above the rest of the part (MPa both): that reading grows as the
    /// mesh gets finer, so the margin leaves it out, but the user should know it is there.
    static func heldLine(heldStress: Double, awayStress: Double) -> String? {
        guard heldStress > 1.15 * awayStress else { return nil }
        return "Right where it is fixed the stress reads higher, about \(StrengthWeight.number(heldStress, digits: 0...0)) MPa. "
            + "That reading is rough (a real clamp gives a little), so the margin goes by the rest of the part."
    }

    /// Said under the result when Twist Sweep threads were meshed untwisted.
    static let straightThreadsLine = "Threads tested as straight."

    /// A margin with one decimal ("3.4"), or none past 100.
    static func times(_ x: Double) -> String {
        x >= 100 ? String(Int(x.rounded())) : String(format: "%.1f", x)
    }
}

/// The result under the panel's controls: the margin, the colours' legend, the bend.
struct StressResultView: View {
    @Bindable var model: DocumentModel
    var body: some View {
        if let o = model.stressOutcome, !model.stressStale {
            let longTerm = model.activeStressTest?.longTerm ?? true
            let f = StressPanel.heldFraction(longTerm: longTerm, material: o.material)
            let lines = StressPanel.marginLines(margin: o.margin, layerMargin: o.layerMargin, bendsTooFar: o.bendsTooFar,
                                                longTerm: longTerm, material: o.material)
            VStack(alignment: .leading, spacing: DS.Spacing.space2) {
                Label(lines.verdict, systemImage: StressPanel.isComfortable(margin: o.margin, layerMargin: o.layerMargin, heldFraction: f) ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(StressPanel.marginColor(margin: o.margin, layerMargin: o.layerMargin, heldFraction: f))
                    .font(.callout.weight(.semibold))
                Text(lines.sentence).font(.callout).fixedSize(horizontal: false, vertical: true)
                ForEach(lines.notes, id: \.self) { note in
                    Text(note).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if let line = StressPanel.onlyJustStandsLine(o) {
                    Text(line).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if model.activeStressTest?.tape == true {
                    ForEach(StressPanel.tapeLines(o, longTerm: longTerm), id: \.text) { line in
                        Text(line.text).font(.caption).foregroundStyle(line.ok ? Color.secondary : .orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                ForEach(o.pulledApart.map { StressPanel.pulledApartLine($0.a, $0.b) }, id: \.self) { line in
                    Text(line).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        .help("The test joins parts where they touch, so they can't come apart. Pulled this way, a part that only rests there would lift off.")
                }
                if o.parts.count > 1 { parts(o, longTerm: longTerm) } else {
                    Text("In \(o.material.name).").font(.caption).foregroundStyle(.secondary)
                }
                if let w = o.weakest {
                    Text(StressPanel.printWayLine(up: w.layersUp)).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let w = o.weakest,
                   let line = StressPanel.heldLine(heldStress: w.heldStress, awayStress: w.material.strength / w.margin) {
                    Text(line).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if o.threadsStraight {
                    Text(StressPanel.straightThreadsLine).font(.caption).foregroundStyle(.secondary)
                        .help("A twisted thread is too fine to test, so it is tested as straight rings.")
                }
                legend
                Toggle(isOn: $model.showStressBend) {
                    Label(model.showStressBend ? StressPanel.bendTitle(scale: StressView.bendScale(o)) : "Show the bend",
                          systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        .frame(maxWidth: .infinity)
                }
                .toggleStyle(.button)
                .help("Draw the part as it bends under the load, blown up so the bend can be seen")
                Text(StressPanel.bendLine(maxBend: o.result.maxDisplacement))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let fill = o.fill {
                    Text(StressPanel.infillLine(fill, known: o.fillKnown)).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .help("Walls, top and bottom layers and infill. They come from the settings picked in Bambu Studio.")
                }
            }
        } else if model.stressOutcome != nil {
            Text("The part, the test or the print settings changed. Run again.").font(.callout).foregroundStyle(.secondary)
        }
    }

    /// Each body of the test: its margin in its own filament (cut for creep when the weight stays on), and the share of the
    /// weight it carries to its holds.
    private func parts(_ o: StressOutcome, longTerm: Bool) -> some View {
        let weakest = o.weakest?.id
        return VStack(alignment: .leading, spacing: DS.Spacing.space1) {
            ForEach(o.parts, id: \.id) { part in
                let f = StressPanel.heldFraction(longTerm: longTerm, material: part.material)
                HStack(alignment: .firstTextBaseline) {
                    Text(part.name).fontWeight(part.id == weakest ? .semibold : .regular).lineLimit(1)
                    Spacer()
                    if let carried = part.carried, simd_length(carried) > 1e-6 {
                        Text("carries \(Self.newtons(simd_length(carried)))").foregroundStyle(.secondary)
                    }
                    Text("\(StressPanel.times(min(part.margin, part.layerMargin) * f))×")
                        .monospacedDigit()
                        .foregroundStyle(part.id == weakest ? StressPanel.marginColor(margin: part.margin, layerMargin: part.layerMargin, heldFraction: f) : .primary)
                }
                .font(.caption)
                .help("\(part.name), in \(part.material.name)\(longTerm ? ", with the weight left on" : ""): "
                    + "margin \(StressPanel.times(part.margin * f))×, across the layers \(StressPanel.times(part.layerMargin * f))×")
            }
            if o.glued > 0 {
                Text(o.glued == 1 ? "Joined where 2 faces touch." : "Joined at \(o.glued) touching faces.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    /// A force as one reads it: "4.2 N (0.43 kg)".
    static func newtons(_ n: Double) -> String {
        "\(StrengthWeight.number(n, digits: 1...1)) N (\(StrengthWeight.number(n / StressPush.gravity, digits: 2...2)) kg)"
    }

    /// The colour ramp the part is drawn in, from barely worked to the filament's strength.
    private var legend: some View {
        VStack(alignment: .leading, spacing: 2) {
            LinearGradient(colors: [.blue, .cyan, .green, .yellow, .red], startPoint: .leading, endPoint: .trailing)
                .frame(height: 8)
                .clipShape(.capsule)
            HStack {
                Text("Hardly loaded")
                Spacer()
                Text("At its limit")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }
}

