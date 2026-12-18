// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import CADCore

@Suite struct FilamentEstimateTests {
    @Test func aThinPlateIsPrintedSolid() {
        // 50 × 50 × 1 mm: all of it is within the 1 mm shell.
        let grams = FilamentEstimate.grams(volume: 2500, area: 2 * 2500 + 4 * 50)
        #expect(abs(grams - 2500 / 1000 * 1.24) < 1e-9)
    }

    @Test func aBigCubeIsMostlySparseInside() {
        // A 40 mm cube: 6 400 mm² of skin 1 mm thick, the rest at 15 %.
        let volume = 64_000.0, area = 9_600.0
        let expected = (9_600 + (64_000 - 9_600) * 0.15) / 1000 * 1.24
        #expect(abs(FilamentEstimate.grams(volume: volume, area: area) - expected) < 1e-9)
        #expect(FilamentEstimate.grams(volume: volume, area: area) < volume / 1000 * 1.24 / 2, "far less than solid")
    }

    @Test func nothingWeighsNothing() {
        #expect(FilamentEstimate.grams(volume: 0, area: 100) == 0)
    }
}
