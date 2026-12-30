// Bodies that only rest on each other or turn on a pin: solved with every contact pressing, then those that would have to pull are
// let go and it is solved again, until none do. And parts nothing holds because their loads cancel out, like a clamp.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import simd

extension StressSolver {
    /// The trace of hold a contact keeps the ways it is free, as a link's coefficient: squared, a million-millionth of a glued
    /// link's stiffness.
    static let slideHold = 1e-6
    /// The most times contacts are let go and the part is solved again.
    static let mostJointRounds = 14

    /// How the contacts of a solved model stand: what they pull and press with (N), and the nodes to let go next, by tie.
    struct ContactState {
        var pull = 0.0, press = 0.0
        var apart: [Set<UInt32>] = []
        /// None that had let go has moved back into the other part.
        var settled = true
        var share: Double { pull / max(press, 1e-12) }
    }

    static func contactState(_ model: StressModel, _ result: StressResult) -> ContactState {
        var state = ContactState()
        let ties = model.ties
        for (k, tie) in ties.enumerated() where tie.contact != nil && k < result.tieForces.count {
            for (node, f) in result.tieForces[k] where !tie.apart.contains(node) {
                guard let away = tie.contact!.away(at: model.mesh.nodes[Int(node)]) else { continue }
                let push = simd_dot(f, away)  // on the node, off the other face: above 0 it is pressed
                if push > 0 { state.press += push } else { state.pull -= push }
            }
        }
        let still = 1e-6 * state.press
        let moved = onAllCores(ties.count) { ties[$0].contact == nil || ties[$0].apart.isEmpty ? [:] : openings(model, ties[$0], result) }
        for (k, tie) in ties.enumerated() {
            guard let contact = tie.contact, k < result.tieForces.count else { state.apart.append([]); continue }
            var apart = tie.apart
            for (node, f) in result.tieForces[k] where !tie.apart.contains(node) {
                guard let away = contact.away(at: model.mesh.nodes[Int(node)]) else { continue }
                if simd_dot(f, away) < -still { apart.insert(node) }
            }
            // One that had let go and has since gone into the other part presses again.
            if !tie.apart.isEmpty {
                let gaps = moved[k]
                let deep = 1e-3 * result.maxDisplacement
                for node in tie.apart where (gaps[node] ?? 0) < -deep { apart.remove(node); state.settled = false }
            }
            state.apart.append(apart)
        }
        return state
    }

    /// How far each node that let go has moved off the face it was on, mm (below 0: into it).
    private static func openings(_ model: StressModel, _ tie: Tie, _ result: StressResult) -> [UInt32: Double] {
        var pressing = tie
        pressing.apart = []
        var out: [UInt32: Double] = [:]
        for link in tieLinks(model.mesh, pressing) {
            let node = UInt32(link[0].dof / 3)
            // The line it holds along, not one of the three traces.
            guard tie.apart.contains(node), link.filter({ $0.dof / 3 == Int(node) }).reduce(0, { $0 + $1.c * $1.c }) > 0.5 else { continue }
            out[node] = link.reduce(0) { $0 + $1.c * result.displacement[$1.dof / 3][$1.dof % 3] }
        }
        return out
    }

    /// How much of the loads' work goes into the trace of hold in the contacts: next to nothing in parts that stand, however far they bend and
    /// slide on each other as they do, and about all of it in one that is free to swing or slide off.
    public static func hangingByATrace(_ model: StressModel, _ result: StressResult) -> Double {
        guard result.work > 0 else { return 0 }
        let stiffness = linkStiffness(model)
        var taken = 0.0
        for tie in model.ties where tie.contact != nil {
            for (_, slid) in slides(model, tie, result) { taken += stiffness * tie.hold * tie.hold * simd_length_squared(slid) }
        }
        return taken / result.work
    }

    /// How far each node of a contact has moved against what is under it, mm.
    private static func slides(_ model: StressModel, _ tie: Tie, _ result: StressResult) -> [UInt32: SIMD3<Double>] {
        var out: [UInt32: SIMD3<Double>] = [:]
        // (A trace by its very number: the line a contact holds along may start as small when it lies all but square to an axis.)
        for link in tieLinks(model.mesh, tie) where link[0].c == tie.hold {
            out[UInt32(link[0].dof / 3), default: .zero][link[0].dof % 3] = link.reduce(0) { $0 + $1.c / tie.hold * result.displacement[$1.dof / 3][$1.dof % 3] }
        }
        return out
    }

    /// The hold a little friction gives in each contact, as a link's coefficient: next to nothing beside the parts' own stiffness, and
    /// enough to keep a part that no load drives from drifting.
    static let rubHold = 6e-5
    /// The most that hold may carry of what presses, or the part really is free to move, unless the test says otherwise.
    public static let mostRub = StressSetup.usualFriction

    /// The answer when parts are free some way that hardly any load drives them: a clip whose hooks are square, which nothing pushes off them, or a
    /// link that hangs a hair off straight. A little friction keeps such a part where it is, so it is solved with that. Nil when it takes more
    /// than `friction` (a coefficient): then it really swings or slides off. The answer says how much it takes (`needsFriction`).
    public static func solveWithFriction(_ model: StressModel, friction: Double = mostRub, progress: ((Double) -> Void)? = nil, stop: (() -> Bool)? = nil) throws
        -> StressResult? {
        var model = model
        for k in model.ties.indices where model.ties[k].contact != nil { model.ties[k].hold = rubHold }
        var result: StressResult
        do { result = try solve(model, progress: progress, stop: stop) } catch StressError.unstable { return nil }
        let needs = worstRub(model, result)
        guard needs <= friction else { return nil }
        result.needsFriction = needs
        return result
    }

    /// The friction it takes, as a coefficient, where the parts need the most of it. Each part, and each few of them that could slide off together, has
    /// to be held by the joints between it and the rest: what presses hard somewhere else doesn't help it.
    static func worstRub(_ model: StressModel, _ result: StressResult) -> Double {
        let mesh = model.mesh, stiffness = linkStiffness(model) * rubHold * rubHold
        // What is one piece: joined by elements, by glue or by a stiff object on both.
        var parent = Array(0..<(mesh.nodes.count + model.pushes.count))
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        func join(_ a: Int, _ b: Int) { let (x, y) = (root(a), root(b)); if x != y { parent[x] = y } }
        for e in mesh.elements { for k in e.n.dropFirst() { join(Int(e.n[0]), Int(k)) } }
        for tie in model.ties where tie.contact == nil { for link in tieLinks(mesh, tie) { for l in link.dropFirst() { join(link[0].dof / 3, l.dof / 3) } } }
        for (k, push) in model.pushes.enumerated() { for (node, _) in stiffTies(mesh, push) { join(mesh.nodes.count + k, Int(node)) } }

        // What rubs and presses in each joint between two pieces.
        var joints: [(a: Int, b: Int, rub: Double, press: Double)] = []
        for (k, tie) in model.ties.enumerated() where tie.contact != nil && k < result.tieForces.count {
            guard let one = faceNodes(mesh, tie.faces).first, let other = faceNodes(mesh, tie.onto).first else { continue }
            let a = root(Int(one)), b = root(Int(other))
            guard a != b else { continue }
            let rub = slides(model, tie, result).values.reduce(0) { $0 + stiffness * simd_length($1) }
            let press = result.tieForces[k].reduce(0) { sum, at in
                sum + max(0, tie.contact!.away(at: mesh.nodes[Int(at.key)]).map { simd_dot(at.value, $0) } ?? 0)
            }
            joints.append((a, b, rub, press))
        }
        let held = Set(model.holds.filter { $0.axes == .all }.flatMap { nodes(of: $0, mesh) }.map { root(Int($0)) })
        let loose = Set(joints.flatMap { [$0.a, $0.b] }).subtracting(held).sorted()
        /// The friction that keeps these pieces, taken as one, on the rest. Next to nothing beside the load is none.
        let least = 1e-4 * loadSize(model)
        func needs(_ pieces: Set<Int>) -> Double {
            var rub = 0.0, press = 0.0
            for j in joints where pieces.contains(j.a) != pieces.contains(j.b) { rub += j.rub; press += j.press }
            return rub > least ? rub / max(press, 1e-12) : 0
        }
        // Every choice of pieces while there are few; of many, each alone and each two that touch.
        guard loose.count > 10 else {
            return (1..<max(1 << loose.count, 1 + 1)).reduce(0) { worst, bits in
                max(worst, needs(Set(loose.indices.filter { bits >> $0 & 1 == 1 }.map { loose[$0] })))
            }
        }
        let pairs = joints.filter { !held.contains($0.a) && !held.contains($0.b) }.map { Set([$0.a, $0.b]) }
        return (loose.map { [$0] } + pairs).map(needs).max() ?? 0
    }

    /// The size of the loads, N, whichever way they point.
    static func loadSize(_ model: StressModel) -> Double {
        var load = 0.0
        if let nodal = try? nodalForces(model) {
            for k in model.mesh.nodes.indices { load += simd_length(SIMD3(nodal[3 * k], nodal[3 * k + 1], nodal[3 * k + 2])) }
        }
        for push in model.pushes { if case .stiff(_, let total, _, _) = push { load += simd_length(total) } }
        return load
    }

    /// `solve` round after round until no contact pulls.
    static func solveContacts(_ model: StressModel, progress: ((Double) -> Void)?,
                              _ solve: (StressModel, ((Double) -> Void)?) throws -> StressResult) throws -> StressResult {
        guard model.ties.contains(where: { $0.contact != nil }) else { return try solve(model, progress) }
        var model = model
        var best: (result: StressResult, state: ContactState)?
        // A part that carries next to nothing, as a vise's jaw when only its frame is pushed, may go on rattling: a pull that is small beside
        // the load changes nothing that is shown.
        let load = loadSize(model)
        func usable(_ s: ContactState) -> Bool { s.share <= mostPull || s.pull <= mostPull * load }
        // With a little friction only few nodes let go at a time, from the edge of a wide face inwards.
        let rounds = model.ties.contains { $0.hold == rubHold } ? 3 * mostJointRounds : mostJointRounds
        for round in 0..<rounds {
            let result: StressResult
            do {
                result = try solve(model, round == 0 ? progress : nil)
            } catch StressError.unstable where best != nil {
                break
            }
            let state = contactState(model, result)
            // Next to nothing presses: it is lifted off, and letting go of it all would only be solved for minutes to find that out.
            if state.pull > 20 * state.press { throw StressError.unstable }
            // One that can be shown before one that can't, then one that has settled, then the least pull.
            func rank(_ s: ContactState) -> Int { (usable(s) ? 2 : 0) + (s.settled ? 1 : 0) }
            if best == nil || rank(state) > rank(best!.state) || (rank(state) == rank(best!.state) && state.share < best!.state.share) {
                best = (result, state)
            }
            if state.share <= contactPull, state.settled { break }
            // Nothing more lets go or comes back: the next round would only say the same.
            if model.ties.indices.allSatisfy({ model.ties[$0].apart == state.apart[$0] }) { break }
            for k in model.ties.indices { model.ties[k].apart = state.apart[k] }
        }
        // Letting go led nowhere: nothing but a pull would hold it.
        guard let best, usable(best.state) else { throw StressError.unstable }
        return best.result
    }

    /// The fewest holds that keep a part with balanced loads from drifting: a point, a second that can only move along the line to it, and a
    /// third that can't leave their plane. They carry nothing. Throws `.notHeld` when the loads don't cancel out.
    public static func balancingHolds(_ model: StressModel) throws -> [Hold] {
        let mesh = model.mesh
        let nodal = try nodalForces(model)
        var force = SIMD3<Double>.zero, moment = SIMD3<Double>.zero, size = 0.0
        func add(_ f: SIMD3<Double>, at p: SIMD3<Double>) { force += f; moment += simd_cross(p - mesh.nodes[0], f); size += simd_length(f) }
        for (k, p) in mesh.nodes.enumerated() { add(SIMD3(nodal[3 * k], nodal[3 * k + 1], nodal[3 * k + 2]), at: p) }
        for push in model.pushes { if case .stiff(_, let total, let at, _) = push { add(total, at: at) } }
        guard size > 0 else { throw StressError.noLoad }
        var lo = SIMD3<Double>(repeating: .infinity), hi = -lo
        for p in mesh.nodes { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        guard simd_length(force) < 0.01 * size, simd_length(moment) < 0.01 * size * simd_length(hi - lo) else { throw StressError.notHeld }

        let all = mesh.nodes.indices, p = mesh.nodes
        let a = all.min { simd_distance_squared(p[$0], lo) < simd_distance_squared(p[$1], lo) }!
        let b = all.max { simd_distance_squared(p[$0], p[a]) < simd_distance_squared(p[$1], p[a]) }!
        let line = simd_normalize(p[b] - p[a])
        func off(_ k: Int) -> Double { simd_length(simd_cross(p[k] - p[a], line)) }
        let c = all.max { off($0) < off($1) }!
        let normal = simd_cross(line, p[c] - p[a])
        func axes(_ v: SIMD3<Double>) -> [Int] { (0..<3).sorted { abs(v[$0]) > abs(v[$1]) } }
        let axis: [Axes] = [.x, .y, .z], along = axes(line)[0]
        return [Hold(nodes: .nodes([UInt32(a)]), axes: .all),
                Hold(nodes: .nodes([UInt32(b)]), axes: Axes(rawValue: 7 - axis[along].rawValue)),
                Hold(nodes: .nodes([UInt32(c)]), axes: axis[axes(normal)[0]])]
    }
}
