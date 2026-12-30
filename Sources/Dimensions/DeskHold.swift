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

    /// Whether what touches the desk, though no flat face, spreads wide enough both ways to stand on: the two edges of a folding stand's
    /// legs, not the bottom of a ball.
    static func standsOnEdges(_ meshes: [Mesh], down: SIMD3<Double>) -> Bool {
        let points = meshes.flatMap { m in
            stride(from: 0, to: m.positions.count - 2, by: 3).map { SIMD3(Double(m.positions[$0]), Double(m.positions[$0 + 1]), Double(m.positions[$0 + 2])) }
        }
        guard let floor = points.map({ -simd_dot($0, down) }).min() else { return false }
        let feet = points.filter { -simd_dot($0, down) < floor + tolerance }
        let x = simd_normalize(simd_cross(down, abs(down.x) < 0.9 ? SIMD3(1, 0, 0) : SIMD3(0, 1, 0))), y = simd_cross(down, x)
        func size(_ of: [SIMD3<Double>]) -> Double {
            let lo = of.reduce(of[0], simd_min), hi = of.reduce(of[0], simd_max)
            return simd_length(hi - lo)
        }
        let least = max(3, 0.05 * size(points))
        // Narrow whichever way it is looked at from is a single edge.
        return (0..<12).allSatisfy { k in
            let a = Double(k) * .pi / 12, way = cos(a) * x + sin(a) * y
            let along = feet.map { simd_dot($0, way) }
            return (along.max() ?? 0) - (along.min() ?? 0) >= least
        }
    }
}

extension PrintFill {
    /// What the print settings picked in Bambu Studio give; for anything they don't say, the usual 2 walls, 15 % infill, and
    /// 1 mm of top and 0.6 mm of bottom layers.
    init(_ process: BambuStudioProcess?) {
        self.init(wallLoops: process?.wallLoops ?? FilamentEstimate.walls, lineWidth: process?.lineWidth ?? 0.42,
                  top: process?.topShell ?? 1, bottom: process?.bottomShell ?? 0.6, infill: process?.infill ?? FilamentEstimate.infill)
        // Bambu Studio's own profiles print a grid. A pattern not known to stand upright gets the careful value every way.
        uprightInfill = process.map { Self.uprightPatterns.contains($0.infillPattern ?? "") } ?? true
        gyroid = process?.infillPattern == "gyroid"
        switch process?.infillPattern ?? "grid" {
        case "grid": infillLines = [45, 135]
        case "triangles", "tri-hexagon": infillLines = [45, 105, 165]
        case "alignedrectilinear": infillLines = [45]
        default: infillLines = []
        }
    }

    /// Bambu Studio's infill patterns that lay the same lines over each other in every layer, so they grow into upright walls.
    static let uprightPatterns: Set = ["grid", "triangles", "tri-hexagon", "honeycomb", "concentric", "alignedrectilinear", "hilbertcurve",
                                       "archimedeanchords", "octagramspiral"]
}

extension DocumentModel {
    /// The faces a test's part stands on, when the test has a weight but nothing fixed; empty when something is fixed, there
    /// is no weight yet, or the part has no flat bottom.
    func deskFaces(for test: StressSetup) -> [FaceRef] {
        desk(for: test).faces
    }

    /// The flat faces it stands on, or else whether it stands on edges far enough apart.
    private func desk(for test: StressSetup) -> (faces: [FaceRef], edges: Bool) {
        guard test.held.isEmpty, !test.pushes.isEmpty || test.ownWeight else { return ([], false) }
        let taken = testable(naming: Set(test.bodies)).map(\.id)
        if let hit = deskFacesCache, hit.revision == sceneRevision, hit.test == test, hit.taken == taken { return (hit.faces, hit.edges) }
        let standing = bodiesStandingWith(test), shapes = meshes.filter { standing.contains($0.id) }
        let faces = DeskHold.faces(shapes.map { ($0.id, $0.mesh) }, down: test.down.vector, leaving: Set(test.pushes.flatMap(\.faces)))
        let edges = faces.isEmpty && DeskHold.standsOnEdges(shapes.map(\.mesh), down: test.down.vector)
        deskFacesCache = (sceneRevision, test, taken, faces, edges)
        return (faces, edges)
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
        let included = test.bodies.isEmpty ? [test.body] : test.bodies
        guard test.glueTouching else { return Set(included) }
        let drawn = Dictionary(meshes.map { ($0.id, $0.mesh) }, uniquingKeysWith: { a, _ in a })
        let down = test.down.vector
        let entries = testable(naming: Set(included)).compactMap { b in
            drawn[b.id].map { mesh in
                (id: b.id, entry: StressJointFinder.Entry(body: b.body, surface: StressRun.surface(from: mesh), bought: document.isHardware(b.id, named: b.name),
                                                             bearing: document.isBearing(b.id, named: b.name), pivot: document.turningBolt(b.id)))
            }
        }
        // The run looks for joints the same way; here a very detailed pair (threads) counts as joined when their boxes meet.
        let finder = StressJointFinder(entries, threads: StressRun.threadFeatures(document))
        finder.quick = true
        let heights = Dictionary(entries.map { ($0.id, StressRun.lowest([$0.entry.surface], down: down)) }, uniquingKeysWith: { a, _ in a })
        let level = heights.values.min() ?? 0
        let found = try? finder.gather(included) { $0.contains { (heights[$0] ?? .infinity) < level + 0.1 } }
        return Set(found?.bodies ?? included)
    }

    /// Whether the test can run: something is fixed, or the part stands on the desk (on a flat bottom, or on edges far enough apart), or
    /// nothing has to hold it because its loads cancel out, which the run finds.
    func stands(_ test: StressSetup) -> Bool {
        if !asRun(test).held.isEmpty { return true }
        if test.pushes.count > 1 || test.pushes.contains(where: { $0.direction == .squeeze }) { return true }
        return standsOnEdges(test)
    }

    /// Nothing is fixed and no flat bottom touches the desk, but the part stands on edges far enough apart.
    func standsOnEdges(_ test: StressSetup) -> Bool { desk(for: test).edges }

    /// Fixed faces pale blue and pushed ones pale orange, so the test can be read off the part. With a result showing, the
    /// tested bodies are drawn in its colours alone, since orange means close to the limit there; the marks still say which is which.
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
