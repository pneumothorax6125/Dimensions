// Not a test of its own: times the motion check on a saved part.
// MOTION_PROBE=/path/part.dimensions MOTION_RUN="LidTurn;0 deg;360 deg;12" swift test --filter MotionProbe
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
@testable import CADKernel
import Foundation
import Testing
@testable import Dimensions

@Suite struct MotionProbe {
    static let environment = ProcessInfo.processInfo.environment

    @Test(.enabled(if: environment["MOTION_PROBE"] != nil)) func run() throws {
        var doc = try CADDocument.decode(Data(contentsOf: URL(fileURLWithPath: Self.environment["MOTION_PROBE"]!)))
        // MOTION_SET="LidTurn=90 deg": with a parameter at another value.
        if let set = Self.environment["MOTION_SET"]?.split(separator: "=").map(String.init), let i = doc.parameters.firstIndex(where: { $0.name == set[0] }) {
            doc.parameters[i].expression = set[1]
        }
        let ask = (Self.environment["MOTION_RUN"] ?? "").split(separator: ";").map(String.init)
        let clock = ContinuousClock(), begin = clock.now
        if ask.isEmpty {  // only: how far apart the bodies are, and how far apart as drawn
            let r = Regenerator.regenerate(doc), bodies = r.bodies
            for i in bodies.indices { for j in (i + 1)..<bodies.count {
                let a = try bodies[i].body.viewMesh(), b = try bodies[j].body.viewMesh()
                if Self.environment["MOTION_NEAR"] != nil {  // what the quick distance is made of
                    var places: [MeshGap.Near] = []
                    let mesh = clock.measure { places = MeshGap.nearest(a, b, slack: 0.1) }
                    var d: KDistance?
                    let whole = clock.measure { d = bodies[i].body.drawnDistance(to: bodies[j].body) }
                    guard whole > .milliseconds(100) else { continue }
                    print("NEAR \(bodies[i].name) \(a.indices.count / 3), \(bodies[j].name) \(b.indices.count / 3) triangles: mesh \(mesh), whole \(whole), \(places.count) places, \(d?.distance ?? -1)")
                    for p in places.prefix(12) { print("NEAR    \(p.distance) \(a.faceNames[p.faceA]) \(b.faceNames[p.faceB]) \(p.a) \(p.b)") }
                    continue
                }
                print("GAP \(bodies[i].name) \(a.indices.count / 3) triangles, \(Set(a.triangleFace).count) of \(a.faceNames.count) faces; "
                    + "\(bodies[j].name) \(b.indices.count / 3), \(Set(b.triangleFace).count) of \(b.faceNames.count); "
                    + "exact \(try bodies[i].body.distance(.body, to: bodies[j].body, .body).distance)")
                for g in [0.01, 0.03, 0.05, 0.08, 0.12, 0.2] {
                    let t = clock.now, clear = MeshGap.clear(a, b, by: g)
                    print("GAP by \(g): \(clear) in \(clock.now - t)")
                }
            } }
            return
        }
        var overlaps: [Duration] = [], distances: [Duration] = []
        let o = try MotionCheck.run(doc, parameter: ask[0], from: ask[1], to: ask[2], steps: Int(ask[3])!, pairs: [], overlap: { a, b in
            let t = clock.now, d = try a.distance(.body, to: b, .body)  // (known already in the real check)
            let before = clock.now - t, from = clock.now
            defer {
                overlaps.append(clock.now - from)
                if clock.now - from > .milliseconds(200) { print("MOTION slow \(clock.now - from) after \(before): \(d.distance) apart, \(a.faceNames[0]) and \(b.faceNames[0])") }
            }
            return try MotionCheck.overlap(a, b, apart: { _, _ in d })
        }, apart: { a, b in
            let t = clock.now
            defer { distances.append(clock.now - t) }
            return try a.distance(.body, to: b, .body)
        }, progress: { print("MOTION progress \($0) at \(clock.now - begin)") })
        print("MOTION all \(clock.now - begin); overlaps \(overlaps.count) \(overlaps.reduce(.zero, +)) worst \(overlaps.max() ?? .zero); "
            + "distances \(distances.count) \(distances.reduce(.zero, +)) worst \(distances.max() ?? .zero)")
        print("MOTION \(MotionCheck.verdict(o)) | \(MotionCheck.headline(o)) | \(o.steps.count) steps | tight \(MotionCheck.tightLine(o) ?? "-") | \(MotionCheck.problemLine(o) ?? "-")")
    }
}
