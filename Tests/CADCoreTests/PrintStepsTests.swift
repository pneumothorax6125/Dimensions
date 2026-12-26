// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Testing
@testable import CADCore

@Suite struct PrintStepsTests {
    private let steps = PrintSteps(layer: 0.2, line: 0.42)

    @Test func aWallIsCountedInLines() {
        let h = steps.hint(1, .wall)
        #expect(h?.text == "2.4 lines wide" && h?.whole == false)
        #expect(h?.snaps == [0.84, 1.26])
        #expect(steps.hint(0.84, .wall) == .init(text: "2 lines wide", whole: true, snaps: []))
        #expect(steps.hint(20, .wall) == nil, "a block is not a wall")
    }

    @Test func aWallThinnerThanALineIsNotPrinted() {
        #expect(steps.hint(0.3, .wall)?.text.contains("not printed") == true)
        #expect(steps.hint(0.3, .wall)?.snaps == [0.42, 0.84])
    }

    @Test func aHeightIsCountedInLayers() {
        let h = steps.hint(3.1, .height)
        #expect(h?.text == "Between 15 and 16 layers" && h?.snaps == [3, 3.2])
        #expect(steps.hint(3, .height) == .init(text: "15 layers", whole: true, snaps: []))
        #expect(steps.hint(-3, .height)?.whole == true, "pushed in as well")
        #expect(steps.hint(0.1, .height)?.snaps == [0.2])
        #expect(steps.hint(0, .height) == nil)
    }

    @Test func aSizeOfUnknownDirectionSaysBoth() {
        #expect(steps.hint(1, .either)?.text == "2.4 lines wide · 5 layers")
        #expect(steps.hint(80.5, .either) == nil)
    }
}
