// The move check (Test ▸ Motion): steps one parameter through a range on copies of the document, and at each step finds the
// bodies that overlap (how deep, where) and the closest gap between chosen ones. The part itself is not touched.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import CKernel
import Foundation
import simd

struct MotionOutcome: @unchecked Sendable {
    struct Clash: Sendable, Equatable {
        var pair: MotionSetup.Pair
        /// About how far one is into the other, mm: the overlap measured the way it is thinnest.
        var depth: Double
        /// The middle of the overlap.
        var at: SIMD3<Double>
    }
    struct Gap: Sendable, Equatable {
        var pair: MotionSetup.Pair
        var distance: Double
        var a: SIMD3<Double>, b: SIMD3<Double>
    }
    struct Step {
        var value: Double
        /// The deepest first.
        var clashes: [Clash]
        var gaps: [Gap]
        /// Features that would not build at this value.
        var problems: [String]
        /// Pairs whose overlap could not be worked out.
        var unchecked: [MotionSetup.Pair] = []
        /// Pairs whose distance could not be measured, here or on the way here: they may have passed through each other, or have
        /// too little room.
        var unmeasured: [MotionSetup.Pair] = []
        /// Pairs that went so far on the way here that they may have passed through each other in between, where nobody looked.
        var jumped: [MotionSetup.Pair] = []
        /// The bodies as they stand at this step, for the view.
        var bodies: [BodyResult]
        var meshes: [BodyMesh]
    }

    var parameter: String
    var unit: UnitKind
    var steps: [Step]
    var names: [FeatureID: String]
    var references: Set<FeatureID>
    /// Hidden bodies, which were left out.
    var skipped: [FeatureID] = []
    /// The bodies that moved (or changed shape) on the way.
    var moved: Set<FeatureID> = []
    /// Two bodies that slide past each other with hardly any room, once a pair, the tightest first.
    struct Tight: Equatable { var pair: MotionSetup.Pair; var distance: Double; var value: Double }
    var tight: [Tight] = []
    /// The piece the words are about: the shown one that goes furthest. Nil when the shapes were not kept.
    var lead: FeatureID?
    /// How far apart the positions it looked at are, in the parameter's unit.
    var every = 0.0
    /// The room each side that pieces need to slide past each other on this printer, mm.
    var room = MotionCheck.slidingRoom
    /// There were two bodies to look at, at least one of them part of the print.
    var compared = true

    var clashes: Bool { steps.contains { !$0.clashes.isEmpty } }
    /// Something could not be built or worked out somewhere, so a clash there may be missed.
    var problems: Bool { steps.contains { !$0.problems.isEmpty || !$0.unchecked.isEmpty || !$0.unmeasured.isEmpty || !$0.jumped.isEmpty } }

    func name(_ id: FeatureID) -> String {
        let name = names[id] ?? id
        return references.contains(id) && !name.localizedCaseInsensitiveContains("reference") ? name + " (reference)" : name
    }

    /// A stretch of the range over which two bodies overlap all the time.
    struct Run: Equatable {
        var pair: MotionSetup.Pair
        /// Steps, first to last, and the one it is deepest at.
        var first: Int, last: Int, worst: Int
        var depth: Double
    }

    /// Every clash as a stretch of steps, in the order they start.
    var runs: [Run] {
        var open: [MotionSetup.Pair: Run] = [:], out: [Run] = []
        for (k, step) in steps.enumerated() {
            for (pair, run) in open where !step.clashes.contains(where: { $0.pair == pair }) { out.append(run); open[pair] = nil }
            for c in step.clashes {
                var run = open[c.pair] ?? Run(pair: c.pair, first: k, last: k, worst: k, depth: c.depth)
                run.last = k
                if c.depth > run.depth { run.depth = c.depth; run.worst = k }
                open[c.pair] = run
            }
        }
        return (out + open.values).sorted { ($0.first, $0.pair.a, $0.pair.b) < ($1.first, $1.pair.a, $1.pair.b) }
    }

    /// Two bodies that clash, with every stretch they do it over.
    struct Hit: Equatable {
        var pair: MotionSetup.Pair
        var runs: [Run]
        var depth: Double { runs.map(\.depth).max() ?? 0 }
        /// The step they are deepest in each other at.
        var worst: Int { runs.max { $0.depth < $1.depth }?.worst ?? 0 }
    }

    /// The clashes pair by pair, the deepest first.
    var hits: [Hit] {
        Dictionary(grouping: runs, by: \.pair).map { Hit(pair: $0.key, runs: $0.value) }
            .sorted { ($1.depth, $0.pair.a, $0.pair.b) < ($0.depth, $1.pair.a, $1.pair.b) }
    }

    /// The least gap of each watched pair over the whole range, and the step it is at.
    var closest: [(gap: Gap, step: Int)] {
        (steps.first?.gaps.map(\.pair) ?? []).compactMap { pair in
            steps.enumerated().compactMap { k, s in s.gaps.first { $0.pair == pair }.map { ($0, k) } }.min { $0.0.distance < $1.0.distance }
        }
    }
}

enum MotionCheck {
    enum Failure: Error, Equatable { case noParameter(String), badRange(String), tooFewBodies, quitting }
    /// The kernel could not work out whether two bodies overlap.
    struct OverlapFailed: Error {}

    /// Overlaps thinner than this (mm) are two bodies that only touch.
    static let touching = 0.01
    /// The room (mm, each side) two printed pieces need to slide past each other, unless the fit test found another: less rubs
    /// or sticks.
    static let slidingRoom = 0.2
    /// How many times over a stretch between two steps is halved, looking for a clash the steps jump over.
    static let halvings = 3
    /// Two pieces that went this much further (mm) than the room between them, and hit at neither end, are let go. Passed through each other, they would
    /// together be thinner there than one printed line; only bumped into each other, they would be half of it deep, the room a print needs anyway.
    static let jump = 0.4

    static func run(_ document: CADDocument, parameter name: String, from: String, to: String, steps count: Int, pairs: [MotionSetup.Pair],
                    keepMeshes: Bool = true, room: Double = slidingRoom, overlap: ((KBody, KBody) throws -> (depth: Double, at: SIMD3<Double>)?)? = nil,
                    apart: (KBody, KBody) throws -> KDistance = { try $0.distance(.body, to: $1, .body) },
                    stop: () -> Bool = { false }, progress: (Double) -> Void = { _ in }) throws -> MotionOutcome {
        guard let index = document.parameters.firstIndex(where: { $0.name == name }) else { throw Failure.noParameter(name) }
        let unit = document.parameters[index].unit, values = ParameterEvaluator.evaluate(document.parameters)
        func value(_ text: String) throws -> Double {
            guard let v = try? values.value(of: text, kind: unit), v.isFinite else { throw Failure.badRange(text) }
            return v
        }
        let start = try value(from), end = try value(to), count = min(max(count, 1), MotionSetup.mostSteps)
        guard abs(end - start) > 1e-9 else { throw Failure.badRange(to) }
        guard KernelActivity.shared.begin() else { throw Failure.quitting }
        defer { KernelActivity.shared.end() }

        // The caches make a step cost only what moves: features before the first one that follows the parameter, the drawn
        // shape of a body that stands still, and the overlap of two that both do.
        let cache = RegenCache(), meshes = MeshCache()
        struct Key: Hashable { var a: ObjectIdentifier, b: ObjectIdentifier }
        enum Overlap { case apart, hit(depth: Double, at: SIMD3<Double>), failed }
        // Both hold the bodies, so that an id is not used again.
        var known: [Key: (KBody, KBody, Overlap)] = [:], distances: [Key: (KBody, KBody, Result<KDistance, any Error>)] = [:]
        /// `apart`, asked once for the same two bodies: at every position it is wanted for what they share, for the gap that is
        /// shown and for what lies between two positions, and most bodies stand still.
        func apartOnce(_ a: KBody, _ b: KBody) throws -> KDistance {
            if let seen = distances[Key(a: ObjectIdentifier(a), b: ObjectIdentifier(b))] { return try seen.2.get() }
            if let seen = distances[Key(a: ObjectIdentifier(b), b: ObjectIdentifier(a))] {
                var d = try seen.2.get()
                swap(&d.a, &d.b)
                return d
            }
            let d = Result { try apart(a, b) }
            distances[Key(a: ObjectIdentifier(a), b: ObjectIdentifier(b))] = (a, b, d)
            return try d.get()
        }
        func shared(_ a: KBody, _ b: KBody) throws -> (depth: Double, at: SIMD3<Double>)? {
            if let overlap { return try overlap(a, b) }
            return try MotionCheck.overlap(a, b, apart: apartOnce)
        }
        var names: [FeatureID: String] = [:], hidden: [FeatureID] = []
        /// The bodies that are checked at one position, and how each is drawn.
        struct Look { var step: MotionOutcome.Step; var bodies: [BodyResult]; var drawn: [FeatureID: Mesh] }
        /// The parts as last built, for which bolt goes into which part.
        var built = RegenResult()
        /// Two real things in each other (the cable's plug in the pencil's socket) are not the part's doing, and a bolt belongs in its part.
        func pairsToCheck(_ bodies: [BodyResult]) -> [(BodyResult, BodyResult)] {
            bodies.indices.flatMap { i in
                bodies[(i + 1)...].filter {
                    !(document.isReference(bodies[i].id) && document.isReference($0.id)) && !built.fastened(bodies[i].id, $0.id)
                }.map { (bodies[i], $0) }
            }
        }
        // A step of the part that comes after the one that moves is built anew at every position, though the housing it makes stands
        // still: the body from before is used for it, so that it is not drawn and measured against everything again.
        var still: [FeatureID: (body: KBody, mesh: Mesh)] = [:], reused: Set<FeatureID> = []
        /// The part with the parameter at `v`. `only`: look at just these pairs.
        func look(_ v: Double, only: Set<MotionSetup.Pair>? = nil) throws -> Look {
            if stop() { throw CancellationError() }
            var copy = document
            copy.parameters[index].expression = expression(v, unit)
            var r = Regenerator.regenerate(copy, cache: cache)
            let drawn = meshes.meshes(for: r.bodies)
            for m in drawn {
                guard let i = r.bodies.firstIndex(where: { $0.id == m.id }) else { continue }
                if let was = still[m.id], was.body !== r.bodies[i].body, was.mesh.isSame(as: m.mesh), was.body.volume == r.bodies[i].body.volume {
                    r.bodies[i].body = was.body
                    reused.insert(m.id)
                } else {
                    still[m.id] = (r.bodies[i].body, m.mesh)
                }
            }
            built = r
            // A hidden body is left out (and said), unless it is there to be bumped into.
            // What stands beside the part to compare sizes with is not in its way.
            let bodies = r.bodies.filter { (!document.hidden.contains($0.id) || document.isReference($0.id)) && !SizeObject.isOne($0.id) }
            for b in r.bodies {
                names[b.id] = document.bodyNames[b.id] ?? b.name
                if document.hidden.contains(b.id), !document.isReference(b.id), !hidden.contains(b.id) { hidden.append(b.id) }
            }
            var clashes: [MotionOutcome.Clash] = [], unchecked: [MotionSetup.Pair] = []
            for (a, b) in pairsToCheck(bodies) {
                let pair = MotionSetup.Pair(a.id, b.id)
                if let only, !only.contains(pair) { continue }
                if stop() { throw CancellationError() }
                let key = Key(a: ObjectIdentifier(a.body), b: ObjectIdentifier(b.body))
                let found: Overlap
                if let seen = known[key]?.2 { found = seen } else {
                    do { found = try shared(a.body, b.body).map { .hit(depth: $0.depth, at: $0.at) } ?? .apart } catch { found = .failed }
                    known[key] = (a.body, b.body, found)
                }
                switch found {
                case .apart: break
                case .hit(let depth, let at): clashes.append(.init(pair: pair, depth: depth, at: at))
                case .failed: unchecked.append(pair)
                }
            }
            var unmeasured: [MotionSetup.Pair] = []
            let gaps = pairs.compactMap { pair -> MotionOutcome.Gap? in
                guard let a = r.body(pair.a), let b = r.body(pair.b) else { return nil }
                guard let d = try? apartOnce(a, b) else { unmeasured.append(pair); return nil }
                // Inside each other there is no gap, whatever lies between their surfaces.
                let clash = clashes.contains { $0.pair.joins(pair.a, pair.b) }
                return .init(pair: pair, distance: clash ? 0 : d.distance, a: d.a, b: d.b)
            }
            let problems = document.activeFeatures.compactMap { f in r.errors[f.id].map { _ in f.name } }
            return Look(step: .init(value: v, clashes: clashes.sorted { $0.depth > $1.depth }, gaps: gaps, problems: problems,
                                    unchecked: unchecked, unmeasured: unmeasured, bodies: keepMeshes ? r.bodies : [], meshes: keepMeshes ? drawn : []),
                        bodies: bodies, drawn: Dictionary(drawn.map { ($0.id, $0.mesh) }, uniquingKeysWith: { a, _ in a }))
        }

        /// The pairs whose distance could not be measured on the way to the step being looked at.
        var unmeasured: Set<MotionSetup.Pair> = []
        /// How far apart two bodies are; `.infinity` when further than `reach`. Throws when it can't be told.
        func distance(_ a: KBody, _ b: KBody, within reach: Double) throws -> Double {
            guard let ba = a.bounds, let bb = b.bounds else { throw OverlapFailed() }
            guard simd_reduce_max(simd_max(ba.min, bb.min) - simd_min(ba.max, bb.max)) < reach else { return .infinity }
            // With more than the room they need between them, it doesn't matter how much more: the true distance of a gear takes a second.
            if let d = a.drawnRoom(to: b), d > room { return d < reach ? d : .infinity }
            return try apartOnce(a, b).distance
        }
        /// The pairs that move past each other from `p` to `c` and clash at neither: how far they move and their distance at both.
        func passing(_ p: Look, _ c: Look, only: Set<MotionSetup.Pair>? = nil) throws
            -> [(pair: MotionSetup.Pair, move: Double, before: Double, after: Double)] {
            var shifts: [FeatureID: Shift] = [:]
            func shift(_ b: BodyResult, _ was: BodyResult) -> Shift {
                if let known = shifts[b.id] { return known }
                var s = Shift(most: 0, all: .zero)
                if b.body !== was.body, let m0 = p.drawn[b.id], let m1 = c.drawn[b.id] { s = Shift(m0, m1) }
                shifts[b.id] = s
                return s
            }
            return try pairsToCheck(c.bodies).compactMap { a, b in
                let pair = MotionSetup.Pair(a.id, b.id)
                if let only, !only.contains(pair) { return nil }
                if stop() { throw CancellationError() }
                func clash(_ l: Look) -> Bool { l.step.clashes.contains { $0.pair == pair } || l.step.unchecked.contains(pair) }
                guard !clash(p), !clash(c), let a0 = p.bodies.first(where: { $0.id == a.id }), let b0 = p.bodies.first(where: { $0.id == b.id })
                else { return nil }
                let sa = shift(a, a0), sb = shift(b, b0)
                var move = sa.most + sb.most
                if let ta = sa.all, let tb = sb.all { move = simd_distance(ta, tb) } else if move > 0,
                    let ma0 = p.drawn[a.id], let mb0 = p.drawn[b.id], let ma1 = c.drawn[a.id], let mb1 = c.drawn[b.id],
                    Shift.together(ma0, mb0, ma1, mb1) { move = 0 }
                guard move > 1e-3 else { return nil }
                let reach = max(move, room)
                do {
                    let before = try distance(a0.body, b0.body, within: reach)
                    guard before < reach else { return nil }
                    let after = try distance(a.body, b.body, within: reach)
                    return after < reach ? (pair, move, before, after) : nil
                } catch { unmeasured.insert(pair); return nil }
            }
        }
        // Pieces that move further than the room between them may have passed through each other on the way: looked at halfway,
        // and halfway again. What clashes there becomes a step of its own.
        var extra = max(40, 2 * count)
        /// The pairs still in doubt when it stopped looking, on the way to the step being looked at.
        var jumped: Set<MotionSetup.Pair> = []
        func between(_ p: Look, _ c: Look, _ near: [(pair: MotionSetup.Pair, move: Double, before: Double, after: Double)],
                     _ level: Int, _ done: ClosedRange<Double>) throws -> [MotionOutcome.Step] {
            let suspects = Set(near.filter { $0.before + $0.after < $0.move - 1e-4 }.map(\.pair))
            guard !suspects.isEmpty else { return [] }
            guard level < halvings, extra > 0 else {
                jumped.formUnion(near.filter { $0.move - $0.before - $0.after > jump }.map(\.pair))
                return []
            }
            extra -= 1
            let v = (p.step.value + c.step.value) / 2, middle = try look(v, only: suspects)
            if !middle.step.clashes.isEmpty || !middle.step.unchecked.isEmpty || !middle.step.problems.isEmpty { return [try look(v).step] }
            // Sliding along at an even distance: nothing to find.
            let steady = Set(near.filter { n in
                guard let a = middle.bodies.first(where: { $0.id == n.pair.a }), let b = middle.bodies.first(where: { $0.id == n.pair.b }) else { return false }
                // (A piece shorter than half the way could still hop over a rib on what it slides along.)
                let long = [a, b].compactMap { $0.body.bounds.map { simd_reduce_max($0.max - $0.min) } }.min() ?? 0
                guard let d = try? distance(a.body, b.body, within: .infinity) else { unmeasured.insert(n.pair); return false }
                // (Told from what is drawn, a round thing's distance changes a little as its corners go by.)
                let even = min(d, n.before, n.after) > room ? 0.05 : 1e-3
                return n.move / 2 <= long && abs(d - n.before) < even && abs(d - n.after) < even
            }.map(\.pair))
            let left = suspects.subtracting(steady)
            guard !left.isEmpty else { return [] }
            // (`done`: the share of the whole check this stretch is, for the bar to go on while it is looked at more closely.)
            let half = (done.lowerBound + done.upperBound) / 2
            let before = try between(p, middle, passing(p, middle, only: left), level + 1, done.lowerBound...half)
            progress(half)
            return try before + between(middle, c, passing(middle, c, only: left), level + 1, half...done.upperBound)
        }

        /// Two bodies that touch while they slide: held in between, with no room to print them, rather than one resting on the
        /// other. Nudged by the room they need they run into each other both ways, and still do with one backed off. Throws when a
        /// nudge can't be worked out.
        func hemmedIn(_ a: KBody, _ b: KBody, along way: SIMD3<Double>?) throws -> Bool {
            let nudge = 0.9 * room
            func hits(_ d: SIMD3<Double>) throws -> Bool { try shared(a.translated(d), b) != nil }
            let axes = [SIMD3<Double>(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)].filter { axis in
                guard let way, simd_length(way) > 1e-9 else { return true }
                return abs(simd_dot(simd_normalize(way), axis)) < 0.9
            }
            let free = try axes.flatMap { [nudge * $0, -nudge * $0] }.filter { try !hits($0) }
            return try axes.contains { axis in
                guard !free.contains(nudge * axis), !free.contains(-nudge * axis) else { return false }
                return try !free.contains { off in try !hits(off + nudge * axis) || !hits(off - nudge * axis) }
            }
        }

        /// A bought part that something turns in or with is meant to sit tight: a bearing on its shaft, a nut in its pocket. (One
        /// that a printed piece slides along still needs its room.)
        func turnsInBoughtPart(_ pair: MotionSetup.Pair, _ p: Look, _ c: Look) -> Bool {
            guard document.isReference(pair.a) || document.isReference(pair.b) else { return false }
            return [pair.a, pair.b].contains { id in
                guard let m0 = p.drawn[id], let m1 = c.drawn[id] else { return false }
                let s = Shift(m0, m1)
                return s.most > 1e-3 && s.all == nil
            }
        }

        /// How far two bodies went past each other at the places where they are nearest at `c`. Nil when it can't be told, or they didn't.
        func moveWhereNearest(_ pair: MotionSetup.Pair, _ p: Look, _ c: Look) -> Double? {
            guard let a = c.bodies.first(where: { $0.id == pair.a }), let b = c.bodies.first(where: { $0.id == pair.b }), let near = try? apartOnce(a.body, b.body),
                  let a0 = p.drawn[a.id], let a1 = c.drawn[a.id], let b0 = p.drawn[b.id], let b1 = c.drawn[b.id],
                  let x = Shift.place(near.a, on: a1, asOf: a0), let y = Shift.place(near.b, on: b1, asOf: b0) else { return nil }
            let went = simd_length((near.a - x) - (near.b - y))
            return went > 1e-3 ? went : nil
        }

        /// The bodies with a pointed thread cut or grown on them. (A trapezoid keeps its whole gap on its slopes too.)
        let threaded = Set(document.activeFeatures.compactMap { f -> FeatureID? in if case .thread(let t) = f.kind, !t.trapezoid { t.face.body } else { nil } })
        /// Two threads screwed into each other have their play sideways: square to their sides, which lean 60°, it is half as much.
        /// A bought piece keeps its true size: only the other one's print can come out fat, so half the room is enough beside it.
        func roomNeeded(_ pair: MotionSetup.Pair) -> Double {
            let oneIsBought = document.isReference(pair.a) != document.isReference(pair.b)
            return oneIsBought || threaded.contains(pair.a) && threaded.contains(pair.b) ? 0.5 * room : room
        }

        var out: [MotionOutcome.Step] = [], moved: Set<FeatureID> = [], tight: [MotionSetup.Pair: MotionOutcome.Tight] = [:]
        var resting: Set<MotionSetup.Pair> = []
        var first: Look?, last: Look?, compared = false
        for k in 0...count {
            var now = try look(start + (end - start) * Double(k) / Double(count))
            unmeasured = []
            jumped = []
            let share = 1 / Double(count + 1), seen = (Double(k) + 0.5) * share
            progress(seen)
            if !compared { compared = !pairsToCheck(now.bodies).isEmpty }
            if let first {
                for b in now.bodies where !moved.contains(b.id) {
                    guard let was = first.bodies.first(where: { $0.id == b.id }) else { moved.insert(b.id); continue }
                    if b.body !== was.body, let m0 = first.drawn[b.id], let m1 = now.drawn[b.id], Shift(m0, m1).most > 1e-3 { moved.insert(b.id) }
                }
            }
            if let last {
                let near = try passing(last, now)
                // (Within 0.03 mm is what a print does anyway: gears drawn with 0.2 mm of play are 0.174 mm apart across their slanted teeth,
                // which is no warning where 0.2 mm is asked for.)
                for n in near where max(n.before, n.after) < 0.85 * roomNeeded(n.pair) && abs(n.after - n.before) < 0.25 * n.move && !resting.contains(n.pair) {
                    if turnsInBoughtPart(n.pair, last, now) { continue }
                    // A handle's far end sweeps past while the spot beside its pivot closes in on a stop: that spot is what counts.
                    // (Close to the pivot it comes in at a slant, down to a fifth of its way in a nutcracker. At a tenth, it slides 2 mm at most
                    // before it has used up the room.)
                    if let here = moveWhereNearest(n.pair, last, now), abs(n.after - n.before) >= 0.1 * here { continue }
                    // Hardly any room, and not from closing in on a stop: they slide past each other this close.
                    // Touching at one end only is a seat it leaves or comes to, a lid on its shoulder: the room is what the other end has.
                    let closer = (min(n.before, n.after) < touching) == (max(n.before, n.after) < touching) ? n.after < n.before : n.after >= n.before
                    let (d, v) = closer ? (n.after, now.step.value) : (n.before, last.step.value)
                    if d < touching, tight[n.pair]?.distance ?? .infinity >= touching {
                        func body(_ l: Look, _ id: FeatureID) -> KBody? { l.bodies.first { $0.id == id }?.body }
                        guard let a = body(now, n.pair.a), let b = body(now, n.pair.b), let a0 = last.drawn[n.pair.a], let a1 = now.drawn[n.pair.a],
                              let b0 = last.drawn[n.pair.b], let b1 = now.drawn[n.pair.b] else { continue }
                        let sa = Shift(a0, a1), sb = Shift(b0, b1)
                        let way = sa.all.flatMap { x in sb.all.map { x - $0 } }
                        guard let hemmed = try? hemmedIn(a, b, along: way) else { unmeasured.insert(n.pair); continue }
                        guard hemmed else { resting.insert(n.pair); continue }
                    }
                    if d < tight[n.pair]?.distance ?? .infinity { tight[n.pair] = .init(pair: n.pair, distance: d, value: v) }
                }
                out += try between(last, now, near, 0, seen...(seen + 0.5 * share))
                now.step.unmeasured += unmeasured.subtracting(now.step.unmeasured).sorted { ($0.a, $0.b) < ($1.a, $1.b) }
                now.step.jumped = jumped.sorted { ($0.a, $0.b) < ($1.a, $1.b) }
            }
            out.append(now.step)
            // What was found about the bodies of the positions behind is not asked for again, and they hold a lot of memory.
            let here = Set(now.bodies.map { ObjectIdentifier($0.body) })
            known = known.filter { here.contains($0.key.a) && here.contains($0.key.b) }
            distances = distances.filter { here.contains($0.key.a) && here.contains($0.key.b) }
            first = first ?? now
            last = now
            progress(Double(k + 1) / Double(count + 1))
        }
        guard names.count > 1 else { throw Failure.tooFewBodies }
        // Something rebuilt at every position that looks the same at all of them may go a whole turn from one to the next.
        if let first, let last, first.bodies.contains(where: { b in
            !moved.contains(b.id) && (reused.contains(b.id) || last.bodies.first { $0.id == b.id }?.body !== b.body)
        }) {
            let part = try look(start + (end - start) * 0.37 / Double(count), only: [])
            for b in part.bodies where !moved.contains(b.id) {
                if let m0 = first.drawn[b.id], let m1 = part.drawn[b.id], Shift(m0, m1).most > 1e-3 {
                    moved.insert(b.id)
                    // It was only ever seen in the one place: what it does on the way round was not looked at.
                    let missed = pairsToCheck(last.bodies).map { MotionSetup.Pair($0.id, $1.id) }.filter { $0.a == b.id || $0.b == b.id }
                    if !out.isEmpty { out[out.count - 1].jumped += missed.filter { !out[out.count - 1].jumped.contains($0) } }
                }
            }
        }
        var made = MotionOutcome(parameter: name, unit: unit, steps: out, names: names,
                                 references: Set(names.keys.filter { document.isReference($0) }), skipped: hidden, moved: moved,
                                 tight: tight.values.sorted { ($0.distance, $0.pair.a, $0.pair.b) < ($1.distance, $1.pair.a, $1.pair.b) },
                                 every: abs(end - start) / Double(count), room: room, compared: compared)
        made.lead = lead(made, hidden: document.hidden)
        return made
    }

}

extension Mesh {
    /// Drawn exactly alike, to the last digit.
    func isSame(as other: Mesh) -> Bool {
        positions == other.positions && indices == other.indices && triangleFace == other.triangleFace && normals == other.normals
            && segments == other.segments && faceNames == other.faceNames && edgeNames == other.edgeNames
    }
}

extension MotionCheck {
    /// How a body went from one position to the next, by its corners as drawn.
    struct Shift {
        /// The furthest any corner went, mm.
        var most: Double
        /// The way all of them went, when they went alike.
        var all: SIMD3<Double>?

        init(most: Double, all: SIMD3<Double>?) { self.most = most; self.all = all }

        init(_ a: Mesh, _ b: Mesh) {
            func p(_ m: Mesh, _ i: Int) -> SIMD3<Double> { SIMD3(Double(m.positions[i]), Double(m.positions[i + 1]), Double(m.positions[i + 2])) }
            guard a.positions.count == b.positions.count, a.positions.count >= 3 else {
                // Another shape: as far as its box changed, and at least as good as moved.
                func box(_ m: Mesh) -> (SIMD3<Double>, SIMD3<Double>) {
                    stride(from: 0, to: m.positions.count, by: 3).reduce((SIMD3(repeating: .infinity), SIMD3(repeating: -.infinity))) {
                        (simd_min($0.0, p(m, $1)), simd_max($0.1, p(m, $1)))
                    }
                }
                let (x, y) = (box(a), box(b)), change = max(simd_distance(x.0, y.0), simd_distance(x.1, y.1))
                self.init(most: change.isFinite ? max(change, 0.01) : 0.01, all: nil)
                return
            }
            let way = p(b, 0) - p(a, 0)
            var most = 0.0, alike = true
            for i in stride(from: 0, to: a.positions.count, by: 3) {
                let d = p(b, i) - p(a, i)
                most = max(most, simd_length(d))
                if simd_distance(d, way) > 1e-3 { alike = false }
            }
            self.init(most: most, all: alike ? way : nil)
        }

        /// Where a place on a body as drawn in `m` was when it was drawn as `was`. Nil when it changed its shape in between.
        static func place(_ q: SIMD3<Double>, on m: Mesh, asOf was: Mesh) -> SIMD3<Double>? {
            guard m.positions.count == was.positions.count, m.positions.count >= 9 else { return nil }
            func p(_ m: Mesh, _ i: Int) -> SIMD3<Double> { SIMD3(Double(m.positions[i * 3]), Double(m.positions[i * 3 + 1]), Double(m.positions[i * 3 + 2])) }
            // Three corners far from each other tell how it lies.
            let all = 0..<(m.positions.count / 3), o = p(m, 0)
            let i = all.max { simd_distance_squared(p(m, $0), o) < simd_distance_squared(p(m, $1), o) }!
            let along = p(m, i) - o
            let j = all.max { simd_length_squared(simd_cross(p(m, $0) - o, along)) < simd_length_squared(simd_cross(p(m, $1) - o, along)) }!
            func frame(_ m: Mesh) -> simd_double3x3? {
                let u = p(m, i) - p(m, 0), n = simd_cross(u, p(m, j) - p(m, 0))
                guard simd_length(u) > 1e-6, simd_length(n) > 1e-9 else { return nil }
                let x = simd_normalize(u), z = simd_normalize(n)
                return simd_double3x3(x, simd_cross(z, x), z)
            }
            guard abs(simd_length(along) - simd_distance(p(was, i), p(was, 0))) < 1e-3, abs(simd_distance(p(m, j), p(m, i)) - simd_distance(p(was, j), p(was, i))) < 1e-3,
                  let f1 = frame(m), let f0 = frame(was) else { return nil }
            return p(was, 0) + f0 * (f1.transpose * (q - o))
        }

        /// Two bodies that turned as one: a few corners of each are as far from the other's as before.
        static func together(_ a0: Mesh, _ b0: Mesh, _ a1: Mesh, _ b1: Mesh) -> Bool {
            guard a0.positions.count == a1.positions.count, b0.positions.count == b1.positions.count else { return false }
            func some(_ m: Mesh) -> [SIMD3<Double>] {
                let n = m.positions.count / 3
                return (0..<5).map { n * $0 / 5 * 3 }.map { SIMD3(Double(m.positions[$0]), Double(m.positions[$0 + 1]), Double(m.positions[$0 + 2])) }
            }
            guard a0.positions.count >= 15, b0.positions.count >= 15 else { return false }
            let (p0, q0, p1, q1) = (some(a0), some(b0), some(a1), some(b1))
            return p0.indices.allSatisfy { i in q0.indices.allSatisfy { j in abs(simd_distance(p0[i], q0[j]) - simd_distance(p1[i], q1[j])) < 1e-3 } }
        }
    }

    /// Where two bodies are in the same place: how deep and where; nil when they are apart or only touch. Throws when it can't be told.
    static func overlap(_ a: KBody, _ b: KBody, apart: (KBody, KBody) throws -> KDistance = { try $0.distance(.body, to: $1, .body) },
                        volume: (KBody) throws -> Double = { try $0.measuredVolume() }) throws -> (depth: Double, at: SIMD3<Double>)? {
        guard let ba = a.bounds, let bb = b.bounds else { throw OverlapFailed() }
        guard simd_reduce_min(simd_min(ba.max, bb.max) - simd_max(ba.min, bb.min)) > touching else { return nil }
        // Drawn this far apart, and neither inside the other, they are apart whatever the true distance is.
        if let ma = try? a.viewMesh(), let mb = try? b.viewMesh(), MeshGap.clear(ma, mb, by: 0.12) { return nil }
        // What two threads share takes seconds to work out. Not needed when their distance is more than a hair and, as drawn (each within
        // 0.05 mm of the real thing), they don't meet either: the one can miss a place where curves meet, the other can't.
        if let d = try? apart(a, b).distance, d >= 0.1, let ma = try? a.viewMesh(), let mb = try? b.viewMesh(),
           MeshGap.clear(ma, mb, by: 0.02) { return nil }
        let common = try a.boolean(b, SK_COMMON)
        // (Not `isEmpty`: that also says yes to a body it can't measure.)
        let shared = try volume(common)
        guard shared.isFinite, shared > -1e-4 else { throw OverlapFailed() }
        guard shared > 1e-4 else { return nil }
        // Each separate overlap on its own (a gear's teeth bite on two sides); the deepest speaks for them.
        let lumps = (try? common.splitIntoParts(featureID: "overlap")) ?? [common]
        var best: (depth: Double, at: SIMD3<Double>)?
        for lump in lumps.isEmpty ? [common] : lumps {
            guard let m = try? lump.tessellate(), m.positions.count >= 9 else { throw OverlapFailed() }
            // A flat piece is never thicker than three times its volume over half its surface. One that is curls round (a thread
            // biting all along its turns): there the thickness of the curl itself counts, not how wide the whole curl is.
            let across = thickness(m), slab = surface(m) > 0 ? 2 * ((try? volume(lump)) ?? 0) / surface(m) : 0
            let depth = slab > 0 && across > 3.3 * slab ? slab : across
            if depth > touching, depth > best?.depth ?? 0 {
                var lo = SIMD3<Double>(repeating: .infinity), hi = -lo
                for i in stride(from: 0, to: m.positions.count, by: 3) {
                    let p = SIMD3(Double(m.positions[i]), Double(m.positions[i + 1]), Double(m.positions[i + 2]))
                    lo = simd_min(lo, p); hi = simd_max(hi, p)
                }
                best = (depth, (lo + hi) / 2)
            }
        }
        return best
    }

    private static func surface(_ m: Mesh) -> Double {
        func p(_ i: UInt32) -> SIMD3<Double> { let k = Int(i) * 3; return SIMD3(Double(m.positions[k]), Double(m.positions[k + 1]), Double(m.positions[k + 2])) }
        return stride(from: 0, to: m.indices.count - 2, by: 3).reduce(0) { sum, t in
            let a = p(m.indices[t])
            return sum + simd_length(simd_cross(p(m.indices[t + 1]) - a, p(m.indices[t + 2]) - a)) / 2
        }
    }

    /// How thick a shape is the way it is thinnest, looking along the axes and square to its faces.
    static func thickness(_ m: Mesh) -> Double {
        func p(_ i: Int) -> SIMD3<Double> { SIMD3(Double(m.positions[i * 3]), Double(m.positions[i * 3 + 1]), Double(m.positions[i * 3 + 2])) }
        var ways: [SIMD3<Double>] = [SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)]
        for t in stride(from: 0, to: m.indices.count, by: 3) where ways.count < 60 {
            let a = p(Int(m.indices[t])), n = simd_cross(p(Int(m.indices[t + 1])) - a, p(Int(m.indices[t + 2])) - a)
            guard simd_length(n) > 1e-9 else { continue }
            let way = simd_normalize(n)
            if !ways.contains(where: { abs(simd_dot($0, way)) > 0.999 }) { ways.append(way) }
        }
        // Square to its biggest faces, exactly: a long thin piece looked at half a degree off seems several times as thick.
        var sizes: [SIMD3<Int>: (way: SIMD3<Double>, area: Double)] = [:]
        for t in stride(from: 0, to: m.indices.count, by: 3) {
            let a = p(Int(m.indices[t])), n = simd_cross(p(Int(m.indices[t + 1])) - a, p(Int(m.indices[t + 2])) - a), area = simd_length(n)
            guard area > 1e-9 else { continue }
            let way = n / area * (n.x < 0 || n.x == 0 && (n.y < 0 || n.y == 0 && n.z < 0) ? -1 : 1), k = way * 1e4
            sizes[SIMD3(Int(k.x.rounded()), Int(k.y.rounded()), Int(k.z.rounded())), default: (way, 0)].area += area
        }
        ways += sizes.values.sorted { $0.area > $1.area }.prefix(12).map(\.way)
        let points = (0..<(m.positions.count / 3)).map(p)
        return ways.map { way in
            let along = points.map { simd_dot($0, way) }
            return along.max()! - along.min()!
        }.min() ?? 0
    }

    /// A value as a parameter's expression.
    static func expression(_ v: Double, _ unit: UnitKind) -> String {
        let n = String(format: "%.6f", shown(v, unit))
        return switch unit {
        case .length: "\(n) mm"
        case .angle: "\(n) deg"
        default: n
        }
    }

    /// A value as people read it: angles are worked with in radians and said in degrees.
    static func shown(_ v: Double, _ unit: UnitKind) -> Double { unit == .angle ? v * 180 / .pi : v }

    // MARK: in words

    /// At most two decimals, a dot whatever the language, and no trailing zeros: "6.6", "8.15".
    static func number(_ x: Double) -> String {
        let r = (x * 100).rounded() / 100
        return (r == 0 ? 0 : r).formatted(.number.precision(.fractionLength(0...2)).grouping(.never).locale(Locale(identifier: "en_US_POSIX")))
    }

    static func words(_ x: Double, _ unit: UnitKind) -> String {
        switch unit {
        case .length: "\(number(x)) mm"
        case .angle: "\(number(shown(x, unit)))°"
        default: number(x)
        }
    }

    /// Nothing is in the way, everything was there and could be checked, and what slides past something else has room to.
    static func isClear(_ o: MotionOutcome) -> Bool {
        o.compared && !o.moved.isEmpty && !o.clashes && !o.problems && o.tight.isEmpty && o.skipped.isEmpty
    }

    /// Where the piece is at a step: how far it has gone when it started at 0, else the value itself.
    static func gone(_ step: Int, _ o: MotionOutcome) -> String {
        words(startsAtZero(o) ? abs(o.steps[step].value) : o.steps[step].value, o.unit)
    }

    /// Then "after 6 mm" says it; from −20° it would be read as the position.
    private static func startsAtZero(_ o: MotionOutcome) -> Bool { abs(shown(o.steps.first?.value ?? 0, o.unit)) < 1e-6 }
    private static func from(_ step: Int, _ o: MotionOutcome) -> String { (startsAtZero(o) ? "after " : "from ") + gone(step, o) }

    /// The two bodies by name, what moves into the other first. If both move or neither does, a reference body comes last.
    private static func inOrder(_ pair: MotionSetup.Pair, _ o: MotionOutcome) -> (String, String) {
        let a = o.moved.contains(pair.a), b = o.moved.contains(pair.b)
        let swap = a == b ? o.references.contains(pair.a) && !o.references.contains(pair.b) : b
        let (x, y) = swap ? (pair.b, pair.a) : (pair.a, pair.b)
        return (o.name(x), o.name(y))
    }

    /// "Plug holder hits Pencil (reference) after 6.6 mm and goes 1.6 mm into it".
    static func line(_ run: MotionOutcome.Run, _ o: MotionOutcome) -> String { line(.init(pair: run.pair, runs: [run]), o) }

    /// The same for two bodies, whichever stretches they clash over.
    static func line(_ hit: MotionOutcome.Hit, _ o: MotionOutcome) -> String {
        guard let from = hit.runs.first, let to = hit.runs.last else { return "" }
        let first = gone(from.first, o), end = gone(to.last, o)
        let (a, b) = inOrder(hit.pair, o), by = "\(number(max(hit.depth, 0.01))) mm"
        if hit.runs.count > 1 { return "\(a) hits \(b) \(hit.runs.count) times between \(first) and \(end), up to \(by) deep" }
        return switch (from.first == 0, to.last == o.steps.count - 1) {
        case (true, true): "\(a) and \(b) are \(by) into each other the whole way"
        case (true, false): "\(a) and \(b) are already \(by) into each other before anything moves, until \(end)"
        case (false, true): "\(a) hits \(b) \(Self.from(from.first, o)) and goes \(by) into it"
        case (false, false): "\(a) hits \(b) \(from.first == to.last ? "at \(first)" : "between \(first) and \(end)"), \(by) deep"
        }
    }

    /// Pieces that slide past each other closer than a print allows, pair by pair.
    static func tightLines(_ o: MotionOutcome) -> [String] {
        o.tight.map { t in
            let (a, b) = inOrder(t.pair, o)
            return t.distance < touching ? "\(a) and \(b) have no room between them. Leave \(number(o.room)) mm on each side."
                : "\(a) and \(b) are only \(number(t.distance)) mm apart. Leave \(number(o.room)) mm on each side or they may stick."
        }
    }

    static func tightLine(_ o: MotionOutcome) -> String? { o.tight.isEmpty ? nil : tightLines(o).joined(separator: " ") }

    /// Hidden bodies that were left out.
    static func skippedLine(_ o: MotionOutcome) -> String? {
        guard !o.skipped.isEmpty else { return nil }
        return "\(o.skipped.count) hidden piece\(o.skipped.count == 1 ? " was" : "s were") not checked: \(o.skipped.map(o.name).joined(separator: ", "))."
    }

    static func gapLine(_ gap: MotionOutcome.Gap, at value: Double, _ o: MotionOutcome) -> String {
        let clash = o.steps.contains { s in s.value == value && s.clashes.contains { $0.pair.joins(gap.pair.a, gap.pair.b) } }
        return "\(o.name(gap.pair.a)) and \(o.name(gap.pair.b)): "
            + (clash ? "they overlap" : gap.distance < 1e-4 ? "they touch" : "\(number(gap.distance)) mm apart") + " at the closest, at \(words(value, o.unit))"
    }

    /// The panel's own first line: what is hit first. Every hit is listed under it.
    static func headline(_ o: MotionOutcome) -> String {
        let hits = o.hits
        guard let first = hits.min(by: { ($0.runs.first?.first ?? 0) < ($1.runs.first?.first ?? 0) }), let at = first.runs.first?.first else { return verdict(o) }
        if o.moved.isEmpty { return "\(o.parameter) doesn't move any piece. Choose another under What moves. These are inside each other anyway:" }
        let (a, b) = inOrder(first.pair, o), all = hits.count > 1 ? ". \(hits.count) pairs hit in all." : ""
        if at == 0 { return "\(a) and \(b) are inside each other before anything moves\(all)" }
        return "\(a) hits \(b) \(hits.count > 1 ? "first, " : "")\(startsAtZero(o) ? "after" : "at") \(gone(at, o))\(all)"
    }

    static func verdict(_ o: MotionOutcome) -> String {
        let hits = o.hits, still = "\(o.parameter) doesn't move any piece"
        if let worst = hits.first {
            let line = line(worst, o) + (hits.count > 1 ? ", and \(hits.count - 1) more pair\(hits.count == 2 ? " hits" : "s hit")" : "")
            return o.moved.isEmpty ? "\(still). \(line)" : line
        }
        if o.moved.isEmpty { return "\(still). Choose another under What moves." }
        let a = o.lead.map(o.name) ?? "The moving piece"
        let range = "from \(gone(0, o)) to \(gone(o.steps.count - 1, o))", way = startsAtZero(o) ? gone(o.steps.count - 1, o) : range
        if !o.compared {
            return "Nothing to check \(a) against: " + (o.skipped.isEmpty ? "all these pieces are for reference only" : "the other pieces are hidden")
        }
        let within = (startsAtZero(o) ? "in " : "") + way
        if o.problems { return "No hits found \(within), but some positions couldn't be checked" }
        if !o.tight.isEmpty { return "\(a) hits nothing \(within), but will probably stick when printed" }
        return o.skipped.isEmpty ? "\(a) moves \(way) without hitting anything" : "\(a) moves \(way) and hits none of the pieces you can see"
    }

    /// Steps at which something could not be built, so what is said about them may miss a clash.
    static func problemLine(_ o: MotionOutcome) -> String? {
        func said(_ steps: [MotionOutcome.Step], _ what: (MotionOutcome.Step) -> String) -> String? {
            steps.first.map { "\(what($0)) at \(words($0.value, o.unit))" + (steps.count > 1 ? " (and at \(steps.count - 1) more position\(steps.count == 2 ? "" : "s"))" : "") }
        }
        func named(_ pairs: [MotionSetup.Pair]) -> String {
            pairs.prefix(2).map { "\(o.name($0.a)) and \(o.name($0.b))" }.joined(separator: ", ")
                + (pairs.count > 2 ? " and \(pairs.count - 2) more pair\(pairs.count == 3 ? "" : "s")" : "")
        }
        let far = o.steps.filter { !$0.unmeasured.isEmpty }
        let parts = [said(o.steps.filter { !$0.problems.isEmpty }) { "\($0.problems.joined(separator: ", ")) couldn't be built" },
                     said(o.steps.filter { !$0.unchecked.isEmpty }) { "Whether \(named($0.unchecked)) overlap couldn't be worked out" },
                     said(far) { "How close \(named($0.unmeasured)) come couldn't be measured" }].compactMap { $0 }
        var lines = parts.isEmpty ? [] : [parts.joined(separator: ". ") + ": a hit\(far.isEmpty ? "" : " or too little room") there may be missed. Move the slider there and look."]
        if let line = said(o.steps.filter { !$0.jumped.isEmpty }, { "\(named($0.jumped)) may have passed through each other between two positions, on the way to the one" }) {
            lines.append("\(line). To tell, set more positions under More options, or check a shorter stretch at a time.")
        }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    static func message(for error: Error) -> String {
        switch error {
        case Failure.noParameter(let name): name.isEmpty ? "Choose what moves first." : "\(name) was deleted or renamed. Choose what moves again."
        case Failure.badRange(let text): "“\(text)” doesn't work as a distance: it must differ from the start. Type a number like 8.15, or a parameter's name."
        case Failure.tooFewBodies: "There is only one piece, so it can't hit anything. Make the moving part a separate body."
        case Failure.quitting: "Dimensions is quitting."
        case TrackCheck.Failure.doesNotFit: "The pin doesn't fit into the groove anywhere. Use a thinner pin or a wider groove."
        case TrackCheck.Failure.badNumbers: "The pin's thickness, the push distance and the number of presses must be more than 0."
        default: error.localizedDescription
        }
    }
}
