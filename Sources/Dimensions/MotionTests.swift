// Test ▸ Motion as the model keeps it: the setup (CADDocument.motion), running the move check and the track check off the main
// thread, the step shown in the view, and which bodies are references (the pencil in its stand).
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
    var track: TrackOutcome?
    /// The step of the outcome the view shows; nil: the part as it is.
    var step: Int?
    /// The presses being played, and which of them it is at.
    var playing: MotionPlay?
    var press = 1
    /// The bodies as the animation draws them now, between two steps.
    @ObservationIgnored var frame: [BodyMesh]?
    @ObservationIgnored var player: Task<Void, Never>?
    var running = false
    var progress = 0.0
    var message: String?
    var trackMessage: String?
    /// The latch works as drawn, but not printed a little off, and what goes wrong then.
    var trackNote: String?
    /// The two bodies of the clash last clicked: while either is picked, the others are drawn faint.
    var focus: MotionSetup.Pair?
    /// What the outcomes were worked out for: the bodies as built then, the parameters and the setup.
    @ObservationIgnored var ranOn: Origin?
    @ObservationIgnored var trackRanOn: Origin?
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

    private var motionOrigin: MotionState.Origin {
        .init(bodies: Dictionary(bodies.map { ($0.id, ObjectIdentifier($0.body)) }, uniquingKeysWith: { a, _ in a }),
              parameters: document.parameters, references: referenceIDs, setup: document.motion)
    }

    /// The move check's result no longer matches the part or what was asked.
    var motionStale: Bool {
        guard motion.outcome != nil, var ran = motion.ranOn else { return false }
        ran.setup.track = document.motion.track  // the other check's setup changes nothing here
        // A body left out because it was hidden is shown now. (Hiding one to look inside changes nothing.)
        if motion.outcome?.skipped.contains(where: { !document.hidden.contains($0) }) == true { return true }
        return ran != motionOrigin
    }

    var trackStale: Bool {
        guard motion.track != nil, let ran = motion.trackRanOn else { return false }
        let now = motionOrigin
        return ran.bodies != now.bodies || ran.parameters != now.parameters || ran.setup.track != now.setup.track
    }

    /// Strength or Motion, from the switch at the top of the Test panel.
    func setTestMode(_ mode: TestMode) {
        guard mode != testMode else { return }
        testMode = mode
        strengthPeek = nil
        sceneRevision += 1  // the Motion side shows a step of its own
        overlayRevision += 1
        #if os(macOS)
        if mode == .strength { rerunStaleStressTests() }
        #endif
    }

    func editMotion(_ action: String, _ change: @escaping (inout MotionSetup) -> Void) {
        mutate(action) { change(&$0.motion) }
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
        sceneRevision += 1
        overlayRevision += 1
    }

    /// The bodies at the shown step, numbered as the part's own are, so a click finds the same body.
    func motionShownMeshes(_ step: MotionOutcome.Step) -> [BodyMesh] {
        step.meshes.compactMap { m in
            // A hidden reference is checked too: drawn while its clash is looked at.
            let looked = motion.focus.map { $0.a == m.id || $0.b == m.id } ?? false
            guard looked || !document.hidden.contains(m.id), let index = meshes.firstIndex(where: { $0.id == m.id }) else { return nil }
            return BodyMesh(index: index, id: m.id, name: m.name, mesh: m.mesh)
        }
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

    /// What the chosen parameter is now, and the note on it: "Now 0 mm. How far the button is pressed."
    func motionParameterLine(_ name: String) -> String? {
        guard let p = document.parameters.first(where: { $0.name == name }) else { return nil }
        let now = (try? ParameterEvaluator.evaluate(document.parameters).value(of: p.name, kind: p.unit)).map { "Now \(MotionCheck.words($0, p.unit))." }
        let line = [now, p.comment.nonEmpty].compactMap { $0 }.joined(separator: " ")
        return line.nonEmpty
    }

    /// A length typed as a number ("1.3", "1,3 mm") or an expression with parameters, mm; nil when it is none, or not above 0.
    func lengthTyped(_ text: String) -> Double? {
        let values = ParameterEvaluator.evaluate(document.parameters)
        let v = (try? values.value(of: text, kind: .length)) ?? (try? values.value(of: text.replacingOccurrences(of: ",", with: "."), kind: .length))
        return v.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }

    /// Shows the bodies a check left out because they are hidden, and checks again.
    func showSkippedAndCheck() {
        guard let skipped = motion.outcome?.skipped, !skipped.isEmpty else { return }
        setHidden(skipped, false)
        runMotionCheck()
    }

    /// The marks in the view on the Motion side: how deep the shown step's clashes are, and where the pin jams.
    var motionMarks: [StrengthMark] {
        guard motionOpen else { return [] }
        var marks = (shownMotionStep?.clashes ?? []).map { c in
            StrengthMark(id: "clash-\(c.pair.a)-\(c.pair.b)", kind: .clash(label: "\(MotionCheck.number(max(c.depth, 0.01))) mm", pair: c.pair),
                         faces: [], point: c.at, normal: SIMD3(0, 0, 1))
        }
        if let track = motion.track, !trackStale {
            var told: [SIMD3<Double>] = []  // a second press jams where the first did
            for s in track.strokes {
                guard !told.contains(where: { simd_distance($0, s.point) < 0.2 }) else { continue }
                switch s.end {
                case .jam: marks.append(StrengthMark(id: "track-\(marks.count)", kind: .clash(label: "Jams", pair: nil), faces: [], point: s.point, normal: SIMD3(0, 0, 1)))
                case .locks: marks.append(StrengthMark(id: "track-\(marks.count)", kind: .locks, faces: [], point: s.point, normal: SIMD3(0, 0, 1)))
                case .travelEnd, .released, .grooveEnd: continue
                }
                told.append(s.point)
            }
        }
        return marks
    }

    // MARK: running

    /// Runs the move check with the document's setup.
    func runMotionCheck() {
        let setup = document.motion
        guard !setup.parameter.isEmpty else { motion.message = MotionCheck.message(for: MotionCheck.Failure.noParameter("")); return }
        motion.task?.cancel()
        motion.generation += 1
        let generation = motion.generation, doc = document, origin = motionOrigin, state = motion, room = Preferences.fitClearanceValue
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

    /// Runs the track check with the document's setup. It takes a blink, so it runs where it is asked.
    func runTrackCheck() {
        motion.trackMessage = nil
        motion.trackNote = nil
        motion.track = nil
        let setup = document.motion.track
        do {
            guard let result, let groove = setup.groove else { throw TrackGrooveError(message: "Pick the groove first: click its flat floor (or its sketch), then Use Picked.") }
            let walls = try Self.trackGroove(groove, direction: setup.direction.vector, in: result)
            let o = try TrackCheck.run(walls, pinDiameter: setup.pinDiameter, travel: setup.travel, cycles: setup.cycles)
            motion.track = o
            motion.trackNote = TrackCheck.onlyJust(walls, o, pinDiameter: setup.pinDiameter, travel: setup.travel, cycles: setup.cycles)
            motion.trackRanOn = motionOrigin
            if motion.outcome != nil { showMotionResult(endingAt: motion.step ?? 0) }  // see it pressed as often as was asked
        } catch let e as TrackGrooveError { motion.trackMessage = e.message
        } catch { motion.trackMessage = MotionCheck.message(for: error) }
        overlayRevision += 1
    }

    struct TrackGrooveError: Error { var message: String }

    /// The groove's walls, from its flat floor or its sketch.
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

    /// The groove the selection names: one flat face, or a sketch (picked in the browser or by one of its profiles).
    var pickedGroove: TrackSetup.Groove? {
        if selection.count == 1, let pick = selection.first {
            if let ref = faceRef(pick) { return .face(ref) }
            if pick.kind == .region, let p = profile(of: pick) { return .sketch(p.sketch) }
            if pick.kind == .sketchCurve, let c = curve(of: pick) { return .sketch(c.sketch) }
        }
        if let id = selectedFeature, result?.sketches[id] != nil { return .sketch(id) }
        return nil
    }

    func grooveName(_ groove: TrackSetup.Groove) -> String {
        switch groove {
        case .face(let ref): "a face of \(bodies.first { $0.id == ref.body }?.name ?? "a body that is gone")"
        case .sketch(let id): featureName(id)
        }
    }

    // MARK: reference bodies

    func isReference(_ id: FeatureID) -> Bool { document.isReference(id) }

    /// Every body there is that stands for a real thing.
    var referenceIDs: Set<FeatureID> { document.referenceBodies.isEmpty ? [] : Set(bodies.map(\.id).filter(isReference)) }

    /// The bodies that are part of the print: all but the references.
    var ownBodies: [BodyResult] { bodies.filter { !isReference($0.id) } }

    /// What goes into a file when these bodies (nil: all) are exported: never a reference.
    func bodiesToExport(_ ids: [FeatureID]?) -> [BodyResult] {
        (result?.bodies ?? []).filter { ids?.contains($0.id) ?? true && !isReference($0.id) }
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
