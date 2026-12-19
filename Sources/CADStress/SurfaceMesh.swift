// A closed triangulated surface, each triangle labelled with the face of the part it belongs to.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import simd

public struct SurfaceMesh: Sendable {
    public var positions: [SIMD3<Double>]
    public var triangles: [SIMD3<UInt32>]   // wound outward
    public var triangleFace: [UInt32]       // the face each triangle lies on

    public init(positions: [SIMD3<Double>], triangles: [SIMD3<UInt32>], triangleFace: [UInt32]) {
        self.positions = positions; self.triangles = triangles; self.triangleFace = triangleFace
    }
}
