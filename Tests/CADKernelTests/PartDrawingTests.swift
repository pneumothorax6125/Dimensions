// The three views of a part as lines, its holes, and the sizes measured on them.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import simd
import Testing
@testable import CADKernel

@Suite struct PartDrawingTests {
    private func box(_ w: Double, _ l: Double, _ h: Double, at o: SIMD3<Double> = .zero, _ id: String = "b") throws -> KBody {
        try KBody.primitive(.box(width: w, length: l, height: h), on: Frame(origin: o, normal: SIMD3(0, 0, 1), xAxis: SIMD3(1, 0, 0)), featureID: id)
    }
    private func shown(_ bodies: KBody...) -> [BodyResult] { bodies.enumerated().map { BodyResult(id: "b\($0)", name: "b\($0)", body: $1) } }

    private func extent(_ lines: [DrawingLine]) -> SIMD2<Double> {
        let p = lines.flatMap(\.points)
        return p.reduce(SIMD2(repeating: -.infinity)) { simd_max($0, $1) } - p.reduce(SIMD2(repeating: .infinity)) { simd_min($0, $1) }
    }

    @Test func aBoxIsThreeRectangles() throws {
        let d = try PartDrawing(shown(box(40, 30, 20)))
        #expect(simd_length(d.extent - SIMD3(40, 30, 20)) < 1e-6)
        for (view, size) in [(DrawingView.front, SIMD2(40.0, 20.0)), (.top, SIMD2(40, 30)), (.right, SIMD2(30, 20))] {
            let lines = try #require(d.lines[view])
            #expect(simd_length(extent(lines) - size) < 1e-6)
            #expect(lines.allSatisfy { !$0.hidden },"what is behind a line is not drawn again")
            let length = lines.flatMap { zip($0.points, $0.points.dropFirst()).map { simd_length($1 - $0) } }.reduce(0, +)
            #expect(abs(length - 2 * (size.x + size.y)) < 1e-6, "each side once")
        }
        #expect(d.holes.isEmpty && d.roundAbout == nil)
    }

    /// The right side is seen with the front of the part on its left.
    @Test func theViewsAreTheRightWayRound() throws {
        // A small block on the right (+x) front (-y) corner of a plate.
        let d = try PartDrawing(shown(box(40, 30, 5), box(10, 10, 10, at: SIMD3(15, -10, 5), "c")))
        let high = { (v: DrawingView) in d.lines[v]!.filter { !$0.hidden }.flatMap(\.points).filter { $0.y > 14.9 }.map(\.x) }
        let lowX = { (v: DrawingView) in d.lines[v]!.flatMap(\.points).map(\.x).min()! }
        #expect((high(.front).min() ?? 0) - lowX(.front) > 29.9)
        #expect((high(.right).max() ?? 99) - lowX(.right) < 10.1)
    }

    @Test func holesAreHiddenFromTheSideAndCountedFromAbove() throws {
        let result = Regenerator.regenerate(.ribDemo())
        let d = try PartDrawing(result.bodies)
        #expect(d.holes.count == 1 && d.holes[0].centers.count == 2 && d.holes[0].bores == [.init(diameter: 6)])
        let dashed = DrawingView.allCases.filter { v in d.lines[v]!.contains { $0.hidden } }
        #expect(!dashed.isEmpty)
    }

    @Test func aRoundPartIsKnownAsOne() throws {
        let rod = try KBody.primitive(.cylinder(diameter: 12, height: 30), on: .xy, featureID: "c")
        let d = try PartDrawing(shown(rod))
        #expect(d.roundAbout == 2 && d.holes.isEmpty, "the outside of a rod is no hole")
        #expect(simd_length(d.extent - SIMD3(12, 12, 30)) < 1e-6)
    }

    /// The quick way (parts with threads) shows the same part.
    @Test func theQuickWayAgrees() throws {
        for body in [try box(40, 30, 20), try KBody.primitive(.cylinder(diameter: 12, height: 30), on: .xy, featureID: "c")] {
            let exact = try PartDrawing(shown(body), quick: false), quick = try PartDrawing(shown(body), quick: true)
            for v in DrawingView.allCases { #expect(simd_length(extent(exact.lines[v]!) - extent(quick.lines[v]!)) < 0.05) }
            #expect(simd_length(exact.extent - quick.extent) < 1e-9, "sizes are measured, not drawn")
        }
    }

    /// Exact, this rod takes 15 seconds: it must be noticed as one for the quick way.
    @Test func aThreadedRodIsDrawnTheQuickWay() throws {
        let rod = try KBody.primitive(.cylinder(diameter: 12, height: 30), on: .xy, featureID: "c")
            .thread(face: "c.side", majorDiameter: 12, pitch: 1.75, length: 20, flipped: false, leftHanded: false, featureID: "t")
        let clock = ContinuousClock(), start = clock.now
        let d = try PartDrawing(shown(rod))
        #expect(clock.now - start < .seconds(8))
        #expect(abs(d.extent.z - 30) < 1e-6 && d.lines[.front]!.count > 10)
    }

    /// An imported mesh is all small flat faces. Only the ones that meet at a real corner make a line.
    @Test func anImportedMeshIsDrawnByItsOutline() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("drawing-\(UUID().uuidString).stl")
        defer { try? FileManager.default.removeItem(at: url) }
        try KBody.exportSTL([KBody.primitive(.sphere(diameter: 20), on: .xy, featureID: "s")], to: url)
        let ball = try KBody.importSTL(Data(contentsOf: url), featureID: "i")
        #expect(ball.faceNames.count > 300)
        let d = try PartDrawing(shown(ball))
        for v in DrawingView.allCases {
            let size = extent(d.lines[v]!)
            #expect(abs(size.x - 20) < 0.3 && abs(size.y - 20) < 0.3)
            let length = d.lines[v]!.flatMap { zip($0.points, $0.points.dropFirst()).map { simd_length($1 - $0) } }.reduce(0, +)
            #expect(length < 1.5 * 20 * .pi, "\(v): \(length) mm of lines, the circle alone is 63")
        }
    }

    @Test func sizesAreMeasuredAsTheViewShowsThem() throws {
        let d = try PartDrawing(shown(box(40, 30, 20)))
        func spot(_ x: Double, _ y: Double, _ z: Double) throws -> DrawingSpot {
            for e in d.edges {
                for p in [DrawingSpot.Place.start, .end] {
                    if let at = e.point(p, in: .front), simd_length(at - SIMD3(x, y, z)) < 1e-6 { return .init(edge: e.ref, place: p) }
                }
            }
            throw CocoaError(.featureUnsupported)
        }
        let lo = d.lo, a = try spot(lo.x, lo.y, lo.z), b = try spot(lo.x + 40, lo.y + 30, lo.z + 20)
        func value(_ v: DrawingView, _ k: DrawingSize.Kind) -> Double {
            if case .between(_, _, let x)? = d.measure(DrawingSize(view: v, kind: k, from: a, to: b)) { x } else { .nan }
        }
        #expect(abs(value(.front, .across) - 40) < 1e-6 && abs(value(.right, .across) - 30) < 1e-6 && abs(value(.top, .up) - 30) < 1e-6)
        let gone = DrawingSpot(edge: EdgeRef(body: "b0", edge: "gone"), place: .start)
        #expect(d.measure(DrawingSize(view: .front, kind: .across, from: a, to: gone)) == nil, "nothing rather than a wrong number")
    }
}
