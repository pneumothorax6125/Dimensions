// A part standing on a desk: the desk pushes up on its feet and never pulls down. First whether it stands at all (the load may
// tip it over or lift it off), then which of its feet's nodes really press: solved with all of them down, those that would have
// to be pulled down are let go and it is solved again, until none are.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import simd

extension StressModel {
    /// What keeps the part, standing on its held nodes, from staying there: `.liftsOff` or `.tipsOver`; nil when it stands.
    /// All the desk can answer with is a push up somewhere inside the outline of the feet. Bodies that are not joined stand each
    /// on their own feet.
    public func deskTrouble(down: SIMD3<Double>) throws -> StressError? {
        guard !holds.isEmpty else { return .notHeld }
        let all = try footings(down: down)
        if all.contains(where: \.lifts) { return .liftsOff }
        return all.contains { $0.room < -0.01 } ? .tipsOver : nil
    }

    /// How one joined group of bodies stands on the desk.
    public struct Footing: Sendable {
        /// Pulled up as hard as it is pressed down, or harder.
        public var lifts: Bool
        /// mm from where the desk must push for balance to the edge of the feet's outline; below 0: outside it.
        public var room: Double
        /// mm, the outline the way it is narrowest.
        public var width: Double
    }

    /// Every group of joined bodies that carries a load, and how it stands.
    public func footings(down: SIMD3<Double>) throws -> [Footing] {
        let up = -simd_normalize(down), n = mesh.nodes.count
        // Nodes joined by elements, by glue or by a stiff weight resting on both belong together.
        let (links, extra, _) = StressSolver.links(self)
        var parent = Array(0..<(n + extra / 6))
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        func join(_ a: Int, _ b: Int) { let (x, y) = (root(a), root(b)); if x != y { parent[x] = y } }
        func owner(_ dof: Int) -> Int { dof < 3 * n ? dof / 3 : n + (dof - 3 * n) / 6 }
        for e in mesh.elements { for k in e.n.dropFirst() { join(Int(e.n[0]), Int(k)) } }
        for link in links { for l in link.dropFirst() { join(owner(link[0].dof), owner(l.dof)) } }

        var force: [Int: SIMD3<Double>] = [:], moment: [Int: SIMD3<Double>] = [:]  // of the loads, about the origin
        func add(_ f: SIMD3<Double>, at p: SIMD3<Double>, to group: Int) {
            force[group, default: .zero] += f; moment[group, default: .zero] += simd_cross(p, f)
        }
        let nodal = try StressSolver.nodalForces(self)
        for (k, p) in mesh.nodes.enumerated() {
            let f = SIMD3(nodal[3 * k], nodal[3 * k + 1], nodal[3 * k + 2])
            if f != .zero { add(f, at: p, to: root(k)) }
        }
        var plate = n
        for push in pushes { if case .stiff(_, let total, let at, _) = push { add(total, at: at, to: root(plate)); plate += 1 } }
        var feet: [Int: [SIMD3<Double>]] = [:]
        for k in Set(holds.flatMap { StressSolver.nodes(of: $0, mesh) }) { feet[root(Int(k)), default: []].append(mesh.nodes[Int(k)]) }

        let x = simd_normalize(simd_cross(up, abs(up.x) < 0.9 ? SIMD3(1, 0, 0) : SIMD3(0, 1, 0))), y = simd_cross(up, x)
        return force.compactMap { group, f in
            guard simd_length(f) > 1e-12, let stood = feet[group], let foot = stood.first else { return nil }
            let press = -simd_dot(f, up)
            guard press > 1e-9 * simd_length(f) else { return Footing(lifts: true, room: 0, width: 1) }
            // Where the desk must push for balance: with the loads' moment about a point of the desk, the spot is (up × −M) / push.
            let spot = foot + simd_cross(up, simd_cross(foot, f) - (moment[group] ?? .zero)) / press
            let outline = Self.outline(stood.map { SIMD2(simd_dot($0 - spot, x), simd_dot($0 - spot, y)) })
            guard outline.count > 2 else {
                // Standing on an edge or a point: no room at all, and past it when it isn't right over it.
                let a = outline[0], d = (outline.last ?? a) - a, l = simd_length_squared(d)
                let t = l > 0 ? min(max(-simd_dot(a, d) / l, 0), 1) : 0
                return Footing(lifts: false, room: -simd_length(a + t * d), width: 1)
            }
            var room = Double.infinity, width = Double.infinity
            for (a, b) in zip(outline, outline.dropFirst() + outline.prefix(1)) {
                let d = simd_normalize(b - a), inward = SIMD2(-d.y, d.x)  // the outline runs anticlockwise
                room = min(room, simd_dot(-a, inward))
                width = min(width, outline.map { simd_dot($0 - a, inward) }.max() ?? 0)
            }
            return Footing(lifts: false, room: room, width: max(width, 1e-6))
        }
    }

    /// The outline round points (their convex hull), anticlockwise.
    static func outline(_ points: [SIMD2<Double>]) -> [SIMD2<Double>] {
        let p = points.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
        func half(_ p: [SIMD2<Double>]) -> [SIMD2<Double>] {
            var h: [SIMD2<Double>] = []
            for q in p {
                while h.count > 1 {
                    let a = h[h.count - 2], b = h[h.count - 1]
                    if (b.x - a.x) * (q.y - a.y) - (b.y - a.y) * (q.x - a.x) > 1e-6 { break }
                    h.removeLast()
                }
                if h.last.map({ simd_distance($0, q) > 1e-6 }) ?? true { h.append(q) }
            }
            return h
        }
        let under = half(p), over = half(p.reversed())
        guard under.count > 1, over.count > 1 else { return Array(p.prefix(1)) }
        return under.count == 2 && over.count == 2 ? under : Array(under.dropLast() + over.dropLast())
    }
}

extension StressSolver {
    /// The most times the feet are let go and the part solved again.
    static let mostContactRounds = 10
    /// The desk may still pull with this share of the load when it stops: less changes nothing that is shown.
    static let contactPull = 0.02
    /// More pull than this left when letting go leads nowhere: the answer would lean on a desk that pulls, and is not given.
    static let mostPull = 0.1
    /// A sideways load under this share of the whole is let pass; more, and friction holds the feet.
    static let sideways = 0.02

    /// The part standing on its held nodes (`StressModel.desk`). A load straight down lets the feet slide, as smooth plastic on a
    /// desk nearly does (that bends the part more, the careful side); a load that also pushes sideways is held by friction.
    static func solveStanding(_ model: StressModel, down: SIMD3<Double>, progress: ((Double) -> Void)?, stop: (() -> Bool)?) throws
        -> StressResult {
        if let trouble = try model.deskTrouble(down: down) { throw trouble }
        let up = -simd_normalize(down), mesh = model.mesh
        let vertical = abs(up.x) > 0.5 ? 0 : abs(up.y) > 0.5 ? 1 : 2
        let axis: [Axes] = [.x, .y, .z], flat = (0..<3).filter { $0 != vertical }
        let feet = model.holds.map { Set(nodes(of: $0, mesh)) }
        var pressing = feet

        // What a sideways push leaves: with more than a little of it, friction holds the feet where they press.
        var force = SIMD3<Double>.zero
        let nodal = try nodalForces(model)
        for (i, f) in nodal.enumerated() { force[i % 3] += f }
        for push in model.pushes { if case .stiff(_, let total, _, _) = push { force += total } }
        var grips = simd_length(force - simd_dot(force, up) * up) > sideways * simd_length(force)

        // Sliding feet still need to be kept from drifting and turning as a whole: one node held both ways, one far from it
        // held across the line between them. With no sideways load they carry nothing.
        let all = feet.reduce(into: Set<UInt32>()) { $0.formUnion($1) }.sorted()
        let middle = all.reduce(SIMD3<Double>.zero) { $0 + mesh.nodes[Int($1)] } / Double(max(all.count, 1))
        func at(_ k: UInt32) -> SIMD3<Double> { mesh.nodes[Int(k)] }
        guard let one = all.min(by: { simd_distance(at($0), middle) < simd_distance(at($1), middle) }),
              let two = all.max(by: { simd_distance(at($0), at(one)) < simd_distance(at($1), at(one)) }) else { throw StressError.notHeld }
        let line = at(two) - at(one)
        let across = abs(line[flat[0]]) > abs(line[flat[1]]) ? flat[1] : flat[0]
        let keep = [Hold(nodes: .nodes([one]), axes: [axis[flat[0]], axis[flat[1]]]), Hold(nodes: .nodes([two]), axes: axis[across])]

        var best: (result: StressResult, share: Double, settled: Bool, deskShare: Double)?
        // Parts that rest on each other or turn on a pin settle in the same rounds as the feet.
        var model = model
        let jointed = model.ties.contains { $0.contact != nil }
        let matrix = try ElementMatrix(model) {
            progress?(0.5 * $0)
            try Task.checkCancellation()
            if stop?() == true { throw CancellationError() }
        }
        rounds: for round in 0..<(jointed ? mostContactRounds + mostJointRounds : mostContactRounds) {
            var standing = model
            standing.desk = nil
            standing.holds = pressing.map { Hold(nodes: .nodes($0.sorted()), axes: grips ? .all : axis[vertical]) } + (grips ? [] : keep)
            var result: StressResult
            do {
                result = try solveOnce(standing, matrix, progress: round == 0 ? progress : nil, stop: stop)
            } catch StressError.unstable {
                if best != nil { break rounds }  // let go of too much: the best answer so far, if it is good enough
                guard !grips else { throw StressError.unstable }
                grips = true  // bodies that stand apart, each free to slide on its own
                continue
            }
            result.holdReactions = Array(result.holdReactions.prefix(feet.count))
            result.holdMoments = Array(result.holdMoments.prefix(feet.count))
            let press = simd_dot(result.reaction, up)
            let pull = pressing.joined().reduce(0) { $0 + max(0, -simd_dot(result.nodeReactions[$1] ?? .zero, up)) }
            // Let go, and gone into the desk: those must press again.
            let deep = 0.02 * result.maxDisplacement
            let sunk = zip(feet, pressing).map { nodes, down in
                nodes.subtracting(down).filter { simd_dot(result.displacement[Int($0)], up) < -deep }
            }
            let joints = jointed ? contactState(model, result) : ContactState()
            let settled = sunk.allSatisfy(\.isEmpty) && joints.settled
            // The least pull, and one whose feet stay out of the desk before one whose feet don't.
            let deskShare = pull / max(press, 1e-12), share = max(deskShare, joints.share)
            if best == nil || (settled && !best!.settled) || (settled == best!.settled && share < best!.share) { best = (result, share, settled, deskShare) }
            if share <= contactPull, settled { break }
            if jointed { for k in model.ties.indices { model.ties[k].apart = joints.apart[k] } }
            for h in feet.indices {
                pressing[h] = pressing[h].filter { simd_dot(result.nodeReactions[$0] ?? .zero, up) > -1e-6 * press }.union(sunk[h])
            }
        }
        guard let best else { throw StressError.unstable }
        guard best.deskShare <= mostPull else { throw StressError.barelyStands }
        return withStress(model, best.result)
    }
}
