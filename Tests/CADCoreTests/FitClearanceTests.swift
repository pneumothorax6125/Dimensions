// The fit clearance found with the fit test (the gap each side that makes two printed parts slide together) is what magnet
// pockets, nut threads and new splits are sized by.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Testing
@testable import CADCore

@Suite struct FitClearanceTests {
    /// A magnet pocket was the magnet + 0.2 mm across: 0.1 mm a side, and holes print small, so a 6 × 3 magnet didn't go in.
    @Test func aMagnetPocketIsTheMagnetPlusTheFitEachSide() throws {
        #expect(try #require(HolePreset.preset("magnet-6x3", fit: 0.2)).diameter == "6.4 mm")
        #expect(try #require(HolePreset.preset("magnet-6x3", fit: 0.15)).diameter == "6.3 mm")
        #expect(try #require(HolePreset.preset("magnet-6x3", fit: 0.2)).depth == "3.2 mm")
        #expect(HolePreset.all(fit: 0.3).first { $0.id == "magnet-10x2" }?.diameter == "10.6 mm")
    }

    /// A nut thread got a share of its size: 3 % is 1.05 mm a side on a 70 mm jar lid (it skips) and 0.15 mm on an M10
    /// (too tight). Now a hole's thread is 2 × the fit larger across, whatever its size; a bolt stays as it is.
    @Test func aNutThreadIsTheFitLargerAllRound() throws {
        let nut = try #require(ThreadFeature.suggestedTolerance(hole: true, fit: 0.2))
        #expect(nut.tolerance == "0.4 mm" && nut.unit == .distance)
        #expect(ThreadFeature.suggestedTolerance(hole: false, fit: 0.2) == nil)
        var thread = ThreadFeature(face: FaceRef(body: "b", face: "b.f"), standard: .metric, size: "M10x1.5",
                                   tolerance: nut.tolerance, toleranceUnit: nut.unit)
        let m10 = try #require(ThreadStandard.metric.size("M10x1.5"))
        #expect(abs(try thread.modeledDiameter(of: m10, ParameterValues()) - 10.4) < 1e-9)
        let jar = ThreadSize(name: "Custom", diameter: 70, pitch: 3)
        #expect(abs(try thread.modeledDiameter(of: jar, ParameterValues()) - 70.4) < 1e-9)
    }

    /// A new split takes the fit the test found: one of its named fits when it is one, else that gap as its own.
    @Test func aNewSplitTakesTheFoundFit() {
        #expect(SplitFit.matching(0.2) == (.standard, nil))
        #expect(SplitFit.matching(0.1) == (.tight, nil))
        #expect(SplitFit.matching(0.25) == (.custom, "0.25 mm"))
    }
}
