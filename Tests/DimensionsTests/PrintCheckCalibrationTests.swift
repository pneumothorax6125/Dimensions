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

    /// Worked out, 1.2 mm is a hair less: "1.2 mm thick (less than 1.2 mm)".
    @Test func aWallAsThickAsAskedForIsNotThin() {
        #expect(!findings(pair(1.2 - 1e-9, axis: 0, wall: true)).contains { $0.code == "THIN_WALL" })
        #expect(findings(pair(1.19, axis: 0, wall: true)).contains { $0.code == "THIN_WALL" })
    }

    @Test func aLevelGapUnderALayerAndABitFusesButTheSameGapStandingUpDoesNot() {
        #expect(findings(pair(0.2, axis: 2, wall: false)).contains { $0.code == "NARROW_GAP" }, "0.2 mm between level faces fuses at 0.2 mm layers")
        #expect(!findings(pair(0.2, axis: 0, wall: false)).contains { $0.code == "NARROW_GAP" }, "0.2 mm standing up is a sliding gap")
    }
}

/// A part that stands on a small base, or is tall and thin, comes off the bed or wobbles while printing: the check says so.
@Suite struct FootprintCheckTests {
    /// A block `w` × `d` × `h` standing on the bed, with its bottom face and its top.
    private func block(_ w: Double, _ d: Double, _ h: Double) -> DesignChecker.BodyData {
        func face(_ name: String, z: Double, nz: Double) -> FaceInfo {
            FaceInfo(id: "face:b/\(name)", shape: "plane", area: w * d, facing: nz < 0 ? "-z" : "+z", direction: [0, 0, nz],
                     center: [0, 0, z], radius: nil, boundsMin: [-w / 2, -d / 2, z], boundsMax: [w / 2, d / 2, z])
        }
        return DesignChecker.BodyData(id: "b", valid: true, min: [-w / 2, -d / 2, 0], max: [w / 2, d / 2, h],
                                      faces: [face("bottom", z: 0, nz: -1), face("top", z: h, nz: 1)])
    }

    private func finding(_ body: DesignChecker.BodyData) -> DesignFinding? {
        DesignChecker.check(bodies: [body], errors: [], parameterCount: 1, fixedSizes: [], featureCount: 1, bed: [180, 180, 180],
                            minWall: 1.2).first { $0.code == "SMALL_FOOTPRINT" }
    }

    @Test func aTallThinPostIsAWarning() {
        let f = finding(block(8, 8, 60))  // 60 mm on an 8 mm base: 7.5 to 1
        #expect(f?.severity == "warning", "\(f?.message ?? "none")")
    }

    @Test func aSmallBaseUnderATallerPartIsAWarning() {
        #expect(finding(block(9, 9, 30)) != nil, "81 mm² under 30 mm")
    }

    @Test func aSquatBlockAndASmallFlatPieceAreFine() {
        #expect(finding(block(40, 40, 60)) == nil)
        #expect(finding(block(6, 6, 3)) == nil, "a small flat piece stays put")
    }

    @Test func thePrintCheckShowsIt() {
        #expect(PrintCheckPanel.printCodes.contains("SMALL_FOOTPRINT"))
        #expect(PrintCheckPanel.advice["SMALL_FOOTPRINT"] != nil)
    }
}
