// Test ▸ Motion as the model keeps it: the setup (CADDocument.motion), running the move check off the main thread,
// the step shown in the view, and which bodies are references (the pencil in its stand).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Observation
import simd

/// What the Motion side found and what of it is shown.
@MainActor @Observable final class MotionState {
    var outcome: MotionOutcome?
    /// The step of the outcome the view shows; nil: the part as it is.
    var step: Int?
    /// The presses being played, and which of them it is at.
    var playing: MotionPlay?
    var press = 1
    /// The bodies as the animation draws them now, between two steps. It outlives the press, so the hidden ones are in it too and are
    /// left out as it is drawn: one hidden or shown afterwards counts at once.
    @ObservationIgnored var frame: [BodyMesh]?
    @ObservationIgnored var player: Task<Void, Never>?
    /// Where in the range the part is drawn, 0 to 1, and whether the last click pressed it in.
    var at = 0.0
    var pressedIn = false
    /// The piece last pressed.
    @ObservationIgnored var piece: FeatureID?
    /// The part at every position with nothing checked, for pressing a piece in the view, and what it was made for.
    var ride: MotionOutcome?
    @ObservationIgnored var rideMadeFor: Origin?
    /// What the positions are being worked out for now; nil: they aren't.
    var preparingFor: Origin?
    var rideMessage: String?
    @ObservationIgnored var rideTask: Task<Void, Never>?
    /// The piece clicked before the positions were there.
    @ObservationIgnored var pressWhenReady: FeatureID?
    /// The parameter and the range found for a part that has none picked.
    var guess: (parameter: String, to: String)?
    var running = false
    var progress = 0.0
    var message: String?
    /// The two bodies of the clash last clicked: while either is picked, the others are drawn faint.
    var focus: MotionSetup.Pair?
    /// What the outcomes were worked out for: the bodies as built then, the parameters and the setup.
    @ObservationIgnored var ranOn: Origin?
    @ObservationIgnored var task: Task<Void, Never>?
    @ObservationIgnored var generation = 0

    struct Origin: Equatable {
        var bodies: [FeatureID: ObjectIdentifier]
        var parameters: [Parameter]
        var references: Set<FeatureID>
        var setup: MotionSetup
    }

    nonisolated init() {}
}

extension DocumentModel {
    /// The Test workspace is open on its Motion side.
    var motionOpen: Bool { workspace == .test && testMode == .motion }

    /// How the view draws the bodies: as chosen in View ▸ Visual Style, but in Motion without edge lines, where only the moving matters.
    var shownStyle: VisualStyle { motionOpen && visualStyle.isShaded ? .shaded : visualStyle }

    private var motionOrigin: MotionState.Origin {
        .init(bodies: Dictionary(bodies.map { ($0.id, ObjectIdentifier($0.body)) }, uniquingKeysWith: { a, _ in a }),
              parameters: document.parameters, references: referenceIDs, setup: motionSetup)
    }

    /// What the positions depend on: not on what else is checked, or how often it is pressed.
    var motionPositionsOrigin: MotionState.Origin {
        var o = motionOrigin
        o.references = []
        o.setup.pairs = []
        o.setup.track = TrackSetup()
        o.setup.presses = 0
        return o
    }

    /// The setup as it is used: the document's, with what was found for a part that has no parameter picked.
    var motionSetup: MotionSetup {
        var s = document.motion
        if s.parameter.isEmpty, let guess = motion.guess { s.parameter = guess.parameter; s.to = guess.to }
        return s
    }

    /// The move check's result no longer matches the part or what was asked.
    var motionStale: Bool {
        guard motion.outcome != nil, var ran = motion.ranOn else { return false }
        ran.setup.track = document.motion.track  // the other check's setup changes nothing here
        ran.setup.presses = document.motion.presses    // nor does how often Play presses
        // A body left out because it was hidden is shown now. (Hiding one to look inside changes nothing.)
        if motion.outcome?.skipped.contains(where: { !document.hidden.contains($0) }) == true { return true }
        return ran != motionOrigin
    }

    /// Strength or Motion, from the switch at the top of the Test panel.
    func setTestMode(_ mode: TestMode) {
        guard mode != testMode else { return }
        testMode = mode
        cancelTool()
        endMakingMove()
        dropUnusableEdges()
        strengthPeek = nil
        sceneRevision += 1  // the Motion side shows a step of its own
        overlayRevision += 1
        #if os(macOS)
        if mode == .strength { rerunStaleStressTests() }
        #endif
    }

    func editMotion(_ action: String, _ change: @escaping (inout MotionSetup) -> Void) {
        let used = motionSetup
        mutate(action) { $0.motion = used; change(&$0.motion) }
        motion.message = nil
        showMotionStep(nil)
    }

    // MARK: the step shown

    /// The step of an up-to-date result the view shows.
    var shownMotionStep: MotionOutcome.Step? {
        guard motionOpen, let k = motion.step, !motionStale else { return nil }
        return motion.outcome?.steps[safe: k]
    }

    /// Shows the part as it stands at a step of the result, or (nil) as it is.
    func showMotionStep(_ k: Int?) {
        let k = k.flatMap { motion.outcome?.steps.indices.contains($0) == true ? $0 : nil }
        guard motion.step != k || motion.playing != nil || motion.frame != nil else { return }
        endMotionPlay()
        motion.step = k
        motion.at = k.flatMap { motion.outcome?.fraction(of: $0) } ?? 0
        motion.pressedIn = motion.at > 0.5
        sceneRevision += 1
        overlayRevision += 1
    }

    /// The bodies at the shown step, numbered as the part's own are, so a click finds the same body.
    func motionShownMeshes(_ step: MotionOutcome.Step) -> [BodyMesh] { motionMeshes(step).filter { motionShows($0.id) } }

    /// The same with the hidden ones among them.
    func motionMeshes(_ step: MotionOutcome.Step) -> [BodyMesh] {
        step.meshes.compactMap { m in
            meshes.firstIndex { $0.id == m.id }.map { BodyMesh(index: $0, id: m.id, name: m.name, mesh: m.mesh) }
        }
    }

    /// Whether a body is drawn on the Motion side. A hidden reference is checked too: drawn while its clash is looked at.
    func motionShows(_ id: FeatureID) -> Bool {
        !document.hidden.contains(id) || motion.focus.map { $0.a == id || $0.b == id } ?? false
    }

    /// A clash clicked in the list or in the view: its two bodies are picked and the others drawn faint, and the view goes to
    /// where it is deepest.
    func selectClash(_ pair: MotionSetup.Pair, step: Int? = nil) {
        if let step { showMotionStep(step) }
        motion.focus = pair
        selectBodies([pair.a, pair.b], replacing: [])
        sceneRevision += 1
        overlayRevision += 1
    }

    /// How faint the bodies that have no part in the clash being looked at are drawn; nil: as they are.
    func motionGhostOpacity(of id: FeatureID) -> Double? {
        guard motionOpen, shownMotionStep != nil, let pair = motion.focus, id != pair.a, id != pair.b,
              selection.contains(where: { pick in meshes[safe: pick.body].map { $0.id == pair.a || $0.id == pair.b } ?? false }) else { return nil }
        return 0.2
    }

    // MARK: choosing the parameter

    /// The parameters that only Moves follow, straight or through other parameters: they make a piece travel. (One that also
    /// sizes something is a size, wherever else it is used.)
    var movingParameters: [Parameter] {
        func used(by kinds: [Feature.Kind]) -> Set<String> {
            let texts = kinds.flatMap(\.expressions)
            var names = Set(document.parameters.map(\.name).filter { name in texts.contains { Expressions.uses($0, name) } })
            var grew = true
            while grew {
                let more = document.parameters.filter { q in
                    !names.contains(q.name) && document.parameters.contains { names.contains($0.name) && Expressions.uses($0.expression, q.name) }
                }
                grew = !more.isEmpty
                names.formUnion(more.map(\.name))
            }
            return names
        }
        func moves(_ k: Feature.Kind) -> Bool { if case .move = k { true } else { false } }
        let kinds = document.features.map(\.kind), sizes = used(by: kinds.filter { !moves($0) })
        let names = used(by: kinds.filter(moves)).subtracting(sizes)
        return document.parameters.filter { names.contains($0.name) }
    }

    /// The bodies whose Moves follow this parameter, straight or through others: "Button cap", "Gear".
    func piecesMoved(by name: String) -> [String] {
        var names: Set<String> = [name], grew = true
        while grew {
            let more = document.parameters.filter { p in !names.contains(p.name) && names.contains { Expressions.uses(p.expression, $0) } }
            grew = !more.isEmpty
            names.formUnion(more.map(\.name))
        }
        var out: [String] = []
        for f in document.activeFeatures {
            guard case .move(let m) = f.kind, f.kind.expressions.contains(where: { text in names.contains { Expressions.uses(text, $0) } }) else { continue }
            for b in bodies where m.bodies.contains(b.id) && !out.contains(b.name) { out.append(b.name) }
        }
        return out
    }

    /// A parameter in the menu, by what it moves: "Button cap, Gear + 3 more (ButtonPressed)".
    func moverTitle(_ name: String) -> String {
        var pieces = piecesMoved(by: name).map(Self.shortName)
        if name == motionSetup.parameter, let lead = motionLeadName, let i = pieces.firstIndex(of: lead) { pieces.insert(pieces.remove(at: i), at: 0) }
        guard !pieces.isEmpty else { return name }
        return pieces.prefix(2).joined(separator: ", ") + (pieces.count > 2 ? " + \(pieces.count - 2) more" : "") + " (\(name))"
    }

    /// The piece to click, by name.
    var motionLeadName: String? {
        guard let o = motionPositions, let id = o.lead else { return nil }
        return Self.shortName(bodies.first { $0.id == id }?.name ?? o.name(id))
    }

    /// A name without the note in brackets after it: "Button knob (print face down)" is "Button knob" in a sentence.
    static func shortName(_ name: String) -> String {
        guard name.hasSuffix(")"), let open = name.firstIndex(of: "(") else { return name }
        return name[..<open].trimmingCharacters(in: .whitespaces).nonEmpty ?? name
    }

    var motionUnitName: String { document.parameters.first { $0.name == motionSetup.parameter }?.unit == .angle ? "°" : "mm" }

    /// When this changes, the positions may have to be worked out again (see `prepareMotion`).
    struct MotionKey: Equatable { var origin: MotionState.Origin; var open: Bool, busy: Bool }
    var motionKey: MotionKey { MotionKey(origin: motionPositionsOrigin, open: motionOpen, busy: isRegenerating || result == nil) }

    /// Finds the parameter that moves the part when none is picked: the only one there is, or the one that is called or
    /// described as a press, a slide or the like. One that pulls the parts asunder for a look is not it.
    func guessMotion() {
        guard document.motion.parameter.isEmpty else { motion.guess = nil; return }
        func says(_ p: Parameter, _ words: [String]) -> Bool { words.contains { p.name.lowercased().contains($0) } }
        let movers = movingParameters.filter { !says($0, ["explode"]) }
        let named = movers.first { says($0, ["press", "push", "pull", "slide", "open", "turn", "click", "unplug"]) }
        let found = named ?? (movers.count == 1 ? movers.first : nil)
        let guess = found.map { (parameter: $0.name, to: motionTravel(of: $0.name) ?? ($0.unit == .angle ? "90" : "10")) }
        if motion.guess?.parameter != guess?.parameter || motion.guess?.to != guess?.to { motion.guess = guess }
    }

    /// The parameter that says how far the piece goes: the one its note says to go to ("Set to PlugTravel to see it pressed"), or
    /// the only one called a travel. A parameter's name can be an everyday word too ("this far above the block"), so one that is
    /// only mentioned doesn't count, and "next to block" doesn't either.
    func motionTravel(of name: String) -> String? {
        guard let p = document.parameters.first(where: { $0.name == name }) else { return nil }
        let others = document.parameters.filter { $0.name != name && $0.unit == p.unit && !Expressions.uses($0.expression, name) }
        let words = p.comment.split { !($0.isLetter || $0.isNumber || $0 == "_") }.map(String.init)
        let told = others.first { other in
            words.indices.dropFirst().contains { i in
                guard words[i] == other.name, words[i - 1].lowercased() == "to" else { return false }
                return other.name.contains { !$0.isLowercase } || (i > 1 && words[i - 2].lowercased() == "set")
            }
        }
        if let told { return told.name }
        let travels = others.filter { $0.name.lowercased().hasSuffix("travel") && !$0.name.lowercased().contains("over") }
        return travels.count == 1 ? travels[0].name : nil
    }

    /// The range typed as a number that is not how far the part says it goes: that parameter, and both distances.
    var motionTravelDiffers: (parameter: String, travel: String, typed: String)? {
        let setup = motionSetup
        guard Double(setup.to.trimmingCharacters(in: .whitespaces)) != nil, let travel = motionTravel(of: setup.parameter),
              let unit = document.parameters.first(where: { $0.name == setup.parameter })?.unit else { return nil }
        let values = ParameterEvaluator.evaluate(document.parameters)
        guard let typed = try? values.value(of: setup.to, kind: unit), let real = try? values.value(of: travel, kind: unit), real != 0,
              abs(typed - real) > 0.05 * abs(real) else { return nil }
        return (travel, MotionCheck.words(real, unit), MotionCheck.words(typed, unit))
    }

    /// What the chosen parameter is now, and the note on it: "Now 0 mm. How far the button is pressed."
    func motionParameterLine(_ name: String) -> String? {
        guard let p = document.parameters.first(where: { $0.name == name }) else { return nil }
        let now = (try? ParameterEvaluator.evaluate(document.parameters).value(of: p.name, kind: p.unit)).map { "Now \(MotionCheck.words($0, p.unit))." }
        let line = [now, p.comment.nonEmpty].compactMap { $0 }.joined(separator: " ")
        return line.nonEmpty
    }

    /// Shows the bodies a check left out because they are hidden, and checks again.
    func showSkippedAndCheck() {
        guard let skipped = motion.outcome?.skipped, !skipped.isEmpty else { return }
        setHidden(skipped, false)
        runMotionCheck()
    }

    /// The marks in the view on the Motion side: how deep the shown step's clashes are.
    var motionMarks: [StrengthMark] {
        guard motionOpen else { return [] }
        return (shownMotionStep?.clashes ?? []).map { c in
            StrengthMark(id: "clash-\(c.pair.a)-\(c.pair.b)", kind: .clash(label: "\(MotionCheck.number(max(c.depth, 0.01))) mm", pair: c.pair),
                         faces: [], point: c.at, normal: SIMD3(0, 0, 1))
        }
    }

    // MARK: running

    /// Runs the move check with the document's setup.
    func runMotionCheck() {
        guessMotion()
        let setup = motionSetup
        guard !setup.parameter.isEmpty else { motion.message = MotionCheck.message(for: MotionCheck.Failure.noParameter("")); return }
        motion.task?.cancel()
        motion.generation += 1
        let generation = motion.generation, doc = document, origin = motionOrigin, state = motion, room = fitClearance
        showMotionStep(nil)
        motion.running = true
        motion.progress = 0
        motion.focus = nil
        motion.message = nil
        motion.task = Task.detached(priority: .userInitiated) { [weak self] in
            let result = Result {
                try MotionCheck.run(doc, parameter: setup.parameter, from: setup.from, to: setup.to, steps: setup.steps, pairs: setup.pairs,
                                    room: room, stop: { Task.isCancelled }, progress: { p in
                    Task { @MainActor in if state.generation == generation { state.progress = p } }
                })
            }
            await MainActor.run {
                guard let self, state.generation == generation else { return }
                state.running = false
                switch result {
                case .success(let o):
                    state.outcome = o
                    state.ranOn = origin
                    // Ending where the worst clash is deepest, or at the start of the way.
                    self.showMotionResult(endingAt: o.hits.first?.worst ?? 0)
                case .failure(let error):
                    if !(error is CancellationError) { state.message = MotionCheck.message(for: error) }
                }
            }
        }
    }

    func cancelMotionCheck() {
        motion.task?.cancel()
        motion.generation += 1
        motion.running = false
    }

    struct TrackGrooveError: Error { var message: String }

    /// The groove's walls, from its flat floor or its sketch: for the assistant's track check, which has no panel in the app.
    nonisolated static func trackGroove(_ groove: TrackSetup.Groove, direction: SIMD3<Double>, in result: RegenResult) throws -> TrackGroove {
        let sideways = TrackGrooveError(message: "The pin's direction must run along the groove, not into it. Pick another direction.")
        switch groove {
        case .face(let ref):
            guard let body = result.body(ref.body), body.hasFace(ref.face) else {
                throw TrackGrooveError(message: "The groove's face is no longer on the part. Pick it again.")
            }
            guard (try? body.measure(.face(ref.face)))?.geometry == .plane, let frame = try? body.faceFrame(ref.face) else {
                throw TrackGrooveError(message: "The groove's floor must be a flat face.")
            }
            let mesh = try body.tessellate(linearDeflection: 0.01, angularDeflection: 0.1)
            let index = mesh.faceNames.firstIndex(of: ref.face).map(UInt32.init)
            let triangles = mesh.triangleFace.indices.filter { mesh.triangleFace[$0] == index }
            guard let made = TrackGroove(mesh, triangles: triangles, normal: frame.normal, direction: direction) else { throw sideways }
            return made
        case .sketch(let id):
            guard let sketch = result.sketches[id], !sketch.regionMeshes.isEmpty else {
                throw TrackGrooveError(message: "That sketch has no closed outline to run the pin in.")
            }
            // The groove is the profile that reaches furthest: an island inside it is a profile of its own, and smaller.
            func reach(_ m: Mesh) -> Double {
                var lo = SIMD3<Float>(repeating: .infinity), hi = -lo
                for i in stride(from: 0, to: m.positions.count, by: 3) {
                    let p = SIMD3(m.positions[i], m.positions[i + 1], m.positions[i + 2])
                    lo = simd_min(lo, p); hi = simd_max(hi, p)
                }
                return Double(simd_length(hi - lo))
            }
            let mesh = sketch.regionMeshes.max { reach($0) < reach($1) }!
            guard let made = TrackGroove(mesh, triangles: Array(0..<(mesh.indices.count / 3)), normal: sketch.frame.normal, direction: direction)
            else { throw sideways }
            return made
        }
    }

    // MARK: reference bodies

    func isReference(_ id: FeatureID) -> Bool { document.isReference(id) }

    /// Every body there is that stands for a real thing.
    var referenceIDs: Set<FeatureID> { document.referenceBodies.isEmpty && !hasBolts ? [] : Set(bodies.map(\.id).filter(isReference)) }

    /// The bodies that are part of the print: all but the references.
    var ownBodies: [BodyResult] { bodies.filter { !isReference($0.id) } }

    /// What goes into a file when these bodies (nil: all that are shown) are exported: never a reference.
    func bodiesToExport(_ ids: [FeatureID]?) -> [BodyResult] {
        (result?.bodies ?? []).filter { !isReference($0.id) && (ids?.contains($0.id) ?? !isHidden($0.id)) }
    }

    /// Why there is nothing to export, when all that was asked for are references; nil when it is something else.
    func onlyReferences(_ ids: [FeatureID]?) -> AlertInfo? {
        let asked = bodies.filter { ids?.contains($0.id) ?? true }
        guard !asked.isEmpty, asked.allSatisfy({ isReference($0.id) }) else { return nil }
        return AlertInfo(title: "There's nothing to export",
                         message: "\(ListFormatter.localizedString(byJoining: asked.map(\.name))) is there for reference only. Right-click it and untick For Reference Only to export it.")
    }

    func setReference(_ ids: [FeatureID], _ on: Bool) {
        let all = bodies.map(\.id)
        mutate(on ? "Mark as Reference" : "Part of the Print") { $0.setReference(ids, on, among: all) }
    }
}
