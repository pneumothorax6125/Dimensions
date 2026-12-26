// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import CADCore

@Suite struct HolePresetTests {
    @Test func presetsHaveUniqueIdsAndGroups() {
        #expect(Set(HolePreset.all.map(\.id)).count == HolePreset.all.count)
        #expect(HolePreset.groups == ["Screw goes through", "Screw cuts into the plastic", "Heat-set insert", "Magnet pocket", "Ball bearing seat"])
    }

    @Test func aBearingRestsOnItsOuterRing() throws {
        let p = try #require(HolePreset.preset("bearing-608"))
        #expect(p.kind == .counterbore && p.headDiameter == "22.2 mm" && p.headDepth == "7 mm" && p.diameter == "16 mm" && p.depth == nil)
        #expect(HolePreset.preset("bearing-608", fit: 0.1)?.headDiameter == "22.1 mm")
    }

    @Test func anInsertPocketIsFlatBottomedAndKeepsWhereTheHoleIs() throws {
        var hole = HoleFeature(face: FaceRef(body: "b", face: "b.end"), u: "12 mm", v: "3 mm", kind: .countersink)
        try #require(HolePreset.preset("M3-insert")).apply(to: &hole)
        #expect(hole.kind == .simple && hole.diameter == "4 mm" && hole.depth == "6.7 mm" && hole.tipAngle == "0 deg")
        #expect(hole.u == "12 mm" && hole.v == "3 mm")
    }

    @Test func aSocketHeadIsCounterboredThrough() throws {
        var hole = HoleFeature(face: FaceRef(body: "b", face: "b.end"), u: "0 mm", v: "0 mm")
        try #require(HolePreset.preset("m3-socket-head")).apply(to: &hole)
        #expect(hole.kind == .counterbore && hole.depth == nil && hole.headDiameter == "6.5 mm" && hole.headDepth == "3.5 mm")
    }

    @Test func aMagnetPocketIsAPushFit() throws {
        let p = try #require(HolePreset.preset("magnet-6x3"))
        #expect(p.diameter == "6.4 mm" && p.depth == "3.2 mm", "at the usual 0.2 mm fit")
    }
}
