// A stress test as the document keeps it: which body, which of its faces are held, and the weights pushing on others.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import simd

/// One named test of a part ("3 kg straight down", "pushed sideways"); a part keeps several (CADDocument.stressTests).
public struct StressSetup: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var body: FeatureID
    public var held: [FaceRef]
    public var pushes: [StressPush]
    public var size: MeshSizeChoice

    public init(id: String = UUID().uuidString, name: String = "Test 1", body: FeatureID, held: [FaceRef] = [],
                pushes: [StressPush] = [], size: MeshSizeChoice = .normal) {
        self.id = id; self.name = name; self.body = body; self.held = held; self.pushes = pushes; self.size = size
    }
}

/// A weight or force pushing on some faces.
public struct StressPush: Codable, Hashable, Sendable {
    public enum Unit: String, Codable, Sendable, CaseIterable { case kilograms, newtons }
    public enum Direction: String, Codable, Sendable, CaseIterable { case down, up, intoFace, plusX, minusX, plusY, minusY }

    public var faces: [FaceRef]
    public var amount: Double
    public var unit: Unit
    public var direction: Direction

    public init(faces: [FaceRef], amount: Double, unit: Unit, direction: Direction) {
        self.faces = faces; self.amount = amount; self.unit = unit; self.direction = direction
    }

    /// Standard gravity: a kilogram weighs this many newtons.
    public static let gravity = 9.81

    public var newtons: Double { unit == .kilograms ? amount * Self.gravity : amount }

    /// The total force, N. "Down" is straight down (−Z) whatever way the faces point, as a weight hangs; "into the face"
    /// follows `inward`, the faces' average inward normal.
    public func force(inward: SIMD3<Double>) -> SIMD3<Double> {
        let along: SIMD3<Double>
        switch direction {
        case .down: along = SIMD3(0, 0, -1)
        case .up: along = SIMD3(0, 0, 1)
        case .intoFace: along = simd_length(inward) > 0 ? simd_normalize(inward) : SIMD3(0, 0, -1)
        case .plusX: along = SIMD3(1, 0, 0)
        case .minusX: along = SIMD3(-1, 0, 0)
        case .plusY: along = SIMD3(0, 1, 0)
        case .minusY: along = SIMD3(0, -1, 0)
        }
        return along * newtons
    }
}

public enum MeshSizeChoice: String, Codable, Sendable, CaseIterable { case coarse, normal, fine }
