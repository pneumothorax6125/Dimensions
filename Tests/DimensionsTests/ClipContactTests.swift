// Printed hooks that press on the edge of a window, as a clip's do: where the load goes, how hard the plastic is worked there, and that a finer
// mesh says the same.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import CADStress
import CKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@Suite struct ClipContactTests {
    typealias Help = StressRunTests

    /// A stem 30 long, 2 thick and 8 high with a head that sticks out 1.5 mm on both sides, between the two sides of a window, `gap` behind the
    /// head. The window leaves 0.2 mm beside the stem, so the head catches 1.3 mm a side, and is a little higher than the head. Both its sides are
    /// held on their outsides, and 10 kg pull on the stem.
    static func hook(gap: Double, size: MeshSizeChoice) throws -> (bodies: [(body: BodyResult, filament: String?)], setup: StressSetup) {
        let stem = BodyResult(id: "stem", name: "Stem", body: try Help.block("stem", SIMD3(31, 2, 8), at: SIMD3(-14.5, 0, 0)).body
            .boolean(Help.block("head", SIMD3(3, 5, 8), at: SIMD3(1.5, 0, 0)).body, SK_FUSE))
        let left = try Help.block("left", SIMD3(8, 3.8, 9), at: SIMD3(-4 - gap, -3.1, -0.5)), right = try Help.block("right", SIMD3(8, 3.8, 9), at: SIMD3(-4 - gap, 3.1, -0.5))
        var setup = StressSetup(body: "stem", held: [try Help.face(left) { $0.y < -5 + 1e-4 }, try Help.face(right) { $0.y > 5 - 1e-4 }],
                                pushes: [StressPush(faces: [try Help.face(stem) { $0.x < -30 + 1e-4 }], amount: 98.1, unit: .newtons, direction: .minusX)])
        setup.size = size
        return ([(stem, nil), (left, nil), (right, nil)], setup)
    }

    /// Statics: 49.05 N on each side of the head, and nothing where the window has no head in front of it. A point of the window beside the head
    /// was tied to the head's edge, and one of them could carry several newtons: a real buckle "broke" there on one mesh and held on the next.
    @Test(arguments: [MeshSizeChoice.coarse, .normal]) func aHookPressesOnlyWhereItFacesItsWindow(size: MeshSizeChoice) throws {
        let (bodies, setup) = try Self.hook(gap: 0.2, size: size)
        let o = try StressRun.run(setup, bodies: bodies)
        var side = [0.0, 0.0], beside = 0.0
        for forces in o.result.tieForces {
            for (node, f) in forces {
                let p = o.mesh.nodes[Int(node)]
                side[p.y > 0 ? 1 : 0] += abs(f.x)
                if abs(p.y) > 2.55 || p.z < -0.05 || p.z > 8.05 { beside += abs(f.x) }
            }
        }
        print("VERIFY hook on its window, \(size): \(side) N a side (hand 49.05), \(beside) N beside the head (hand 0)")
        #expect(side.allSatisfy { abs($0 - 49.05) < 0.5 }, "\(side)")
        print("VERIFY hook's joints as told: \(o.forces.map { "\($0.part) on \($0.onto ?? "its hold"): \($0.newtons)" })")
        // What the result says is the whole force: the pull and the 14 N the stem presses sideways on the wall of the window beside it. Each side
        // of the window passes on to its hold just what it takes.
        for id in ["Left", "Right"] {
            let joint = o.forces.filter { [$0.part, $0.onto].contains(id) && $0.onto != nil }.flatMap(\.newtons)
            let hold = o.forces.filter { $0.part == id && $0.onto == nil }.flatMap(\.newtons)
            #expect(joint.count == 1 && hold.count == 1 && abs(joint[0] - hold[0]) < 0.01 && joint[0] > 48.5 && joint[0] < 52, "\(o.forces)")
            let along = o.parts.first { $0.name == id }?.carried?.x ?? 0
            #expect(abs(abs(along) - 49.05) < 0.5, "\(along)")
        }
        #expect(beside < 0.05, "\(beside)")
    }

    /// With no play the same hook touches its window, and is taken as joined to it. That was not said: a clip that can't slip off is no test of a clip.
    @Test func theFacesTakenAsJoinedAreNamed() throws {
        let (bodies, setup) = try Self.hook(gap: 0, size: .coarse)
        let o = try StressRun.run(setup, bodies: bodies)
        let line = try #require(StressPanel.touchingLine(o) { ref in "face of \(ref.body)" })
        print("VERIFY hook that touches: \(line)")
        #expect(Set(o.touching.flatMap { [$0.a.body, $0.b.body] }) == ["stem", "left", "right"])
        for t in o.touching {
            for ref in [t.a, t.b] { #expect(bodies.first { $0.body.id == ref.body }?.body.body.faceNames.contains(ref.face) == true) }
        }
        #expect(line.contains("stem") && line.contains("left") && line.contains("0.2 mm"))
        let (apart, loose) = try Self.hook(gap: 0.2, size: .coarse)
        #expect(StressPanel.touchingLine(try StressRun.run(loose, bodies: apart)) { $0.face } == nil, "nothing touches")
    }

    /// A block 0.2 mm over a slope, pressed down. By hand it needs a friction of tan 3° = 0.05 to stay on a slope of 3°, which plastic has, and
    /// 0.36 on one of 20°, which the test must not count on. A clip with square hooks was refused as if it stood on the second.
    @Test(arguments: [3.0, 20]) func aLittleFrictionHoldsWhatHardlyAnythingDrives(_ slope: Double) throws {
        func made(_ id: String, _ points: [SIMD2<Double>]) throws -> BodyResult {
            // Drawn in x and z, and pulled out 20 mm along y.
            let s = try KSketch(frame: Frame(origin: SIMD3(0, 10, 0), normal: SIMD3(0, -1, 0), xAxis: SIMD3(1, 0, 0)))
            for i in points.indices { try s.addLine("l\(i)", points[i], points[(i + 1) % points.count]) }
            let region = try #require(try s.buildRegions().first)
            return BodyResult(id: id, name: id.capitalized, body: try KBody.extrude([s.profile(region.index)], direction: SIMD3(0, -1, 0), distance: 20, featureID: id))
        }
        let t = tan(slope * .pi / 180)
        func top(_ x: Double) -> Double { 20 + t * x }
        let base = try made("base", [SIMD2(-30, 0), SIMD2(30, 0), SIMD2(30, top(30)), SIMD2(-30, top(-30))])
        let block = try made("block", [SIMD2(-10, top(-10) + 0.2), SIMD2(10, top(10) + 0.2), SIMD2(10, 40), SIMD2(-10, 40)])
        let setup = StressSetup(body: "block", held: [try Help.face(base) { $0.z < 1e-4 }],
                                pushes: [StressPush(faces: [try Help.face(block) { $0.z > 40 - 1e-4 }], amount: 20, unit: .newtons, direction: .down)], size: .coarse)
        if slope < 10 {
            let o = try StressRun.run(setup, bodies: [(block, nil), (base, nil)])
            print("VERIFY block on a slope of \(slope)°: margin \(o.margin), by friction \(o.byFriction), carried \(o.parts.map(\.carried))")
            #expect(o.byFriction)
            #expect(abs((o.parts.first { $0.id == "base" }?.carried?.z ?? 0) - 20) < 0.1)
        } else {
            #expect(throws: StressError.swings("Block")) { try StressRun.run(setup, bodies: [(block, nil), (base, nil)]) }
        }
    }

    /// The head's sharp edge pressing into the window has no limit to its stress either, like a sharp corner: the finer the mesh, the higher.
    @Test func aFinerMeshSaysTheSameOfAHook() throws {
        var margins: [String: [Double]] = [:]
        for size in [MeshSizeChoice.coarse, .normal] {
            let (bodies, setup) = try Self.hook(gap: 0.2, size: size)
            for part in try StressRun.run(setup, bodies: bodies).parts { margins[part.name, default: []].append(part.leastMargin) }
        }
        print("VERIFY hook and window, margins coarse, normal:\(margins)")
        // A coarse mesh reads a corner less well, but what grows without limit shows as a margin that falls.
        for (name, m) in margins { #expect(m[1] > 0.9 * m[0] && m[1] < 1.4 * m[0], "\(name) \(m)") }
    }
}
