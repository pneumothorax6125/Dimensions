// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Testing
@testable import Dimensions

/// Sketch tools are named in plain words, not after another CAD program's menus.
@Suite struct PlainToolNameTests {
    @Test func sketchToolsHavePlainNames() {
        #expect(SketchTool.rectangle.menuTitle == "Rectangle by corners")
        #expect(SketchTool.circle.menuTitle == "Circle from centre")
        #expect(SketchTool.arc.menuTitle == "Arc from centre")
        #expect(SketchTool.polygon.menuTitle == "Polygon (corners on a circle)")
        #expect(SketchTool.slot.menuTitle == "Slot")
        #expect(SketchTool.bezier.menuTitle == "Smooth curve through points")
        #expect(SketchTool.fillet.shortTitle == "Round Corner" && SketchTool.fillet.menuTitle == "Round Corner")
    }

    @Test func thePlanesAreCalledFloorFrontAndSide() {
        #expect(OriginPlane.allCases.map(\.label) == ["Floor (XY)", "Front (XZ)", "Side (YZ)"])
        // The viewport's label ids stay as they were, so nothing that names them breaks.
        #expect(OriginPlane.xy.labelID == "plane:XY")
    }
}
