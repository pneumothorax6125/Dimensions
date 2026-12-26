// Found by trying every button of the app by hand.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Testing
@testable import CADCore

/// A rectangle with a known centre has a dashed diagonal from corner to corner. Round Corner and Chamfer counted it as a third line
/// and refused those two corners.
@Suite struct CornerWithHelperLineTests {
    private func centred() -> (sketch: Sketch, corners: [EntityID], middle: EntityID) {
        var s = Sketch()
        let r = s.addRectangle(0, 0, 40, 20)
        let middle = s.addPoint(20, 10)
        let diagonal = s.addLine(r.corners[0], r.corners[2], construction: true)
        s.constrain(.midpoint(point: middle, line: diagonal))
        return (s, r.corners, middle)
    }

    @Test(arguments: 0..<4) func everyCornerCanBeRounded(corner: Int) throws {
        var (s, corners, middle) = centred()
        let made = s.filletCorner(corners[corner], radius: 3, expression: "3 mm")
        let dim = try #require(made)
        #expect(SketchSolver.solve(&s, dimensionValues: [dim: 3]).status == .solved)
        let at = try #require(s.position(middle))
        #expect(abs(at.x - 20) < 1e-6 && abs(at.y - 10) < 1e-6, "the centre stays the centre")
    }

    @Test(arguments: 0..<4) func everyCornerCanBeChamfered(corner: Int) throws {
        var (s, corners, middle) = centred()
        let made = s.chamferCorner(corners[corner], distance: 3, expression: "3 mm")
        let dim = try #require(made)
        #expect(SketchSolver.solve(&s, dimensionValues: [dim: 3]).status == .solved)
        let at = try #require(s.position(middle))
        #expect(abs(at.x - 20) < 1e-6 && abs(at.y - 10) < 1e-6, "the centre stays the centre")
    }

    @Test func aDrawnLineMeetingAConstructionLineIsStillACorner() {
        var s = Sketch()
        let corner = s.addPoint(10, 0)
        s.addLine(s.addPoint(0, 0), corner)
        s.addLine(corner, s.addPoint(10, 10), construction: true)
        let rounded = s.filletCorner(corner, radius: 2, expression: "2 mm")
        #expect(rounded != nil)
    }

    @Test func threeRealLinesAreStillNoCorner() {
        var s = Sketch()
        let r = s.addRectangle(0, 0, 40, 20)
        s.addLine(r.corners[0], r.corners[2])
        let rounded = s.filletCorner(r.corners[0], radius: 3, expression: "3 mm")
        #expect(rounded == nil)
        let cut = s.chamferCorner(r.corners[0], distance: 3, expression: "3 mm")
        #expect(cut == nil)
    }
}
