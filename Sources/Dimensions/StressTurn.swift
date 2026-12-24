// A strength test says which way is down along the part's axes. When the part is turned in the design afterwards, that same down is
// another way for the part, and the test would answer another question without a word. So each test remembers which way a few faces
// pointed when it was set up; a part that has been turned since is not tested until the user says what down is now.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import simd

enum StressTurn {
    /// Less than this (degrees) is a face that was sloped a little, not a part that was turned.
    static let smallest = 10.0
    /// How far (degrees) a turned direction may be from an axis and still be called that axis.
    static let axisSlack = 5.0
    /// How many faces a test remembers.
    static let faceCount = 6

    /// The biggest flat faces of a body and the way each points.
    static func facing(_ mesh: Mesh) -> [StressSetup.FaceDirection] {
        func p(_ i: UInt32) -> SIMD3<Double> {
            let k = Int(i) * 3
            return SIMD3(Double(mesh.positions[k]), Double(mesh.positions[k + 1]), Double(mesh.positions[k + 2]))
        }
        var sum: [UInt32: SIMD3<Double>] = [:], area: [UInt32: Double] = [:]
        for t in mesh.triangleFace.indices {
            let a = p(mesh.indices[3 * t]), n = simd_cross(p(mesh.indices[3 * t + 1]) - a, p(mesh.indices[3 * t + 2]) - a) / 2
            sum[mesh.triangleFace[t], default: .zero] += n
            area[mesh.triangleFace[t], default: 0] += simd_length(n)
        }
        // Flat: its triangles all point one way, so their areas add up along it.
        return area.filter { $0.value > 0 && simd_length(sum[$0.key]!) > 0.99999 * $0.value }
            .sorted { ($0.value, $1.key) > ($1.value, $0.key) }
            .prefix(faceCount)
            .map { .init(face: mesh.faceNames[Int($0.key)], normal: simd_normalize(sum[$0.key]!)) }
    }

    /// How the part was turned from `before` to `now`; nil when it was not, or when its shape changed instead.
    static func turn(from before: [StressSetup.FaceDirection], to mesh: Mesh) -> simd_quatd? {
        let now = Dictionary(facing(mesh, only: Set(before.map(\.face))).map { ($0.face, $0.normal) }, uniquingKeysWith: { a, _ in a })
        let pairs = before.compactMap { b in now[b.face].map { (was: b.normal, now: $0) } }
        guard let first = pairs.first else { return nil }
        let turn: simd_quatd
        if let second = pairs.first(where: { abs(simd_dot($0.was, first.was)) < 0.9 }) {
            // Two faces that aren't parallel fix the turn: the frame they make then, onto the one they make now.
            func frame(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> simd_double3x3? {
                let c = simd_cross(a, b)
                guard simd_length(c) > 0.1 else { return nil }
                let z = simd_normalize(c)
                return simd_double3x3(a, simd_cross(z, a), z)
            }
            guard let was = frame(first.was, second.was), let is_ = frame(first.now, second.now) else { return nil }
            turn = simd_quatd(is_ * was.transpose)
        } else if simd_dot(first.was, first.now) < -0.999 {
            turn = simd_quatd(angle: .pi, axis: simd_normalize(simd_cross(first.was, abs(first.was.x) < 0.9 ? SIMD3(1, 0, 0) : SIMD3(0, 1, 0))))
        } else {
            turn = simd_quatd(from: first.was, to: first.now)
        }
        // Every face went along with it, or it is not a turn.
        guard pairs.allSatisfy({ simd_dot(turn.act($0.was), $0.now) > cos(5 * .pi / 180) }) else { return nil }
        let half = min(1, abs(turn.real))
        return 2 * acos(half) * 180 / .pi > smallest ? turn : nil
    }

    private static func facing(_ mesh: Mesh, only names: Set<String>) -> [StressSetup.FaceDirection] {
        var some = mesh
        let keep = mesh.triangleFace.indices.filter { names.contains(mesh.faceNames[Int(mesh.triangleFace[$0])]) }
        some.triangleFace = keep.map { mesh.triangleFace[$0] }
        some.indices = keep.flatMap { [mesh.indices[3 * $0], mesh.indices[3 * $0 + 1], mesh.indices[3 * $0 + 2]] }
        return facing(some)
    }

    /// The test with its down and its sideways pushes turned along with the part; nil when they no longer lie along an axis, or a
    /// push would point a way the test has no name for.
    static func turned(_ test: StressSetup, by turn: simd_quatd) -> StressSetup? {
        let close = cos(axisSlack * .pi / 180)
        var out = test
        let down = turn.act(test.down.vector)
        guard let newDown = StressSetup.Down.allCases.first(where: { simd_dot($0.vector, down) > close }) else { return nil }
        out.down = newDown
        let ways: [(StressPush.Direction, SIMD3<Double>)] = [
            (.down, newDown.vector), (.up, -newDown.vector), (.plusX, SIMD3(1, 0, 0)), (.minusX, SIMD3(-1, 0, 0)),
            (.plusY, SIMD3(0, 1, 0)), (.minusY, SIMD3(0, -1, 0))]
        for i in out.pushes.indices {
            guard let was = ways.dropFirst(2).first(where: { $0.0 == out.pushes[i].direction })?.1 else { continue }  // down, up and into the face follow by themselves
            let now = turn.act(was)
            guard let way = ways.first(where: { simd_dot($0.1, now) > close }) else { return nil }
            out.pushes[i].direction = way.0
        }
        return out
    }
}

extension DocumentModel {
    private func facingNow(_ test: StressSetup) -> [StressSetup.FaceDirection]? {
        meshes.first { $0.id == test.body }.map { StressTurn.facing($0.mesh) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// How the part was turned since the test was set up; nil when it wasn't.
    func stressTurn(_ test: StressSetup) -> simd_quatd? {
        guard let before = test.facing ?? stressFacing[test.id], let mesh = meshes.first(where: { $0.id == test.body })?.mesh else { return nil }
        if let kept = stressTurnCache[test.id], kept.revision == sceneRevision, kept.before == before { return kept.turn }
        let turn = StressTurn.turn(from: before, to: mesh)
        stressTurnCache[test.id] = (sceneRevision, before, turn)
        return turn
    }

    /// Writes down which way the part lies, for a test being set up now. A part turned since keeps the old note until the user has
    /// said what down is.
    func noteFacing(_ test: inout StressSetup) {
        if stressTurn(test) == nil { test.facing = facingNow(test) ?? test.facing }
    }

    /// Tests from older files say nothing about it: from here on the app watches them itself, without changing the file.
    func watchStressFacing() {
        for t in document.stressTests where t.facing == nil && stressFacing[t.id] == nil { stressFacing[t.id] = facingNow(t) }
    }

    /// Down in use, chosen for the part as it lies now.
    func setStressDown(_ down: StressSetup.Down) {
        guard let test = activeStressTest else { return }
        settleTurn(of: test, "Change Down") { $0.down = down }
    }

    /// The part was turned: down and the sideways pushes turn with it, so the test asks what it asked before.
    func turnStressTestWithPart(_ test: StressSetup) {
        guard let turn = stressTurn(test), let turned = StressTurn.turned(test, by: turn) else { return }
        settleTurn(of: test, "Turn Test with Part") { $0.down = turned.down; $0.pushes = turned.pushes }
        rerunStaleStressTests()
    }

    /// The part was turned to test it that way: down stays where it is in the view.
    func keepStressDirections(_ test: StressSetup) {
        settleTurn(of: test, "Keep Down as It Is") { _ in }
        rerunStaleStressTests()
    }

    private func settleTurn(of test: StressSetup, _ action: String, _ change: (inout StressSetup) -> Void) {
        let facing = facingNow(test)
        stressFacing[test.id] = nil
        mutate(action) { doc in
            guard let i = doc.stressTests.firstIndex(where: { $0.id == test.id }) else { return }
            change(&doc.stressTests[i])
            doc.stressTests[i].facing = facing
        }
    }
}
