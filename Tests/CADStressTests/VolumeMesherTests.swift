// Netgen fills closed surfaces with tetrahedra that keep the volume and the surface.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
import simd
@testable import CADStress

@Suite struct VolumeMesherTests {
    @Test func aCubeBecomesTetrahedra() throws {
        let cube = TestShapes.box(SIMD3(10, 10, 10)).surface
        let m = try VolumeMesher.tetrahedra(of: cube, maxSize: 3)
        #expect(m.tets.count > 50, "\(m.tets.count) tetrahedra")
        var volume = 0.0
        var inverted = 0
        for t in m.tets {
            let v = TestShapes.signedVolume(m.positions[Int(t.x)], m.positions[Int(t.y)], m.positions[Int(t.z)], m.positions[Int(t.w)])
            if v <= 0 { inverted += 1 }
            volume += abs(v)
        }
        #expect(abs(volume - 1000) < 1e-6 * 1000, "volume \(volume)")
        #expect(inverted == 0)
        for tri in m.boundary {
            for i in [tri.x, tri.y, tri.z] {
                let p = m.positions[Int(i)]
                let onSurface = [p.x, p.y, p.z].contains { abs($0) < 1e-9 || abs($0 - 10) < 1e-9 }
                #expect(onSurface, "a boundary corner inside the cube: \(p)")
            }
        }
    }

    static let size = SIMD3<Double>(20, 10, 5)
    static func boxMesh() throws -> TetMesh {
        let (surface, names) = TestShapes.box(size)
        return try VolumeMesher.mesh(surface, faceNames: names, size: 2.5)
    }

    @Test func everyBoundaryTriangleKnowsItsFace() throws {
        let m = try Self.boxMesh()
        let s = Self.size
        // Which coordinate each named face holds fixed, and at what value.
        let planes: [String: (Int, Double)] = ["x-": (0, 0), "x+": (0, s.x), "y-": (1, 0), "y+": (1, s.y),
                                               "bottom": (2, 0), "top": (2, s.z)]
        var seen = Set<String>()
        for tri in m.boundary {
            let name = m.faceNames[Int(tri.face)]
            seen.insert(name)
            let (axis, value) = try #require(planes[name])
            for i in tri.n.prefix(3) {
                #expect(abs(m.nodes[Int(i)][axis] - value) < 1e-9, "a triangle called \(name) is not on it")
            }
        }
        #expect(seen == Set(planes.keys))
    }

    @Test(arguments: [false, true]) func boundaryTrianglesFaceOutward(insideOut: Bool) throws {
        var (surface, names) = TestShapes.box(Self.size)
        if insideOut { surface.triangles = surface.triangles.map { SIMD3($0.x, $0.z, $0.y) } }
        let m = try VolumeMesher.mesh(surface, faceNames: names, size: 2.5)
        let middle = Self.size / 2
        for tri in m.boundary {
            let (a, b, c) = (m.nodes[Int(tri.n[0])], m.nodes[Int(tri.n[1])], m.nodes[Int(tri.n[2])])
            #expect(simd_dot(simd_cross(b - a, c - a), (a + b + c) / 3 - middle) > 0)
        }
    }

    @Test func midpointsSitHalfway() throws {
        let m = try Self.boxMesh()
        for e in m.elements {
            for (k, (i, j)) in Tet10.edges.enumerated() {
                let mid = (m.nodes[Int(e.n[i])] + m.nodes[Int(e.n[j])]) / 2
                #expect(simd_distance(m.nodes[Int(e.n[4 + k])], mid) < 1e-12)
            }
        }
        for tri in m.boundary {
            for (k, (i, j)) in [(0, 1), (1, 2), (2, 0)].enumerated() {
                let mid = (m.nodes[Int(tri.n[i])] + m.nodes[Int(tri.n[j])]) / 2
                #expect(simd_distance(m.nodes[Int(tri.n[3 + k])], mid) < 1e-12)
            }
        }
    }

    @Test func aSharedMidpointIsOneNode() throws {
        let m = try Self.boxMesh()
        var corners = Set<UInt32>(), edges = Set<SIMD2<UInt32>>()
        for e in m.elements {
            corners.formUnion(e.n.prefix(4))
            for (i, j) in Tet10.edges { edges.insert(SIMD2(min(e.n[i], e.n[j]), max(e.n[i], e.n[j]))) }
        }
        #expect(m.nodes.count == corners.count + edges.count)
    }

    /// Two faces that meet without a crease (the top of a box cut in two halves) keep their boundary: no triangle crosses it,
    /// so a hold or a push on one half stays on that half.
    @Test func aBoundaryBetweenFacesThatMeetSmoothlyIsKept() throws {
        var (surface, names) = TestShapes.box(SIMD3(20, 10, 5))
        let top = UInt32(names.firstIndex(of: "top")!)
        // Replace the top's two triangles with four, split at x = 7 (off the middle, so Netgen would not land there by chance).
        let keep = surface.triangles.indices.filter { surface.triangleFace[$0] != top }
        surface.triangles = keep.map { surface.triangles[$0] }
        surface.triangleFace = keep.map { surface.triangleFace[$0] }
        let base = UInt32(surface.positions.count)
        surface.positions += [SIMD3(7, 0, 5), SIMD3(7, 10, 5)]
        let (a, b, c, d) = (UInt32(4), UInt32(5), UInt32(6), UInt32(7))  // the box's top corners (0,0) (20,0) (20,10) (0,10)
        let left = UInt32(names.count)
        names.append("top-left")
        surface.triangles += [SIMD3(a, base, base + 1), SIMD3(a, base + 1, d), SIMD3(base, b, c), SIMD3(base, c, base + 1)]
        surface.triangleFace += [left, left, top, top]
        // The side faces' top edges now have a point in them too, so the surface stays closed.
        for (i, t) in surface.triangles.enumerated() {
            if t == SIMD3(0, 5, 4) { surface.triangles[i] = SIMD3(0, 5, base); surface.triangles.append(SIMD3(0, base, 4)) }
            if t == SIMD3(3, 7, 6) { surface.triangles[i] = SIMD3(3, 7, base + 1); surface.triangles.append(SIMD3(3, base + 1, 6)) }
        }
        let added = surface.triangles.count - surface.triangleFace.count
        surface.triangleFace += [UInt32(names.firstIndex(of: "y-")!), UInt32(names.firstIndex(of: "y+")!)].prefix(added)
        let m = try VolumeMesher.mesh(surface, faceNames: names, size: 2.5)
        for tri in m.boundary where tri.face == left || tri.face == top {
            let xs = tri.n.prefix(3).map { m.nodes[Int($0)].x }
            if tri.face == left { #expect(xs.allSatisfy { $0 <= 7 + 1e-9 }, "a top-left triangle reaches \(xs.max()!)") }
            else { #expect(xs.allSatisfy { $0 >= 7 - 1e-9 }, "a top triangle reaches \(xs.min()!)") }
        }
    }

    typealias Raw = (positions: [SIMD3<Double>], tets: [SIMD4<UInt32>], boundary: [SIMD3<UInt32>])
    typealias Finished = (result: Result<Raw, Error>, at: ContinuousClock.Instant)

    /// Meshes on a thread of its own and notes when it returned. Every time in these tests is taken on plain threads: other
    /// tests waiting for Netgen block the shared task threads, which can hold up a task's sleep or wake-up by half a minute.
    static func onThread(_ work: @escaping @Sendable () throws -> Raw) async -> Finished {
        await withCheckedContinuation { (c: CheckedContinuation<Finished, Never>) in
            Thread { let r = Result { try work() }; c.resume(returning: (r, .now)) }.start()
        }
    }

    /// When a cancel was sent, written on one thread and read on another.
    final class Moment: @unchecked Sendable {
        private let lock = NSLock()
        private var at: ContinuousClock.Instant?
        func mark() { lock.withLock { at = .now } }
        var value: ContinuousClock.Instant? { lock.withLock { at } }
    }

    /// Waits on a plain thread until `ticket` is meshing, then `milliseconds` more, then cancels `target` and notes when.
    static func cancel(_ target: MeshTicket, onceMeshing ticket: MeshTicket, afterMilliseconds milliseconds: UInt32,
                       noting at: Moment) {
        Thread {
            let deadline = ContinuousClock.now + .seconds(60)
            while !ticket.isMeshing, ContinuousClock.now < deadline { usleep(1000) }
            usleep(milliseconds * 1000)
            at.mark()
            target.cancel()
        }.start()
    }

    /// Stopping a run stops Netgen too: before, the mesher went on to the end and every later run queued behind it.
    @Test func cancellingStopsTheMesher() async throws {
        let (surface, _) = TestShapes.box(SIMD3(100, 100, 100))
        let ticket = MeshTicket()
        let cancelledAt = Moment()
        Self.cancel(ticket, onceMeshing: ticket, afterMilliseconds: 300, noting: cancelledAt)
        let done = await Self.onThread { try VolumeMesher.tetrahedra(of: surface, maxSize: 1.5, ticket: ticket) }
        let at = try #require(cancelledAt.value)
        #expect(done.at - at < .seconds(2), "the mesher went on for \(done.at - at)")
        #expect(throws: CancellationError.self) { try done.result.get() }
    }

    /// Stopping at any moment is a plain cancel: Netgen throws "Meshing stopped" from some of its steps, and before, that
    /// went uncaught and closed the whole app.
    @Test(arguments: [0, 5, 20, 60, 150, 400] as [UInt32])
    func cancellingAtAnyMomentIsSafe(afterMilliseconds ms: UInt32) async throws {
        let (surface, _) = TestShapes.box(SIMD3(60, 60, 60))
        let ticket = MeshTicket()
        Self.cancel(ticket, onceMeshing: ticket, afterMilliseconds: ms, noting: Moment())
        let done = await Self.onThread { try VolumeMesher.tetrahedra(of: surface, maxSize: 1.5, ticket: ticket) }
        #expect(throws: CancellationError.self) { try done.result.get() }
    }

    /// A cancelled run waiting for its turn leaves the queue at once, and does not stop the run meshing now.
    @Test func cancellingAWaitingRunLeavesTheOtherAlone() async throws {
        let (big, _) = TestShapes.box(SIMD3(100, 100, 100))
        let (small, _) = TestShapes.box(SIMD3(10, 10, 10))
        let meshing = MeshTicket(), waiting = MeshTicket()
        async let first = Self.onThread { try VolumeMesher.tetrahedra(of: big, maxSize: 1.5, ticket: meshing) }
        let cancelledAt = Moment()
        Self.cancel(waiting, onceMeshing: meshing, afterMilliseconds: 100, noting: cancelledAt)
        // Asked for once the first is meshing, all on plain threads: a task's sleep can be held up by other tests.
        // Whether the first still meshes is read there too, the moment the second gives up.
        let firstStillMeshing = Moment()
        let second = await Self.onThread {
            let deadline = ContinuousClock.now + .seconds(60)
            while !meshing.isMeshing, ContinuousClock.now < deadline { usleep(1000) }
            defer { if meshing.isMeshing { firstStillMeshing.mark() } }
            return try VolumeMesher.tetrahedra(of: small, maxSize: 3, ticket: waiting)
        }
        let at = try #require(cancelledAt.value, "the first mesh never got its turn")
        #expect(second.at - at < .milliseconds(500), "it kept waiting for its turn: \(second.at - at)")
        #expect(throws: CancellationError.self) { try second.result.get() }
        #expect(firstStillMeshing.value != nil, "the first run was stopped too")
        meshing.cancel()
        _ = await first
    }

    /// A mesh triangle cutting a round edge's corner can lean further from every face there than from one elsewhere on the part. It
    /// was given that far one: a bracket's arm was held still at a spot of its edge, as if it were the countersink of a screw.
    @Test func aLeaningTriangleBelongsToAFaceItLiesOn() {
        let near: [SIMD3<Double>] = [SIMD3(0, 0, 0), SIMD3(10, 0, 0), SIMD3(0, 10, 0)]           // facing up
        let far: [SIMD3<Double>] = [SIMD3(60, 0, 0), SIMD3(70, 0, 0), SIMD3(60, 10, 10)]         // facing up and back, 45°
        let surface = SurfaceMesh(positions: near + far, triangles: [SIMD3(0, 1, 2), SIMD3(3, 4, 5)], triangleFace: [1, 2])
        let finder = FaceFinder(surface), leaning = simd_normalize(SIMD3(0.0, -1, 1))
        #expect(finder.face(at: SIMD3(2, 2, -0.1), normal: leaning, within: 1) == 1)
        #expect(finder.face(at: SIMD3(62, 2, 2), normal: leaning, within: 1) == 2)
    }

    /// An M5 bolt from a scissor lift, made finer where it touches its sleeve. The mesher lost its place on it and ended the whole app.
    @Test func aBoltTheMesherGetsLostOnIsStillFilled() throws {
        struct Part: Decodable { var points: [SIMD3<Double>], triangles: [SIMD3<UInt32>], faces: [UInt32], finerAt: [SIMD3<Double>], finerSize: Double, size: Double }
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Parts/bolt-surface.json")
        let p = try JSONDecoder().decode(Part.self, from: Data(contentsOf: file))
        let surface = SurfaceMesh(positions: p.points, triangles: p.triangles, triangleFace: p.faces)
        let names = (0...p.faces.max()!).map { "face \($0)" }
        let m = try VolumeMesher.mesh(surface, faceNames: names, size: p.size, refine: p.finerAt.map { (point: $0, size: p.finerSize) })
        let filled = m.elements.reduce(0.0) { v, e in
            v + TestShapes.signedVolume(m.nodes[Int(e.n[0])], m.nodes[Int(e.n[1])], m.nodes[Int(e.n[2])], m.nodes[Int(e.n[3])])
        }
        let whole = VolumeMesher.volume(of: surface)
        // Elements of 2.2 mm cut across a 5 mm shaft, which takes about 5 % off it.
        #expect(filled > 0.93 * whole && filled < whole, "\(filled) of \(whole) mm³")
    }

    /// Surfaces the mesher got lost on at every size it was tried with: a rack with rounded tooth feet, and an air duct whose square end
    /// turns round (with hair-thin faces between, and with none).
    @Test(arguments: [("rack-surface", 1.0), ("duct-surface", 1.0), ("round-duct-surface", 1.2)])
    func partsWithManySmoothEdgesAreFilled(name: String, finer: Double) throws {
        struct Part: Decodable { var points: [SIMD3<Double>], triangles: [SIMD3<UInt32>], faces: [UInt32], finerAt: [SIMD4<Double>], size: Double }
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Parts/\(name).json")
        let p = try JSONDecoder().decode(Part.self, from: Data(contentsOf: file))
        let surface = SurfaceMesh(positions: p.points, triangles: p.triangles, triangleFace: p.faces)
        let names = (0...p.faces.max()!).map { "face \($0)" }
        let m = try VolumeMesher.mesh(surface, faceNames: names, size: p.size * finer, refine: p.finerAt.map { (point: SIMD3($0.x, $0.y, $0.z), size: $0.w * finer) })
        let filled = m.elements.reduce(0.0) { v, e in
            v + TestShapes.signedVolume(m.nodes[Int(e.n[0])], m.nodes[Int(e.n[1])], m.nodes[Int(e.n[2])], m.nodes[Int(e.n[3])])
        }
        let whole = VolumeMesher.volume(of: surface)
        #expect(abs(filled - whole) < 0.05 * whole, "\(filled) of \(whole) mm³")
        // Every face that a load or a hold would be put on still has about its own size.
        var own = [Double](repeating: 0, count: names.count), got = own
        func area(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) -> Double { simd_length(simd_cross(b - a, c - a)) / 2 }
        for (t, f) in zip(surface.triangles, surface.triangleFace) { own[Int(f)] += area(p.points[Int(t.x)], p.points[Int(t.y)], p.points[Int(t.z)]) }
        for t in m.boundary { got[Int(t.face)] += area(m.nodes[Int(t.n[0])], m.nodes[Int(t.n[1])], m.nodes[Int(t.n[2])]) }
        for f in own.indices where own[f] > 0.02 * own.reduce(0, +) {
            #expect(abs(got[f] - own[f]) < 0.15 * own[f], "face \(f): \(got[f]) of \(own[f]) mm²")
        }
    }

    @Test func aFarTooFineMeshIsRefusedBeforeMeshing() throws {
        let (surface, names) = TestShapes.box(SIMD3(100, 100, 100))
        let start = ContinuousClock.now
        #expect {
            try VolumeMesher.mesh(surface, faceNames: names, size: 0.2)
        } throws: { error in
            if case StressError.tooDetailed = error { return true }
            return false
        }
        #expect(ContinuousClock.now - start < .seconds(1))
    }
}
