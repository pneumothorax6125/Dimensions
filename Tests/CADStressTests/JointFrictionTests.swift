// Several joints that only friction holds: each part has to be held by the joints it is in, whatever presses elsewhere.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
import simd
@testable import CADStress

@Suite struct JointFrictionTests {
    /// A box set down at `place`, its top or its bottom leaning along x.
    static func block(_ size: SIMD3<Double>, at place: SIMD3<Double>, slope: Double = 0, topLeans: Bool = false, bottomLeans: Bool = false) throws -> TetMesh {
        let (surface, names) = TestShapes.box(size)
        var m = try VolumeMesher.mesh(surface, faceNames: names, size: 6)
        for i in m.nodes.indices {
            let p = m.nodes[i], share = p.z / size.z
            m.nodes[i] = p + place + SIMD3(0, 0, slope * (p.x + place.x) * ((topLeans ? share : 0) + (bottomLeans ? 1 - share : 0)))
        }
        return m
    }

    /// 5 N on a block that rests on a slope and, on a base of its own beside it, a block that `other` presses down flat.
    static func pair(slope degrees: Double, other: Double?) throws -> StressResult? {
        let a = degrees * .pi / 180, t = tan(a)
        var parts = [try block(SIMD3(60, 20, 20), at: SIMD3(-30, 0, 0), slope: t, topLeans: true),
                     try block(SIMD3(20, 20, 20), at: SIMD3(-10, 0, 20), slope: t, bottomLeans: true)]
        if other != nil { parts += [try block(SIMD3(40, 20, 20), at: SIMD3(100, 0, 0)), try block(SIMD3(20, 20, 20), at: SIMD3(110, 0, 20))] }
        let whole = TetMesh.merged(parts)
        func face(_ part: Int, _ name: String) -> UInt32 { whole.faceStart[part] + UInt32(parts[part].faceNames.firstIndex(of: name)!) }
        var holds = [Hold(nodes: .faces([face(0, "bottom")]), axes: .all)]
        var pushes: [Push] = [.force(faces: [face(1, "top")], total: SIMD3(0, 0, -5))]
        var ties = [Tie(faces: [face(1, "bottom")], onto: [face(0, "top")], contact: .flat(normal: SIMD3(-sin(a), 0, cos(a))))]
        if let other {
            holds.append(Hold(nodes: .faces([face(2, "bottom")]), axes: .all))
            pushes.append(.force(faces: [face(3, "top")], total: SIMD3(0, 0, -other)))
            ties.append(Tie(faces: [face(3, "bottom")], onto: [face(2, "top")], contact: .flat(normal: SIMD3(0, 0, 1))))
        }
        let model = StressModel(mesh: whole.mesh, materials: [BigBendTests.pla], elementMaterial: [], holds: holds, pushes: pushes, ties: ties)
        return try StressSolver.solveWithFriction(model, friction: 0.2)
    }

    /// 20° takes a friction of 0.36: at 0.2 it slides, however hard another joint is pressed.
    @Test(arguments: [nil, 20, 100.0]) func aBlockThatSlidesIsNotHeldByAnotherJoint(_ other: Double?) throws {
        let found = try Self.pair(slope: 20, other: other)
        #expect(found == nil, "\(found?.needsFriction ?? -1)")
    }

    /// 8° takes 0.14, and that is what is said beside a joint that needs none.
    @Test(arguments: [nil, 100.0]) func theJointThatNeedsMostSpeaks(_ other: Double?) throws {
        let needs = try #require(try Self.pair(slope: 8, other: other)?.needsFriction)
        #expect(abs(needs - tan(8 * Double.pi / 180)) < 0.01, "\(needs)")
    }
}
