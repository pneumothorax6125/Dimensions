// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import CADKernel

@Suite struct HardwareListTests {
    typealias Base = NewFeatureTests

    private func list(_ features: [Feature]) throws -> [HardwareItem] {
        var d = CADDocument()
        d.features = features
        return try Base.regen(features).hardware(of: d)
    }

    private func hole(_ preset: String, id: FeatureID = "h", u: Double = 20, v: Double = 20) throws -> Feature {
        var h = HoleFeature(face: FaceRef(body: "b", face: "b.top"), u: "\(u) mm", v: "\(v) mm")
        try #require(HolePreset.preset(preset)).apply(to: &h)
        return Feature(id: id, name: id, .hole(h))
    }

    @Test func aBoltWithItsNutAndWasherIsListed() throws {
        let items = try list([BoltTests.block(10), BoltTests.bolt { $0.nut = .surface; $0.washer = true }])
        #expect(items.map(\.kind) == [.screw, .washer, .nut], "\(items)")
        #expect(items[0].name.hasPrefix("M3 × ") && items[0].name.hasSuffix(" mm socket head screw") && items[0].count == 1)
        #expect(items[1] == .init(kind: .washer, name: "M3 washer", count: 2))
        #expect(items[2] == .init(kind: .nut, name: "M3 nut", count: 1))
    }

    @Test func magnetsBearingsAndInsertsComeFromTheirHoles() throws {
        #expect(try list([BoltTests.block(20), hole("magnet-6x2")]) == [.init(kind: .magnet, name: "6 × 2 mm magnet", count: 1)])
        #expect(try list([BoltTests.block(20), hole("bearing-608")]).map(\.kind) == [.bearing])
        let insert = try list([BoltTests.block(20), hole("m3-insert")])
        #expect(insert.first { $0.kind == .insert }?.name.hasPrefix("M3 heat-set insert") == true)
        #expect(insert.first { $0.kind == .screw }?.note != nil, "a screw goes in it, its length isn't known")
    }

    @Test func repeatedHolesAreCounted() throws {
        let pattern = Feature(id: "p", name: "p", .pattern(PatternFeature(kind: .linear, bodies: [], count: "3", spacing: "8 mm", features: ["h"])))
        let items = try list([BoltTests.block(20), hole("magnet-5x2", u: 8), pattern])
        #expect(items.first?.count == 3, "\(items)")
    }

    @Test func aPlainHoleNeedsNothing() throws {
        let h = Feature(id: "h", name: "h", .hole(HoleFeature(face: FaceRef(body: "b", face: "b.top"), u: "20 mm", v: "20 mm")))
        #expect(try list([BoltTests.block(20), h]).isEmpty)
    }

    /// A lid's clearance hole and the hole under it are for one screw, and a bolt placed there is that screw.
    @Test func aScrewIsNotCountedTwice() throws {
        let one = try list([BoltTests.block(20), hole("m3-clearance", id: "h1", u: 10), hole("m3-into-plastic", id: "h2", u: 30)])
        #expect(one.filter { $0.kind == .screw }.map(\.count) == [1])
    }
}
