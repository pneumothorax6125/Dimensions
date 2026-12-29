// Not a test of its own: how many triangles each face of a saved part is drawn with.
// MESH_PROBE=/path/part.dimensions swift test --filter MeshProbe
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
@testable import CADKernel
import Foundation
import Testing
@testable import Dimensions

@Suite struct MeshProbe {
    static let file = ProcessInfo.processInfo.environment["MESH_PROBE"]

    @Test(.enabled(if: file != nil)) func run() throws {
        let doc = try CADDocument.decode(Data(contentsOf: URL(fileURLWithPath: Self.file!)))
        for b in Regenerator.regenerate(doc).bodies {
            let m = try b.body.viewMesh()
            var count = [Int](repeating: 0, count: m.faceNames.count)
            for f in m.triangleFace { count[Int(f)] += 1 }
            print("MESH \(b.name): \(m.indices.count / 3) triangles on \(m.faceNames.count) faces")
            for (n, name) in zip(count, m.faceNames).sorted(by: { $0.0 > $1.0 }).prefix(6) {
                print("MESH    \(n) \(name) \((try? b.body.measure(.face(name)).geometry).map { "\($0)" } ?? "?")")
            }
        }
    }
}
