// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CKernel
import Foundation
import Testing
import simd
@testable import CADKernel

/// Laying bodies out for printing: the side each one goes down on, and where it sits on the bed.
@Suite struct PrintLayoutTests {
    private let bed = SIMD3<Double>(180, 180, 180)

    private func box(_ w: Double, _ l: Double, _ h: Double, at origin: SIMD3<Double> = .zero, id: String = "b") throws -> KBody {
        try KBody.primitive(.box(width: w, length: l, height: h), on: Frame(origin: origin, normal: SIMD3(0, 0, 1), xAxis: SIMD3(1, 0, 0)), featureID: id)
    }

    /// A 10 mm square stem 20 mm tall under a 40 mm square cap 5 mm thick: as modelled the cap's underside hangs in the air.
    private func mushroom() throws -> KBody {
        try box(10, 10, 20, id: "stem").boolean(try box(40, 40, 5, at: SIMD3(0, 0, 20), id: "cap"), SK_FUSE)
    }

    /// The flat face lying on the bed (z = 0, facing down), if any, and its area.
    private func areaOnBed(_ body: KBody) -> Double {
        PrintLayout.flats(of: body).filter { $0.normal.z < -0.999 && abs($0.hi.z) < 0.01 }.reduce(0) { $0 + $1.area }
    }

    /// The size was measured again each time it was asked for, which the view does on every frame: turning the view in Print stuttered.
    @Test func theBoxOfALaidBodyIsKept() throws {
        let laid = try PrintLayout.laid([mushroom(), box(30, 20, 10, at: SIMD3(5, 6, 7))], bed: bed)
        for body in try PrintLayout.plates(laid, bed: bed, turn: 30).bodies {
            let kept = try #require(body.box), measured = try #require(body.body.measure(.body).bounds)
            #expect(simd_distance(kept.min, measured.min) < 1e-4 && simd_distance(kept.max, measured.max) < 1e-4, "it follows the turns and shifts")
        }
        let one = try #require(laid.first), clock = ContinuousClock()
        let took = clock.measure { for _ in 0..<10_000 { _ = one.size } }
        #expect(took < .milliseconds(200), "10,000 looks took \(took)")
    }

    @Test func aMushroomIsPrintedCapDown() throws {
        let body = try mushroom()
        #expect(PrintLayout.bestDown(of: body, bed: bed) == SIMD3(0, 0, 1))
        let laid = try PrintLayout.laidFlat(body, bed: bed)
        let b = try #require(laid.measure(.body).bounds)
        #expect(abs(b.min.z) < 0.01)
        #expect(abs(b.max.z - 25) < 0.01)
        #expect(abs(areaOnBed(laid) - 1600) < 0.5, "the cap's top is on the bed")
    }

    @Test func aMushroomLyingOnItsSideIsStillPrintedCapDown() throws {
        // The same part turned so its cap points along x: whichever way the kernel turns, the cap must end on the bed.
        let body = try mushroom().rotated(about: .zero, axis: SIMD3(0, 1, 0), angle: .pi / 2)
        let laid = try PrintLayout.laidFlat(body, bed: bed)
        #expect(abs(areaOnBed(laid) - 1600) < 0.5)
        let b = try #require(laid.measure(.body).bounds)
        #expect(abs((b.max.z - b.min.z) - 25) < 0.01)
    }

    /// A headphone stand's saddle was stood on its two tips, with nothing flat on the bed, because every flat side needed some support.
    @Test func nothingIsStoodOnItsTips() {
        func side(_ d: SIMD3<Double>, _ overhang: Double, _ contact: Double, fits: Bool = true) -> PrintLayout.Side { .init(down: d, overhang: overhang, contact: contact, fits: fits) }
        let d = PrintLayout.downs
        let saddle = [side(d[0], 2382, 0), side(d[1], 605, 0), side(d[2], 0, 0), side(d[3], 0, 0), side(d[4], 1404, 4054), side(d[5], 1404, 4054)]
        #expect(PrintLayout.best(saddle).down == d[4])
        // Nor on a corner that is only just flat.
        #expect(PrintLayout.best([side(d[0], 0, 3), side(d[1], 40, 2000)]).down == d[1])
        // A ball has nothing better, and a side that doesn't fit the printer is no reason against the others.
        #expect(PrintLayout.best([side(d[0], 0, 0), side(d[1], 0, 0)]).down == d[0])
        #expect(PrintLayout.best([side(d[0], 0, 20), side(d[1], 0, 9000, fits: false)]).down == d[0])
    }

    @Test func aPlainBlockStaysAsModelled() throws {
        let body = try box(30, 20, 10)
        #expect(PrintLayout.bestDown(of: body, bed: bed) == SIMD3(0, 0, -1))
    }

    @Test func aPartTooTallToStandIsLaidDown() throws {
        let body = try box(20, 20, 100)
        let low = SIMD3<Double>(180, 180, 80)
        let laid = try PrintLayout.laidFlat(body, bed: low)
        let b = try #require(laid.measure(.body).bounds)
        #expect(b.max.z - b.min.z < 21)
    }

    /// DIM-42: on a bed that isn't square a long part is turned a quarter when only that way fits.
    @Test func aPartThatOnlyFitsAcrossTheBedIsTurned() throws {
        let deep = SIMD3<Double>(120, 220, 180)
        let laid = try #require(PrintLayout.arranged([try box(200, 60, 10)], bed: deep).first)
        let b = try #require(laid.measure(.body).bounds)
        #expect(abs((b.max.y - b.min.y) - 200) < 0.01 && abs((b.max.x - b.min.x) - 60) < 0.01)
        #expect(b.min.x >= -0.01 && b.max.x <= 120.01 && b.min.y >= -0.01 && b.max.y <= 220.01, "on the bed: \(b)")
    }

    @Test func bodiesInTheSamePlaceAreSpreadOverTheBed() throws {
        let parts = [try box(30, 30, 10, id: "a"), try box(30, 30, 10, id: "b"), try box(50, 20, 5, id: "c")]
        let arranged = try PrintLayout.arranged(parts, bed: bed)
        let boxes = try arranged.map { try #require($0.measure(.body).bounds) }
        for b in boxes { #expect(abs(b.min.z) < 0.01) }
        for i in boxes.indices {
            for j in boxes.indices where j > i {
                let apart = boxes[i].max.x <= boxes[j].min.x || boxes[j].max.x <= boxes[i].min.x
                    || boxes[i].max.y <= boxes[j].min.y || boxes[j].max.y <= boxes[i].min.y
                #expect(apart, "parts \(i) and \(j) overlap")
            }
        }
        let lo = boxes.map(\.min).reduce(SIMD3(repeating: Double.infinity)) { simd_min($0, $1) }
        let hi = boxes.map(\.max).reduce(SIMD3(repeating: -Double.infinity)) { simd_max($0, $1) }
        #expect(abs((lo.x + hi.x) / 2 - 90) < 0.5 && abs((lo.y + hi.y) / 2 - 90) < 0.5, "centred on the bed")
    }
}
