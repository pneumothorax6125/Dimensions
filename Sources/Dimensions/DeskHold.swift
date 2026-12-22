// A strength test with a weight but nothing fixed: the part is taken to stand on the desk, so the faces it rests on (the
// lowest flat ones, facing down) are fixed for it. Also the pale tint on fixed and pushed faces, and the print's walls and
// infill as the test takes them.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import CADStress
import simd

enum DeskHold {
    /// How far above the very lowest point a face may lie and still rest on the desk, mm.
    static let tolerance = 0.05
    /// A flat patch smaller than this (mm²) is not something a part stands on.
    static let smallest = 1.0

    /// The faces `bodies` rest on when `down` is down: flat, square to it, and as low as anything gets. `leaving`: faces that
    /// may not be fixed (a weight pushes on them). None when the part has no flat bottom (a ball, a rounded foot).
    static func faces(_ bodies: [(id: FeatureID, mesh: Mesh)], down: SIMD3<Double>, leaving: Set<FaceRef> = []) -> [FaceRef] {
        func height(_ m: Mesh, _ i: UInt32) -> Double {
            let k = Int(i) * 3
            return -simd_dot(SIMD3(Double(m.positions[k]), Double(m.positions[k + 1]), Double(m.positions[k + 2])), down)
        }
        var lowest = Double.infinity
        for b in bodies { for i in 0..<(b.mesh.positions.count / 3) { lowest = min(lowest, height(b.mesh, UInt32(i))) } }
        guard lowest.isFinite else { return [] }
        var out: [FaceRef] = []
        for b in bodies {
            let m = b.mesh
            // Every corner of a resting face is on the desk, so it is flat and level; its area says whether it is a real foot.
            var area: [UInt32: Double] = [:], lifted = Set<UInt32>()
            for t in m.triangleFace.indices {
                let face = m.triangleFace[t]
                if lifted.contains(face) { continue }
                let c = (0..<3).map { m.indices[3 * t + $0] }
                if c.contains(where: { height(m, $0) > lowest + tolerance }) { lifted.insert(face); continue }
                let p = c.map { i in SIMD3(Double(m.positions[Int(i) * 3]), Double(m.positions[Int(i) * 3 + 1]), Double(m.positions[Int(i) * 3 + 2])) }
                area[face, default: 0] += simd_length(simd_cross(p[1] - p[0], p[2] - p[0])) / 2
            }
            for (face, a) in area.sorted(by: { $0.key < $1.key }) where !lifted.contains(face) && a >= smallest {
                let ref = FaceRef(body: b.id, face: m.faceNames[Int(face)])
                if !leaving.contains(ref) { out.append(ref) }
            }
        }
        return out
    }
}

extension PrintFill {
    /// What the print settings picked in Bambu Studio give; for anything they don't say, the usual 2 walls, 15 % infill, and
    /// 1 mm of top and 0.6 mm of bottom layers.
    init(_ process: BambuStudioProcess?) {
        self.init(wallLoops: process?.wallLoops ?? FilamentEstimate.walls, lineWidth: process?.lineWidth ?? 0.42,
                  top: process?.topShell ?? 1, bottom: process?.bottomShell ?? 0.6, infill: process?.infill ?? FilamentEstimate.infill)
    }
}

extension DocumentModel {
    /// The faces a test's part stands on, when the test has a weight but nothing fixed; empty when something is fixed, there
    /// is no weight yet, or the part has no flat bottom.
    func deskFaces(for test: StressSetup) -> [FaceRef] {
        guard test.held.isEmpty, !test.pushes.isEmpty || test.ownWeight else { return [] }
        if let hit = deskFacesCache, hit.revision == sceneRevision, hit.test == test, hit.references == document.referenceBodies { return hit.faces }
        let standing = bodiesStandingWith(test)
        let faces = DeskHold.faces(meshes.filter { standing.contains($0.id) }.map { ($0.id, $0.mesh) }, down: test.down.vector,
                                   leaving: Set(test.pushes.flatMap(\.faces)))
        deskFacesCache = (sceneRevision, test, document.referenceBodies, faces)
        return faces
    }

    /// The test as it runs: standing on the desk when nothing is fixed.
    func asRun(_ test: StressSetup) -> StressSetup {
        guard test.held.isEmpty else { return test }
        var test = test
        test.held = deskFaces(for: test)
        return test
    }

    /// The bodies a test takes in: those it pushes on (or its own body), and with joining on, all they touch, one after the
    /// other. A weight on a lid stands on the box's bottom, not the lid's.
    private func bodiesStandingWith(_ test: StressSetup) -> Set<FeatureID> {
        var included = test.bodies.isEmpty ? [test.body] : test.bodies
        guard test.glueTouching else { return Set(included) }
        let surfaces = Dictionary(meshes.filter { !document.referenceBodies.contains($0.id) || included.contains($0.id) }
            .map { ($0.id, StressRun.surface(from: $0.mesh)) }, uniquingKeysWith: { a, _ in a })
        var k = 0
        while k < included.count {
            if let a = surfaces[included[k]] {
                for (id, b) in surfaces.sorted(by: { $0.key < $1.key }) where !included.contains(id) {
                    guard simd_reduce_min(simd_min(a.hi, b.hi) - simd_max(a.lo, b.lo)) > -StressRun.threadGap else { continue }
                    // A very detailed pair (threads) is taken to touch when their boxes do: looking closer takes seconds,
                    // and the run itself looks.
                    let detailed = a.surface.triangles.count + b.surface.triangles.count > 40_000
                    if detailed || (try? StressRun.touching(a, b).isEmpty) == false { included.append(id) }
                }
            }
            k += 1
        }
        return Set(included)
    }

    /// Fixed faces pale blue and pushed ones pale orange, so the test can be read off the part. With a result showing, the
    /// tested bodies are drawn in its colours instead, and these faces are striped (StressVertex.tint).
    func strengthTints(for visible: [BodyMesh]) -> [[Int: Renderer.FaceLook]]? {
        guard strengthOpen, let test = activeStressTest else { return nil }
        let held = Set(asRun(test).held), pushed = Set(test.pushes.flatMap(\.faces))
        guard !held.isEmpty || !pushed.isEmpty else { return nil }
        return visible.map { m in
            var out: [Int: Renderer.FaceLook] = [:]
            for (i, name) in m.mesh.faceNames.enumerated() {
                let ref = FaceRef(body: m.id, face: name)
                let color: SIMD4<Float>? = held.contains(ref) ? SIMD4(0.56, 0.74, 1, 1) : pushed.contains(ref) ? SIMD4(1, 0.76, 0.45, 1) : nil
                if let color { out[i] = Renderer.FaceLook(color: color, material: Renderer.materialCode(nil), roughness: -1) }
            }
            return out
        }
    }
}
