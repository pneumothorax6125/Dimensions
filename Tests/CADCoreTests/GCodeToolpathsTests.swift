// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import CADCore

/// Reading the extrusion moves out of sliced G-code, in the comment dialect Bambu Studio writes.
@Suite struct GCodeToolpathsTests {
    /// Two layers the way Bambu Studio writes them: a wipe and a retract between features, a Z hop as a helical travel arc,
    /// and the unretract that does not move.
    private let twoLayers = """
    ; HEADER_BLOCK_START
    ; total layer number: 2
    ; layer_height = 0.2
    M83 ; use relative distances for extrusion
    ; CHANGE_LAYER
    ; Z_HEIGHT: 0.2
    ; LAYER_HEIGHT: 0.2
    G1 X0 Y0 Z.2 F42000
    G1 E.8 F1800
    ; FEATURE: Outer wall
    ; LINE_WIDTH: 0.42
    G1 X10 Y0 E.5
    G1 X10 Y10 E.5 ; a comment after the move
    G1 X0 Y10 E.5
    G1 X0 Y0 E.5
    ; WIPE_START
    G1 X2 Y0 E-.3
    ; WIPE_END
    G1 E-.04 F1800
    ; FEATURE: Inner wall
    ; LINE_WIDTH: 0.45
    G1 X1 Y1 F42000
    G1 E.8
    G1 X9 Y1 E.4
    ; CHANGE_LAYER
    ; Z_HEIGHT: 0.4
    ; LAYER_HEIGHT: 0.2
    G17
    G3 Z.6 I-.858 J.863 P1  F42000
    G1 X5 Y5 Z.6
    G1 Z.4
    G1 E.8 F1800
    ; FEATURE: Top surface
    ; LINE_WIDTH: 0.42
    G1 X6 Y5 E.1
    G1 X6 Y6 E.1
    """

    @Test func readsSegmentsFeaturesWidthsAndLayers() {
        let t = GCodeToolpaths.parse(twoLayers)
        #expect(t.count == 7)
        #expect(t.layerCount == 2)
        #expect(t.layerZ == [0.2, 0.4])
        #expect(t.features == [.outerWall, .outerWall, .outerWall, .outerWall, .innerWall, .topSurface, .topSurface])
        #expect(t.layers == [0, 0, 0, 0, 0, 1, 1])
        #expect(t.widths == [0.42, 0.42, 0.42, 0.42, 0.45, 0.42, 0.42])
        #expect(t.heights.allSatisfy { $0 == 0.2 })
        #expect(t[0].start == SIMD3(0, 0, 0.2) && t[0].end == SIMD3(10, 0, 0.2))
        #expect(t[4].start == SIMD3(1, 1, 0.2) && t[4].end == SIMD3(9, 1, 0.2))
        // The Z hop's helical arc only travels; the top surface is laid at the layer's own height after it.
        #expect(t[5].start == SIMD3(5, 5, 0.4) && t[6].end == SIMD3(6, 6, 0.4))
    }

    @Test func wipesRetractsAndTravelsAreNotBeads() {
        let t = GCodeToolpaths.parse(twoLayers)
        // The wipe ends at x = 2 with negative E; no segment may end there.
        for i in 0..<t.count { #expect(t[i].end != SIMD3(2, 0, 0.2)) }
    }

    @Test func absoluteExtrusionAndResets() {
        let t = GCodeToolpaths.parse("""
        M82
        G92 E0
        ; FEATURE: Outer wall
        G1 X0 Y0 Z.2
        G1 X10 E1
        G1 X20 E1
        G1 X30 E2
        G92 E0
        G1 X40 E.5
        G1 X50 E.4
        M83
        G1 X60 E.3
        """)
        // 0→10 extrudes, 10→20 does not (E unchanged), 20→30 extrudes, the reset makes 30→40 extrude 0.5,
        // 40→50 goes back (a retract), and after M83 the E is a step of its own.
        #expect(t.count == 4)
        #expect((0..<t.count).map { t[$0].end.x } == [10, 30, 40, 60])
    }

    @Test func arcsAreBrokenIntoShortChords() throws {
        let t = GCodeToolpaths.parse("""
        M83
        ; FEATURE: Outer wall
        G1 X10 Y0 Z.2
        G3 X0 Y10 I-10 J0 E1
        G1 X10 Y0
        G2 X0 Y-10 I-10 J0 E1
        """)
        let ccw = (0..<t.count).filter { t[$0].end.y > 0 || t[$0].start.y > 0 }
        let cw = (0..<t.count).filter { t[$0].end.y < 0 }
        #expect(ccw.count > 8, "a quarter turn of radius 10 needs many chords to stay within a hundredth of a mm")
        #expect(cw.count == ccw.count)
        #expect(t[try #require(ccw.first)].start == SIMD3(10, 0, 0.2))
        let last = t[try #require(ccw.last)].end
        #expect(abs(last.x) < 1e-4 && abs(last.y - 10) < 1e-4)
        for i in 0..<t.count {
            let p = t[i].end
            #expect(abs((p.x * p.x + p.y * p.y).squareRoot() - 10) < 1e-3)
            // Counter-clockwise from +x to +y stays in the first quadrant; clockwise to -y stays in the fourth.
            #expect(p.x > -1e-4)
        }
    }

    @Test func featureNames() {
        #expect(GCodeToolpaths.Feature(name: "Outer wall") == .outerWall)
        #expect(GCodeToolpaths.Feature(name: "Inner wall") == .innerWall)
        #expect(GCodeToolpaths.Feature(name: "Overhang wall") == .overhangWall)
        #expect(GCodeToolpaths.Feature(name: "Top surface") == .topSurface)
        #expect(GCodeToolpaths.Feature(name: "Bottom surface") == .bottomSurface)
        #expect(GCodeToolpaths.Feature(name: "Sparse infill") == .sparseInfill)
        #expect(GCodeToolpaths.Feature(name: "Internal solid infill") == .internalSolidInfill)
        #expect(GCodeToolpaths.Feature(name: "Ironing") == .ironing)
        #expect(GCodeToolpaths.Feature(name: "Bridge") == .bridge)
        #expect(GCodeToolpaths.Feature(name: "Gap infill") == .gapInfill)
        #expect(GCodeToolpaths.Feature(name: "Support") == .support)
        #expect(GCodeToolpaths.Feature(name: "Support interface") == .supportInterface)
        #expect(GCodeToolpaths.Feature(name: "Prime tower") == .primeTower)
        #expect(GCodeToolpaths.Feature(name: "Floating vertical shell") == .other)
        #expect(GCodeToolpaths.Feature(name: "Custom") == .other)
    }

    @Test func orcaStyleCommentsAreReadToo() {
        let t = GCodeToolpaths.parse("""
        M83
        ;LAYER_CHANGE
        ;Z:0.3
        ;HEIGHT:0.3
        ;TYPE:Outer wall
        ;WIDTH:0.5
        G1 X0 Y0 Z.3
        G1 X5 Y0 E.2
        """)
        #expect(t.count == 1 && t.features == [.outerWall] && t.widths == [0.5] && t.heights == [0.3] && t.layerZ == [0.3])
    }

    @Test func visibleKeepsTheOutsideAndSeamsAreLoopStarts() {
        let t = GCodeToolpaths.parse(twoLayers)
        let v = t.visible
        #expect(v.features == [.outerWall, .outerWall, .outerWall, .outerWall, .topSurface, .topSurface])
        #expect(v.layerZ == t.layerZ)
        let seams = t.seams()
        #expect(seams.count == 1)
        #expect(seams.first?.layer == 0 && seams.first?.point == SIMD3(0, 0, 0.2))
    }
}
