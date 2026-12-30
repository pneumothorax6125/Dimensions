// A lid that screws on took two minutes to check and the bar stood still. What makes it quick, and that quick is not wrong.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
@testable import CADKernel
import CKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@MainActor @Suite struct MotionSpeedTests {
    private func cylinder(_ id: String, _ diameter: String, _ height: String) -> Feature {
        Feature(id: id, name: id, .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, height: height, diameter: diameter, operation: .newBody)))
    }

    /// An M16 × 2 rod in a nut made `room` mm bigger, and Turn, which screws the rod up through it.
    private func screw(room: String) throws -> CADDocument {
        var d = CADDocument()
        d.parameters = [Parameter("Turn", "0 deg", unit: .angle)]
        d.features = [cylinder("rod", "16 mm", "30 mm"), cylinder("nut", "30 mm", "12 mm"),
                      Feature(id: "bore", name: "bore", .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, height: "12 mm", diameter: "14 mm",
                                                                                  operation: .cut, target: "nut")))]
        func wall(_ id: String, hole: Bool) throws -> FaceRef {
            let body = try #require(Regenerator.regenerate(d).body(id))
            return FaceRef(body: id, face: try #require(body.faceNames.first { (try? body.faceCylinder($0))?.isHole == hole }))
        }
        let side = try wall("rod", hole: false), hole = try wall("nut", hole: true)
        d.features.append(Feature(id: "t1", name: "t1", .thread(ThreadFeature(face: side, size: "M16x2"))))
        var inside = ThreadFeature(face: hole, size: "M16x2")
        inside.tolerance = room
        inside.toleranceUnit = .distance
        d.features.append(Feature(id: "t2", name: "t2", .thread(inside)))
        d.features.append(Feature(id: "spin", name: "spin", .move(MoveFeature(bodies: ["rod"], dz: "2 mm * Turn / 360 deg", rz: "Turn", rotating: true,
                                                                            pivot: ["0 mm", "0 mm", "0 mm"]))))
        return d
    }

    private func seconds(_ work: () throws -> Void) rethrows -> Double {
        let start = Date()
        try work()
        return Date().timeIntervalSince(start)
    }

    /// Two bodies that stand still were measured again at every position, and those that move three times over: minutes on a gearbox.
    @Test func noTwoBodiesAreMeasuredTwice() throws {
        var d = try screw(room: "0.6")
        d.features.append(Feature(id: "post", name: "post", .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, u: "40 mm", height: "20 mm", diameter: "5 mm", operation: .newBody))))
        var measured: [(KBody, KBody)] = []
        _ = try MotionCheck.run(d, parameter: "Turn", from: "0", to: "90", steps: 3, pairs: [.init("nut", "post"), .init("rod", "nut")], apart: { a, b in
            #expect(!measured.contains { $0.0 === a && $0.1 === b || $0.0 === b && $0.1 === a }, "measured before")
            measured.append((a, b))
            return try a.distance(.body, to: b, .body)
        })
        #expect(measured.count >= 5, "\(measured.count)")  // the rod in the nut at each position, and the nut and the post once
    }

    /// The carrier of a planetary gear turns a millimetre above the gears: how far exactly was worked out at every position, for ten minutes.
    @Test func whatPassesWellClearIsNotMeasuredExactly() throws {
        func post(_ id: String, at u: String) -> Feature {
            Feature(id: id, name: id, .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, u: u, height: "20 mm", diameter: "5 mm", operation: .newBody)))
        }
        var d = CADDocument()
        d.parameters = [Parameter("Up", "0 mm")]
        d.features = [post("one", at: "0 mm"), post("two", at: "6 mm"), post("near", at: "-5.1 mm"),
                      Feature(id: "lift", name: "lift", .move(MoveFeature(bodies: ["one"], dz: "Up")))]
        var measured: [[Double]] = []
        let o = try MotionCheck.run(d, parameter: "Up", from: "0", to: "10", steps: 4, pairs: [], apart: { a, b in
            measured.append([a, b].map { ($0.bounds!.min.x + $0.bounds!.max.x) / 2 }.sorted())
            return try a.distance(.body, to: b, .body)
        })
        #expect(!measured.contains { $0[1] > 5 }, "the one a millimetre away: \(measured)")
        #expect(measured.contains { $0[0] < -5 }, "the one a tenth away still is")
        #expect(!o.clashes && o.tight.map(\.pair) == [.init("one", "near")], "\(o.tight)")
    }

    /// Every body of every position was kept until the check was over: 18 GB on a gearbox.
    @Test func thePositionsBehindItAreLetGo() throws {
        func post(_ id: String, at u: String) -> Feature {
            Feature(id: id, name: id, .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, u: u, height: "20 mm", diameter: "5 mm", operation: .newBody)))
        }
        final class Seen { weak var body: KBody?; init(_ b: KBody) { body = b } }
        var d = CADDocument()
        d.parameters = [Parameter("Up", "0 mm")]
        d.features = [post("one", at: "0 mm"), post("two", at: "5.1 mm"), Feature(id: "lift", name: "lift", .move(MoveFeature(bodies: ["one"], dz: "Up")))]
        var seen: [Seen] = [], most = 0
        _ = try MotionCheck.run(d, parameter: "Up", from: "0", to: "10", steps: 30, pairs: [], keepMeshes: false, apart: { a, b in
            for x in [a, b] where !seen.contains(where: { $0.body === x }) { seen.append(Seen(x)) }
            most = max(most, seen.count { $0.body != nil })
            return try a.distance(.body, to: b, .body)
        })
        #expect(seen.count > 30 && most < 8, "\(most) of \(seen.count) bodies at once")
    }

    /// A gearbox's housing comes after the gears that turn, so it was built anew at every position, and measured anew against everything.
    @Test func whatStandsStillIsMeasuredOnceThoughBuiltAnew() throws {
        func post(_ id: String, at u: String) -> Feature {
            Feature(id: id, name: id, .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, u: u, height: "20 mm", diameter: "5 mm", operation: .newBody)))
        }
        var d = try screw(room: "0.6")
        d.features += [post("one", at: "40 mm"), post("two", at: "46 mm")]
        var posts = 0
        let o = try MotionCheck.run(d, parameter: "Turn", from: "0", to: "90", steps: 3, pairs: [.init("one", "two")], apart: { a, b in
            if [a, b].allSatisfy({ ($0.volume - 392.7).magnitude < 1 }) { posts += 1 }
            return try a.distance(.body, to: b, .body)
        })
        #expect(posts == 1, "\(posts) times")
        #expect(o.steps.allSatisfy { abs(($0.gaps.first?.distance ?? 0) - 1) < 1e-6 } && o.moved == ["rod"], "\(o.moved)")
    }

    /// Check Design asked of every sliver of a thread which end has air beyond it, which it has no use for: half a minute on a vise.
    @Test func checkingAThreadedPartAsksOnlyForWhatItNeeds() throws {
        let nut = try #require(Regenerator.regenerate(try screw(room: "0.6")).body("nut"))
        // (Moved copies: what one has worked out, the other doesn't know.)
        let one = try nut.translated(SIMD3(50, 0, 0)), other = try nut.translated(SIMD3(50, 0, 0))
        var ends: [String: KCylinder] = [:]
        let long = seconds { for f in one.faceNames { ends[f] = try? one.faceCylinder(f) } }
        var data: DesignChecker.BodyData?
        let short = seconds { data = DesignChecker.bodyData(id: "nut", other) }
        let rounds = try #require(data).rounds
        #expect(rounds.count == ends.count && rounds.count > 3)
        for r in rounds {
            let c = try #require(ends.first { r.id.hasSuffix("/" + $0.key) }?.value)
            #expect(abs(r.radius - c.radius) < 1e-9 && abs(r.length - c.length) < 1e-9 && r.isHole == c.isHole)
            let here = [r.start, r.start + r.axis * r.length], there = [c.start, c.start + c.direction * c.length]
            #expect(here.allSatisfy { p in there.contains { simd_distance(p, $0) < 1e-6 } })
        }
        #expect(short < long / 2, "\(short) s against \(long) s")
    }

    /// Turning a thread and drawing it again took as long as the first time.
    @Test func aBodyThatOnlyMovedIsNotDrawnAnew() throws {
        let r = Regenerator.regenerate(try screw(room: "0.6"))
        let nut = try #require(r.body("nut"))
        var mesh = Mesh.empty
        let first = try seconds { mesh = try nut.viewMesh() }
        let axis = simd_normalize(SIMD3<Double>(1, 2, 3))
        let moved = try nut.translated(SIMD3(3, 4, 5)).rotated(about: SIMD3(7, 0, 1), axis: axis, angle: 0.7)
        var after = Mesh.empty
        let second = try seconds { after = try moved.viewMesh() }
        #expect(second < first / 4, "\(second) s against \(first) s")
        // And it is where the body is.
        #expect(after.faceNames == moved.faceNames && after.edgeNames == moved.edgeNames && after.indices == mesh.indices)
        let real = try moved.tessellate(angularDeflection: 0.12)
        for k in 0..<3 {
            let drawn = stride(from: k, to: after.positions.count, by: 3).map { after.positions[$0] }
            let anew = stride(from: k, to: real.positions.count, by: 3).map { real.positions[$0] }
            #expect(abs(drawn.min()! - anew.min()!) < 0.05 && abs(drawn.max()! - anew.max()!) < 0.05, "\(k): \(drawn.min()!) \(anew.min()!)")
        }
    }

    /// Two threads with room between them are told apart without working out what they share; ones that bite are still found.
    @Test func threadsWithRoomAreQuicklyToldApart() throws {
        // (1 mm on the diameter is 0.25 mm square to a thread's slanted sides.)
        let loose = Regenerator.regenerate(try screw(room: "1")), tight = Regenerator.regenerate(try screw(room: "-0.6"))
        #expect(loose.errors.isEmpty && tight.errors.isEmpty, "\(loose.errors) \(tight.errors)")
        let rod = try #require(loose.body("rod")), nut = try #require(loose.body("nut"))
        // (No stopwatch: the triangles are searched in 0.1 s in the app, but slowly in an unoptimised test.)
        var workedOut = 0
        let found = try MotionCheck.overlap(rod, nut, volume: { workedOut += 1; return try $0.measuredVolume() })
        let far = try rod.distance(.body, to: nut, .body).distance, drawn = try apart(rod, nut, by: 0.02)
        #expect(found == nil && workedOut == 0, "\(workedOut) times, \(far) mm apart, as drawn \(drawn)")
        let biting = try #require(tight.body("rod")), bitten = try #require(tight.body("nut"))
        let bite = try MotionCheck.overlap(biting, bitten)
        #expect(bite != nil)
    }

    /// How far apart two threads are: a jar's lid took minutes, nearly all of it on this. The same answer as the slow way, much sooner.
    @Test func theRoomBetweenThreadsIsMeasuredQuickly() throws {
        let r = Regenerator.regenerate(try screw(room: "1"))
        let rod = try #require(r.body("rod")), nut = try #require(r.body("nut"))
        // (No stopwatch here either, see above.)
        let quick = try #require(rod.drawnDistance(to: nut)), exact = try rod.exactDistance(.body, to: nut, .body)
        #expect(abs(quick.distance - exact.distance) < 0.002, "\(quick) against \(exact)")
        #expect(abs(simd_distance(quick.a, quick.b) - quick.distance) < 1e-9)
        #expect(try rod.distance(.body, to: nut, .body) == quick, "and it is the one that is used")
        // Plain bodies get the exact one, crossing edges too.
        let bar = try KBody.primitive(.box(width: 40, length: 2, height: 2), on: Frame(origin: SIMD3(0, 0, 11), normal: SIMD3(0, 0, 1), xAxis: SIMD3(1, 0, 0)), featureID: "bar")
        let block = try box(10, at: 0)
        #expect(abs(try block.distance(.body, to: bar, .body).distance - 1) < 1e-9 && abs((block.drawnDistance(to: bar)?.distance ?? 0) - 1) < 1e-6)
    }

    /// A gear in a plain housing: every edge of its teeth against every edge of the walls, seven seconds for each position of a gearbox.
    @Test func aGearIsQuicklyMeasuredAgainstAPlainBody() throws {
        var s = Sketch()
        var gear = SketchGearDef(teeth: "15", module: "1.5 mm")
        gear.center = s.addPoint(0, 0)
        try s.addGear(gear, ParameterEvaluator.evaluate([]))
        var d = CADDocument()
        d.features = [Feature(id: "sk", name: "sk", .sketch(SketchFeature(plane: .xy, sketch: s)))]
        let region = try #require(Regenerator.regenerate(d).sketches["sk"]?.regions.first)
        let all = ProfileRef(curves: region.tags.split(separator: ",").map(String.init), hintU: region.sample.x, hintV: region.sample.y)
        d.features.append(Feature(id: "gear", name: "gear", .extrude(ExtrudeFeature(sketch: "sk", profiles: [all], extent: .distance("5 mm")))))
        let wheel = try #require(Regenerator.regenerate(d).bodies.first?.body)
        // A tooth's side is straight from floor to ceiling: hundreds of triangles each made everything about a gear slow.
        let drawn = try wheel.viewMesh()
        var each = [Int](repeating: 0, count: drawn.faceNames.count)
        for f in drawn.triangleFace { each[Int(f)] += 1 }
        let sides = zip(each, drawn.faceNames).filter { $0.1.contains(".side.") }.map(\.0)
        #expect(sides.count > 60 && sides.max()! <= 100 && sides.min()! >= 2, "\(sides.max() ?? 0) triangles on one side")
        func corner(_ i: UInt32) -> SIMD3<Double> { let k = Int(i) * 3; return SIMD3(Double(drawn.positions[k]), Double(drawn.positions[k + 1]), Double(drawn.positions[k + 2])) }
        let made = stride(from: 0, to: drawn.indices.count, by: 3).reduce(0.0) { sum, t in
            sum + simd_dot(corner(drawn.indices[t]), simd_cross(corner(drawn.indices[t + 1]), corner(drawn.indices[t + 2]))) / 6
        }
        #expect(abs(made / wheel.volume - 1) < 0.003, "still the same gear: \(made) against \(wheel.volume)")
        func block(_ w: Double, _ h: Double, from z: Double) throws -> KBody {
            try KBody.primitive(.box(width: w, length: w, height: h), on: Frame(origin: SIMD3(0, 0, z), normal: SIMD3(0, 0, 1), xAxis: SIMD3(1, 0, 0)), featureID: "wall")
        }
        let housing = try block(40, 20, from: -5).boolean(try block(30, 20, from: -2), SK_CUT)
        let used = try wheel.distance(.body, to: housing, .body), exact = try wheel.exactDistance(.body, to: housing, .body)
        #expect(used == wheel.drawnDistance(to: housing), "the quick one is used: \(used)")
        #expect(abs(used.distance - exact.distance) < 0.002, "\(used) against \(exact)")
        // Nothing to bring onto the true faces where flat lies above flat: that made it slower than the exact way.
        var refined = 0
        _ = wheel.drawnDistance(to: housing, refining: { refined += 1 })
        #expect(refined == 0, "\(refined) places")
        // Up against the wall it says so too.
        let near = try wheel.translated(SIMD3(2, 0, 0))
        #expect(abs(try near.distance(.body, to: housing, .body).distance - near.exactDistance(.body, to: housing, .body).distance) < 0.002)
    }

    /// Where a bolt goes was worked out anew at every position of a gearbox, though neither the bolt nor its hole had moved.
    @Test func aBoltsHoleIsLookedAtOnce() throws {
        let nut = BodyResult(id: "nut", name: "nut", body: try #require(Regenerator.regenerate(try screw(room: "0.6")).body("nut")))
        let axis = BoltBuilder.Axis(o: SIMD3(0, 0, 12), n: SIMD3(0, 0, 1), x: SIMD3(1, 0, 0))
        var one: [BoltBuilder.Span] = [], two: [BoltBuilder.Span] = []
        let first = try seconds { one = try BoltBuilder.spans(axis, radius: 9, [nut]) }
        // (Another body that moves changes nothing for this one.)
        let post = BodyResult(id: "post", name: "post", body: try box(10, at: 60))
        let again = try seconds { two = try BoltBuilder.spans(axis, radius: 9, [nut, post]).filter { $0.body == "nut" } }
        #expect(!one.isEmpty && one.map(\.lo) == two.map(\.lo) && one.map(\.hi) == two.map(\.hi), "\(one.count) \(two.count)")
        #expect(again < first / 3, "\(first) s, then \(again) s")
        let wider = try BoltBuilder.spans(axis, radius: 12, [nut])
        func reach(_ s: [BoltBuilder.Span]) -> Double { s.flatMap(\.points).map(\.radius).max() ?? 0 }
        #expect(reach(wider) > reach(one) + 2, "another width is looked at by itself")
    }

    /// A thread's sides lean 60°, so 0.2 mm of play each side leaves 0.1 mm square to them. That screws; less still sticks.
    @Test(arguments: [("0.45", true), ("0.25", false)]) func aThreadNeedsHalfTheRoom(room: String, clear: Bool) throws {
        let o = try MotionCheck.run(try screw(room: room), parameter: "Turn", from: "0", to: "90", steps: 2, pairs: [])
        #expect(!o.clashes && MotionCheck.isClear(o) == clear, "\(MotionCheck.verdict(o)) \(MotionCheck.tightLine(o) ?? "")")
    }

    /// The bar moves inside a step too, and never back.
    @Test func theBarGoesOnWithinAStep() throws {
        var seen: [Double] = []
        _ = try MotionCheck.run(try screw(room: "0.6"), parameter: "Turn", from: "0", to: "90", steps: 2, pairs: [], progress: { seen.append($0) })
        #expect(seen.count > 3, "\(seen)")
        #expect(seen == seen.sorted() && abs((seen.last ?? 0) - 1) < 1e-9, "\(seen)")
    }

    // MARK: MeshGap

    private func box(_ size: Double, at z: Double) throws -> KBody {
        try KBody.primitive(.box(width: size, length: size, height: size), on: Frame(origin: SIMD3(0, 0, z), normal: SIMD3(0, 0, 1), xAxis: SIMD3(1, 0, 0)),
                            featureID: "b\(size)\(z)")
    }

    @Test func aSmallBodyInsideABigOneIsNotApart() throws {
        let big = try box(20, at: 0), small = try box(4, at: 8)
        #expect(try !apart(big, small, by: 0.1), "it lies in the material")
        #expect(try !apart(small, big, by: 0.1))
        let hollow = try big.boolean(try box(10, at: 5), SK_CUT)
        #expect(try apart(hollow, small, by: 0.1), "it lies in the hollow")
    }

    private func apart(_ a: KBody, _ b: KBody, by gap: Double) throws -> Bool {
        let (ma, mb) = (try a.viewMesh(), try b.viewMesh())
        return MeshGap.clear(ma, mb, by: gap)
    }

    @Test func theGapIsKept() throws {
        let low = try box(10, at: 0)
        let high = try box(10, at: 10.2), close = try box(10, at: 10.1)
        #expect(try apart(low, high, by: 0.12))
        #expect(try !apart(low, close, by: 0.12))
        // Crossing without a corner of either near the other.
        let bar = try KBody.primitive(.box(width: 40, length: 2, height: 2), on: Frame(origin: SIMD3(0, 0, 4), normal: SIMD3(0, 0, 1), xAxis: SIMD3(1, 0, 0)), featureID: "bar")
        #expect(try !apart(low, bar, by: 0.12))
    }
}
