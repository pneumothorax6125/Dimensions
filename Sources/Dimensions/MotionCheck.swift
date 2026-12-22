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
        /// The bodies as they stand at this step, for the view.
        var bodies: [BodyResult]
        var meshes: [BodyMesh]
    }

    var parameter: String
    var unit: UnitKind
    var steps: [Step]
    var names: [FeatureID: String]
    var references: Set<FeatureID>

    var clashes: Bool { steps.contains { !$0.clashes.isEmpty } }
    var problems: Bool { steps.contains { !$0.problems.isEmpty } }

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

    /// The least gap of each watched pair over the whole range, and the step it is at.
    var closest: [(gap: Gap, step: Int)] {
        (steps.first?.gaps.map(\.pair) ?? []).compactMap { pair in
            steps.enumerated().compactMap { k, s in s.gaps.first { $0.pair == pair }.map { ($0, k) } }.min { $0.0.distance < $1.0.distance }
        }
    }
}

enum MotionCheck {
    enum Failure: Error, Equatable { case noParameter(String), badRange(String), tooFewBodies, quitting }

    /// Overlaps thinner than this (mm) are two bodies that only touch.
    static let touching = 0.01

    static func run(_ document: CADDocument, parameter name: String, from: String, to: String, steps count: Int, pairs: [MotionSetup.Pair],
                    keepMeshes: Bool = true, stop: () -> Bool = { false }, progress: (Double) -> Void = { _ in }) throws -> MotionOutcome {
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
        typealias Overlap = (depth: Double, at: SIMD3<Double>)?
        var known: [Key: (KBody, KBody, Overlap)] = [:]  // holds the bodies, so an id is not used again
        var out: [MotionOutcome.Step] = []
        var names: [FeatureID: String] = [:]
        for k in 0...count {
            if stop() { throw CancellationError() }
            let v = start + (end - start) * Double(k) / Double(count)
            var copy = document
            copy.parameters[index].expression = expression(v, unit)
            let r = Regenerator.regenerate(copy, cache: cache)
            // A hidden body is a leftover (the original of a split), unless it is there to be bumped into.
            let bodies = r.bodies.filter { !document.hidden.contains($0.id) || document.referenceBodies.contains($0.id) }
            for b in r.bodies { names[b.id] = document.bodyNames[b.id] ?? b.name }
            var clashes: [MotionOutcome.Clash] = [], seen = known
            known = [:]
            for (i, a) in bodies.enumerated() {
                // Two real things in each other (the cable's plug in the pencil's socket) are not the part's doing.
                for b in bodies[(i + 1)...] where !(document.referenceBodies.contains(a.id) && document.referenceBodies.contains(b.id)) {
                    if stop() { throw CancellationError() }
                    let key = Key(a: ObjectIdentifier(a.body), b: ObjectIdentifier(b.body))
                    let hit = seen[key]?.2 ?? overlap(a.body, b.body)
                    known[key] = (a.body, b.body, hit)
                    seen[key] = nil
                    if let hit { clashes.append(.init(pair: .init(a.id, b.id), depth: hit.depth, at: hit.at)) }
                }
            }
            let gaps = pairs.compactMap { pair -> MotionOutcome.Gap? in
                guard let a = r.body(pair.a), let b = r.body(pair.b), let d = try? a.distance(.body, to: b, .body) else { return nil }
                // Inside each other there is no gap, whatever lies between their surfaces.
                let clash = clashes.contains { $0.pair.joins(pair.a, pair.b) }
                return .init(pair: pair, distance: clash ? 0 : d.distance, a: d.a, b: d.b)
            }
            let problems = document.activeFeatures.compactMap { f in r.errors[f.id].map { _ in f.name } }
            out.append(.init(value: v, clashes: clashes.sorted { $0.depth > $1.depth }, gaps: gaps, problems: problems, bodies: r.bodies,
                             meshes: keepMeshes ? meshes.meshes(for: r.bodies) : []))
            progress(Double(k + 1) / Double(count + 1))
        }
        guard out.contains(where: { $0.bodies.count > 1 }) else { throw Failure.tooFewBodies }
        return MotionOutcome(parameter: name, unit: unit, steps: out, names: names, references: document.referenceBodies)
    }

    /// Where two bodies are in the same place: how deep and where; nil when they are apart or only touch.
    static func overlap(_ a: KBody, _ b: KBody) -> (depth: Double, at: SIMD3<Double>)? {
        guard let ba = a.bounds, let bb = b.bounds, simd_reduce_min(simd_min(ba.max, bb.max) - simd_max(ba.min, bb.min)) > touching,
              let common = try? a.boolean(b, SK_COMMON), !common.isEmpty, common.volume > 1e-4 else { return nil }
        // Each separate overlap on its own (a gear's teeth bite on two sides); the deepest speaks for them.
        let lumps = (try? common.splitIntoParts(featureID: "overlap")) ?? [common]
        var best: (depth: Double, at: SIMD3<Double>)?
        for lump in lumps.isEmpty ? [common] : lumps {
            guard let m = try? lump.tessellate(), m.positions.count >= 9 else { continue }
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

    /// "Plug holder hits Pencil (reference) from 6.6 mm on, 1.6 mm deep".
    static func line(_ run: MotionOutcome.Run, _ o: MotionOutcome) -> String {
        let last = o.steps.count - 1
        let first = words(o.steps[run.first].value, o.unit), end = words(o.steps[run.last].value, o.unit)
        let when = switch (run.first == 0, run.last == last) {
        case (true, true): "all the way"
        case (true, false): "until \(end)"
        case (false, true): "from \(first) on"
        case (false, false): run.first == run.last ? "at \(first)" : "from \(first) to \(end)"
        }
        // What moves into something else reads better first; a reference body stands still.
        let (a, b) = o.references.contains(run.pair.a) ? (run.pair.b, run.pair.a) : (run.pair.a, run.pair.b)
        return "\(o.name(a)) hits \(o.name(b)) \(when), \(number(max(run.depth, 0.01))) mm deep"
    }

    static func gapLine(_ gap: MotionOutcome.Gap, at value: Double, _ o: MotionOutcome) -> String {
        "\(o.name(gap.pair.a)) and \(o.name(gap.pair.b)): "
            + (gap.distance < 1e-4 ? "they touch" : "\(number(gap.distance)) mm apart") + " at the closest, at \(words(value, o.unit))"
    }

    static func verdict(_ o: MotionOutcome) -> String {
        let range = "from \(number(o.steps.first?.value ?? 0)) to \(words(o.steps.last?.value ?? 0, o.unit))"
        let runs = o.runs
        if let first = runs.first { return line(first, o) + (runs.count > 1 ? ", and \(runs.count - 1) more" : "") }
        return o.problems ? "No clashes in the steps that could be built, \(range)" : "No clashes \(range)"
    }

    /// Steps at which something could not be built, so what is said about them may miss a clash.
    static func problemLine(_ o: MotionOutcome) -> String? {
        guard let step = o.steps.first(where: { !$0.problems.isEmpty }) else { return nil }
        let count = o.steps.filter { !$0.problems.isEmpty }.count
        return "\(step.problems.joined(separator: ", ")) couldn't be built at \(words(step.value, o.unit))"
            + (count > 1 ? " (and at \(count - 1) more steps)" : "") + ": a clash there may be missed."
    }

    static func message(for error: Error) -> String {
        switch error {
        case Failure.noParameter(let name): name.isEmpty ? "Pick the parameter that moves the part." : "There is no parameter named \(name)."
        case Failure.badRange(let text): "The range doesn't work: \"\(text)\". Give two different values, like 0 and 8 mm, or the names of parameters."
        case Failure.tooFewBodies: "There is only one body, so nothing can clash. Model the moving pieces as separate bodies."
        case Failure.quitting: "Dimensions is quitting."
        case TrackCheck.Failure.doesNotFit: "The pin doesn't fit into the groove anywhere. Use a thinner pin or a wider groove."
        case TrackCheck.Failure.badNumbers: "The pin's thickness, the travel and the number of presses must be more than 0."
        default: error.localizedDescription
        }
    }
}
