// How round the round shapes in the view are, and that the lines along their edges lie on them.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import simd
import Testing
@testable import Dimensions

@Suite struct SmoothRoundTests {
    private func meshes(_ document: CADDocument) throws -> [Mesh] {
        let result = Regenerator.regenerate(document)
        #expect(result.errors.isEmpty)
        return MeshCache().meshes(for: result.bodies).map(\.mesh)
    }

    /// The headphone stand in docs/examples: rounded edges of many sizes, straight and curved.
    private func stand() throws -> CADDocument {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/examples/headphone-stand.dimensions")
        return try CADDocument.decode(Data(contentsOf: file))
    }

    private func point(_ a: [Float], _ i: Int) -> SIMD3<Float> { SIMD3(a[3 * i], a[3 * i + 1], a[3 * i + 2]) }

    /// Seen from near by, a round edge was a row of straight pieces with corners between them, 18 to a full circle.
    @Test func aRoundEdgeHasNoCorners() throws {
        let round = Feature(id: "round", name: "Round", .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, height: "40 mm", diameter: "60 mm",
                                                                                    operation: .newBody)))
        let mesh = try #require(try meshes(CADDocument(features: [round])).first)
        var worst: Float = 0, pieces = 0
        for i in 0..<mesh.segments.count / 6 {
            let a = point(mesh.segments, 2 * i), b = point(mesh.segments, 2 * i + 1)
            guard abs(a.z - b.z) < 1e-4 else { continue }  // the rims, not the seam
            worst = max(worst, acos(min(simd_dot(simd_normalize(SIMD2(a.x, a.y)), simd_normalize(SIMD2(b.x, b.y))), 1)) * 180 / .pi)
            pieces += 1
        }
        #expect(pieces > 0)
        #expect(worst < 8, "\(pieces) pieces, one turns \(worst)°")
    }

    /// The black line along an edge was worked out apart from the surface, so it dipped in and out of it: a row of broken dashes.
    @Test func theLinesLieOnTheSurface() throws {
        struct Place: Hashable { var x, y, z: Int32 }
        struct Side: Hashable { var a, b: Place }
        func place(_ p: SIMD3<Float>) -> Place { Place(x: Int32((p.x * 2000).rounded()), y: Int32((p.y * 2000).rounded()), z: Int32((p.z * 2000).rounded())) }
        for mesh in try meshes(try stand()) + meshes(.demo()) {
            var sides: Set<Side> = []
            for t in 0..<mesh.indices.count / 3 {
                let c = (0..<3).map { place(point(mesh.positions, Int(mesh.indices[3 * t + $0]))) }
                for k in 0..<3 {
                    sides.insert(Side(a: c[k], b: c[(k + 1) % 3]))
                    sides.insert(Side(a: c[(k + 1) % 3], b: c[k]))
                }
            }
            let count = mesh.segments.count / 6
            let off = (0..<count).filter { !sides.contains(Side(a: place(point(mesh.segments, 2 * $0)), b: place(point(mesh.segments, 2 * $0 + 1)))) }
            #expect(count > 0 && off.isEmpty, "\(off.count) of \(count) pieces of line are not on the side of a triangle")
        }
    }

    /// Test ▸ Motion shows the pieces without edge lines, whichever shaded style is chosen; the choice itself stays for elsewhere.
    @MainActor @Test func motionShowsNoEdgeLines() async throws {
        let model = DocumentModel(document: .demo())
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.shownStyle == .standard)
        model.openTest(.motion)
        #expect(model.shownStyle == .shaded)
        model.visualStyle = .shadedWithVisibleEdges
        #expect(model.shownStyle == .shaded)
        model.visualStyle = .wireframe
        #expect(model.shownStyle == .wireframe, "nothing but lines to show")
        model.visualStyle = .shadedWithVisibleEdges
        model.setWorkspace(.design)
        #expect(model.shownStyle == .shadedWithVisibleEdges)
    }

    /// While a size is dragged the body that changes is drawn the quick way, and smoothly again once the drag is over, though the
    /// body itself is the same one. A body already drawn smoothly stays so.
    @Test func aDragIsQuickAndEndsSmooth() throws {
        let bodies = Regenerator.regenerate(try stand()).bodies, cache = MeshCache()
        func triangles(quick: Bool) -> Int { cache.meshes(for: bodies, quick: quick).reduce(0) { $0 + $1.mesh.indices.count / 3 } }
        let dragging = triangles(quick: true), after = triangles(quick: false), again = triangles(quick: true)
        #expect(dragging * 2 < after, "\(dragging) while dragging, \(after) after")
        #expect(again == after)
        #expect(after < 90_000, "light enough to turn: \(after)")
    }
}
