// Sharp inner corners against printed PLA bars that were really broken: Ahmed and Susmel 2018, "A material length scale-based methodology to
// assess static strength of notched additively manufactured polylactide (PLA)", doi:10.1111/ffe.12746 (accepted version: eprints.whiterose.ac.uk/123322).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import CADStress
import CKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@Suite struct NotchedBarTests {
    typealias Help = StressRunTests

    /// The strength of the paper's plain bars, MPa.
    static let plain = 42.9

    /// One kind of notched bar. `load`: the mean load it broke at, N, over every way its lines were laid.
    struct Bar: CustomStringConvertible, Sendable {
        var description: String
        /// The notch's opening in degrees, how deep, and the bar's whole width and thickness, mm.
        var opening: Double, deep: Double, wide: Double, thick: Double
        var bent: Bool, load: Double
    }

    static let bars = [
        Bar(description: "pulled, 30° crack", opening: 30, deep: 4.2, wide: 24.86, thick: 4.2, bent: false, load: 2826),
        Bar(description: "pulled, 135° notch", opening: 135, deep: 4.8, wide: 25.1, thick: 4.19, bent: false, load: 3114),
        Bar(description: "bent, 30° notch", opening: 30, deep: 9.8, wide: 25.1, thick: 4.26, bent: true, load: 925),
        Bar(description: "bent, 135° notch", opening: 135, deep: 10, wide: 25, thick: 4.16, bent: true, load: 801),
    ]

    /// Lying along x, held at x = 0. Pulled: notched from both sides half way. Bent: notched from one side 25 mm from its end, which is pushed
    /// with half the load, as either half of a bar on two supports 50 mm apart is.
    static func test(_ bar: Bar, load: Double) throws -> (body: BodyResult, setup: StressSetup) {
        let length = 90.0, at = bar.bent ? length - 25 : length / 2, half = bar.wide / 2
        var body = try Help.block("bar", SIMD3(length, bar.wide, bar.thick), at: SIMD3(length / 2, 0, 0)).body
        let open = tan(bar.opening / 2 * .pi / 180) * (bar.deep + 1)
        for side in bar.bent ? [1.0] : [1, -1] {
            let s = try KSketch(frame: Frame(origin: SIMD3(at, 0, -1), normal: SIMD3(0, 0, 1), xAxis: SIMD3(1, 0, 0)))
            let outline = [SIMD2(0, side * (half - bar.deep)), SIMD2(open, side * (half + 1)), SIMD2(-open, side * (half + 1))]
            for i in 0..<3 { try s.addLine("l\(i)", outline[i], outline[(i + 1) % 3]) }
            let region = try #require(try s.buildRegions().first)
            let wedge = try KBody.extrude([s.profile(region.index)], direction: SIMD3(0, 0, 1), distance: bar.thick + 2, featureID: "notch")
            body = try body.boolean(wedge, SK_CUT)
        }
        let made = BodyResult(id: "bar", name: "Bar", body: body)
        let end = try Help.face(made) { $0.x > length - 1e-4 }
        let push = StressPush(faces: [end], amount: bar.bent ? load / 2 : load, unit: .newtons, direction: bar.bent ? .minusY : .plusX)
        return (made, StressSetup(body: "bar", held: [try Help.face(made) { $0.x < 1e-4 }], pushes: [push]))
    }

    /// At the load it broke at (scaled from the paper's plastic to ours) a bar's margin should be 1. Judged 0.7 mm off the corner it was
    /// 0.39 to 0.57: the test called them broken at half of what they held. Above 1 would be calling a broken bar whole.
    @Test(arguments: bars) func aNotchedBarBreaksWhereItReallyDid(_ bar: Bar) throws {
        let (body, setup) = try Self.test(bar, load: bar.load * PrintMaterial.forFilament(line: nil)!.strength / Self.plain)
        let o = try StressRun.run(setup, bodies: [(body, nil)], layersUp: ["bar": SIMD3(0, 0, 1)])
        print("VERIFY \(bar): margin \(o.margin) at the load it broke at")
        #expect(o.margin < 1.05, "\(o.margin)")
        #expect(o.margin > (bar.bent ? 0.48 : 0.75), "\(o.margin)")
    }

    /// An arm out of a plate, 8 times as long as thick, its root at 10 MPa by the beam formula. In a thin one the corner is judged closer in,
    /// or its own bend would be missed. A little is always: 0.7 mm out from the root, a 12 mm arm bends 6 % less.
    @Test(arguments: [1.5, 3, 6, 12, 24]) func anArmReadsWhatItsRootDoesByHand(_ h: Double) throws {
        let wide = 10.0, long = 8 * h, base = max(8, h)
        let plate = try Help.block("plate", SIMD3(base, 20 + wide, 20 + 3 * h), at: SIMD3(base / 2, 0, 0)).body
        let arm = try Help.block("arm", SIMD3(long, wide, h), at: SIMD3(base + long / 2, 0, 10 + h)).body
        let body = BodyResult(id: "a", name: "A", body: try plate.boolean(arm, SK_FUSE))
        let setup = StressSetup(body: "a", held: [try Help.face(body) { $0.x < 1e-4 }],
                                pushes: [StressPush(faces: [try Help.face(body) { $0.x > base + long - 1e-4 }], amount: 10 * wide * h * h / (6 * long),
                                                    unit: .newtons, direction: .down)])
        let o = try StressRun.run(setup, bodies: [(body, nil)], layersUp: ["a": SIMD3(0, 1, 0)])
        let read = o.parts[0].material.strength / o.margin
        print("VERIFY arm \(h) thick: \(read) MPa, by hand 10")
        #expect(read > 9.1 && read < 11.5, "\(read)")
        #expect(StressRun.surface(from: try body.body.tessellate()).surface.sharpInnerEdges().map(\.a)
            == StressRun.surface(from: try body.body.tessellate()).surface.sharpInnerEdges().map(\.a), "the same order every time")
    }

    /// Bambu Studio's gyroid setting reaches the test; any other pattern keeps the careful square of the density.
    @Test func theGyroidSettingIsUsed() {
        func core(_ pattern: String?) -> Double {
            PrintFill(BambuStudioProcess(name: "p", layerHeight: 0.2, lineWidth: 0.42, infill: 0.15, infillPattern: pattern)).core
        }
        #expect(abs(core("gyroid") - 0.0367) < 1e-4)
        #expect([nil, "grid", "cubic"].allSatisfy { abs(core($0) - 0.0225) < 1e-9 })
    }

    /// Only PLA and plain PETG were broken (see PublishedBreakTests for PETG), and printed flat: other plastics, PETG HF and those with fibres
    /// among them, and the bond between the layers, are judged close in.
    @Test(arguments: [("PLA Basic", 2.3), ("PETG Basic", 1.4), ("PETG Translucent", 1.4), ("PETG HF", 0.7), ("PETG-CF", 0.7), ("PET-CF", 0.7), ("ABS", 0.7)])
    func onlyWhatWasBrokenIsJudgedFurtherOff(_ line: String, _ reach: Double) throws {
        let surface = StressRun.surface(from: try Self.test(Self.bars[0], load: 1).body.body.tessellate()).surface
        let edges = StressCorners.edges(surface, try #require(PrintMaterial.forFilament(line: line)))
        #expect(edges.count == 2 && edges.allSatisfy { $0.reach == reach }, "\(edges.map(\.reach))")
    }
}
