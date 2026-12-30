// The forces a strength test found where parts meet and where they are held: what a pin, a hook or a screw has to carry.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADStress
import Foundation
import simd

/// What one part passes on to another, or to what it is fixed to, place by place.
struct StressForce: Equatable {
    var part: String
    /// The part it presses on or is joined to; nil: it is fixed there.
    var onto: String?
    /// N, one for each separate place, the largest first.
    var newtons: [Double]
}

extension StressRun {
    /// The least force worth a line, as a share of the largest one.
    static let forceShare = 0.01

    /// Where the parts meet, pair by pair, then where they are fixed. A fork's two ears on their bolt are two places; the head of a bolt and
    /// its shank in the hole below it are one.
    static func forces(_ result: StressResult, _ prepared: Prepared) -> [StressForce] {
        let model = prepared.model
        guard result.tieForces.count == model.ties.count, prepared.tieBodies.count == model.ties.count else { return [] }
        var nodesOf: [UInt32: Set<UInt32>] = [:]
        var wanted = Set(model.ties.flatMap { $0.faces + $0.onto })
        for h in model.holds { if case .faces(let faces) = h.nodes { wanted.formUnion(faces) } }
        for t in model.mesh.boundary where wanted.contains(t.face) { for n in t.n { nodesOf[t.face, default: []].insert(n) } }
        func meet(_ x: UInt32, _ y: UInt32) -> Bool { x == y || !(nodesOf[x] ?? []).isDisjoint(with: nodesOf[y] ?? []) }
        func touch(_ a: [UInt32], _ b: [UInt32]) -> Bool { a.contains { x in b.contains { y in meet(x, y) } } }
        func name(_ id: FeatureID) -> String { prepared.parts.first { $0.id == id }?.name ?? id }
        /// `items` in groups that hang together by `joined`, as the force of each group.
        func places<T>(_ items: [T], _ force: (T) -> SIMD3<Double>, _ joined: (T, T) -> Bool) -> [Double] {
            var left = items, out: [Double] = []
            while let first = left.popLast() {
                var sum = force(first), queue = [first]
                while let a = queue.popLast() {
                    for b in left.filter({ joined(a, $0) }) { queue.append(b); sum += force(b) }
                    left.removeAll { joined(a, $0) }
                }
                out.append(simd_length(sum))
            }
            return out.sorted(by: >)
        }
        var out: [StressForce] = [], pairs: [[FeatureID]] = []
        for t in prepared.tieBodies where !pairs.contains([t.body, t.onto]) && !pairs.contains([t.onto, t.body]) { pairs.append([t.body, t.onto]) }
        for pair in pairs {
            // The faces on the first of the pair, those on the other, and the force on the first.
            let ties = model.ties.indices.filter { Set([prepared.tieBodies[$0].body, prepared.tieBodies[$0].onto]) == Set(pair) }.map { k in
                let own = prepared.tieBodies[k].body == pair[0], tie = model.ties[k]
                let sum = result.tieForces[k].values.reduce(SIMD3<Double>.zero, +)
                return (mine: own ? tie.faces : tie.onto, other: own ? tie.onto : tie.faces, force: own ? sum : -sum)
            }
            out.append(StressForce(part: name(pair[0]), onto: name(pair[1]),
                                   newtons: places(ties, \.force) { touch($0.mine, $1.mine) && touch($0.other, $1.other) }))
        }
        out.sort { ($0.newtons.first ?? 0) > ($1.newtons.first ?? 0) }
        for (k, part) in prepared.parts.enumerated() {
            guard let h = prepared.holdOf[k], case .faces(let faces) = model.holds[h].nodes else { continue }
            // A node on the edge between two faces belongs to one place either way: they hang together there.
            var counted = Set<UInt32>()
            let held = Array(Set(faces)).sorted().map { face in
                let nodes = (nodesOf[face] ?? []).subtracting(counted)
                counted.formUnion(nodes)
                return (face: face, force: nodes.reduce(SIMD3<Double>.zero) { $0 + (result.nodeReactions[$1] ?? .zero) })
            }
            out.append(StressForce(part: part.name, onto: nil, newtons: places(held, \.force) { touch([$0.face], [$1.face]) }))
        }
        let least = max(0.01, forceShare * (out.flatMap(\.newtons).max() ?? 0))
        return out.compactMap { f in
            var f = f
            f.newtons.removeAll { $0 < least }
            return f.newtons.isEmpty ? nil : f
        }
    }
}

extension StressPanel {
    /// The most lines of forces shown at once.
    static let mostForces = 8

    /// "Bolt1 on Lower handle: 108.1 N at each of 2 places." The ones that carry most, and how many were left out.
    static func forceLines(_ o: StressOutcome) -> [String] {
        // One part held in one place carries what its row in the list says.
        let shown = o.forces.filter { $0.onto != nil || $0.newtons.count > 1 }
        var lines = shown.prefix(mostForces).map { f in
            let numbers = f.newtons.map { "\(StrengthWeight.number($0, digits: 1...1)) N" }
            let much: String
            if numbers.count > 1, f.newtons.last! > 0.98 * f.newtons[0] {
                much = "\(numbers[0]) at each of \(numbers.count) places"
            } else if numbers.count > 4 {
                much = "\(numbers.prefix(3).joined(separator: ", ")) and less at \(numbers.count - 3) more places"
            } else {
                much = ListFormatter.localizedString(byJoining: numbers)
            }
            return f.onto.map { "Force between \(f.part) and \($0): \(much)." } ?? "Force where \(f.part) is fixed: \(much)."
        }
        if shown.count > mostForces { lines.append("Smaller forces at \(shown.count - mostForces) more joints aren't listed.") }
        return lines
    }
}
