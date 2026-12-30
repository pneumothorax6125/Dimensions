// Found by making a scissor lift longer: its slot refused to follow.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Testing
@testable import CADCore

/// Sizes that change a lot at once: the sketch takes them in steps when one jump ends nowhere.
@Suite struct LongChangeTests {
    /// The slot of the lift's top: 8.4 high with corners of 4, so its ends are straight for only 0.4 mm.
    private func slot() throws -> (sketch: Sketch, values: [EntityID: Double], corners: [EntityID]) {
        var s = Sketch()
        let drawn = s.addCenterRoundedRectangle(center: SketchSnap(SIMD2(124.8, 0)), corner: SketchSnap(SIMD2(157.6, 4.2)), radius: 4, expression: "4 mm")
        let made = try #require(drawn)
        let middle = try #require(s.points.first { !$0.fixed && abs($0.x - 124.8) < 1e-9 && abs($0.y) < 1e-9 }).id
        s.dimension(.distance(made.corners[0], made.corners[1]), "65.6 mm", id: "width")
        s.dimension(.distance(made.corners[1], made.corners[2]), "8.4 mm", id: "height")
        s.dimension(.horizontalDistance("origin", middle), "124.8 mm", id: "x")
        s.dimension(.verticalDistance("origin", middle), "0 mm", id: "y")
        return (s, s.dimensionValues(ParameterValues()), made.corners)
    }

    @Test func aSlotGetsLongerAndMovesAtOnce() throws {
        var (s, values, _) = try slot()
        values["width"] = 80
        values["x"] = 156
        let r = SketchSolver.solveLocally(&s, dimensionValues: values)
        #expect(r.status == .solved, "residual \(r.maxResidual)")
        let xs = s.points.filter { !$0.fixed }.map(\.x)
        #expect(abs((xs.min() ?? 0) - 116) < 1e-6 && abs((xs.max() ?? 0) - 196) < 1e-6, "\(xs)")
    }

    @Test func sizesThatCannotHoldAreStillRefused() throws {
        var (s, values, corners) = try slot()
        s.dimension(.distance(corners[0], corners[1]), "90 mm", id: "never")
        values["width"] = 80
        values["never"] = 90
        #expect(SketchSolver.solveLocally(&s, dimensionValues: values).status == .failed)
    }
}
