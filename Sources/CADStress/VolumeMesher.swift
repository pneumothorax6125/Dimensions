// Fills a closed surface with tetrahedra (Netgen, through CMesher).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CMesher
import Synchronization
import simd

/// Stops one mesh from any thread: Netgen gives up if it is meshing, or the mesh is skipped if it is still waiting for its
/// turn (Netgen meshes one part at a time). A stopped run therefore never holds up the next one.
public final class MeshTicket: Sendable {
    let id = sm_new_ticket()
    private let cancelled = Mutex(false)

    public init() {}
    deinit { sm_ticket_done(id) }

    public func cancel() {
        cancelled.withLock { $0 = true }
        sm_cancel(id)
    }

    public var isCancelled: Bool { cancelled.withLock { $0 } }

    /// Its mesh has Netgen's turn and is being made now (not waiting, not done).
    public var isMeshing: Bool { sm_is_meshing(id) != 0 }

    /// For tests: holds Netgen's turn (waiting for it first) without meshing, until `releaseTurn`; meshes asked for meanwhile
    /// wait, as they would behind a long one.
    public func holdTurn() { sm_hold_turn(id) }
    public func releaseTurn() { sm_release_turn(id) }
}

public enum VolumeMesher {
    /// Netgen's tetrahedra for a closed surface: corner nodes, 4 per tetrahedron, and the outward boundary triangles.
    /// `keepSmooth`: no triangle lies across two faces, not even where they meet smoothly (see faceBoundaries).
    static func tetrahedra(of surface: SurfaceMesh, maxSize: Double, minSize: Double = 0,
                           refine: [(point: SIMD3<Double>, size: Double)] = [], closeEdges: Bool = true, keepSmooth: Bool = true,
                           ticket: MeshTicket? = nil) throws
        -> (positions: [SIMD3<Double>], tets: [SIMD4<UInt32>], boundary: [SIMD3<UInt32>]) {
        var xyz: [Double] = []
        xyz.reserveCapacity(surface.triangles.count * 9)
        for t in surface.triangles {
            for i in [t.x, t.y, t.z] {
                let p = surface.positions[Int(i)]
                xyz += [p.x, p.y, p.z]
            }
        }
        let points = refine.flatMap { [$0.point.x, $0.point.y, $0.point.z] }
        let sizes = refine.map(\.size)
        let edges = keepSmooth ? faceBoundaries(surface) : []
        var error = [CChar](repeating: 0, count: 256)
        let ticket = ticket ?? MeshTicket()
        if ticket.isCancelled { throw CancellationError() }
        let mesh = sm_mesh_surface(xyz, UInt32(surface.triangles.count), edges, UInt32(edges.count / 6), maxSize, minSize,
                                   points, sizes, UInt32(refine.count), closeEdges ? 1 : 0, ticket.id, &error, error.count)
        if ticket.isCancelled {
            if let mesh { sm_tet_mesh_free(mesh) }
            throw CancellationError()
        }
        guard let m = mesh else { throw StressError.meshFailed(String(cString: error)) }
        defer { sm_tet_mesh_free(m) }
        let positions = (0..<Int(m.pointee.nodeCount)).map { i in
            SIMD3(m.pointee.positions[3 * i], m.pointee.positions[3 * i + 1], m.pointee.positions[3 * i + 2])
        }
        // Netgen winds its tetrahedra the other way round; every one here has a positive volume.
        let tets = (0..<Int(m.pointee.tetCount)).map { i -> SIMD4<UInt32> in
            let t = SIMD4(m.pointee.tets[4 * i], m.pointee.tets[4 * i + 1], m.pointee.tets[4 * i + 2], m.pointee.tets[4 * i + 3])
            let (a, b, c, d) = (positions[Int(t.x)], positions[Int(t.y)], positions[Int(t.z)], positions[Int(t.w)])
            return simd_dot(b - a, simd_cross(c - a, d - a)) < 0 ? SIMD4(t.x, t.z, t.y, t.w) : t
        }
        let boundary = (0..<Int(m.pointee.triangleCount)).map { i in
            SIMD3(m.pointee.triangles[3 * i], m.pointee.triangles[3 * i + 1], m.pointee.triangles[3 * i + 2])
        }
        return (positions, tets, boundary)
    }

    /// Every edge between two triangles of different faces, as point pairs (6 doubles each). Netgen keeps sharp edges on its
    /// own; these make it keep the smooth ones too, so no triangle of its mesh lies across two faces of the part.
    static func faceBoundaries(_ s: SurfaceMesh) -> [Double] {
        // Edges by position, since a tessellation repeats a point once per face.
        func key(_ p: SIMD3<Double>) -> SIMD3<Int64> { SIMD3<Int64>((p * 1e6).rounded(.toNearestOrAwayFromZero)) }
        var faceOf: [[SIMD3<Int64>]: (face: UInt32, a: SIMD3<Double>, b: SIMD3<Double>)] = [:]
        var out: [Double] = []
        for (i, t) in s.triangles.enumerated() {
            let c = [t.x, t.y, t.z].map { s.positions[Int($0)] }
            for (a, b) in [(c[0], c[1]), (c[1], c[2]), (c[2], c[0])] {
                let k = [key(a), key(b)].sorted { ($0.x, $0.y, $0.z) < ($1.x, $1.y, $1.z) }
                if let other = faceOf.removeValue(forKey: k) {
                    if other.face != s.triangleFace[i] { out += [a.x, a.y, a.z, b.x, b.y, b.z] }
                } else {
                    faceOf[k] = (s.triangleFace[i], a, b)
                }
            }
        }
        return out
    }
}

/// What can go wrong in a stress test, each with a plain message in the app.
public enum StressError: Error, Equatable, Sendable {
    case meshFailed(String)
    /// The same, with the name of the body it was, for a test that takes in several; `why` is the mesher's own word for it.
    case cantMesh(String, why: String)
    /// A body whose sides only meet along a line somewhere (see SurfaceMesh.pinch): no detail setting helps, the shape has to change.
    case touchesItself(String)
    case tooDetailed(estimated: Int)
    /// So many bodies joined to the tested one that all of them together are too much, though none is alone.
    case tooManyJoined(bodies: Int)
    case notHeld
    case unstable
    case noLoad
    /// A weight on a held face: it goes straight into the hold and the part feels nothing.
    case pushOnHeld
    case unsupportedMaterial(String)
    /// A body in the test that is neither held nor glued (through others) to one that is: nothing stops it flying off.
    case looseBody(String)
    /// "Into the face" on faces that go all the way round (a whole hole, a shaft, a ball): their inward directions cancel
    /// out, so there is no one way to push.
    case goesAllRound
    /// A weight at one place, and that place isn't on its faces.
    case besideItsFace
    /// A body that can turn about its pin or slide off: nothing stops it that way.
    case swings(String)
    /// The part would stand in mid-air: what it rests on isn't joined to the first body, and the second is under it.
    case midAir(String, String)
    /// A turning force on faces that aren't round.
    case nothingToTurn
    /// A push by a distance next to another weight: only one of them can say how far things move.
    case distanceNotAlone
    /// Moving the faces that far takes no force: nothing resists.
    case distanceMeetsNothing
    /// Standing on a desk, the load is past the outline of its feet.
    case tipsOver
    /// Standing on a desk, with so little of the feet pressing that what they do could not be settled.
    case barelyStands
    /// Standing on a desk, the load pulls up harder than it presses down.
    case liftsOff
}
