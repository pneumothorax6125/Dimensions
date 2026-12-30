// Linear elastic statics on 10-node tetrahedra: assemble, take out the held degrees of freedom, solve with Accelerate's
// sparse Cholesky, and work out the stress.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Accelerate
import CADCore
import Dispatch
import simd

public enum StressSolver {
    /// `stop`: asked now and then, besides the task's own cancellation, for a solve run on a thread of its own.
    public static func solve(_ model: StressModel, progress: ((Double) -> Void)? = nil, stop: (() -> Bool)? = nil) throws
        -> StressResult {
        func checkCancellation() throws {
            try Task.checkCancellation()
            if stop?() == true { throw CancellationError() }
        }
        if let down = model.desk { return try solveStanding(model, down: down, progress: progress, stop: stop) }
        if model.balanced {
            var model = model
            model.balanced = false
            model.holds = try balancingHolds(model)
            var result = try solve(model, progress: progress, stop: stop)
            result.holdReactions = []; result.holdMoments = []
            return result
        }
        let matrix = try ElementMatrix(model) { progress?(0.5 * $0); try checkCancellation() }
        return withStress(model, try solveContacts(model, progress: progress) { try solveOnce($0, matrix, progress: $1, stop: stop) })
    }

    /// `work` for 0 ..< `count` on all cores, the answers in order.
    static func onAllCores<T: Sendable>(_ count: Int, _ work: @Sendable (Int) -> T) -> [T] {
        var out = [T?](repeating: nil, count: count)
        out.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let made = buffer
            DispatchQueue.concurrentPerform(iterations: count) { made[$0] = work($0) }
        }
        return out.map { $0! }
    }

    /// `result` with the stress its displacements make. `bent`: the part has moved far (see `solveBending`), and each element's stress is what its own bend
    /// makes in its own turned frame, so that the print layers still lie in it as drawn.
    static func withStress(_ model: StressModel, _ result: StressResult, bent: Bool = false) -> StressResult {
        let mesh = model.mesh, u = result.displacement
        var stressSum = [StressTensor](repeating: .zero, count: mesh.nodes.count)
        var shared = [Double](repeating: 0, count: mesh.nodes.count)
        var gauss: [Double] = []
        gauss.reserveCapacity(mesh.elements.count * 4)
        let chunk = 256
        let made = onAllCores((mesh.elements.count + chunk - 1) / chunk) { block in
            (block * chunk..<min((block + 1) * chunk, mesh.elements.count)).map { e -> (nodes: [StressTensor], gauss: [Double]) in
                let element = mesh.elements[e], material = model.material(of: e)
                let x = element.n.map { mesh.nodes[Int($0)] }
                var ue = element.n.map { u[Int($0)] }
                if bent, let turn = Tet10Element.turn(x, ue) { ue = Tet10Element.ownMoves(x, ue, turn: turn) }
                return (Tet10Element.nodeCoordinates.map { Tet10Element.stress(x, ue, at: $0, material) },
                        Tet10Element.gaussPoints.map { Tet10Element.stress(x, ue, at: $0, material).vonMises })
            }
        }
        for (element, own) in zip(mesh.elements, made.joined()) {
            for (a, s) in own.nodes.enumerated() {
                stressSum[Int(element.n[a])] = stressSum[Int(element.n[a])] + s
                shared[Int(element.n[a])] += 1
            }
            gauss += own.gauss
        }
        var out = result
        out.nodeStress = zip(stressSum, shared).map { $1 > 0 ? $0 * (1 / $1) : $0 }
        out.gaussVonMises = gauss
        out.maxVonMises = out.nodeStress.map(\.vonMises).max() ?? 0
        return out
    }

    /// The model solved as it stands: every contact pressing but where it has let go. Without the stress, which only the last answer needs
    /// (see `withStress`). `matrix`: the elements' stiffness, the same however the contacts and holds are.
    static func solveOnce(_ model: StressModel, _ matrix: ElementMatrix, progress: ((Double) -> Void)? = nil, stop: (() -> Bool)? = nil) throws
        -> StressResult {
        func checkCancellation() throws {
            try Task.checkCancellation()
            if stop?() == true { throw CancellationError() }
        }
        let mesh = model.mesh
        let n = mesh.nodes.count * 3
        guard !model.holds.isEmpty else { throw StressError.notHeld }
        guard !model.pushes.isEmpty else { throw StressError.noLoad }
        let held = heldDegrees(model)
        let (links, extra, tieLinks) = self.links(model)
        let total = n + extra
        var f = try nodalForces(model)
        f += [Double](repeating: 0, count: extra)
        // A stiff push's force acts on its plate, at the point its translation is measured from: no turning moment.
        var plate = n
        for push in model.pushes { if case .stiff(_, let force, _, _) = push { for k in 0..<3 { f[plate + k] = force[k] }; plate += 6 } }
        let penalty = linkStiffness(model)
        try checkCancellation()

        let (free, m) = numbered(held, extra: extra)
        guard m > 0 else { throw StressError.notHeld }
        let (rows, cols, values) = assembled(matrix, links, penalty: penalty, free: free)
        try checkCancellation()
        progress?(0.6)

        var rhs = [Double](repeating: 0, count: m)
        for i in 0..<total where free[i] >= 0 { rhs[Int(free[i])] = f[i] }
        let solution = try Factored(size: m, rows: rows, cols: cols, values: values).solve(rhs)
        progress?(0.9)

        var all = [Double](repeating: 0, count: total)
        for i in 0..<total where free[i] >= 0 { all[i] = solution[Int(free[i])] }
        guard all.allSatisfy(\.isFinite) else { throw StressError.unstable }

        // What the stiffness (and any link through a held node) needs at a held degree of freedom.
        var inner = [Double](repeating: 0, count: n)
        for (e, element) in mesh.elements.enumerated()
        where element.n.contains(where: { held[Int($0) * 3] || held[Int($0) * 3 + 1] || held[Int($0) * 3 + 2] }) {
            let k = model.stiffness(of: e, element.n.map { mesh.nodes[Int($0)] })
            let flat = element.n.flatMap { [all[Int($0) * 3], all[Int($0) * 3 + 1], all[Int($0) * 3 + 2]] }
            for r in 0..<30 {
                var s = 0.0
                for c in 0..<30 { s += k[r * 30 + c] * flat[c] }
                inner[Int(element.n[r / 3]) * 3 + r % 3] += s
            }
        }
        for link in links where link.contains(where: { $0.dof < n && held[$0.dof] }) {
            let stretch = link.reduce(0) { $0 + $1.c * all[$1.dof] }
            for (i, c) in link where i < n && held[i] { inner[i] += penalty * c * stretch }
        }
        progress?(1)
        return answer(model, moves: all, inner: inner, loads: f, links: links, tieLinks: tieLinks, held: held)
    }

    /// Free degrees of freedom are numbered 0…; held ones are −1. A stiff push's plate (`extra`, past the nodes) is never held.
    static func numbered(_ held: [Bool], extra: Int) -> (index: [Int32], count: Int) {
        var free = [Int32](repeating: -1, count: held.count + extra)
        var count: Int32 = 0
        for i in free.indices where i >= held.count || !held[i] { free[i] = count; count += 1 }
        return (free, Int(count))
    }

    /// The free part of the elements' stiffness with the links' put in: the lower triangle, sorted and summed.
    static func assembled(_ matrix: ElementMatrix, _ links: [Link], penalty: Double, free: [Int32]) -> (rows: [Int32], cols: [Int32], values: [Double]) {
        let n = matrix.start.count - 1
        // What the links add to the lower triangle, as (row, column) keys to be summed.
        var entries: [(key: UInt64, value: Double)] = []
        entries.reserveCapacity(links.reduce(0) { $0 + $1.count * $1.count })
        // Each link Σ c·u = 0 adds the stiff spring penalty · c cᵀ, which keeps the matrix symmetric positive definite.
        for link in links {
            for (i, ci) in link {
                let gr = free[i]
                if gr < 0 { continue }
                for (j, cj) in link {
                    let gc = free[j]
                    if gc < 0 || gc > gr { continue }
                    entries.append((UInt64(gr) << 32 | UInt64(gc), penalty * ci * cj))
                }
            }
        }
        entries.sort { $0.key < $1.key }
        // The elements' free part with the links' put in between. Leaving out the held degrees of freedom keeps the rest in order.
        var rows: [Int32] = [], cols: [Int32] = [], values: [Double] = []
        let size = matrix.values.count + entries.count / 2
        rows.reserveCapacity(size); cols.reserveCapacity(size); values.reserveCapacity(size)
        var lastKey = UInt64.max
        func add(_ key: UInt64, _ value: Double) {
            if key == lastKey { values[values.count - 1] += value; return }
            rows.append(Int32(key >> 32)); cols.append(Int32(key & 0xFFFF_FFFF)); values.append(value)
            lastKey = key
        }
        var next = 0
        for i in 0..<n where free[i] >= 0 {
            for k in matrix.start[i]..<matrix.start[i + 1] {
                let column = free[Int(matrix.columns[k])]
                if column < 0 { continue }
                let key = UInt64(free[i]) << 32 | UInt64(column)
                while next < entries.count, entries[next].key < key { add(entries[next].key, entries[next].value); next += 1 }
                add(key, matrix.values[k])
            }
        }
        for entry in entries[next...] { add(entry.key, entry.value) }
        return (rows, cols, values)
    }

    /// The answer from how far every degree of freedom moves (`all`), without the stress. `inner`: what the part itself pushes back with at the held ones.
    static func answer(_ model: StressModel, moves all: [Double], inner: [Double], loads f: [Double], links: [Link], tieLinks: [Range<Int>], held: [Bool])
        -> StressResult {
        let mesh = model.mesh, n = mesh.nodes.count * 3, total = all.count, penalty = linkStiffness(model)
        let u = (0..<mesh.nodes.count).map { SIMD3(all[$0 * 3], all[$0 * 3 + 1], all[$0 * 3 + 2]) }
        // Reactions: what the holds push with, the force needed at a held degree of freedom beyond the load there. In balance they cancel the loads.
        var reaction = SIMD3<Double>.zero, applied = SIMD3<Double>.zero
        for i in 0..<total { applied[i % 3] += i < n || (i - n) % 6 < 3 ? f[i] : 0 }
        for i in 0..<n where held[i] { reaction[i % 3] += inner[i] - f[i] }
        // Each held degree of freedom counts for the first hold that names it.
        var holdReactions = [SIMD3<Double>](repeating: .zero, count: model.holds.count)
        var holdMoments = [SIMD3<Double>](repeating: .zero, count: model.holds.count)
        var counted = [Bool](repeating: false, count: n)
        var nodeReactions: [UInt32: SIMD3<Double>] = [:]
        for (h, hold) in model.holds.enumerated() {
            for node in nodes(of: hold, mesh) {
                var r = SIMD3<Double>.zero
                for a in 0..<3 where hold.axes.contains(a == 0 ? .x : a == 1 ? .y : .z) {
                    let i = Int(node) * 3 + a
                    if counted[i] { continue }
                    counted[i] = true
                    r[a] = inner[i] - f[i]
                }
                holdReactions[h] += r
                holdMoments[h] += simd_cross(mesh.nodes[Int(node)], r)
                nodeReactions[node, default: .zero] += r
            }
        }
        // What each joint pulls its nodes with: the springs' own force. (The stress there is no measure of it: with infill it is
        // the plastic's own, and only a part of the face is plastic.)
        func pulls(_ range: some Sequence<Int>) -> [UInt32: SIMD3<Double>] {
            var forces: [UInt32: SIMD3<Double>] = [:]
            for link in range.lazy.map({ links[$0] }) {
                let stretch = link.reduce(0) { $0 + $1.c * all[$1.dof] }, node = link[0].dof / 3
                for (dof, c) in link where dof / 3 == node { forces[UInt32(node), default: .zero][dof % 3] -= penalty * c * stretch }
            }
            return forces
        }
        let tieForces = tieLinks.map { pulls($0) }
        // The stiff objects' links come before the ties', each naming its own plate.
        let stiff = Dictionary(grouping: 0..<(tieLinks.first?.lowerBound ?? links.count)) { k in
            links[k].first { $0.dof >= n }.map { ($0.dof - n) / 6 } ?? 0
        }
        var result = StressResult(displacement: u, nodeStress: [], gaussVonMises: [], reaction: reaction,
                                  holdReactions: holdReactions, holdMoments: holdMoments, applied: applied,
                                  maxDisplacement: u.map(simd_length).max() ?? 0, maxVonMises: 0)
        result.nodeReactions = nodeReactions
        result.tieForces = tieForces
        result.stiffForces = (0..<(total - n) / 6).map { pulls(stiff[$0] ?? []) }
        result.work = zip(f, all).reduce(0) { $0 + $1.0 * $1.1 }
        result.asSolved = model
        return result
    }

    /// A constraint Σ c·u = 0 over degrees of freedom: node × 3 + axis, or past the nodes, a stiff push's plate.
    public typealias Link = [(dof: Int, c: Double)]

    /// The links the ties and the stiff pushes make, and how many degrees of freedom the plates add (6 each: how far the
    /// plate moves, then how far it turns, about the push's point). `ties`: which of the links each tie made; the first
    /// degree of freedom of each is the tied node's.
    static func links(_ model: StressModel) -> (links: [Link], extra: Int, ties: [Range<Int>]) {
        let mesh = model.mesh
        var links: [Link] = []
        var plate = mesh.nodes.count * 3
        for push in model.pushes {
            guard case .stiff(_, _, let at, _) = push else { continue }
            for (node, directions) in stiffTies(mesh, push) {
                // u = t + θ × r, so u − t − θ × r = u − t + [r]× θ = 0; along v: v·u − v·t + vᵀ[r]× θ = 0.
                let r = mesh.nodes[Int(node)] - at
                let cross: [[Double]] = [[0, -r.z, r.y], [r.z, 0, -r.x], [-r.y, r.x, 0]]
                for v in directions {
                    var link: Link = []
                    for a in 0..<3 where v[a] != 0 { link.append((Int(node) * 3 + a, v[a])); link.append((plate + a, -v[a])) }
                    for b in 0..<3 {
                        let c = (0..<3).reduce(0) { $0 + v[$1] * cross[$1][b] }
                        if abs(c) > 1e-15 { link.append((plate + 3 + b, c)) }
                    }
                    links.append(link)
                }
            }
            plate += 6
        }
        var ranges: [Range<Int>] = []
        for made in onAllCores(model.ties.count, { tieLinks(mesh, model.ties[$0]) }) {
            let from = links.count
            links += made
            ranges.append(from..<links.count)
        }
        return (links, plate - mesh.nodes.count * 3, ranges)
    }

    /// How far past the border of a face a node may lie and still press on it, mm: what two meshes of one curve differ by.
    static let pastBorder = 0.05
    /// An edge by its two nodes, whichever comes first.
    static func edgeKey(_ a: UInt32, _ b: UInt32) -> UInt64 { UInt64(min(a, b)) << 32 | UInt64(max(a, b)) }

    /// Each node of the tie's faces moves with the point under it on `onto` (that 6-node triangle's quadratic shape there);
    /// a node further than the tie's gap from `onto` is not glued (the faces overlap only in part), and one beside `onto` doesn't press on it.
    static func tieLinks(_ mesh: TetMesh, _ tie: Tie) -> [Link] {
        let wanted = Set(tie.onto)
        let tris = mesh.boundary.filter { wanted.contains($0.face) }
        guard !tris.isEmpty else { return [] }
        // The triangles in a grid of cells about the size of the largest, to look only at those nearby.
        var cell = 0.0
        for t in tris {
            let (a, b, c) = (mesh.nodes[Int(t.n[0])], mesh.nodes[Int(t.n[1])], mesh.nodes[Int(t.n[2])])
            cell = max(cell, simd_distance(a, b), simd_distance(b, c), simd_distance(c, a))
        }
        cell = max(cell, tie.gap * 2, 1e-6)
        func key(_ p: SIMD3<Double>) -> SIMD3<Int> { SIMD3(Int((p.x / cell).rounded(.down)), Int((p.y / cell).rounded(.down)), Int((p.z / cell).rounded(.down))) }
        var grid: [SIMD3<Int>: [Int]] = [:]
        for (i, t) in tris.enumerated() {
            let corners = (0..<3).map { mesh.nodes[Int(t.n[$0])] }
            let lo = key(corners.reduce(corners[0], simd_min)), hi = key(corners.reduce(corners[0], simd_max))
            for x in lo.x...hi.x { for y in lo.y...hi.y { for z in lo.z...hi.z { grid[SIMD3(x, y, z), default: []].append(i) } } }
        }
        // The border of the faces under a contact, by its nodes: which way each piece of it looks out over nothing.
        var outward: [UInt64: SIMD3<Double>] = [:]
        if tie.contact != nil {
            for t in tris {
                let middle = (0..<3).reduce(SIMD3<Double>.zero) { $0 + mesh.nodes[Int(t.n[$1])] } / 3
                for k in 0..<3 {
                    let i = t.n[k], j = t.n[(k + 1) % 3], key = edgeKey(i, j), a = mesh.nodes[Int(i)], d = mesh.nodes[Int(j)] - a
                    guard simd_length_squared(d) > 1e-18 else { continue }
                    if outward.updateValue(.zero, forKey: key) != nil { continue }  // a second triangle: no border
                    let out = (a - middle) - simd_dot(a - middle, d) / simd_length_squared(d) * d
                    outward[key] = simd_length(out) > 1e-12 ? simd_normalize(out) : .zero
                }
            }
        }
        var atNode: [UInt32: [SIMD3<Double>]] = [:]
        for (key, out) in outward where out != .zero { atNode[UInt32(key >> 32), default: []].append(out); atNode[UInt32(key & 0xffff_ffff), default: []].append(out) }
        /// The pieces of border the place `l` of a triangle lies on: none inside the face.
        func border(_ t: BoundaryTriangle, _ l: SIMD3<Double>) -> [SIMD3<Double>] {
            if let k = (0..<3).first(where: { l[$0] > 1 - 1e-6 }) { return atNode[t.n[k]] ?? [] }
            return (0..<3).filter { l[$0] < 1e-6 }.compactMap { outward[edgeKey(t.n[($0 + 1) % 3], t.n[($0 + 2) % 3])] }.filter { $0 != .zero }
        }
        var links: [Link] = []
        for node in faceNodes(mesh, tie.faces) {
            let p = mesh.nodes[Int(node)]
            let k = key(p)
            var best: (d: Double, t: Int, l: SIMD3<Double>)?
            for x in k.x - 1...k.x + 1 { for y in k.y - 1...k.y + 1 { for z in k.z - 1...k.z + 1 {
                for i in grid[SIMD3(x, y, z)] ?? [] {
                    let t = tris[i]
                    let (a, b, c) = (mesh.nodes[Int(t.n[0])], mesh.nodes[Int(t.n[1])], mesh.nodes[Int(t.n[2])])
                    let l = closest(p, a, b, c)
                    let d = simd_distance(p, l.x * a + l.y * b + l.z * c)
                    if best == nil || d < best!.d { best = (d, i, l) }
                }
            } } }
            guard let best, best.d <= tie.gap else { continue }
            let l = best.l, t = tris[best.t]
            let shape = [l.x * (2 * l.x - 1), l.y * (2 * l.y - 1), l.z * (2 * l.z - 1), 4 * l.x * l.y, 4 * l.y * l.z, 4 * l.z * l.x]
            // The node stands off the face by the clearance between them, so where the face tilts it is carried round with it: without that a
            // nut and its bolt, tied as if they touched, were forced against each other by the tilt of what they are in.
            let x = t.n.map { mesh.nodes[Int($0)] }
            let off = p - zip(shape, x).reduce(SIMD3<Double>.zero) { $0 + $1.0 * $1.1 }
            var lean: (slope: [SIMD3<Double>], normal: SIMD3<Double>, height: Double)?
            if simd_length(off) > 1e-6 {
                let along1 = [1 - 4 * l.x, 4 * l.y - 1, 0, 4 * (l.x - l.y), 4 * l.z, -4 * l.z]
                let along2 = [1 - 4 * l.x, 0, 4 * l.z - 1, -4 * l.y, 4 * l.y, 4 * (l.x - l.z)]
                let g1 = zip(along1, x).reduce(SIMD3<Double>.zero) { $0 + $1.0 * $1.1 }, g2 = zip(along2, x).reduce(SIMD3<Double>.zero) { $0 + $1.0 * $1.1 }
                let across = simd_cross(g1, g2), size = simd_length_squared(across)
                if size > 1e-18 {
                    let d1 = simd_cross(g2, across) / size, d2 = simd_cross(across, g1) / size, normal = simd_normalize(across)
                    lean = ((0..<6).map { along1[$0] * d1 + along2[$0] * d2 }, normal, simd_dot(off, normal))
                }
            }
            // Beside the face, not in front of it: nothing there to press on. (Only past its border: on a round face the mesh's flat sides lean
            // a little, and a node in front of the seam between two of them stands off both.)
            if let away = tie.contact?.away(at: p) {
                let beside = off - simd_dot(off, away) * away
                if simd_length(beside) > pastBorder, border(t, l).contains(where: { simd_dot(beside, $0) > pastBorder }) { continue }
            }
            /// How far the point the node stands off moves along `way`, by the triangle's nodes.
            func carried(_ way: SIMD3<Double>) -> Link {
                var out: Link = []
                for j in 0..<6 {
                    var c = shape[j] * way
                    if let lean { c += simd_dot(off, lean.slope[j]) * way - lean.height * simd_dot(lean.slope[j], way) * lean.normal }
                    for b in 0..<3 where abs(c[b]) > 1e-12 { out.append((Int(t.n[j]) * 3 + b, c[b])) }
                }
                return out
            }
            // A contact holds along one line only; a trace of hold every way keeps a part that is free there from being
            // impossible to solve (it then moves absurdly far, which is noticed).
            for a in 0..<3 {
                let c = tie.contact == nil ? 1 : tie.hold
                var way = SIMD3<Double>.zero
                way[a] = 1
                links.append([(Int(node) * 3 + a, c)] + (tie.contact == nil ? carried(way) : shape.enumerated().compactMap { j, s in
                    abs(s) > 1e-12 ? (Int(t.n[j]) * 3 + a, s) : nil
                }).map { ($0.0, -$0.1 * c) })
            }
            if let away = tie.contact?.away(at: p), !tie.apart.contains(node) {
                links.append((0..<3).filter { abs(away[$0]) > 1e-12 }.map { (Int(node) * 3 + $0, away[$0]) } + carried(away).map { ($0.dof, -$0.c) })
            }
        }
        return links
    }

    /// The point of triangle a b c nearest `p`, as barycentric weights (each 0…1, summing to 1).
    public static func closest(_ p: SIMD3<Double>, _ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) -> SIMD3<Double> {
        let v0 = b - a, v1 = c - a, v2 = p - a
        let d00 = simd_dot(v0, v0), d01 = simd_dot(v0, v1), d11 = simd_dot(v1, v1)
        let d20 = simd_dot(v2, v0), d21 = simd_dot(v2, v1)
        let den = d00 * d11 - d01 * d01
        if den > 1e-18 {
            let v = (d11 * d20 - d01 * d21) / den, w = (d00 * d21 - d01 * d20) / den
            if v >= 0, w >= 0, v + w <= 1 { return SIMD3(1 - v - w, v, w) }
        }
        // Outside: the nearest point on the nearest edge.
        func onEdge(_ s: SIMD3<Double>, _ e: SIMD3<Double>) -> Double {
            let d = e - s, len = simd_dot(d, d)
            return len > 0 ? min(max(simd_dot(p - s, d) / len, 0), 1) : 0
        }
        let tab = onEdge(a, b), tbc = onEdge(b, c), tca = onEdge(c, a)
        let options: [SIMD3<Double>] = [SIMD3(1 - tab, tab, 0), SIMD3(0, 1 - tbc, tbc), SIMD3(tca, 0, 1 - tca)]
        return options.min { simd_distance(p, $0.x * a + $0.y * b + $0.z * c) < simd_distance(p, $1.x * a + $1.y * b + $1.z * c) }!
    }

    /// How stiff a link's spring is, N/mm: ten thousand times an element's own stiffness (its modulus × its size), so a
    /// link gives way about 1/10 000 as much as the part, and the solve stays well within double precision.
    static func linkStiffness(_ model: StressModel) -> Double {
        let mesh = model.mesh
        guard !mesh.elements.isEmpty else { return 0 }
        var volume = 0.0
        for e in mesh.elements {
            let (a, b, c, d) = (mesh.nodes[Int(e.n[0])], mesh.nodes[Int(e.n[1])], mesh.nodes[Int(e.n[2])], mesh.nodes[Int(e.n[3])])
            volume += abs(simd_dot(b - a, simd_cross(c - a, d - a))) / 6
        }
        let size = cbrt(volume / Double(mesh.elements.count) * 6 * 2.squareRoot())  // a regular tet's edge
        // Steel among plastic: between the two, so that a link is stiff to both and the sums keep their digits.
        let moduli = model.materials.map(\.youngsModulus)
        guard let stiffest = moduli.max(), let softest = moduli.min() else { return 0 }
        return 1e4 * (stiffest > 20 * softest ? (stiffest * softest).squareRoot() : stiffest) * size
    }

    static func nodes(of hold: Hold, _ mesh: TetMesh) -> [UInt32] {
        switch hold.nodes {
        case .faces(let faces): faceNodes(mesh, faces)
        case .nodes(let list): list
        case .points(let test): mesh.nodes.indices.filter { test(mesh.nodes[$0]) }.map(UInt32.init)
        }
    }

    /// Which degrees of freedom (node × 3 + axis) are held.
    static func heldDegrees(_ model: StressModel) -> [Bool] {
        let mesh = model.mesh
        var held = [Bool](repeating: false, count: mesh.nodes.count * 3)
        for hold in model.holds {
            for node in nodes(of: hold, mesh) {
                if hold.axes.contains(.x) { held[Int(node) * 3] = true }
                if hold.axes.contains(.y) { held[Int(node) * 3 + 1] = true }
                if hold.axes.contains(.z) { held[Int(node) * 3 + 2] = true }
            }
        }
        return held
    }

    static func faceNodes(_ mesh: TetMesh, _ faces: [UInt32]) -> [UInt32] {
        let wanted = Set(faces)
        return Array(Set(mesh.boundary.filter { wanted.contains($0.face) }.flatMap(\.n)))
    }

    /// A boundary triangle's area and its normal out of the material.
    static func geometry(_ mesh: TetMesh, _ tri: BoundaryTriangle) -> (area: Double, normal: SIMD3<Double>) {
        let (a, b, c) = (mesh.nodes[Int(tri.n[0])], mesh.nodes[Int(tri.n[1])], mesh.nodes[Int(tri.n[2])])
        let n = simd_cross(b - a, c - a)
        return (simd_length(n) / 2, simd_normalize(n))
    }

    /// The small pieces of a triangle inside a round place: where each is on it (area coordinates) and its area. The place is
    /// a ball round its middle, so on a flat face it is a disc.
    public static func pieces(_ mesh: TetMesh, _ tri: BoundaryTriangle, in spot: Push.Spot) -> [(at: SIMD3<Double>, area: Double)] {
        let (a, b, c) = (mesh.nodes[Int(tri.n[0])], mesh.nodes[Int(tri.n[1])], mesh.nodes[Int(tri.n[2])])
        let middle = (a + b + c) / 3, reach = max(simd_distance(a, middle), simd_distance(b, middle), simd_distance(c, middle))
        guard simd_distance(middle, spot.at) < reach + spot.radius else { return [] }
        // Pieces a twelfth of the place across, so its edge is round enough.
        let longest = max(simd_distance(a, b), simd_distance(b, c), simd_distance(c, a))
        let n = min(200, max(1, Int((longest / (spot.radius / 6)).rounded(.up)))), size = geometry(mesh, tri).area / Double(n * n)
        var out: [(at: SIMD3<Double>, area: Double)] = []
        for i in 0..<n {
            for j in 0..<(n - i) {
                for up in [true, false] where up || i + j < n - 1 {
                    let third = up ? 1.0 / 3 : 2.0 / 3
                    let (u, v) = ((Double(i) + third) / Double(n), (Double(j) + third) / Double(n))
                    let at = SIMD3(1 - u - v, u, v)
                    if simd_distance(at.x * a + at.y * b + at.z * c, spot.at) <= spot.radius { out.append((at, size)) }
                }
            }
        }
        return out
    }

    /// How much a triangle of a bearing face takes of a load along `along` (a unit vector): cos θ between its inward normal
    /// and the load, on the half a pin presses; nothing on the half it pulls away from.
    static func bearingWeight(_ normal: SIMD3<Double>, along: SIMD3<Double>) -> Double { max(0, -simd_dot(normal, along)) }

    /// A bearing load whose faces, all together, hardly face it (pulled along a pin's own axis): spread as it would be
    /// without a pin, rather than over a sliver.
    static let bearingFloor = 0.1

    /// The nodes a stiff push's plate holds, and along which directions. Every node of its faces, every way; or with
    /// `bearing`, as a smooth pin holds a hole: only the nodes whose triangles face the load (more than they face away),
    /// and only straight into the wall and along the hole's axis, so the wall may still stretch round the pin. One node,
    /// the one facing the load most, is held round the hole too, so the pin can't spin in it.
    static func stiffTies(_ mesh: TetMesh, _ push: Push) -> [(node: UInt32, along: [SIMD3<Double>])] {
        guard case .stiff(let faces, let total, _, let bearing) = push else { return [] }
        let every: [SIMD3<Double>] = [SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)]
        let all = faceNodes(mesh, faces).map { (node: $0, along: every) }
        guard bearing, simd_length(total) > 0 else { return all }
        let along = simd_normalize(total), wanted = Set(faces)
        var normal: [UInt32: SIMD3<Double>] = [:], area = 0.0, pressed = 0.0
        // Σ A n nᵀ: its least direction is the hole's axis, the one way none of the wall faces.
        var spread = simd_double3x3()
        for tri in mesh.boundary where wanted.contains(tri.face) {
            let g = geometry(mesh, tri)
            area += g.area; pressed += g.area * bearingWeight(g.normal, along: along)
            spread += simd_double3x3(columns: (g.normal * g.normal.x, g.normal * g.normal.y, g.normal * g.normal.z)) * g.area
            for node in tri.n { normal[node, default: .zero] += g.area * g.normal }
        }
        guard pressed > bearingFloor * area else { return all }
        // The least direction of `spread`: the greatest of (its trace) I − spread, by repeated multiplying.
        let trace = spread[0][0] + spread[1][1] + spread[2][2]
        let flipped = simd_double3x3(diagonal: SIMD3(repeating: trace)) - spread
        var axis = simd_normalize(SIMD3(0.31, 0.57, 0.76))
        for _ in 0..<100 { let next = flipped * axis; if simd_length(next) > 0 { axis = simd_normalize(next) } }
        let facing = normal.filter { simd_dot($0.value, along) < 0 }
        guard let front = facing.min(by: { simd_dot(simd_normalize($0.value), along) < simd_dot(simd_normalize($1.value), along) })
        else { return all }
        return facing.map { node, sum in
            let n = simd_normalize(sum)
            var ways = [n, simd_normalize(axis - simd_dot(axis, n) * n)]
            if node == front.key { ways.append(simd_normalize(simd_cross(axis, n))) }
            return (node, ways)
        }
    }

    /// The loads as forces on each degree of freedom: each face's traction spread over its 6-node triangles with their
    /// own shape functions (a uniform traction puts nothing on the corners and a third on each midpoint).
    static func nodalForces(_ model: StressModel) throws -> [Double] {
        let mesh = model.mesh
        var f = [Double](repeating: 0, count: mesh.nodes.count * 3)
        // The 3-point rule on a triangle (exact for quadratics), each point a third of the area.
        let points: [SIMD3<Double>] = [SIMD3(2.0 / 3, 1.0 / 6, 1.0 / 6), SIMD3(1.0 / 6, 2.0 / 3, 1.0 / 6), SIMD3(1.0 / 6, 1.0 / 6, 2.0 / 3)]
        func shape(_ l: SIMD3<Double>) -> [Double] {
            [l.x * (2 * l.x - 1), l.y * (2 * l.y - 1), l.z * (2 * l.z - 1), 4 * l.x * l.y, 4 * l.y * l.z, 4 * l.z * l.x]
        }
        func spread(_ tri: BoundaryTriangle, traction: SIMD3<Double>, area: Double) {
            for l in points {
                for (a, s) in shape(l).enumerated() {
                    let w = s * area / 3
                    for k in 0..<3 { f[Int(tri.n[a]) * 3 + k] += w * traction[k] }
                }
            }
        }
        func geometry(_ tri: BoundaryTriangle) -> (area: Double, normal: SIMD3<Double>) { Self.geometry(mesh, tri) }
        for push in model.pushes {
            switch push {
            case .force(let faces, let total, let bearing, let spot):
                let wanted = Set(faces)
                let tris = mesh.boundary.filter { wanted.contains($0.face) }
                let area = tris.reduce(0) { $0 + geometry($1).area }
                guard area > 0 else { throw StressError.noLoad }
                if let spot {
                    // The mesh doesn't know the place: each triangle is cut in small pieces, and those inside it carry the load.
                    let inside = tris.map { tri in (tri: tri, pieces: Self.pieces(mesh, tri, in: spot)) }
                    let covered = inside.reduce(0) { $0 + $1.pieces.reduce(0) { $0 + $1.area } }
                    guard covered > 0 else { throw StressError.besideItsFace }
                    for (tri, pieces) in inside {
                        for piece in pieces {
                            for (a, s) in shape(piece.at).enumerated() {
                                let w = s * piece.area / covered
                                for k in 0..<3 { f[Int(tri.n[a]) * 3 + k] += w * total[k] }
                            }
                        }
                    }
                    continue
                }
                // A smooth pin's load: a pressure straight into the wall, the most where the wall looks straight back at the
                // load (p ∝ cos θ), none where it turns away; scaled to the same total, and the little the mesh leaves
                // across it put back the same way, so the total is exact.
                if bearing, simd_length(total) > 0 {
                    let along = simd_normalize(total)
                    let g = tris.map(geometry)
                    let weights = g.map { bearingWeight($0.normal, along: along) }
                    let pressed = zip(g, weights).reduce(0) { $0 + $1.0.area * $1.1 }
                    let squared = zip(g, weights).reduce(0) { $0 + $1.0.area * $1.1 * $1.1 }
                    if pressed > bearingFloor * area {
                        let p = simd_length(total) / squared
                        let made = zip(g, weights).reduce(SIMD3<Double>.zero) { $0 - p * $1.1 * $1.0.area * $1.0.normal }
                        let rest = total - made
                        for (k, tri) in tris.enumerated() where weights[k] > 0 {
                            spread(tri, traction: -p * weights[k] * g[k].normal + rest * (weights[k] / pressed), area: g[k].area)
                        }
                        continue
                    }
                }
                for tri in tris { spread(tri, traction: total / area, area: geometry(tri).area) }
            case .pressure(let faces, let mpa):
                let wanted = Set(faces)
                for tri in mesh.boundary where wanted.contains(tri.face) {
                    let g = geometry(tri)
                    spread(tri, traction: -mpa * g.normal, area: g.area)
                }
            case .torque(let faces, let moment, let axis):
                let wanted = Set(faces)
                let tris = mesh.boundary.filter { wanted.contains($0.face) }.map { tri in
                    (tri: tri, area: geometry(tri).area, at: (0..<3).reduce(SIMD3<Double>.zero) { $0 + mesh.nodes[Int(tri.n[$1])] } / 3)
                }
                // About the faces' own middle, so that it only turns and pushes nowhere: a turn is the same about any line that way.
                let middle = tris.reduce(SIMD3<Double>.zero) { $0 + $1.area * $1.at } / max(tris.reduce(0) { $0 + $1.area }, 1e-12)
                let round = tris.map { (tri: $0.tri, area: $0.area, swing: simd_cross(axis, $0.at - middle)) }
                // t = k (axis × r), with k such that the moments add up.
                let sum = round.reduce(0) { $0 + $1.area * simd_length_squared($1.swing) }
                guard sum > 1e-9 else { throw StressError.noLoad }
                for r in round { spread(r.tri, traction: moment / sum * r.swing, area: r.area) }
            case .stiff(let faces, _, _, _):
                // Its force goes on the plate (see solve); the faces only need to be there.
                guard mesh.boundary.contains(where: { Set(faces).contains($0.face) }) else { throw StressError.noLoad }
            case .weight(let perVolume):
                // A steady weight in a 10-node tetrahedron: each corner takes −1/20 of it and each edge midpoint 1/5
                // (the quadratic shape functions integrated; they sum to 1).
                for (e, el) in mesh.elements.enumerated() where e < perVolume.count {
                    let p = (0..<4).map { mesh.nodes[Int(el.n[$0])] }
                    let volume = abs(simd_dot(p[1] - p[0], simd_cross(p[2] - p[0], p[3] - p[0]))) / 6
                    let w = perVolume[e] * volume
                    for (a, node) in el.n.enumerated() {
                        let share = a < 4 ? -1.0 / 20 : 1.0 / 5
                        for k in 0..<3 { f[Int(node) * 3 + k] += share * w[k] }
                    }
                }
            }
        }
        return f
    }

}

/// A symmetric positive definite matrix, given as its lower triangle in coordinate form (sorted, summed), ready to solve K u = f for any number of f.
final class Factored {
    private let size: Int, matrix: SparseMatrix_Double, factor: SparseOpaqueFactorization_Double

    init(size: Int, rows: [Int32], cols: [Int32], values: [Double]) throws {
        self.size = size
        var attributes = SparseAttributes_t()
        attributes.kind = SparseSymmetric
        attributes.triangle = SparseLowerTriangle
        matrix = rows.withUnsafeBufferPointer { r in
            cols.withUnsafeBufferPointer { c in
                values.withUnsafeBufferPointer { v in
                    SparseConvertFromCoordinate(Int32(size), Int32(size), r.count, 1, attributes, r.baseAddress!, c.baseAddress!,
                                                v.baseAddress!)
                }
            }
        }
        factor = SparseFactor(SparseFactorizationCholesky, matrix)
        // A part that can still slide or spin has no positive definite stiffness.
        guard factor.status == SparseStatusOK else { throw StressError.unstable }
    }

    deinit { SparseCleanup(factor); SparseCleanup(matrix) }

    func solve(_ rhs: [Double]) -> [Double] {
        var x = rhs
        x.withUnsafeMutableBufferPointer { p in
            SparseSolve(factor, DenseVector_Double(count: Int32(size), data: p.baseAddress!))
        }
        return x
    }
}
