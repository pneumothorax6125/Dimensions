// The infill's stiffness and stress against the same part with every infill wall drawn in, and its strength against printed cores that were
// really broken: Junaedi et al. 2024 (gyroid, doi:10.3390/polym16121698) and Derevianko et al. 2021 (honeycomb, doi:10.15407/pmach2021.04.071).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import CKernel
import Testing
import simd
@testable import CADStress
@testable import Dimensions

@Suite struct DrawnInfillTests {
    typealias Help = StressRunTests
    static let size = SIMD3<Double>(80, 20, 20), up = SIMD3<Double>(0, 0, 1)

    static var fill: PrintFill {
        var f = PrintFill(wallLoops: 2, lineWidth: 0.42, top: 1, bottom: 0.6, infill: 0.15)
        f.uprightInfill = true
        return f
    }

    /// The bar with its walls, top, bottom and the grid's walls as they are printed: 0.42 mm thick, at 45° and across, 5.6 mm apart.
    static func drawn() throws -> BodyResult {
        let f = fill, solid = try Help.block("a", size, at: SIMD3(size.x / 2, 0, 0)).body
        let inside = SIMD3(size.x - 2 * f.walls, size.y - 2 * f.walls, size.z - f.top - f.bottom)
        var holes = try Help.block("in", inside, at: SIMD3(size.x / 2, 0, f.bottom)).body
        // Every wall as a long thin rectangle, one body after the other.
        let apart = 2 * 0.42 / f.infill, half = 0.5.squareRoot()
        for way in [SIMD2(half, half), SIMD2(half, -half)] {
            let across = SIMD2(-way.y, way.x)
            for i in -14...14 {
                let middle = SIMD2(size.x / 2, 0) + across * (Double(i) + 0.5) * apart
                guard abs(middle.x - size.x / 2) < size.x / 2 + size.y else { continue }
                let sketch = try KSketch(frame: Frame(origin: SIMD3(0, 0, -1), normal: up, xAxis: SIMD3(1, 0, 0)))
                let c = [(-60.0, -0.21), (60, -0.21), (60, 0.21), (-60, 0.21)].map { middle + way * $0.0 + across * $0.1 }
                for k in 0..<4 { try sketch.addLine("l\(k)", c[k], c[(k + 1) % 4]) }
                let region = try #require(try sketch.buildRegions().first)
                holes = try holes.boolean(try KBody.extrude([sketch.profile(region.index)], direction: up, distance: size.z + 2, featureID: "w\(i)\(way.y > 0)"),
                                          SK_CUT)
            }
        }
        return BodyResult(id: "a", name: "A", body: try solid.boolean(holes, SK_CUT))
    }

    /// Held at x = 0, 60 N on the other end.
    static func run(_ body: BodyResult, _ way: StressPush.Direction, _ fill: PrintFill?) throws -> StressOutcome {
        let setup = StressSetup(body: "a", held: [try Help.face(body) { $0.x < 1e-4 }],
                                pushes: [StressPush(faces: [try Help.face(body) { $0.x > size.x - 1e-4 }], amount: 60, unit: .newtons, direction: way)])
        return try StressRun.run(setup, bodies: [(body, nil)], layersUp: ["a": up], fill: fill)
    }

    /// A thick bar bent down (its infill sheared along the layers' way) and sideways (sheared flat).
    @Test(arguments: [StressPush.Direction.down, .minusY]) func aThickBarBendsAsWithItsInfillDrawn(_ way: StressPush.Direction) throws {
        let drawn = try Self.run(try Self.drawn(), way, nil)
        let counted = try Self.run(try Help.block("a", Self.size, at: SIMD3(Self.size.x / 2, 0, 0)), way, Self.fill)
        let m = counted.parts[0].material, f = Self.fill
        // The infill in the middle of the bar, clear of the skin.
        func isInside(_ p: SIMD3<Double>) -> Bool { p.x > 25 && p.x < 55 && abs(p.y) < 10 - f.walls - 0.8 && p.z > f.bottom + 0.8 && p.z < 20 - f.top - 0.8 }
        // Drawn: the walls themselves, clear of where they cross.
        let apart = 2 * 0.42 / f.infill, half = 0.5.squareRoot()
        func fromWall(_ p: SIMD3<Double>, _ side: Double) -> Double {
            let d = (-(p.x - 40) * side * half + p.y * half) / apart - 0.5
            return abs(d - d.rounded()) * apart
        }
        let real = drawn.mesh.nodes.indices.filter { k in
            let p = drawn.mesh.nodes[k]
            return isInside(p) && max(fromWall(p, 1), fromWall(p, -1)) > 1
        }.map { m.equivalent(drawn.result.nodeStress[$0]) }
        let said = counted.mesh.nodes.indices.filter { isInside(counted.mesh.nodes[$0]) }.map { k -> Double in
            let s = counted.result.nodeStress[k]
            return m.equivalent(s) / PrintFill.shearCount(s)  // without what broken cores say about shear
        }.max() ?? 0
        let top = try #require(real.max())
        print("DRAWN \(way): moves \(drawn.result.maxDisplacement), counted \(counted.result.maxDisplacement); worst in the infill \(top), "
            + "counted \(said) MPa; \(drawn.mesh.elements.count) elements, \(real.count) spots")
        #expect(counted.result.maxDisplacement > 0.95 * drawn.result.maxDisplacement, "never much stiffer than it is")
        #expect(counted.result.maxDisplacement < 1.25 * drawn.result.maxDisplacement)
        #expect(said > top && said < 1.5 * top, "\(said) against \(top)")
    }

    /// A bare core sheared until it broke. `held`: MPa over the whole core; `plastic`: MPa, its plastic pulled (35, ours, where it isn't told).
    @Test(arguments: [(0.10, true, 0.43, 50.0), (0.15, true, 0.63, 50), (0.20, true, 1.04, 50), (0.0756, false, 0.497, 35)])
    func aShearedCoreBreaksWhereMeasured(_ core: (infill: Double, gyroid: Bool, held: Double, plastic: Double)) throws {
        var fill = PrintFill(wallLoops: 0, lineWidth: 0.42, top: 0, bottom: 0, infill: core.infill)
        fill.gyroid = core.gyroid; fill.uprightInfill = !core.gyroid; fill.infillLines = []
        var m = try #require(PrintMaterial.forFilament(line: "PLA Basic"))
        m.strength = core.plastic
        // Sheared along the layers' way: the share of solid plastic's stiffness that works, and solid plastic's stress at that slide.
        let share = fill.core + (fill.ribs(up: Self.up)?.slide ?? 0), slide = core.held / share
        let s = fill.infillStress(StressTensor(xx: 0, yy: 0, zz: 0, xy: 0, yz: 0, zx: slide), m, up: Self.up)
        let margin = min(m.strength / m.equivalent(s), m.strength * m.layerFactor / StressRun.layerDemand(s, up: Self.up))
        print("CORE \(core.infill) \(core.gyroid ? "gyroid" : "honeycomb"): margin \(margin) where it broke")
        #expect(margin > 0.75 && margin < 1.1, "\(margin)")
    }
}
