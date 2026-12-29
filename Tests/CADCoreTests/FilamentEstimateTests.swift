// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import CADCore

@Suite struct FilamentEstimateTests {
    @Test func aThinPlateIsPrintedSolid() {
        // 50 × 50 × 1 mm: all of it is within the solid outside.
        let grams = FilamentEstimate.grams(volume: 2500, area: 2 * 2500 + 4 * 50)
        #expect(abs(grams - 2500 / 1000 * 1.24) < 1e-9)
    }

    @Test func aBigCubeIsMostlySparseInside() {
        // A 40 mm cube: 9 600 mm² of skin 0.87 mm thick, the rest at 15 %.
        let volume = 64_000.0, area = 9_600.0
        let expected = (8_352 + (64_000 - 8_352) * 0.15) / 1000 * 1.24
        #expect(abs(FilamentEstimate.grams(volume: volume, area: area) - expected) < 1e-9)
        #expect(FilamentEstimate.grams(volume: volume, area: area) < volume / 1000 * 1.24 / 2, "far less than solid")
    }

    /// Each filament line weighs what its plastic does; a line the app does not know is taken as PLA.
    @Test func eachFilamentHasItsOwnDensity() {
        #expect(FilamentEstimate.density(line: "PLA Basic") == 1.24)
        #expect(FilamentEstimate.density(line: "PETG HF") == 1.27)
        #expect(FilamentEstimate.density(line: "ABS") == 1.04)
        #expect(FilamentEstimate.density(line: "ASA Aero") == 1.07)
        #expect(FilamentEstimate.density(line: "TPU for AMS") == 1.21)
        #expect(FilamentEstimate.density(line: "PC FR") == 1.20)
        #expect(FilamentEstimate.density(line: "PAHT-CF") == 1.12)
        #expect(FilamentEstimate.density(line: "Something new") == 1.24)
        #expect(FilamentEstimate.density(line: nil) == 1.24)
    }

    /// The print settings change the weight: fuller infill weighs more, and so do more walls (each 0.5 mm of solid outside).
    @Test func theInfillAndWallsChangeTheWeight() {
        let volume = 64_000.0, area = 9_600.0
        let standard = FilamentEstimate.grams(volume: volume, area: area)
        #expect(FilamentEstimate.grams(volume: volume, area: area, infill: 0.15, walls: 2) == standard, "15 % and 2 walls is the default")
        let fuller = (8_352 + (64_000 - 8_352) * 0.4) / 1000 * 1.24
        #expect(abs(FilamentEstimate.grams(volume: volume, area: area, infill: 0.4) - fuller) < 1e-9)
        let fourWalls = (16_704 + (64_000 - 16_704) * 0.15) / 1000 * 1.24
        #expect(abs(FilamentEstimate.grams(volume: volume, area: area, walls: 4) - fourWalls) < 1e-9)
    }

    @Test func nothingWeighsNothing() {
        #expect(FilamentEstimate.grams(volume: 0, area: 100) == 0)
    }
}
