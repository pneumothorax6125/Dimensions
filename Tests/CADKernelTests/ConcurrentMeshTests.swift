// One body read from several threads at once, as the app does (the view's mesh, the print check's measuring, an export,
// a later feature's boolean). Meshing a body must leave the body alone: OpenCascade's mesher writes into the edges it
// meshes and swaps those entries out when it meshes again at another fineness, so a thread reading the same edges then
// read freed curves and the whole app went down (a segfault in Geom_Ellipse or Geom2d_TrimmedCurve).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import CADKernel

@Suite struct ConcurrentMeshTests {
    @Test func aBodyCanBeMeshedAtTwoFinenessesWhileItIsMeasured() async throws {
        let cylinder = try KBody.primitive(.cylinder(diameter: 20, height: 30), on: .xy, featureID: "c")
        let body = try cylinder.fillet(edges: cylinder.edgeNames, radius: 2, featureID: "f")
        let edges = body.edgeNames
        let rounds = 60
        try await withThrowingTaskGroup(of: Void.self) { group in
            for worker in 0..<8 {
                group.addTask {
                    for i in 0..<rounds {
                        switch (worker + i) % 3 {
                        case 0: _ = try body.tessellate(linearDeflection: 0.01, angularDeflection: 0.1)
                        case 1: _ = try body.tessellate(linearDeflection: 0.5, angularDeflection: 0.8)
                        default: for e in edges { _ = try body.measure(.edge(e)) }
                        }
                    }
                }
            }
            try await group.waitForAll()
        }
        let mesh = try body.tessellate()
        #expect(!mesh.positions.isEmpty)
    }
}
