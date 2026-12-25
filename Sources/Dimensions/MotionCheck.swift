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
    var problems: Bool { steps.contains { !$0.problems.isEmpty || !$0.unchecked.isEmpty || !$0.unmeasured.isEmpty } }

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

    static func run(_ document: CADDocument, parameter name: String, from: String, to: String, steps count: Int, pairs: [MotionSetup.Pair],
                    keepMeshes: Bool = true, room: Double = slidingRoom, overlap: (KBody, KBody) throws -> (depth: Double, at: SIMD3<Double>)? = { try MotionCheck.overlap($0, $1) },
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
        var known: [Key: (KBody, KBody, Overlap)] = [:], distances: [Key: Double] = [:]  // `known` holds the bodies, so an id is not used again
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
        /// The part with the parameter at `v`. `only`: look at just these pairs.
        func look(_ v: Double, only: Set<MotionSetup.Pair>? = nil) throws -> Look {
            if stop() { throw CancellationError() }
            var copy = document
            copy.parameters[index].expression = expression(v, unit)
            let r = Regenerator.regenerate(copy, cache: cache)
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
                    do { found = try overlap(a.body, b.body).map { .hit(depth: $0.depth, at: $0.at) } ?? .apart } catch { found = .failed }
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
                guard let d = try? apart(a, b) else { unmeasured.append(pair); return nil }
                // Inside each other there is no gap, whatever lies between their surfaces.
                let clash = clashes.contains { $0.pair.joins(pair.a, pair.b) }
                return .init(pair: pair, distance: clash ? 0 : d.distance, a: d.a, b: d.b)
            }
            let problems = document.activeFeatures.compactMap { f in r.errors[f.id].map { _ in f.name } }
            let drawn = meshes.meshes(for: r.bodies)
            return Look(step: .init(value: v, clashes: clashes.sorted { $0.depth > $1.depth }, gaps: gaps, problems: problems,
                                    unchecked: unchecked, unmeasured: unmeasured, bodies: r.bodies, meshes: keepMeshes ? drawn : []),
                        bodies: bodies, drawn: Dictionary(drawn.map { ($0.id, $0.mesh) }, uniquingKeysWith: { a, _ in a }))
        }

        /// The pairs whose distance could not be measured on the way to the step being looked at.
        var unmeasured: Set<MotionSetup.Pair> = []
        /// How far apart two bodies are; `.infinity` when further than `reach`. Throws when it can't be told.
        func distance(_ a: KBody, _ b: KBody, within reach: Double) throws -> Double {
            guard let ba = a.bounds, let bb = b.bounds else { throw OverlapFailed() }
            guard simd_reduce_max(simd_max(ba.min, bb.min) - simd_min(ba.max, bb.max)) < reach else { return .infinity }
            let key = Key(a: ObjectIdentifier(a), b: ObjectIdentifier(b))
            if let seen = distances[key] { return seen }
            let d = try apart(a, b).distance
            distances[key] = d
            return d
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
        func between(_ p: Look, _ c: Look, _ near: [(pair: MotionSetup.Pair, move: Double, before: Double, after: Double)],
                     _ level: Int) throws -> [MotionOutcome.Step] {
            let suspects = Set(near.filter { $0.before + $0.after < $0.move - 1e-4 }.map(\.pair))
            guard !suspects.isEmpty, level < halvings, extra > 0 else { return [] }
            extra -= 1
            let v = (p.step.value + c.step.value) / 2, middle = try look(v, only: suspects)
            if !middle.step.clashes.isEmpty || !middle.step.unchecked.isEmpty || !middle.step.problems.isEmpty { return [try look(v).step] }
            // Sliding along at an even distance: nothing to find.
            let steady = Set(near.filter { n in
                guard let a = middle.bodies.first(where: { $0.id == n.pair.a }), let b = middle.bodies.first(where: { $0.id == n.pair.b }) else { return false }
                // (A piece shorter than half the way could still hop over a rib on what it slides along.)
                let long = [a, b].compactMap { $0.body.bounds.map { simd_reduce_max($0.max - $0.min) } }.min() ?? 0
                guard let d = try? distance(a.body, b.body, within: .infinity) else { unmeasured.insert(n.pair); return false }
                return n.move / 2 <= long && abs(d - n.before) < 1e-3 && abs(d - n.after) < 1e-3
            }.map(\.pair))
            let left = suspects.subtracting(steady)
            guard !left.isEmpty else { return [] }
            return try between(p, middle, passing(p, middle, only: left), level + 1)
                + between(middle, c, passing(middle, c, only: left), level + 1)
        }

        /// Two bodies that touch while they slide: held in between, with no room to print them, rather than one resting on the
        /// other. Nudged by the room they need they run into each other both ways, and still do with one backed off. Throws when a
        /// nudge can't be worked out.
        func hemmedIn(_ a: KBody, _ b: KBody, along way: SIMD3<Double>?) throws -> Bool {
            let nudge = 0.9 * room
            func hits(_ d: SIMD3<Double>) throws -> Bool { try overlap(a.translated(d), b) != nil }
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

        var out: [MotionOutcome.Step] = [], moved: Set<FeatureID> = [], tight: [MotionSetup.Pair: MotionOutcome.Tight] = [:]
        var resting: Set<MotionSetup.Pair> = []
        var first: Look?, last: Look?, compared = false
        for k in 0...count {
            var now = try look(start + (end - start) * Double(k) / Double(count))
            unmeasured = []
            if !compared { compared = !pairsToCheck(now.bodies).isEmpty }
            if let first {
                for b in now.bodies where !moved.contains(b.id) {
                    guard let was = first.bodies.first(where: { $0.id == b.id }) else { moved.insert(b.id); continue }
                    if b.body !== was.body, let m0 = first.drawn[b.id], let m1 = now.drawn[b.id], Shift(m0, m1).most > 1e-3 { moved.insert(b.id) }
                }
            }
            if let last {
                let near = try passing(last, now)
                for n in near where max(n.before, n.after) < room - 1e-3 && abs(n.after - n.before) < 0.25 * n.move && !resting.contains(n.pair) {
                    // Hardly any room, and not from closing in on a stop: they slide past each other this close.
                    let (d, v) = n.after < n.before ? (n.after, now.step.value) : (n.before, last.step.value)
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
                out += try between(last, now, near, 0)
                now.step.unmeasured += unmeasured.subtracting(now.step.unmeasured).sorted { ($0.a, $0.b) < ($1.a, $1.b) }
            }
            out.append(now.step)
            first = first ?? now
            last = now
            progress(Double(k + 1) / Double(count + 1))
        }
        guard out.contains(where: { $0.bodies.count > 1 }) else { throw Failure.tooFewBodies }
        var made = MotionOutcome(parameter: name, unit: unit, steps: out, names: names,
                                 references: Set(names.keys.filter { document.isReference($0) }), skipped: hidden, moved: moved,
                                 tight: tight.values.sorted { ($0.distance, $0.pair.a, $0.pair.b) < ($1.distance, $1.pair.a, $1.pair.b) },
                                 every: abs(end - start) / Double(count), room: room, compared: compared)
        made.lead = lead(made, hidden: document.hidden)
        return made
    }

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
    static func overlap(_ a: KBody, _ b: KBody, volume: (KBody) throws -> Double = { try $0.measuredVolume() }) throws -> (depth: Double, at: SIMD3<Double>)? {
        guard let ba = a.bounds, let bb = b.bounds else { throw OverlapFailed() }
        guard simd_reduce_min(simd_min(ba.max, bb.max) - simd_max(ba.min, bb.min)) > touching else { return nil }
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
            let depth = thickness(m)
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
        let points = (0..<(m.positions.count / 3)).map(p)
        return ways.map { way in
            let along = points.map { simd_dot($0, way) }
            return along.max()! - along.min()!
        }.min() ?? 0
    }

    /// A value as a parameter's expression.
    static func expression(_ v: Double, _ unit: UnitKind) -> String {
        let n = String(format: "%.6f", v)
        return switch unit {
        case .length: "\(n) mm"
        case .angle: "\(n) deg"
        default: n
        }
    }

    // MARK: in words

    /// At most two decimals, a dot whatever the language, and no trailing zeros: "6.6", "8.15".
    static func number(_ x: Double) -> String {
        let r = (x * 100).rounded() / 100
        return (r == 0 ? 0 : r).formatted(.number.precision(.fractionLength(0...2)).grouping(.never).locale(Locale(identifier: "en_US_POSIX")))
    }

    static func words(_ x: Double, _ unit: UnitKind) -> String {
        switch unit {
        case .length: "\(number(x)) mm"
        case .angle: "\(number(x))°"
        default: number(x)
        }
    }

    /// Nothing is in the way, everything was there and could be checked, and what slides past something else has room to.
    static func isClear(_ o: MotionOutcome) -> Bool {
        o.compared && !o.moved.isEmpty && !o.clashes && !o.problems && o.tight.isEmpty && o.skipped.isEmpty
    }

    /// How far the piece has gone at a step, from where it started.
    static func gone(_ step: Int, _ o: MotionOutcome) -> String { words(abs(o.steps[step].value - o.steps[0].value), o.unit) }

    /// The two bodies by name, what moves into the other first; a reference body stands still.
    private static func inOrder(_ pair: MotionSetup.Pair, _ o: MotionOutcome) -> (String, String) {
        let still = { (id: FeatureID) in o.references.contains(id) || !o.moved.contains(id) }
        let (x, y) = still(pair.a) && !still(pair.b) ? (pair.b, pair.a) : (pair.a, pair.b)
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
        case (false, true): "\(a) hits \(b) after \(first) and goes \(by) into it"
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
        return "\(a) hits \(b) \(hits.count > 1 ? "first, " : "")after \(gone(at, o))\(all)"
    }

    static func verdict(_ o: MotionOutcome) -> String {
        let hits = o.hits, still = "\(o.parameter) doesn't move any piece"
        if let worst = hits.first {
            let line = line(worst, o) + (hits.count > 1 ? ", and \(hits.count - 1) more pair\(hits.count == 2 ? " hits" : "s hit")" : "")
            return o.moved.isEmpty ? "\(still). \(line)" : line
        }
        if o.moved.isEmpty { return "\(still). Choose another under What moves." }
        let a = o.lead.map(o.name) ?? "The moving piece", way = gone(o.steps.count - 1, o)
        if !o.compared {
            return "Nothing to check \(a) against: " + (o.skipped.isEmpty ? "all these pieces are for reference only" : "the other pieces are hidden")
        }
        if o.problems { return "No hits found in \(way), but some positions couldn't be checked" }
        if !o.tight.isEmpty { return "\(a) hits nothing in \(way), but will probably stick when printed" }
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
        return parts.isEmpty ? nil : parts.joined(separator: ". ") + ": a hit\(far.isEmpty ? "" : " or too little room") there may be missed. Move the slider there and look."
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
