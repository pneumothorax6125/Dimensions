// Parts that bend far: the load is put on in steps and the part followed as its shape changes. The plain solve takes every force to act on the
// part as drawn, which is wrong once an arm hangs down: the load then sits nearer the wall, and pulls along the arm instead of across it.
//
// Every element is turned with the part and bends only a little in its own turned frame (corotational), so its stiffness is the one the plain solve
// uses, walls and infill included. The plastic itself is still taken to stretch in a straight line.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import simd

extension Tet10Element {
    /// How the element is turned as a whole when its nodes move by `u`: the turning part of the stretch at its middle. Nil when it is
    /// turned inside out.
    static func turn(_ x: [SIMD3<Double>], _ u: [SIMD3<Double>]) -> simd_double3x3? {
        let grad = gradients(x, at: SIMD4(repeating: 0.25)).grad
        var f = matrix_identity_double3x3
        for a in 0..<10 { f += simd_double3x3(u[a] * grad[a].x, u[a] * grad[a].y, u[a] * grad[a].z) }
        guard f.determinant > 1e-3 else { return nil }
        // The nearest pure turn (polar decomposition, by Newton's iteration).
        for _ in 0..<30 {
            let next = 0.5 * (f + f.inverse.transpose), d = next - f
            f = next
            if simd_length(d[0]) + simd_length(d[1]) + simd_length(d[2]) < 1e-14 { break }
        }
        return f
    }

    /// The nodes' moves seen from the element's own turned frame: what really bends and stretches it.
    static func ownMoves(_ x: [SIMD3<Double>], _ u: [SIMD3<Double>], turn: simd_double3x3) -> [SIMD3<Double>] {
        let back = turn.transpose
        return (0..<10).map { back * (x[$0] - x[0] + u[$0] - u[0]) - (x[$0] - x[0]) }
    }

    /// What the stress in an element adds to its stiffness, one number for each two nodes (the same along x, y and z), 10 × 10: a pulled
    /// part resists being moved sideways, a squeezed one gives way more easily. `u`: its moves in its own frame; `d`: the elasticity matrix of all that
    /// carries in it, by how much of the element each part of that fills.
    static func stressStiffness(_ x: [SIMD3<Double>], _ u: [SIMD3<Double>], _ d: [Double]) -> [Double] {
        var k = [Double](repeating: 0, count: 100)
        for xi in gaussPoints {
            let (grad, detJ) = gradients(x, at: xi), e = strain(x, u, at: xi).voigt, w = gaussWeight * abs(detJ)
            let s = StressTensor(voigt: (0..<6).map { r in (0..<6).reduce(0) { $0 + d[r * 6 + $1] * e[$1] } }).matrix
            for a in 0..<10 {
                let t = s * grad[a]
                for b in 0..<10 { k[a * 10 + b] += w * simd_dot(t, grad[b]) }
            }
        }
        return k
    }
}

extension StressModel {
    /// How much of element `e` is plastic, by stiffness.
    func share(of e: Int) -> Double {
        guard let m = fill[e] else { return 1 }
        return (0..<4).reduce(0) { $0 + simd_reduce_add(m[$1]) }
    }

    /// What the stress in element `e` adds to its stiffness (see `Tet10Element.stressStiffness`): the plastic's, and that of the infill's upright walls,
    /// which fill what the skin leaves.
    func stressStiffness(of e: Int, _ x: [SIMD3<Double>], _ u: [SIMD3<Double>]) -> [Double] {
        let m = material(of: e), share = share(of: e)
        var d = Tet10Element.dMatrix(m).map { $0 * share }
        if fill[e] != nil, let ribs = ribs[elementMaterial.isEmpty ? 0 : elementMaterial[e]] {
            let inside = (1 - share) / (1 - ribs.core)
            for (i, r) in Tet10Element.dMatrix(m, ribs: ribs).enumerated() { d[i] += inside * r }
        }
        return Tet10Element.stressStiffness(x, u, d)
    }
}

extension StressSolver {
    /// The least step of the load, as a share of it, before following the part is given up.
    static let leastStep = 1.0 / 64
    /// The most times the bent part's stiffness is worked out, all steps together: an arm whose end goes down by 0.7 of its length takes over 60, and
    /// a rubbery part that never settles would go on for an hour.
    static let mostBendSolves = 120

    /// Whether `solveBending` can take this model: held fast and pushed on directly. Parts that press or turn on each other, a stiff object
    /// resting on the part and feet on a desk are worked out where they touch as drawn, which a large bend changes. A twist is put on as forces that keep
    /// their direction, so it would lose some of itself as the part turns.
    public static func canFollowBend(_ model: StressModel) -> Bool {
        model.desk == nil && !model.balanced && !model.ties.contains { $0.contact != nil }
            && !model.pushes.contains { push in
                switch push {
                case .stiff, .torque: true
                default: false
                }
            }
    }

    /// The model with its load put on in steps, each solved on the shape the part has by then. The loads keep their size and direction. Nil when the
    /// part can't be followed to the whole load: it folds or snaps through on the way.
    public static func solveBending(_ model: StressModel, progress: ((Double) -> Void)? = nil, stop: (() -> Bool)? = nil) throws -> StressResult? {
        guard canFollowBend(model) else { return nil }
        guard !model.holds.isEmpty else { throw StressError.notHeld }
        let mesh = model.mesh, n = mesh.nodes.count * 3, held = heldDegrees(model), penalty = linkStiffness(model)
        let (links, _, tieLinks) = self.links(model)
        let f = try nodalForces(model)
        let load = f.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard load > 0 else { throw StressError.noLoad }
        let free = numbered(held, extra: 0)
        // Each element's stiffness as drawn, which only turns with it from then on.
        let own = onAllCores(mesh.elements.count) { e in model.stiffness(of: e, mesh.elements[e].n.map { mesh.nodes[Int($0)] }) }

        /// What the bent part pushes back with, or nil when an element is turned inside out.
        func inner(_ u: [Double]) -> [Double]? {
            let made = onAllCores(mesh.elements.count) { e -> [SIMD3<Double>]? in
                let (x, ue) = places(mesh, e, u)
                guard let r = Tet10Element.turn(x, ue) else { return nil }
                let d = Tet10Element.ownMoves(x, ue, turn: r)
                return (0..<10).map { a in
                    var force = SIMD3<Double>.zero
                    for i in 0..<3 {
                        for b in 0..<10 { for j in 0..<3 { force[i] += own[e][(3 * a + i) * 30 + 3 * b + j] * d[b][j] } }
                    }
                    return r * force
                }
            }
            var out = [Double](repeating: 0, count: n)
            for (element, forces) in zip(mesh.elements, made) {
                guard let forces else { return nil }
                for (a, node) in element.n.enumerated() { for i in 0..<3 { out[Int(node) * 3 + i] += forces[a][i] } }
            }
            for link in links {
                let stretch = link.reduce(0) { $0 + $1.c * u[$1.dof] }
                for (dof, c) in link { out[dof] += penalty * c * stretch }
            }
            return out
        }
        /// How stiff the bent part is. Without the stress's own part it is always firm, which gets a step started where the first guess overshoots.
        func stiffness(_ u: [Double], stressed: Bool) throws -> Factored {
            let matrix = try ElementMatrix(mesh, step: { _ in
                try Task.checkCancellation()
                if stop?() == true { throw CancellationError() }
            }) { e in
                let (x, ue) = places(mesh, e, u), r = Tet10Element.turn(x, ue) ?? matrix_identity_double3x3
                var k = [Double](repeating: 0, count: 900)
                for a in 0..<10 {
                    for b in 0..<10 {
                        var block = simd_double3x3()
                        for i in 0..<3 { for j in 0..<3 { block[j][i] = own[e][(3 * a + i) * 30 + 3 * b + j] } }
                        block = r * block * r.transpose
                        for i in 0..<3 { for j in 0..<3 { k[(3 * a + i) * 30 + 3 * b + j] = block[j][i] } }
                    }
                }
                if stressed {
                    let s = model.stressStiffness(of: e, x, Tet10Element.ownMoves(x, ue, turn: r))
                    for a in 0..<10 { for b in 0..<10 { for i in 0..<3 { k[(3 * a + i) * 30 + 3 * b + i] += s[a * 10 + b] } } }
                }
                return k
            }
            let (rows, cols, values) = assembled(matrix, links, penalty: penalty, free: free.index)
            return try Factored(size: free.count, rows: rows, cols: cols, values: values)
        }
        var solves = 0
        /// The part under `share` of the load, from the shape `u` it has under a little less.
        func settled(_ u: [Double], at share: Double) throws -> [Double]? {
            var u = u, last = Double.infinity, worse = 0
            for _ in 0..<25 where solves < mostBendSolves {
                solves += 1
                guard let back = inner(u) else { return nil }
                var rest = [Double](repeating: 0, count: free.count), size = 0.0
                for i in 0..<n where free.index[i] >= 0 { let r = share * f[i] - back[i]; rest[Int(free.index[i])] = r; size += r * r }
                size = size.squareRoot()
                if size < 1e-5 * load { return u }
                guard size.isFinite else { return nil }
                worse = size > last ? worse + 1 : 0
                if worse > 3 { return nil }
                last = size
                let factor: Factored
                do { factor = try stiffness(u, stressed: true) } catch StressError.unstable { factor = try stiffness(u, stressed: false) }
                let move = factor.solve(rest)
                for i in 0..<n where free.index[i] >= 0 { u[i] += move[Int(free.index[i])] }
            }
            return nil
        }

        var u = [Double](repeating: 0, count: n), done = 0.0, step = 0.25
        while done < 1 {
            let next = min(1, done + step)
            let found: [Double]?
            do { found = try settled(u, at: next) } catch StressError.unstable { found = nil }
            guard let found else {
                step /= 2
                if step < leastStep || solves >= mostBendSolves { return nil }
                continue
            }
            // On the far side of folding there is a balance too, but one the part doesn't stay in.
            u = found; done = next
            progress?(done)
        }
        do { _ = try stiffness(u, stressed: true) } catch StressError.unstable { return nil }
        guard let back = inner(u) else { return nil }
        let result = answer(model, moves: u, inner: back, loads: f, links: links, tieLinks: tieLinks, held: held)
        return withStress(model, result, bent: true)
    }

    /// Element `e`'s nodes as drawn, and how far they have moved.
    private static func places(_ mesh: TetMesh, _ e: Int, _ u: [Double]) -> (x: [SIMD3<Double>], u: [SIMD3<Double>]) {
        let nodes = mesh.elements[e].n.map(Int.init)
        return (nodes.map { mesh.nodes[$0] }, nodes.map { SIMD3(u[3 * $0], u[3 * $0 + 1], u[3 * $0 + 2]) })
    }
}
