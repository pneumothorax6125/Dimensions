// Test ▸ Motion's animation: the checked range played as presses, in and back out, drawn smoothly between the steps.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import CADKernel

/// The presses as they are played. Where the part is goes from 0 (the start of the range) to 1 (its end).
struct MotionPlay: Equatable {
    /// 0: it only goes from where it is to `end`, as when a piece is clicked.
    var presses: Int
    /// Where it is when it is clicked. (The presses begin at the start of the range.)
    var start = 0.0
    /// Where it comes to rest: after the last press it goes there from the start.
    var end: Double

    /// The most presses that can be asked for, and how long playing them may take, s: many are played faster.
    static let mostPresses = 50, longest = 20.0

    /// How long it takes one way, s.
    var stroke: Double { presses == 0 ? 0.35 : min(0.7, Self.longest / Double(2 * presses)) }
    private var pressing: Double { Double(presses) * 2 * stroke }
    private var restsFrom: Double { presses == 0 ? start : 0 }
    var seconds: Double { pressing + (end != restsFrom ? stroke : 0) }

    func fraction(at t: Double) -> Double {
        guard t < seconds else { return end }
        func eased(_ x: Double) -> Double { x * x * (3 - 2 * x) }  // slow at both ends, as a finger is
        if t >= pressing { return restsFrom + (end - restsFrom) * eased((t - pressing) / stroke) }
        let x = (max(t, 0) / stroke).truncatingRemainder(dividingBy: 2)
        return eased(x < 1 ? x : 2 - x)
    }

    /// Which press it is in, from 1.
    func press(at t: Double) -> Int { min(max(Int(t / (2 * stroke)) + 1, 1), presses) }
}

extension DocumentModel {
    // MARK: pressing a piece in the view

    /// The part at every position of the range: the check's result, or else the positions alone, which are there much sooner.
    var motionPositions: MotionOutcome? {
        if let o = motion.outcome, !motionStale { return o }
        guard let ride = motion.ride, motion.rideMadeFor == motionPositionsOrigin else { return nil }
        return ride
    }

    /// Works out where the pieces are along the range, so they can be pressed without running the check. Does nothing when
    /// that is known or being worked out.
    func prepareMotion() {
        guard motionOpen, !isRegenerating, result != nil else { return }
        guessMotion()
        let setup = motionSetup, origin = motionPositionsOrigin
        guard !setup.parameter.isEmpty, motionPositions == nil, motion.preparingFor != origin else { return }
        motion.rideTask?.cancel()
        motion.preparingFor = origin
        motion.rideMessage = nil
        let doc = document, state = motion
        motion.rideTask = Task.detached(priority: .userInitiated) { [weak self] in
            let made = Result {
                try MotionCheck.positions(doc, parameter: setup.parameter, from: setup.from, to: setup.to, steps: min(setup.steps, 40),
                                          stop: { Task.isCancelled })
            }
            await MainActor.run {
                guard let self, state.preparingFor == origin else { return }
                state.preparingFor = nil
                let waiting = state.pressWhenReady
                state.pressWhenReady = nil
                switch made {
                case .success(let o):
                    state.ride = o
                    state.rideMadeFor = origin
                    guard self.motionPositions != nil else { return }
                    if !o.steps.isEmpty, state.outcome == nil || self.motionStale { self.showMotionStep(nil) }
                    if let waiting { self.pressMotion(waiting) }
                case .failure(let error):
                    if !(error is CancellationError) { state.rideMessage = MotionCheck.message(for: error) }
                }
            }
        }
    }

    /// Whether a click on this body presses it: it is one of the pieces that move.
    func canPressMotion(_ id: FeatureID) -> Bool {
        motionOpen && motionPositions.map { $0.steps.count > 1 && $0.moved.contains(id) } ?? false
    }

    /// A moving piece clicked: it goes in, or back out when it is in. False when it is not one that moves.
    @discardableResult
    func pressMotion(_ id: FeatureID) -> Bool {
        guard motionOpen else { return false }
        guard motionPositions != nil else {  // still being worked out: pressed as soon as it can be
            motion.pressWhenReady = id
            prepareMotion()
            return false
        }
        guard canPressMotion(id) else { return false }
        motion.focus = nil
        motion.piece = id
        let end = motion.pressedIn ? 0.0 : 1.0
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { restMotion(at: end) } else {
            play(MotionPlay(presses: 0, start: motion.at, end: end))
        }
        motion.pressedIn = end == 1
        return true
    }

    // MARK: playing

    /// Plays the presses, then stops at a step of the result.
    func playMotion(endingAt step: Int = 0) {
        guard let o = motionPositions else { return }
        play(MotionPlay(presses: min(max(document.motion.presses, 1), MotionPlay.mostPresses), end: o.fraction(of: step)))
    }

    private func play(_ play: MotionPlay) {
        endMotionPlay()
        guard motionOpen, let o = motionPositions, o.steps.count > 1 else { return }
        motion.playing = play
        motion.press = 1
        motion.player = Task { @MainActor [weak self] in
            let start = ContinuousClock.now
            while !Task.isCancelled, let self {
                // Another workspace, or the part changed under it.
                guard self.motionOpen, self.motionPositions != nil else { self.showMotionStep(nil); return }
                let t = (ContinuousClock.now - start) / .seconds(1)
                guard t < play.seconds else { self.stopMotionPlay(); return }
                let press = play.press(at: t)
                if self.motion.press != press { self.motion.press = press }
                self.showMotionFrame(play.fraction(at: t))
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    /// Ends the animation where it would have come to rest.
    func stopMotionPlay() {
        guard let play = motion.playing else { return }
        restMotion(at: play.end)
    }

    /// The part standing still at a place in the range: at a step of the check's result, or drawn there when there is none.
    func restMotion(at end: Double) {
        if let o = motion.outcome, !motionStale {
            showMotionStep(o.steps.indices.min { abs(o.fraction(of: $0) - end) < abs(o.fraction(of: $1) - end) })
        } else {
            endMotionPlay()
            showMotionFrame(end)
        }
        motion.at = end
        motion.pressedIn = end > 0.5
    }

    /// Ends the animation as it is.
    func endMotionPlay() {
        motion.player?.cancel()
        motion.player = nil
        if motion.playing != nil { motion.playing = nil }
        motion.frame = nil
    }

    /// Draws the part at a place between two steps. The slider and the marks go with the nearer one.
    func showMotionFrame(_ fraction: Double) {
        guard let o = motionPositions, let next = o.steps.indices.first(where: { o.fraction(of: $0) >= fraction - 1e-9 }) else { return }
        motion.at = fraction
        let last = max(next - 1, 0), a = o.steps[last], b = o.steps[next]
        let from = o.fraction(of: last), to = o.fraction(of: next)
        let x = to > from ? min(max((fraction - from) / (to - from), 0), 1) : 1
        let before = Dictionary(motionShownMeshes(a).map { ($0.id, $0.mesh) }, uniquingKeysWith: { a, _ in a })
        motion.frame = motionShownMeshes(b).map { shown in
            guard let was = before[shown.id], let k0 = a.bodies.first(where: { $0.id == shown.id })?.body,
                  k0 !== b.bodies.first(where: { $0.id == shown.id })?.body else { return shown }  // stands still
            var shown = shown
            shown.mesh = was.blended(with: shown.mesh, x)
            return shown
        }
        // (The positions alone have no steps to show marks for.)
        let nearer = motion.outcome == nil || motionStale ? nil : x < 0.5 ? last : next
        if motion.step != nearer { motion.step = nearer; overlayRevision += 1 }
        sceneRevision += 1
    }

    /// After a check: the presses, then the worst clash. (With Reduce Motion, straight there.)
    func showMotionResult(endingAt step: Int) {
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { playMotion(endingAt: step) }
        if motion.playing == nil { showMotionStep(step) }
    }
}

extension MotionCheck {
    /// The piece to press, of those that move and are shown: the one the parameter is named after (ButtonPressed: "Button cap"),
    /// or else the one that goes furthest.
    static func lead(_ o: MotionOutcome, hidden: Set<FeatureID>) -> FeatureID? {
        guard let first = o.steps.first, let last = o.steps.last else { return nil }
        let shown = last.meshes.filter { o.moved.contains($0.id) && !o.references.contains($0.id) && !hidden.contains($0.id) }
        let parameter = o.parameter.lowercased()
        func named(_ id: FeatureID) -> Bool {
            o.name(id).lowercased().split { !$0.isLetter }.contains { $0.count > 2 && parameter.contains($0) }
        }
        if let id = shown.first(where: { named($0.id) })?.id { return id }
        return shown.compactMap { m in
            first.meshes.first { $0.id == m.id }.map { (id: m.id, way: Shift($0.mesh, m.mesh).most) }
        }.max { $0.way < $1.way - 1e-3 }?.id
    }

    /// Where every piece is along the range, with nothing measured or checked: only what moves is built again.
    static func positions(_ document: CADDocument, parameter name: String, from: String, to: String, steps count: Int,
                          stop: () -> Bool = { false }) throws -> MotionOutcome {
        guard let index = document.parameters.firstIndex(where: { $0.name == name }) else { throw Failure.noParameter(name) }
        let unit = document.parameters[index].unit, values = ParameterEvaluator.evaluate(document.parameters)
        func value(_ text: String) throws -> Double {
            guard let v = try? values.value(of: text, kind: unit), v.isFinite else { throw Failure.badRange(text) }
            return v
        }
        let start = try value(from), end = try value(to), count = max(count, 1)
        guard abs(end - start) > 1e-9 else { throw Failure.badRange(to) }
        guard KernelActivity.shared.begin() else { throw Failure.quitting }
        defer { KernelActivity.shared.end() }
        let cache = RegenCache(), meshes = MeshCache()
        var steps: [MotionOutcome.Step] = [], names: [FeatureID: String] = [:], moved: Set<FeatureID> = []
        for k in 0...count {
            if stop() { throw CancellationError() }
            var copy = document
            let v = start + (end - start) * Double(k) / Double(count)
            copy.parameters[index].expression = expression(v, unit)
            let r = Regenerator.regenerate(copy, cache: cache), drawn = meshes.meshes(for: r.bodies)
            for b in r.bodies { names[b.id] = document.bodyNames[b.id] ?? b.name }
            for m in drawn where !moved.contains(m.id) {
                guard let first = steps.first else { break }
                guard let was = first.meshes.first(where: { $0.id == m.id }) else { moved.insert(m.id); continue }
                if Shift(was.mesh, m.mesh).most > 1e-3 { moved.insert(m.id) }
            }
            steps.append(.init(value: v, clashes: [], gaps: [], problems: [], bodies: r.bodies, meshes: drawn))
        }
        var made = MotionOutcome(parameter: name, unit: unit, steps: steps, names: names, references: Set(names.keys.filter { document.isReference($0) }),
                                 moved: moved, every: abs(end - start) / Double(count), compared: false)
        made.lead = lead(made, hidden: document.hidden)
        return made
    }
}

extension MotionOutcome {
    /// Where a step is in the range, 0 to 1.
    func fraction(of step: Int) -> Double {
        guard let a = steps.first?.value, let b = steps.last?.value, a != b, let v = steps[safe: step]?.value else { return 0 }
        return (v - a) / (b - a)
    }
}

extension Mesh {
    /// This shape on its way to `other` (`x` from 0 to 1). A shape that changed its make-up can't be followed: the nearer one.
    func blended(with other: Mesh, _ x: Double) -> Mesh {
        guard x > 0 else { return self }
        guard x < 1 else { return other }
        guard positions.count == other.positions.count, normals.count == other.normals.count, segments.count == other.segments.count,
              indices.count == other.indices.count else { return x < 0.5 ? self : other }
        let t = Float(x)
        func mix(_ a: [Float], _ b: [Float]) -> [Float] {
            [Float](unsafeUninitializedCapacity: a.count) { out, n in
                for i in a.indices { out[i] = a[i] + (b[i] - a[i]) * t }
                n = a.count
            }
        }
        var m = self
        m.positions = mix(positions, other.positions)
        m.normals = mix(normals, other.normals)
        m.segments = mix(segments, other.segments)
        return m
    }
}
