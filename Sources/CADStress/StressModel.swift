// What a stress test asks: the mesh, the material, what is held and what pushes on it; and what it answers.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import simd

public struct Axes: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let x = Axes(rawValue: 1), y = Axes(rawValue: 2), z = Axes(rawValue: 4)
    public static let all: Axes = [.x, .y, .z]
}

/// Which nodes: those on some faces of the part, some by number, or those whose position passes a test.
public enum NodeSet: @unchecked Sendable {
    case faces([UInt32])
    case nodes([UInt32])
    case points((SIMD3<Double>) -> Bool)
}

/// Nodes kept from moving along some axes (screwed, glued, clamped, or a plane of symmetry).
public struct Hold: Sendable {
    public var nodes: NodeSet
    public var axes: Axes
    public init(nodes: NodeSet, axes: Axes) { self.nodes = nodes; self.axes = axes }
}

/// A load on some faces: a total force spread evenly over their area (N), or a pressure along their inward normal (MPa;
/// negative pulls outward).
public enum Push: Sendable {
    case force(faces: [UInt32], total: SIMD3<Double>)
    case pressure(faces: [UInt32], mpa: Double)
}

public struct StressModel: Sendable {
    public var mesh: TetMesh
    public var material: PrintMaterial
    public var holds: [Hold]
    public var pushes: [Push]
    public init(mesh: TetMesh, material: PrintMaterial, holds: [Hold], pushes: [Push]) {
        self.mesh = mesh; self.material = material; self.holds = holds; self.pushes = pushes
    }
}

public struct StressResult: Sendable {
    public var displacement: [SIMD3<Double>]   // mm, per node
    public var nodeStress: [StressTensor]      // MPa, per node, averaged over the elements that share it
    public var gaussVonMises: [Double]         // MPa, 4 per element, in element order
    public var reaction: SIMD3<Double>         // N, the total the holds push back with
    public var applied: SIMD3<Double>          // N, the total of the loads
    public var maxDisplacement: Double
    public var maxVonMises: Double
}
