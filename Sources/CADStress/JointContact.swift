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
            for (node, f) in result.tieForces[k] {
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
        let trace = linkStiffness(model) * slideHold * slideHold
        var taken = 0.0
        for tie in model.ties where tie.contact != nil {
            // (A trace by its very number: the line a contact holds along may start as small when it lies all but square to an axis.)
            for link in tieLinks(model.mesh, tie) where link[0].c == slideHold {
                let slid = link.reduce(0) { $0 + $1.c / slideHold * result.displacement[$1.dof / 3][$1.dof % 3] }
                taken += trace * slid * slid
            }
        }
        return taken / result.work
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
        for round in 0..<mostJointRounds {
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
