// Moving sliced beads from Bambu Studio's bed coordinates back onto the model they were sliced from.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import CADCore

@Suite struct GCodeModelPlacementTests {
    /// A 20 × 10 mm part, two layers of 0.2 mm, centred on a 256 mm bed at (128, 128) as Bambu Studio places it, after a purge
    /// line along the front of the bed that has no feature of its own and must not count.
    private let sliced = """
    M83
    G1 X18 Y-2 Z.2 F42000
    G1 X240 Y-2 E12
    ; CHANGE_LAYER
    ; Z_HEIGHT: 0.2
    ; LAYER_HEIGHT: 0.2
    ; FEATURE: Outer wall
    ; LINE_WIDTH: 0.42
    G1 X118.21 Y123.21 F42000
    G1 X137.79 Y123.21 E.5
    G1 X137.79 Y132.79 E.5
    G1 X118.21 Y132.79 E.5
    G1 X118.21 Y123.21 E.5
    ; CHANGE_LAYER
    ; Z_HEIGHT: 0.4
    ; LAYER_HEIGHT: 0.2
    G1 Z.4
    G1 X118.21 Y123.21 F42000
    G1 X137.79 Y123.21 E.5
    G1 X137.79 Y132.79 E.5
    """

    @Test func theBeadsLandOnTheModelTheyWereSlicedFrom() throws {
        let t = GCodeToolpaths.parse(sliced)
        // The model sits off the origin and above the floor: x -30…-10, y 5…15, z 3…3.4.
        let offset = try #require(t.offset(toModelMin: SIMD3(-30, 5, 3), max: SIMD3(-10, 15, 3.4)))
        #expect(abs(offset.x - -148) < 1e-3 && abs(offset.y - -118) < 1e-3, "centred across: \(offset)")
        #expect(abs(offset.z - 3) < 1e-4, "the first layer's bottom (bed z 0) is the model's bottom: \(offset)")

        let moved = t.translated(by: offset)
        let wall = try #require((0..<moved.count).first { moved.features[$0] == .outerWall })
        let first = moved[wall]
        #expect(abs(first.start.x - -29.79) < 1e-3 && abs(first.start.y - 5.21) < 1e-3, "half a bead inside the corner: \(first.start)")
        #expect(abs(first.start.z - 3.2) < 1e-4, "the bead's top is the layer's top on the model")
        #expect(moved.layerZ.map { ($0 * 1000).rounded() / 1000 } == [3.2, 3.4], "the layers move with the beads")
    }

    @Test func onlyThePrintersOwnLinesGiveNoPlacement() {
        let purgeOnly = GCodeToolpaths.parse("M83\nG1 X18 Y-2 Z.2\nG1 X240 Y-2 E12\n")
        #expect(purgeOnly.count == 1)
        #expect(purgeOnly.offset(toModelMin: .zero, max: SIMD3(10, 10, 10)) == nil)
    }
}
