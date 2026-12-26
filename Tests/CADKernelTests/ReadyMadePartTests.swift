// The ready-made parts build, have the sizes their systems ask for, and follow their parameters.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CKernel
import Foundation
import Testing
import simd
@testable import CADKernel

@Suite struct ReadyMadePartTests {
    private func build(_ part: ReadyMadePart, _ values: [String: String] = [:]) throws -> KBody {
        var doc = part.document
        for i in doc.parameters.indices { if let v = values[doc.parameters[i].name] { doc.parameters[i].expression = v } }
        let r = Regenerator.regenerate(doc)
        try #require(r.errors.isEmpty, "\(part): \(r.errors)")
        #expect(r.bodies.count == 1, "\(part): \(r.bodies.map(\.id))")
        return try #require(r.bodies.first).body
    }

    private func size(_ b: KBody) throws -> SIMD3<Double> { try #require(PrintLayout.tightBounds(b).map { $0.max - $0.min }) }

    /// Whether a point is inside the plastic: a line up from it meets an odd number of faces.
    private func isSolid(_ b: KBody, _ p: SIMD3<Double>) throws -> Bool {
        let m = try b.tessellate(linearDeflection: 0.02)
        var hits = 0
        let d = SIMD3(0.0123, 0.0071, 1.0)
        for t in stride(from: 0, to: m.indices.count, by: 3) {
            let q = (0..<3).map { k in let i = Int(m.indices[t + k]) * 3; return SIMD3(Double(m.positions[i]), Double(m.positions[i + 1]), Double(m.positions[i + 2])) }
            let e1 = q[1] - q[0], e2 = q[2] - q[0], h = simd_cross(d, e2), a = simd_dot(e1, h)
            if abs(a) < 1e-12 { continue }
            let s = p - q[0], u = simd_dot(s, h) / a, c = simd_cross(s, e1), v = simd_dot(d, c) / a
            if u >= 0, v >= 0, u + v <= 1, simd_dot(e2, c) / a > 0 { hits += 1 }
        }
        return hits % 2 == 1
    }

    @Test func aBinHasTheGridsSizes() throws {
        let b = try build(.gridBin)
        #expect(simd_distance(try size(b), SIMD3(83.5, 41.5, 21)) < 0.02)
        // Two feet with a gap between them, narrow at the bottom.
        #expect(try isSolid(b, SIMD3(21, 21, 1)))
        #expect(try isSolid(b, SIMD3(63, 21, 1)))
        #expect(try !isSolid(b, SIMD3(42, 21, 1)))
        #expect(try isSolid(b, SIMD3(21 + 18.4, 21, 1.7)), "37.2 mm wide where it is straight")
        #expect(try !isSolid(b, SIMD3(21 + 18.8, 21, 1.7)))
        #expect(try !isSolid(b, SIMD3(21, 21, 12)), "hollow")
        #expect(try isSolid(b, SIMD3(0.8, 21, 12)), "with walls")
        let big = try build(.gridBin, ["CellsWide": "3", "CellsDeep": "2", "HeightSteps": "6"])
        #expect(simd_distance(try size(big), SIMD3(125.5, 83.5, 42)) < 0.02)
        #expect(try isSolid(big, SIMD3(105, 63, 1)), "a foot in the last cell too")
    }

    @Test func aBinDropsIntoTheBaseplate() throws {
        let plate = try build(.gridPlate, ["CellsWide": "2", "CellsDeep": "1"]), bin = try build(.gridBin)
        #expect(simd_distance(try size(plate), SIMD3(84, 42, 4.4)) < 0.02)
        #expect(try !isSolid(plate, SIMD3(21, 21, 1)))
        #expect(try isSolid(plate, SIMD3(42, 21, 1.5)))
        let inside = try plate.boolean(bin.translated(SIMD3(0, 0, 0.001)), SK_COMMON)
        #expect(try inside.tessellate().indices.isEmpty, "they go nowhere through each other")
        _ = try build(.gridPlate, ["CellsWide": "1", "CellsDeep": "1"])
    }

    @Test func theBracketHasFourBoltHoles() throws {
        let b = try build(.cornerBracket)
        #expect(simd_distance(try size(b), SIMD3(40, 40, 20)) < 0.02)
        let holes = b.faceNames.compactMap { try? b.faceCylinder($0) }.filter(\.isHole)
        #expect(holes.count == 4 && holes.allSatisfy { abs($0.radius - 2.75) < 1e-6 && abs($0.length - 5) < 1e-6 }, "\(holes)")
        #expect(holes.allSatisfy { abs($0.start.z - 10) < 1e-6 && (abs($0.start.x - 12) < 1e-6 || abs($0.start.x - 33) < 1e-6 || $0.start.x < 6) }, "in the middle of the extrusion's slot: \(holes.map(\.start))")
        for along in [\SIMD3<Double>.x, \SIMD3<Double>.y] {
            let places = holes.map { $0.start[keyPath: along] }.filter { $0 > 5.5 }.sorted()
            #expect(places.count == 2 && abs(places[0] - 12) < 1e-6 && abs(places[1] - 33) < 1e-6, "clear of the other leg and of the end: \(places)")
        }
        let frames = ["bracket.front", "bracket.left"].map { try? b.faceFrame($0) }
        if holes.count != 4 { Issue.record("\(frames)") }
        let side = PrintLayout.bestDown(of: b, bed: SIMD3(180, 180, 180))
        #expect(side == SIMD3(0, 0, -1), "it prints lying on the side plate")
        _ = try build(.cornerBracket, ["LegLength": "60 mm"])
    }
}
