// How a part's moving pieces are checked, as the document keeps it: the parameter that moves them and its range, the bodies
// whose gap is watched, and the groove a pin runs through (a push-push latch, a cam).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public struct MotionSetup: Codable, Hashable, Sendable {
    /// Two bodies whose closest gap is reported at every step.
    public struct Pair: Codable, Hashable, Sendable {
        public var a: FeatureID, b: FeatureID
        public init(_ a: FeatureID, _ b: FeatureID) { self.a = a; self.b = b }
        /// The same two bodies, whichever was named first.
        public func joins(_ x: FeatureID, _ y: FeatureID) -> Bool { (a == x && b == y) || (a == y && b == x) }
    }

    /// The parameter that moves the part ("ButtonPressed"); empty: none picked yet.
    public var parameter = ""
    /// Where it starts and ends, as expressions ("0", "PlugTravel").
    public var from = "0", to = "10"
    /// How many steps the range is cut into.
    public var steps = 20
    /// How many times Play presses it. (The latch check has a count of its own.)
    public var presses = 2
    public var pairs: [Pair] = []
    public var track = TrackSetup()

    public static let mostSteps = 200

    public init() {}

    private enum CodingKeys: String, CodingKey { case parameter, from, to, steps, presses, pairs, track }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        parameter = try c.decodeIfPresent(String.self, forKey: .parameter) ?? ""
        from = try c.decodeIfPresent(String.self, forKey: .from) ?? "0"
        to = try c.decodeIfPresent(String.self, forKey: .to) ?? "10"
        steps = try c.decodeIfPresent(Int.self, forKey: .steps) ?? 20
        pairs = try c.decodeIfPresent([Pair].self, forKey: .pairs) ?? []
        track = try c.decodeIfPresent(TrackSetup.self, forKey: .track) ?? TrackSetup()
        presses = try c.decodeIfPresent(Int.self, forKey: .presses) ?? track.cycles  // a file from when the two were one
    }
}

/// A pin pushed through a groove and let back.
public struct TrackSetup: Codable, Hashable, Sendable {
    /// The groove: its flat floor, or a sketch of its outline.
    public enum Groove: Codable, Hashable, Sendable {
        case face(FaceRef)
        case sketch(FeatureID)
    }

    public var groove: Groove?
    public var pinDiameter = 1.0
    /// The way the pin goes through the groove when pressed.
    public var direction = StressSetup.Down.plusX
    /// How far a press can take it, mm.
    public var travel = 10.0
    /// How many times it is pressed and let go.
    public var cycles = 2

    public init() {}
}
