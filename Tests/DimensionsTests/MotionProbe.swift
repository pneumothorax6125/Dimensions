// Not a test of its own: runs the motion check of a saved part and prints which pairs of bodies take the time.
// MOTION_PROBE=/path/part.dimensions MOTION_SET="Crank 0 12 4" swift test --filter MotionProbe
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import CADKernel
@testable import Dimensions

@Suite struct MotionProbe {
    static var path: String? { ProcessInfo.processInfo.environment["MOTION_PROBE"] }

    @Test(.enabled(if: path != nil)) func run() throws {
        let doc = try CADDocument.decode(Data(contentsOf: URL(fileURLWithPath: Self.path!)))
        let set = (ProcessInfo.processInfo.environment["MOTION_SET"] ?? "").split(separator: " ").map(String.init)
        let clock = ContinuousClock(), began = clock.now
        // Bodies are told apart by their size: they are built anew at every position.
        var names: [Int: String] = [:]
        for b in Regenerator.regenerate(doc).bodies { names[Int(b.body.volume.rounded()), default: ""] += "\(b.id) " }
        func name(_ b: KBody) -> String { (names[Int(b.volume.rounded())] ?? "?").split(separator: " ").first.map(String.init) ?? "?" }
        var spent: [String: (n: Int, t: Duration)] = [:]
        func timed<T>(_ what: String, _ a: KBody, _ b: KBody, _ work: () throws -> T) rethrows -> T {
            let from = clock.now
            defer { spent["\(what) \([name(a), name(b)].sorted())", default: (0, .zero)].n += 1
                    spent["\(what) \([name(a), name(b)].sorted())", default: (0, .zero)].t += clock.now - from }
            return try work()
        }
        let o = try MotionCheck.run(doc, parameter: set[0], from: set[1], to: set[2], steps: Int(set[3])!, pairs: [], keepMeshes: false, room: 0.2,
                                    overlap: { a, b in try timed("overlap", a, b) { try MotionCheck.overlap(a, b) } },
                                    apart: { a, b in try timed("apart", a, b) { try a.distance(.body, to: b, .body) } })
        print("MOTION \(MotionCheck.verdict(o)) in \(clock.now - began), \(o.steps.count) steps")
        for (k, v) in spent.sorted(by: { $0.value.t > $1.value.t }).prefix(20) { print("MOTION \(k): \(v.n) times, \(v.t)") }
        for r in o.runs { print("MOTION \(MotionCheck.line(r, o))") }
    }
}
