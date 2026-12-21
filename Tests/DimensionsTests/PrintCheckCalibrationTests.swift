// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Testing
@testable import Dimensions

/// The print check's thresholds follow what a 0.4 mm nozzle really does: a wall thinner than one line drops out, a wall of two or
/// three lines prints (only a note), and a level gap thinner than a layer and a bit fuses.
@Suite struct PrintCheckCalibrationTests {
    /// Two flat faces facing apart (`wall`: material between) or towards each other (air between), `d` apart along `axis`.
    private func pair(_ d: Double, axis: Int, wall: Bool) -> DesignChecker.BodyData {
        func vec(_ s: Double) -> [Double] { (0..<3).map { $0 == axis ? s : 0 } }
        let lo = [-10.0, -10, -10], hi = [10.0, 10, 10]
        func face(_ name: String, at s: Double, facing: Double) -> FaceInfo {
            var mn = lo, mx = hi
            mn[axis] = s; mx[axis] = s
            return FaceInfo(id: "face:b/\(name)", shape: "plane", area: 400, facing: nil, direction: vec(facing), center: vec(s),
                            radius: nil, boundsMin: mn, boundsMax: mx)
        }
        // Material between: the lower face looks down, the upper up. Air between: they look at each other.
        let faces = wall ? [face("a", at: 0, facing: -1), face("c", at: d, facing: 1)] : [face("a", at: 0, facing: 1), face("c", at: d, facing: -1)]
        return DesignChecker.BodyData(id: "b", valid: true, min: lo, max: hi, faces: faces)
    }

    private func findings(_ body: DesignChecker.BodyData) -> [DesignFinding] {
        DesignChecker.check(bodies: [body], errors: [], parameterCount: 1, fixedSizes: [], featureCount: 1, bed: [180, 180, 180],
                            minWall: 1.2, layer: 0.2)
    }

    @Test func aWallThinnerThanOneLineIsAWarning() {
        let f = findings(pair(0.3, axis: 0, wall: true)).first { $0.code == "THIN_WALL" }
        #expect(f?.severity == "warning", "\(f?.message ?? "none")")
    }

    @Test func aWallOfTwoLinesIsOnlyANote() {
        let f = findings(pair(0.9, axis: 0, wall: true)).first { $0.code == "THIN_WALL" }
        #expect(f?.severity == "note", "\(f?.message ?? "none")")
    }

    @Test func aLevelGapUnderALayerAndABitFusesButTheSameGapStandingUpDoesNot() {
        #expect(findings(pair(0.2, axis: 2, wall: false)).contains { $0.code == "NARROW_GAP" }, "0.2 mm between level faces fuses at 0.2 mm layers")
        #expect(!findings(pair(0.2, axis: 0, wall: false)).contains { $0.code == "NARROW_GAP" }, "0.2 mm standing up is a sliding gap")
    }
}
