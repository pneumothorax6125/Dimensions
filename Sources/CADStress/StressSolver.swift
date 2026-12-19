// Linear elastic statics on 10-node tetrahedra: assemble, take out the held degrees of freedom, solve with Accelerate's
// sparse Cholesky, and work out the stress.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Accelerate
import CADCore
import simd

public enum StressSolver {
    public static func solve(_ model: StressModel, progress: ((Double) -> Void)? = nil) throws -> StressResult {
        let mesh = model.mesh
        let n = mesh.nodes.count * 3
        guard !model.holds.isEmpty else { throw StressError.notHeld }
        guard !model.pushes.isEmpty else { throw StressError.noLoad }
        let held = heldDegrees(model)
        let f = try nodalForces(model)
        try Task.checkCancellation()

        // Free degrees of freedom are numbered 0…; held ones are −1.
        var free = [Int32](repeating: -1, count: n)
        var count: Int32 = 0
        for i in 0..<n where !held[i] { free[i] = count; count += 1 }
        let m = Int(count)
        guard m > 0 else { throw StressError.notHeld }

        // The lower triangle of the free part of the stiffness, as (row, column) keys to be summed.
        var entries: [(key: UInt64, value: Double)] = []
        entries.reserveCapacity(mesh.elements.count * 465)
        for (e, element) in mesh.elements.enumerated() {
            if e % 2000 == 0 { progress?(0.5 * Double(e) / Double(mesh.elements.count)); try Task.checkCancellation() }
            let x = element.n.map { mesh.nodes[Int($0)] }
            let k = Tet10Element.stiffness(x, model.material)
            for r in 0..<30 {
                let gr = free[Int(element.n[r / 3]) * 3 + r % 3]
                if gr < 0 { continue }
                for c in 0..<30 {
                    let gc = free[Int(element.n[c / 3]) * 3 + c % 3]
                    if gc < 0 || gc > gr { continue }
                    entries.append((UInt64(gr) << 32 | UInt64(gc), k[r * 30 + c]))
                }
            }
        }
        entries.sort { $0.key < $1.key }
        var rows: [Int32] = [], cols: [Int32] = [], values: [Double] = []
        rows.reserveCapacity(entries.count / 2); cols.reserveCapacity(entries.count / 2); values.reserveCapacity(entries.count / 2)
        for entry in entries {
            if let last = rows.indices.last, UInt64(rows[last]) << 32 | UInt64(cols[last]) == entry.key {
                values[last] += entry.value
            } else {
                rows.append(Int32(entry.key >> 32)); cols.append(Int32(entry.key & 0xFFFF_FFFF)); values.append(entry.value)
            }
        }
        entries = []
        try Task.checkCancellation()
        progress?(0.6)

        var rhs = [Double](repeating: 0, count: m)
        for i in 0..<n where free[i] >= 0 { rhs[Int(free[i])] = f[i] }
        let solution = try factorAndSolve(size: m, rows: rows, cols: cols, values: values, rhs: rhs)
        progress?(0.9)

        var u = [SIMD3<Double>](repeating: .zero, count: mesh.nodes.count)
        for i in 0..<n where free[i] >= 0 { u[i / 3][i % 3] = solution[Int(free[i])] }
        guard u.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { throw StressError.unstable }

        // Reactions: what the holds push with, the force the stiffness needs at a held degree of freedom beyond the load
        // there. In balance they cancel the loads.
        var inner = [Double](repeating: 0, count: n)
        var stressSum = [StressTensor](repeating: .zero, count: mesh.nodes.count)
        var shared = [Double](repeating: 0, count: mesh.nodes.count)
        var gauss: [Double] = []
        gauss.reserveCapacity(mesh.elements.count * 4)
        for element in mesh.elements {
            let x = element.n.map { mesh.nodes[Int($0)] }
            let ue = element.n.map { u[Int($0)] }
            if element.n.contains(where: { held[Int($0) * 3] || held[Int($0) * 3 + 1] || held[Int($0) * 3 + 2] }) {
                let k = Tet10Element.stiffness(x, model.material)
                let flat = ue.flatMap { [$0.x, $0.y, $0.z] }
                for r in 0..<30 {
                    var s = 0.0
                    for c in 0..<30 { s += k[r * 30 + c] * flat[c] }
                    inner[Int(element.n[r / 3]) * 3 + r % 3] += s
                }
            }
            for (a, xi) in Tet10Element.nodeCoordinates.enumerated() {
                stressSum[Int(element.n[a])] = stressSum[Int(element.n[a])] + Tet10Element.stress(x, ue, at: xi, model.material)
                shared[Int(element.n[a])] += 1
            }
            for xi in Tet10Element.gaussPoints { gauss.append(Tet10Element.stress(x, ue, at: xi, model.material).vonMises) }
        }
        var reaction = SIMD3<Double>.zero, applied = SIMD3<Double>.zero
        for i in 0..<n {
            applied[i % 3] += f[i]
            if held[i] { reaction[i % 3] += inner[i] - f[i] }
        }
        let nodeStress = zip(stressSum, shared).map { $1 > 0 ? $0 * (1 / $1) : $0 }
        progress?(1)
        return StressResult(displacement: u, nodeStress: nodeStress, gaussVonMises: gauss, reaction: reaction, applied: applied,
                            maxDisplacement: u.map(simd_length).max() ?? 0,
                            maxVonMises: nodeStress.map(\.vonMises).max() ?? 0)
    }

    /// Which degrees of freedom (node × 3 + axis) are held.
    static func heldDegrees(_ model: StressModel) -> [Bool] {
        let mesh = model.mesh
        var held = [Bool](repeating: false, count: mesh.nodes.count * 3)
        for hold in model.holds {
            let nodes: [UInt32]
            switch hold.nodes {
            case .faces(let faces): nodes = faceNodes(mesh, faces)
            case .nodes(let list): nodes = list
            case .points(let test): nodes = mesh.nodes.indices.filter { test(mesh.nodes[$0]) }.map(UInt32.init)
            }
            for node in nodes {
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
        func geometry(_ tri: BoundaryTriangle) -> (area: Double, normal: SIMD3<Double>) {
            let (a, b, c) = (mesh.nodes[Int(tri.n[0])], mesh.nodes[Int(tri.n[1])], mesh.nodes[Int(tri.n[2])])
            let n = simd_cross(b - a, c - a)
            return (simd_length(n) / 2, simd_normalize(n))
        }
        for push in model.pushes {
            switch push {
            case .force(let faces, let total):
                let wanted = Set(faces)
                let tris = mesh.boundary.filter { wanted.contains($0.face) }
                let area = tris.reduce(0) { $0 + geometry($1).area }
                guard area > 0 else { throw StressError.noLoad }
                for tri in tris { spread(tri, traction: total / area, area: geometry(tri).area) }
            case .pressure(let faces, let mpa):
                let wanted = Set(faces)
                for tri in mesh.boundary where wanted.contains(tri.face) {
                    let g = geometry(tri)
                    spread(tri, traction: -mpa * g.normal, area: g.area)
                }
            }
        }
        return f
    }

    /// Solves K u = f with K symmetric positive definite, given as its lower triangle in coordinate form (sorted, summed).
    static func factorAndSolve(size: Int, rows: [Int32], cols: [Int32], values: [Double], rhs: [Double]) throws -> [Double] {
        var attributes = SparseAttributes_t()
        attributes.kind = SparseSymmetric
        attributes.triangle = SparseLowerTriangle
        let matrix = rows.withUnsafeBufferPointer { r in
            cols.withUnsafeBufferPointer { c in
                values.withUnsafeBufferPointer { v in
                    SparseConvertFromCoordinate(Int32(size), Int32(size), r.count, 1, attributes, r.baseAddress!, c.baseAddress!,
                                                v.baseAddress!)
                }
            }
        }
        defer { SparseCleanup(matrix) }
        let factor = SparseFactor(SparseFactorizationCholesky, matrix)
        defer { SparseCleanup(factor) }
        // A part that can still slide or spin has no positive definite stiffness.
        guard factor.status == SparseStatusOK else { throw StressError.unstable }
        var x = rhs
        x.withUnsafeMutableBufferPointer { p in
            SparseSolve(factor, DenseVector_Double(count: Int32(size), data: p.baseAddress!))
        }
        return x
    }
}
