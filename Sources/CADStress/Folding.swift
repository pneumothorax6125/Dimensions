// Thin parts that are squeezed: a slender post folds out sideways long before its plastic is worked to its limit, and the stress says nothing of it.
// Here is how many times the load that takes: where the stress it makes has used up all of the part's stiffness against some sideways move
// (linear buckling, K φ = −λ Kσ φ).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import simd

extension StressSolver {
    /// Folding later than at this many times the load is not told, as it takes next to nothing off the margin by then. By the secant formula it takes
    /// π²/8 · margin ÷ folding: under a weight that stays on, which leaves 0.3 of the folding load, 2 % off a margin of 3.
    static let foldsNever = 600.0
    /// Later than this it only shaves a little off, and needn't be known to the last digit.
    static let foldsFar = 60.0

    /// Whether `foldingLoad` can say anything about this part: not when parts press or turn on each other.
    public static func canTellFolding(_ result: StressResult) -> Bool {
        result.asSolved.map { !$0.ties.contains { $0.contact != nil } } ?? false
    }

    /// How many times its load the solved part takes before it folds sideways. Nil when that is far off, when nothing in it is squeezed, or when parts
    /// press or turn on each other: how those joints hold a part that starts to fold is not known. `throughJoints`: then too, as if each joint went on
    /// holding just where it presses now. That is no answer, but it tells whether anything there is slim enough to ask.
    public static func foldingLoad(_ result: StressResult, throughJoints: Bool = false, stop: (() -> Bool)? = nil) throws -> Double? {
        guard let model = result.asSolved, throughJoints || canTellFolding(result) else { return nil }
        func check(_: Double) throws {
            try Task.checkCancellation()
            if stop?() == true { throw CancellationError() }
        }
        let mesh = model.mesh, u = result.displacement
        let (links, extra, _) = self.links(model)
        let free = numbered(heldDegrees(model), extra: extra)
        let (rows, cols, values) = assembled(try ElementMatrix(model, step: check), links, penalty: linkStiffness(model), free: free.index)
        let stiff = try Factored(size: free.count, rows: rows, cols: cols, values: values)
        let stressed = try ElementMatrix(mesh, step: check) { e in
            let nodes = mesh.elements[e].n.map(Int.init)
            let s = model.stressStiffness(of: e, nodes.map { mesh.nodes[$0] }, nodes.map { u[$0] })
            var k = [Double](repeating: 0, count: 900)
            for a in 0..<10 { for b in 0..<10 { for i in 0..<3 { k[(3 * a + i) * 30 + 3 * b + i] = s[a * 10 + b] } } }
            return k
        }
        let index = free.index, n = mesh.nodes.count * 3
        // A stiff object leans over with what it rests on, and its weight above that pushes it over further. Turned by θ, each node it holds goes
        // ½ θ × (θ × r) further than θ × r, and the force there works along that.
        var plates: [(at: Int, turning: simd_double3x3)] = []
        for push in model.pushes {
            guard case .stiff(_, _, let at, _) = push else { continue }
            var turning = simd_double3x3()
            for (node, f) in plates.count < result.stiffForces.count ? result.stiffForces[plates.count] : [:] {
                let r = mesh.nodes[Int(node)] - at
                for i in 0..<3 { for j in 0..<3 { turning[j][i] += (f[i] * r[j] + r[i] * f[j]) / 2 - (i == j ? simd_dot(f, r) : 0) } }
            }
            plates.append((n + 6 * plates.count + 3, turning))
        }
        /// −Kσ v.
        func softened(_ v: [Double]) -> [Double] {
            var out = [Double](repeating: 0, count: v.count)
            for i in 0..<n where index[i] >= 0 {
                let r = Int(index[i])
                for k in stressed.start[i]..<stressed.start[i + 1] {
                    let c = Int(index[Int(stressed.columns[k])])
                    if c < 0 { continue }
                    out[r] -= stressed.values[k] * v[c]
                    if c != r { out[c] -= stressed.values[k] * v[r] }
                }
            }
            for plate in plates {
                let own = (0..<3).map { Int(index[plate.at + $0]) }
                for i in 0..<3 where own[i] >= 0 { for j in 0..<3 where own[j] >= 0 { out[own[i]] -= plate.turning[j][i] * v[own[j]] } }
            }
            return out
        }
        func dot(_ a: [Double], _ b: [Double]) -> Double {
            var s = 0.0
            for i in a.indices { s += a[i] * b[i] }
            return s
        }

        // The largest 1/λ of K⁻¹ (−Kσ), by Lanczos with K as the measure: each step needs one solve with the stiffness factored once. `forces` are K times
        // `moves`. Started from an uneven push on every node, so that no way of folding is missed for being even.
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        var force = (0..<free.count).map { _ -> Double in
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return Double(seed >> 11) / Double(1 << 53) - 0.5
        }
        var move = stiff.solve(force)
        let length = dot(move, force).squareRoot()
        guard length.isFinite, length > 0 else { return nil }
        for i in move.indices { move[i] /= length; force[i] /= length }
        var moves = [move], forces = [force], diagonal: [Double] = [], beside: [Double] = []
        var best = 0.0
        for step in 1...min(60, free.count) {
            try check(0)
            var kw = softened(moves[step - 1]), w = stiff.solve(kw)
            diagonal.append(dot(w, forces[step - 1]))
            // Twice over: once leaves enough of the earlier ones behind to find the same answer again.
            for _ in 0..<2 {
                for (v, kv) in zip(moves, forces) {
                    let c = dot(w, kv)
                    for i in w.indices { w[i] -= c * v[i]; kw[i] -= c * kv[i] }
                }
            }
            let size = max(0, dot(w, kw)).squareRoot()
            let found = largest(diagonal, beside)
            let ended = size < 1e-12 * max(abs(found), 1e-300)
            let near = found < 1 / foldsFar ? 1e-3 : 1e-6
            if ended || (step >= 12 && abs(found - best) < near * abs(found)) { best = found; break }
            best = found
            // It only grows from here, and by step 8 not by much: a block that is nowhere near folding needs no closer look.
            if step >= 8, found < 0.3 / foldsNever { return nil }
            beside.append(size)
            for i in w.indices { w[i] /= size; kw[i] /= size }
            moves.append(w); forces.append(kw)
        }
        return best > 1 / foldsNever ? 1 / best : nil
    }

    /// The largest eigenvalue of the symmetric matrix with `diagonal` and, next to it, `beside`: halving the range it must lie in, counting how many lie below.
    static func largest(_ diagonal: [Double], _ beside: [Double]) -> Double {
        let n = diagonal.count
        func reach(_ i: Int) -> Double { (i > 0 ? abs(beside[i - 1]) : 0) + (i < n - 1 ? abs(beside[i]) : 0) }
        var low = diagonal.indices.map { diagonal[$0] - reach($0) }.min() ?? 0, high = diagonal.indices.map { diagonal[$0] + reach($0) }.max() ?? 0
        for _ in 0..<100 {
            let middle = (low + high) / 2
            var below = 0, d = 1.0
            for i in 0..<n {
                d = diagonal[i] - middle - (i > 0 ? beside[i - 1] * beside[i - 1] / d : 0)
                if d == 0 { d = 1e-300 }
                if d < 0 { below += 1 }
            }
            if below == n { high = middle } else { low = middle }
        }
        return high
    }
}
