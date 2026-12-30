// The strength test against printed parts that others really broke, PETG above all (NotchedBarTests has the first PLA bars). Only the papers'
// numbers are used:
// - PETG bars on two supports, 20 × 10 mm, slotted half through: Khosravani, Soltani, Ayatollahi and Reinicke 2025, "Fracture Characteristics of
//   3D-Printed Polymer Parts: Role of Manufacturing Process", doi:10.3390/jmmp9100339 (CC BY 4.0). Means of five bars each.
// - PLA and PETG half discs on two supports, 10 to 40 mm in radius and 6 mm thick, cracked half through: Marșavina, Marghitas and Vălean 2022,
//   "Size effect in PLA and PETG specimens obtained using FDM", doi:10.1016/j.prostr.2022.12.160. Means of five discs each.
// All were solid and printed lying flat.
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

@Suite struct PublishedBreakTests {
    typealias Help = StressRunTests

    /// `load`: the mean load it broke at, N. `plain`: the strength of the same paper's plain bars, MPa.
    struct Slotted: CustomStringConvertible, Sendable {
        var description: String
        var rounded: Bool, load: Double, plain: Double
    }
    static let slotted = [
        Slotted(description: "PETG bar, printed slot, lines at 0/90°", rounded: false, load: 599, plain: 33.1),
        Slotted(description: "PETG bar, printed slot, lines at ±45°", rounded: false, load: 545, plain: 29.9),
        Slotted(description: "PETG bar, milled slot, lines at 0/90°", rounded: true, load: 417, plain: 33.1),
        Slotted(description: "PETG bar, milled slot, lines at ±45°", rounded: true, load: 440, plain: 29.9),
    ]

    struct Disc: CustomStringConvertible, Sendable {
        var filament: String, plain: Double, radius: Double
        /// The paper's nominal stress at the load it broke at: 6 M / (thickness × radius²), M = load × span / 4, span = 1.6 × radius.
        var nominal: Double
        var load: Double { nominal * 6 * radius * radius / 6 * 4 / (1.6 * radius) }
        var description: String { "\(filament) half disc, radius \(Int(radius))" }
    }
    static let discs = [
        Disc(filament: "PLA Basic", plain: 50, radius: 10, nominal: 37.66),
        Disc(filament: "PLA Basic", plain: 50, radius: 20, nominal: 30.84),
        Disc(filament: "PLA Basic", plain: 50, radius: 30, nominal: 21.44),
        Disc(filament: "PLA Basic", plain: 50, radius: 40, nominal: 18.25),
        Disc(filament: "PETG Basic", plain: 52.7, radius: 10, nominal: 37.23),
        Disc(filament: "PETG Basic", plain: 52.7, radius: 20, nominal: 32.56),
        Disc(filament: "PETG Basic", plain: 52.7, radius: 30, nominal: 25.53),
        Disc(filament: "PETG Basic", plain: 52.7, radius: 40, nominal: 22.43),
    ]

    static func cut(_ body: KBody, at: Double, _ draw: (KSketch) throws -> Void, thick: Double) throws -> KBody {
        let s = try KSketch(frame: Frame(origin: SIMD3(at, 0, -1), normal: SIMD3(0, 0, 1), xAxis: SIMD3(1, 0, 0)))
        try draw(s)
        let region = try #require(try s.buildRegions().first)
        return try body.boolean(KBody.extrude([s.profile(region.index)], direction: SIMD3(0, 0, 1), distance: thick + 2, featureID: "slot"), SK_CUT)
    }

    /// Half of the bar on its two supports 80 mm apart: held far from the slot, and pushed with half the load 40 mm from it.
    @Test(arguments: slotted) func aSlottedPETGBar(_ bar: Slotted) throws {
        let length = 100.0, at = length - 40
        let whole = try Help.block("bar", SIMD3(length, 20, 10), at: SIMD3(length / 2, 0, 0)).body
        let body = BodyResult(id: "bar", name: "Bar", body: try Self.cut(whole, at: at, { s in
            // 1 mm wide, from the bar's upper side (y = 10) down to its middle.
            let foot = bar.rounded ? 0.5 : 0
            try s.addLine("left", SIMD2(-0.5, 11), SIMD2(-0.5, foot))
            if bar.rounded {
                try s.addArc("foot", center: SIMD2(0, 0.5), radius: 0.5, from: .pi, to: 2 * .pi)
            } else {
                try s.addLine("foot", SIMD2(-0.5, 0), SIMD2(0.5, 0))
            }
            try s.addLine("right", SIMD2(0.5, foot), SIMD2(0.5, 11))
            try s.addLine("top", SIMD2(0.5, 11), SIMD2(-0.5, 11))
        }, thick: 10))
        let petg = try #require(PrintMaterial.forFilament(line: "PETG Basic"))
        let setup = StressSetup(body: "bar", held: [try Help.face(body) { $0.x < 1e-4 }], pushes: [
            StressPush(faces: [try Help.face(body) { $0.x > length - 1e-4 }], amount: bar.load / 2 * petg.strength / bar.plain, unit: .newtons,
                       direction: .minusY)])
        let o = try StressRun.run(setup, bodies: [(body, "PETG Basic")], layersUp: ["bar": SIMD3(0, 0, 1)])
        // The bar's other side is squeezed, and reads worse than the slot, so the slot is read on its own: as far off it as the app judges it.
        let surface = StressRun.surface(from: try body.body.tessellate()).surface
        let edges = bar.rounded ? StressCorners.roundings(surface, petg, size: o.diagonal) : StressCorners.edges(surface, petg)
        let foot = edges.filter { abs($0.a.x - at) < 1 && abs($0.a.y) < 1 }
        try #require(!foot.isEmpty)
        let worst = try #require(o.mesh.nodes.indices.lazy.filter { k in
            let p = o.mesh.nodes[k]
            return abs(p.x - at) < 5 && abs(p.y) < 5 && foot.allSatisfy { StressCorners.distance(p, $0) >= $0.reach }
        }.map { petg.equivalent(o.result.nodeStress[$0]) }.max())
        let slot = petg.strength / worst
        print("VERIFY \(bar): at the load it broke at, margin \(slot) at the slot, judged \(foot[0].reach) mm off it, and \(o.margin) in all")
        #expect(o.margin < 1.05, "\(o.margin)")
        #expect(slot < 1.05, "\(slot)")
        #expect(o.margin > 0.52, "far too careful: \(o.margin)")  // 0.47 judged 0.7 mm off the corner
    }

    /// A half disc standing on its flat side (y = 0), cracked up from there to half its radius. Pressed on at the top, on two supports: held at the
    /// top here, and pushed up at the supports, through small pads.
    @Test(arguments: discs) func aCrackedHalfDisc(_ disc: Disc) throws {
        let r = disc.radius, thick = 6.0
        let s = try KSketch(frame: Frame(origin: .zero, normal: SIMD3(0, 0, 1), xAxis: SIMD3(1, 0, 0)))
        try s.addLine("flat", SIMD2(-r, 0), SIMD2(r, 0))
        try s.addArc("round", center: .zero, radius: r, from: 0, to: .pi)
        let region = try #require(try s.buildRegions().first)
        var body = try KBody.extrude([s.profile(region.index)], direction: SIMD3(0, 0, 1), distance: thick, featureID: "disc")
        for x in [-0.8 * r, 0.8 * r] {
            body = try body.boolean(Help.block("foot", SIMD3(0.2 * r, 1.5, thick), at: SIMD3(x, -0.25, 0)).body, SK_FUSE)
        }
        // A flat to hold it by, 0.35 of the radius wide. (A pad there made a corner of its own, worse than the crack in the small discs.)
        let top = 0.985 * r
        body = try body.boolean(Help.block("top", SIMD3(r, r, thick + 2), at: SIMD3(0, top + r / 2, -1)).body, SK_CUT)
        body = try Self.cut(body, at: 0, { s in
            let outline = [SIMD2(0, r / 2), SIMD2(-0.5, -1), SIMD2(0.5, -1)]
            for i in 0..<3 { try s.addLine("l\(i)", outline[i], outline[(i + 1) % 3]) }
        }, thick: thick)
        let made = BodyResult(id: "disc", name: "Disc", body: body)
        let ours = try #require(PrintMaterial.forFilament(line: disc.filament))
        let feet = [try Help.face(made) { $0.y < -0.999 && $0.x < 0 }, try Help.face(made) { $0.y < -0.999 && $0.x > 0 }]
        let setup = StressSetup(body: "disc", held: [try Help.face(made) { $0.y > top - 1e-4 }], pushes: [
            StressPush(faces: feet, amount: disc.load * ours.strength / disc.plain, unit: .newtons, direction: .plusY)])
        let o = try StressRun.run(setup, bodies: [(made, disc.filament)], layersUp: ["disc": SIMD3(0, 0, 1)])
        // Some discs read worse beside where they are held, so the crack is read on its own: as far off it as the app judges it.
        let end = SIMD2(0, r / 2), edges = StressCorners.edges(StressRun.surface(from: try body.tessellate()).surface, ours)
        let reach = try #require(edges.first { abs($0.a.x) < 0.01 && abs($0.a.y - r / 2) < 0.01 }?.reach)
        let worst = try #require(o.mesh.nodes.indices.lazy.filter {
            let p = SIMD2(o.mesh.nodes[$0].x, o.mesh.nodes[$0].y)
            return simd_distance(p, end) >= reach && abs(p.x) < 0.25 * r && abs(p.y - r / 2) < 0.25 * r
        }.map { ours.equivalent(o.result.nodeStress[$0]) }.max())
        let crack = ours.strength / worst
        print("VERIFY \(disc): broke at \(disc.load) N, margin \(crack) at the crack, judged \(reach) mm off it, and \(o.margin) in all")
        #expect(o.margin < 1.05, "\(o.margin)")
        #expect(crack < 1.05, "\(crack)")
        #expect(crack > 0.5, "far too careful: \(crack)")  // PETG 0.45 to 0.50 judged 0.7 mm off
    }
}
