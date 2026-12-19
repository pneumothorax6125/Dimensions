// Runs a stress test on a body: its surface to Netgen, its held faces and weights to the solver, and the answer with its
// safety margins in the body's filament.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import CADStress
import simd

/// A finished stress test.
struct StressOutcome: @unchecked Sendable {
    var result: StressResult
    var mesh: TetMesh
    var material: PrintMaterial
    /// How many times the load before the most worked spot reaches the filament's strength.
    var margin: Double
    /// The same across the layers (Z), where prints split first; infinite when nothing pulls the layers apart.
    var layerMargin: Double
    /// It bends more than 5 % of its size: past where a straight-line answer can be trusted.
    var bendsTooFar: Bool
    /// Held or pushed faces the body no longer has.
    var missingFaces: Int
    /// The body's size corner to corner, mm.
    var diagonal: Double
}

enum StressRun {
    static func run(_ setup: StressSetup, body: KBody, filament: String?, progress: ((Double) -> Void)? = nil) throws -> StressOutcome {
        guard let material = PrintMaterial.forFilament(line: filament) else {
            throw StressError.unsupportedMaterial(filament ?? "")
        }
        let (model, missing, diagonal) = try prepare(setup, body: body, material: material)
        let result = try StressSolver.solve(model) { progress?(0.2 + 0.8 * $0) }
        let tension = result.nodeStress.map(\.zz).max() ?? 0
        return StressOutcome(result: result, mesh: model.mesh, material: material,
                             margin: material.strength / max(result.maxVonMises, 1e-12),
                             layerMargin: tension > 0 ? material.strength * material.layerFactor / tension : .infinity,
                             bendsTooFar: result.maxDisplacement > 0.05 * diagonal,
                             missingFaces: missing, diagonal: diagonal)
    }

    /// The body as a stress model: meshed at the setup's size, finer near the faces that are held or pushed (where parts
    /// break), with the held faces fixed and each weight spread over its faces.
    static func prepare(_ setup: StressSetup, body: KBody, material: PrintMaterial) throws
        -> (model: StressModel, missingFaces: Int, diagonal: Double) {
        let bounds = try body.tessellate().positions
        var lo = SIMD3<Double>(repeating: .infinity), hi = SIMD3<Double>(repeating: -.infinity)
        for i in stride(from: 0, to: bounds.count, by: 3) {
            let p = SIMD3(Double(bounds[i]), Double(bounds[i + 1]), Double(bounds[i + 2]))
            lo = simd_min(lo, p); hi = simd_max(hi, p)
        }
        let diagonal = simd_length(hi - lo)
        let size = MeshSize(rawValue: setup.size.rawValue)!.maxSize(diagonal: diagonal)
        let tess = try body.tessellate(linearDeflection: size / 10, angularDeflection: 0.2)
        let positions = stride(from: 0, to: tess.positions.count, by: 3).map {
            SIMD3(Double(tess.positions[$0]), Double(tess.positions[$0 + 1]), Double(tess.positions[$0 + 2]))
        }
        let triangles = stride(from: 0, to: tess.indices.count, by: 3).map {
            SIMD3(tess.indices[$0], tess.indices[$0 + 1], tess.indices[$0 + 2])
        }
        let surface = SurfaceMesh(positions: positions, triangles: triangles, triangleFace: tess.triangleFace)

        var missing = 0
        func faces(_ refs: [FaceRef]) -> [UInt32] {
            refs.compactMap { ref in
                guard ref.body == setup.body, let i = tess.faceNames.firstIndex(of: ref.face) else { missing += 1; return nil }
                return UInt32(i)
            }
        }
        let held = faces(setup.held)
        let pushed = setup.pushes.map { faces($0.faces) }

        // Finer near the faces that matter: a point on every few of their triangles.
        let touched = Set(held + pushed.flatMap { $0 })
        let near = triangles.indices.filter { touched.contains(tess.triangleFace[$0]) }
        let step = max(1, near.count / 300)
        let refine = stride(from: 0, to: near.count, by: step).map { k -> (point: SIMD3<Double>, size: Double) in
            let t = triangles[near[k]]
            return ((positions[Int(t.x)] + positions[Int(t.y)] + positions[Int(t.z)]) / 3, size / 3)
        }
        let mesh = try VolumeMesher.mesh(surface, faceNames: tess.faceNames, size: size, refine: refine)

        let pushes = zip(setup.pushes, pushed).compactMap { push, faces -> Push? in
            guard !faces.isEmpty else { return nil }
            // The faces' inward normal, weighted by area, for "into the face".
            let wanted = Set(faces)
            var inward = SIMD3<Double>.zero
            for (i, t) in triangles.enumerated() where wanted.contains(tess.triangleFace[i]) {
                inward -= simd_cross(positions[Int(t.y)] - positions[Int(t.x)], positions[Int(t.z)] - positions[Int(t.x)])
            }
            return .force(faces: faces, total: push.force(inward: inward))
        }
        let holds = held.isEmpty ? [] : [Hold(nodes: .faces(held), axes: .all)]
        return (StressModel(mesh: mesh, material: material, holds: holds, pushes: pushes), missing, diagonal)
    }
}
