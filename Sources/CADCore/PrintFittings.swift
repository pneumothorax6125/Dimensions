// Snap Lid, Hinge and Screw Post: a lid that snaps on a box that is there already, a hinge between two parts that prints in one go, and a
// post to screw into. They are steps of their own rather than a row of sketches: what they are made of is read from the parts at every
// rebuild, so the lid stays the shape of its box, the hinge stays between its parts and a post stays under the rim, whatever size those get.
// Their sizes are expressions, like any step's. They are built in CADKernel (SnapLidBuilder, HingeBuilder, ScrewPostBuilder).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A lid on the rim of an open box: a plate over the rim, a ring under it that goes into the opening, and a ridge round the ring that
/// snaps into a groove cut in the box's inside wall.
public struct SnapLidFeature: Codable, Hashable, Sendable {
    /// The box's flat rim: a face with the opening in it.
    public var rim: FaceRef
    /// The gap on each side between the ring and the inside wall.
    public var clearance: String
    /// The plate's.
    public var thickness: String
    /// How far the ring reaches into the box.
    public var depth: String
    /// How thick the ring's wall is.
    public var wall: String
    /// How far the ridge reaches into the box's wall; 0 is a lid that only slides in.
    public var snap: String

    public init(rim: FaceRef, clearance: String = "0.2 mm", thickness: String = "3 mm", depth: String = "6 mm", wall: String = "1.6 mm",
                snap: String = "0.3 mm") {
        self.rim = rim; self.clearance = clearance; self.thickness = thickness; self.depth = depth; self.wall = wall; self.snap = snap
    }
}

/// A pin hinge between two parts that stand side by side: two outer knuckles with the pin on one, the middle knuckle round the pin on the
/// other. It prints together with them, already assembled.
public struct HingeFeature: Codable, Hashable, Sendable {
    /// The upright side that gets the pin and the outer knuckles, and the one across from it.
    public var face: FaceRef
    public var other: FaceRef
    /// Where along the sides it sits, from the middle of the stretch they share.
    public var position: String
    /// Across a knuckle.
    public var diameter: String
    /// Across the pin.
    public var pin: String
    /// The length of one of the three knuckles.
    public var knuckle: String
    /// The gap between the knuckles, and round the pin.
    public var gap: String

    public init(face: FaceRef, other: FaceRef, position: String = "0 mm", diameter: String = "8 mm", pin: String = "3 mm", knuckle: String = "10 mm",
                gap: String = "0.4 mm") {
        self.face = face; self.other = other; self.position = position; self.diameter = diameter; self.pin = pin; self.knuckle = knuckle; self.gap = gap
    }

    /// The gap for a filament in which `fit` slides. What prints side by side needs twice the room of what is put together afterwards;
    /// under 0.3 mm it comes off the bed as one piece, and far over 0.8 it rattles.
    public static func gap(fit: Double) -> Double { min(max((2 * fit * 100).rounded() / 100, 0.3), 0.8) }
}

/// A round post on a flat face, with a hole down its middle that a screw cuts its own thread into. In an open box it can reach to just under
/// the rim, however high the box is.
public struct ScrewPostFeature: Codable, Hashable, Sendable, PlacedOnFace {
    /// The face it stands on, and where on it its middle is.
    public var face: FaceRef
    public var u: String
    public var v: String
    public var fromPart: Bool?
    /// The screw it is for: "M3".
    public var screw: String
    public var diameter: String
    /// Nil: up to `below` under the rim of the box it stands in.
    public var height: String?
    public var below: String
    /// The hole, and how deep it goes. It always stops above the face the post stands on.
    public var hole: String
    public var depth: String

    public init(face: FaceRef, u: String = "0 mm", v: String = "0 mm", screw: String = "M3", diameter: String = "7 mm", height: String? = "10 mm",
                below: String = "0.5 mm", hole: String = "2.6 mm", depth: String = "10 mm") {
        self.face = face; self.u = u; self.v = v; self.screw = screw; self.diameter = diameter; self.height = height; self.below = below
        self.hole = hole; self.depth = depth
    }

    /// The post's width and the hole's depth that suit a screw: two and a half times as wide, so the plastic doesn't split.
    public static func sizes(for screw: BoltSize) -> (diameter: Double, depth: Double) {
        let d = screw.diameter
        return (d == 2 ? 5.5 : d == 3 ? 7 : (d * 5).rounded(.up) / 2, d < 3 ? 8 : d < 4 ? 10 : max(12, 3 * d))
    }
}

extension CADDocument {
    /// These names, or all of them with the same number after them ("LidClearance2"), so that none is taken and a set stays a set.
    public func freeParameterNames(_ names: [String]) -> [String] {
        let taken = Set(parameters.map { $0.name.lowercased() })
        var n = 1
        while true {
            let made = n == 1 ? names : names.map { "\($0)\(n)" }
            if !made.contains(where: { taken.contains($0.lowercased()) }) { return made }
            n += 1
        }
    }
}
