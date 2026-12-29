// A stress test as the document keeps it: which body, which of its faces are held, and the weights pushing on others.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import simd

/// One named test of a part ("3 kg straight down", "pushed sideways"); a part keeps several (CADDocument.stressTests).
/// A test may take in several bodies: those its held and pushed faces are on, and (with `glueTouching`) those glued to
/// them where their faces touch.
public struct StressSetup: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// The body the test was first set up on. Older files tested this body only; now the faces say which bodies.
    public var body: FeatureID
    public var held: [FaceRef]
    public var pushes: [StressPush]
    public var size: MeshSizeChoice
    /// Bodies whose faces touch are glued there (tape, glue, a tight screw), so force passes from one to the next.
    public var glueTouching: Bool
    /// The weight stays on for a long time (a hook, a shelf, a stand), so the plastic creeps: the margin is judged against
    /// the strength it keeps under a lasting load (PrintMaterial.heldFraction). Off for a short push, a button or a knock.
    /// Changes only how the result is judged, not the run.
    public var longTerm: Bool
    /// The held faces are stuck on with double-sided foam tape (VHB), not screwed or clamped: the result says whether the tape
    /// holds what they carry (TapeCheck). Changes only how the result is judged, not the run.
    public var tape = false
    /// Which way is down when the part is in use: a key holder drawn lying flat but hung on a wall has its down toward the
    /// front (−Y). Weights hang this way ("Down" and "Up" pushes, the part's own weight). The layers are still judged by how
    /// the part sits in the file, as it prints.
    public var down: Down = .minusZ
    /// The part's own weight pulls on it too, worked out from its filament's density and the print's infill (OwnWeight).
    public var ownWeight = false
    /// Which way some flat faces of `body` pointed when the test was set up, so a part turned in the design afterwards is
    /// noticed: down and sideways mean something else then. Nil in older files.
    public var facing: [FaceDirection]?

    /// A flat face and the way it points (its outward normal).
    public struct FaceDirection: Codable, Hashable, Sendable {
        public var face: String
        public var normal: SIMD3<Double>
        public init(face: String, normal: SIMD3<Double>) { self.face = face; self.normal = normal }
    }

    /// The six ways down can be, along the part's axes.
    public enum Down: String, Codable, Hashable, Sendable, CaseIterable {
        case minusZ, minusY, plusY, minusX, plusX, plusZ
        public var vector: SIMD3<Double> {
            switch self {
            case .minusZ: SIMD3(0, 0, -1)
            case .plusZ: SIMD3(0, 0, 1)
            case .minusY: SIMD3(0, -1, 0)
            case .plusY: SIMD3(0, 1, 0)
            case .minusX: SIMD3(-1, 0, 0)
            case .plusX: SIMD3(1, 0, 0)
            }
        }
    }

    public init(id: String = UUID().uuidString, name: String = "Test 1", body: FeatureID, held: [FaceRef] = [],
                pushes: [StressPush] = [], size: MeshSizeChoice = .normal, glueTouching: Bool = true, longTerm: Bool = true) {
        self.id = id; self.name = name; self.body = body; self.held = held; self.pushes = pushes; self.size = size
        self.glueTouching = glueTouching; self.longTerm = longTerm
    }

    /// The bodies the held and pushed faces are on, in the order first named.
    public var bodies: [FeatureID] {
        var seen: [FeatureID] = []
        for ref in held + pushes.flatMap(\.faces) where !seen.contains(ref.body) { seen.append(ref.body) }
        return seen
    }

    enum CodingKeys: String, CodingKey { case id, name, body, held, pushes, size, glueTouching, longTerm, tape, down, ownWeight, facing }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        body = try c.decode(FeatureID.self, forKey: .body)
        held = try c.decode([FaceRef].self, forKey: .held)
        pushes = try c.decode([StressPush].self, forKey: .pushes)
        size = try c.decode(MeshSizeChoice.self, forKey: .size)
        glueTouching = try c.decodeIfPresent(Bool.self, forKey: .glueTouching) ?? true  // older files: one body, nothing to glue
        longTerm = try c.decodeIfPresent(Bool.self, forKey: .longTerm) ?? true  // older files: most parts hold a weight
        tape = try c.decodeIfPresent(Bool.self, forKey: .tape) ?? false
        down = try c.decodeIfPresent(Down.self, forKey: .down) ?? .minusZ  // older files: down as drawn
        ownWeight = try c.decodeIfPresent(Bool.self, forKey: .ownWeight) ?? false
        facing = try c.decodeIfPresent([FaceDirection].self, forKey: .facing)
    }
}

/// A weight or force pushing on some faces.
public struct StressPush: Codable, Hashable, Sendable {
    /// `millimeters`: not a force but how far the faces are moved (a clip pushed aside); the test finds the force it takes.
    /// `newtonMeters`: a turning force, for `turn` and `turnBack` only.
    public enum Unit: String, Codable, Sendable, CaseIterable { case kilograms, newtons, millimeters, newtonMeters }
    /// `squeeze`: each face on its own, pressed straight in (a clamp's two jaws). `turn`: about the axis of round faces,
    /// anticlockwise seen from the axis's own end (the way +X, +Y or +Z points nearest); `turnBack`: the other way.
    public enum Direction: String, Codable, Sendable, CaseIterable { case down, up, intoFace, plusX, minusX, plusY, minusY, squeeze, turn, turnBack }
    /// How the weight meets its faces. `even`: spread evenly over their area (water, a soft bag, a hand). `stiff`: through
    /// one stiff object resting on them all (a laptop on its brackets), so a face that gives way less takes more, and the
    /// solver finds each one's share.
    public enum Spread: String, Codable, Sendable, CaseIterable { case even, stiff }

    public var faces: [FaceRef]
    public var amount: Double
    public var unit: Unit
    public var direction: Direction
    public var spread: Spread
    /// mm, for a stiff weight: how far above where it rests its own middle sits (a laptop's is a few mm, a stack of books'
    /// half its height). A sideways push there tips it, pressing harder on the faces it tips toward. 0: at the faces.
    public var height: Double = 0

    public init(faces: [FaceRef], amount: Double, unit: Unit, direction: Direction, spread: Spread = .even) {
        self.faces = faces; self.amount = amount; self.unit = unit; self.direction = direction; self.spread = spread
    }

    enum CodingKeys: String, CodingKey { case faces, amount, unit, direction, spread, height }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        faces = try c.decode([FaceRef].self, forKey: .faces)
        amount = try c.decode(Double.self, forKey: .amount)
        unit = try c.decode(Unit.self, forKey: .unit)
        direction = try c.decode(Direction.self, forKey: .direction)
        spread = try c.decodeIfPresent(Spread.self, forKey: .spread) ?? .even  // older files spread every weight evenly
        height = try c.decodeIfPresent(Double.self, forKey: .height) ?? 0  // older files put a stiff weight at its faces
    }

    /// Standard gravity: a kilogram weighs this many newtons.
    public static let gravity = 9.81

    /// How hard it pushes, N. For a push by a distance, the force the test tries first; it is scaled to the distance afterwards.
    public var newtons: Double {
        switch unit {
        case .kilograms: amount * Self.gravity
        case .newtons: amount
        case .millimeters: 10
        case .newtonMeters: 0
        }
    }

    /// Turns its faces rather than pushing them.
    public var turns: Bool { direction == .turn || direction == .turnBack }
    /// Set by how far the faces move, not by a force.
    public var byDistance: Bool { unit == .millimeters }

    /// Says the same weight in another unit: 2 kg becomes 19.62 N, not 2 N. A distance or a turning force is another thing, so the
    /// number stays.
    public mutating func say(in unit: Unit) {
        guard unit != self.unit else { return }
        if self.unit == .kilograms, unit == .newtons { amount = newtons }
        if self.unit == .newtons, unit == .kilograms { amount /= Self.gravity }
        self.unit = unit
    }

    /// Points it another way; a turn is in newton metres and nothing else is.
    public mutating func aim(_ direction: Direction) {
        self.direction = direction
        if turns { unit = .newtonMeters; spread = .even } else if unit == .newtonMeters { unit = .newtons }
        if direction == .squeeze { spread = .even }
    }

    /// The total force, N. "Down" is the test's down (StressSetup.down, −Z unless it says otherwise) whatever way the faces
    /// point, as a weight hangs, and "up" the other way; "into the face" follows `inward`, the faces' average inward normal.
    public func force(inward: SIMD3<Double>, down: SIMD3<Double> = SIMD3(0, 0, -1)) -> SIMD3<Double> {
        let along: SIMD3<Double>
        switch direction {
        case .down: along = down
        case .up: along = -down
        case .intoFace, .squeeze, .turn, .turnBack: along = simd_length(inward) > 0 ? simd_normalize(inward) : SIMD3(0, 0, -1)
        case .plusX: along = SIMD3(1, 0, 0)
        case .minusX: along = SIMD3(-1, 0, 0)
        case .plusY: along = SIMD3(0, 1, 0)
        case .minusY: along = SIMD3(0, -1, 0)
        }
        return along * newtons
    }

    /// Faces whose inward directions all but cancel (a whole hole, a shaft, a ball): `inward`, their normals summed by
    /// area, is less than `closedShare` of `normals`, those normals' lengths summed the same way. "Into the face" on them
    /// has no one way to push; what is left of the sum is the mesh's noise.
    public static func goesAllRound(inward: SIMD3<Double>, normals: Double) -> Bool {
        simd_length(inward) < closedShare * normals
    }

    /// A half-round face (a channel) sums to about 0.64 of its normals, a flat one to 1; a closed one to nearly 0.
    public static let closedShare = 0.3
}

public enum MeshSizeChoice: String, Codable, Sendable, CaseIterable { case coarse, normal, fine }
