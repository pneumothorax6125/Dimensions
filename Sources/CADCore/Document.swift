// The parametric document: parameters + an ordered feature timeline.
// It stores design intent only; geometry is always regenerated from it.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public typealias FeatureID = String

/// Where a sketch lives.
public enum PlaneRef: Codable, Hashable, Sendable {
    case xy, xz, yz
    case face(FaceRef)
    /// A construction plane, by the id of its Plane feature.
    case plane(FeatureID)

    /// A face or a construction plane, whose axes can point any way (not an origin plane).
    public var isFaceOrPlane: Bool {
        switch self {
        case .face, .plane: return true
        case .xy, .xz, .yz: return false
        }
    }
}

/// A face of a body, by persistent name ("plate.end"). `body` is the id of the feature that created the body.
public struct FaceRef: Codable, Hashable, Sendable {
    public var body: FeatureID
    public var face: String
    public init(body: FeatureID, face: String) { self.body = body; self.face = face }
}

/// A step at a point (u, v) of a flat face.
public protocol PlacedOnFace {
    var face: FaceRef { get }
    var u: String { get set }
    var v: String { get set }
    /// u and v are measured from the part's own zero point, straight onto the face. Nil: from the face's zero point, which can be a
    /// corner of the face and then moves when the part gets wider.
    var fromPart: Bool? { get set }
}

/// An edge of a body, by persistent name ("plate.end|plate.side.L3").
public struct EdgeRef: Codable, Hashable, Sendable {
    public var body: FeatureID
    public var edge: String
    public init(body: FeatureID, edge: String) { self.body = body; self.edge = edge }
}

/// A closed sketch region, identified by the ids of the curves bounding it. `hint` (sketch u, v)
/// picks between regions bounded by the same curves, e.g. two halves of a circle split by a line.
public struct ProfileRef: Codable, Hashable, Sendable {
    public var curves: [EntityID]
    public var hintU: Double
    public var hintV: Double
    /// Which side of each of its curves the region is on: true for the left of a line and the inside of a circle or arc. The
    /// hint is a fixed point, which means nothing once the sketch has moved; the sides move along. Nil in older files.
    public var sides: [EntityID: Bool]?
    public init(curves: [EntityID], hintU: Double = 0, hintV: Double = 0, sides: [EntityID: Bool]? = nil) {
        self.curves = curves.sorted(); self.hintU = hintU; self.hintV = hintV; self.sides = sides
    }
    public var tagString: String { curves.joined(separator: ",") }
}

public struct SketchFeature: Codable, Hashable, Sendable {
    public var plane: PlaneRef
    public var sketch: Sketch
    /// On a face or construction plane: the sketch's x axis runs level and its y axis upward, as the
    /// view shows the plane (true: every new sketch), or the kernel's own axes for the face, which
    /// can point any way (nil: sketches from before; Straighten Axes in the inspector turns one
    /// upright). The origin planes' axes are upright already.
    public var uprightAxes: Bool?
    /// Where the sketch's zero point lies on its plane, in the plane's own x and y, for one that was put on another face or plane
    /// (SketchReplane): the drawing lands well without one of its sizes or constraints changing. Nil: on the plane's zero point.
    public var zeroPoint: SIMD2<Double>?
    public init(plane: PlaneRef, sketch: Sketch, uprightAxes: Bool? = true) {
        self.plane = plane; self.sketch = sketch; self.uprightAxes = uprightAxes
    }
}

public enum ExtrudeExtent: Codable, Hashable, Sendable {
    case distance(String)                      // one side
    case symmetric(String)                     // total length, centred on the sketch plane
    case twoSides(String, back: String)
    /// Far enough to go through every body there is (for cuts, mostly).
    case throughAll
    /// Up to a flat face parallel to the sketch, wherever that face ends up.
    case toFace(FaceRef)
}

/// How far an extrude reaches from its sketch plane, the three ways with a typed size (the toolbar's choices).
public enum ExtrudeMode: String, Codable, CaseIterable, Sendable {
    /// One distance, to one side of the plane.
    case oneDirection
    /// A distance on each side of the plane.
    case twoDirections
    /// One length shared evenly: half to each side of the plane.
    case mirrored

    public var title: String {
        switch self {
        case .oneDirection: return "One Direction Extrude"
        case .twoDirections: return "Two Directions Extrude"
        case .mirrored: return "Mirrored Extrude"
        }
    }

    /// The title under its icon in the toolbar.
    public var shortTitle: String {
        switch self {
        case .oneDirection: return "One Direction"
        case .twoDirections: return "Two Directions"
        case .mirrored: return "Mirrored"
        }
    }
}

extension ExtrudeExtent {
    /// Which of the three sized ways this is; nil for Through All and To Face, which take no size.
    public var mode: ExtrudeMode? {
        switch self {
        case .distance: return .oneDirection
        case .twoSides: return .twoDirections
        case .symmetric: return .mirrored
        case .throughAll, .toFace: return nil
        }
    }

    /// The first (or only, or total) size typed, if the extent has one.
    public var size: String? {
        switch self {
        case .distance(let d), .symmetric(let d), .twoSides(let d, _): return d
        case .throughAll, .toFace: return nil
        }
    }

    /// The same size, reaching the way `new` says. The size carries over; a second side starts as
    /// long as the first.
    public func changed(to new: ExtrudeMode, fallback: String = "4 mm") -> ExtrudeExtent {
        let d = size ?? fallback
        switch new {
        case .oneDirection: return .distance(d)
        case .mirrored: return .symmetric(d)
        case .twoDirections:
            if case .twoSides = self { return self }
            return .twoSides(d, back: d)
        }
    }
}

public enum BodyOperation: String, Codable, Hashable, Sendable, CaseIterable {
    case newBody = "New Body", join = "Join", cut = "Cut", intersect = "Intersect"
}

public struct ExtrudeFeature: Codable, Hashable, Sendable {
    public var sketch: FeatureID
    public var profiles: [ProfileRef]
    public var extent: ExtrudeExtent
    /// Extrude against the sketch normal (into the material, for cuts on a face).
    public var flipped: Bool
    public var operation: BodyOperation
    /// Body to join/cut/intersect. Nil = the most recently created body.
    public var target: FeatureID?
    /// The bodies a Join, Cut or Intersect works on, picked in the Inspector; it wins over `target`. Nil = automatic:
    /// a cut goes through every body it reaches, a join or intersect works on `target` or else the newest body.
    /// A join with several bodies merges them into the first one.
    public var targets: [FeatureID]?
    /// Extrude a flat face of a body instead of sketch profiles (press-pull); `sketch` is then empty.
    public var face: FaceRef?
    /// More flat faces pulled out together with `face`, by the same distance, each along its own normal.
    public var moreFaces: [FaceRef]?
    /// Every face this extrude pulls: `face` and then `moreFaces`.
    public var allFaces: [FaceRef] { (face.map { [$0] } ?? []) + (moreFaces ?? []) }
    /// How far the sides lean as they leave the sketch plane, an angle expression: positive leans out (the
    /// shape grows as it goes), negative leans in. Nil (and zero) is a straight extrude.
    public var taper: String?
    /// Start from this flat face (parallel to the sketch) instead of the sketch plane: the profile is carried to
    /// the face's plane and extruded from there. Nil = start on the sketch plane.
    public var start: FaceRef?

    public init(sketch: FeatureID, profiles: [ProfileRef], extent: ExtrudeExtent, flipped: Bool = false,
                operation: BodyOperation = .newBody, target: FeatureID? = nil) {
        self.sketch = sketch; self.profiles = profiles; self.extent = extent
        self.flipped = flipped; self.operation = operation; self.target = target
    }

    /// Pulls a body's flat face out (join) or pushes it in (cut, with a negative distance).
    public init(face: FaceRef, more: [FaceRef] = [], extent: ExtrudeExtent = .distance("4 mm")) {
        self.init(sketch: "", profiles: [], extent: extent, operation: .join, target: face.body)
        self.face = face
        moreFaces = more.isEmpty ? nil : more
    }
}

/// How a projection meets the surface it lands on.
public enum ProjectMode: String, Codable, CaseIterable, Sendable {
    /// Stands out of the surface and joins the body (raised lettering).
    case emboss = "Emboss"
    /// Goes into the surface and is cut out of the body (engraved lettering).
    case deboss = "Deboss"
}

/// Sketch profiles (text, shapes) projected onto a body the way a projector throws them on a wall: along the
/// sketch's normal (or against it, flipped), landing on the faces that face the sketch. What lands follows the
/// surface, curved or flat, and is `height` thick along the surface's normals: raised (emboss) or cut in (deboss).
public struct ProjectFeature: Codable, Hashable, Sendable {
    public var sketch: FeatureID
    public var profiles: [ProfileRef]
    /// The body projected onto, by the id of the feature that made it.
    public var target: FeatureID
    /// The faces projected onto; none = every face of the body that faces the sketch.
    public var faces: [FaceRef]
    public var mode: ProjectMode
    /// How far it stands out of the surface or sinks into it (always more than zero; `mode` says which way).
    public var height: String
    /// Project against the sketch's normal, as for an extrude.
    public var flipped: Bool
    /// Lay the profiles onto round faces like a label on a can, at their true size, instead of throwing them on from
    /// the side, which stretches them where the surface turns away. Nil in files from before this existed: those
    /// keep projecting, so that they come out as they always did.
    public var wrap: Bool?
    public init(sketch: FeatureID, profiles: [ProfileRef], target: FeatureID, faces: [FaceRef] = [], mode: ProjectMode = .emboss,
                height: String = "1 mm", flipped: Bool = false, wrap: Bool? = nil) {
        self.sketch = sketch; self.profiles = profiles; self.target = target; self.faces = faces
        self.mode = mode; self.height = height; self.flipped = flipped; self.wrap = wrap
    }

    /// Sets the height from a size as typed or dragged: a negative one sinks the profiles in (a deboss), a positive one
    /// stands them out (an emboss), so one size drags both ways. The mode follows the sign; the height stays positive.
    public mutating func setHeight(_ text: String) {
        let typed = text.trimmingCharacters(in: .whitespaces)
        let sinks = typed.hasPrefix("-")
        height = sinks ? Self.withoutBrackets(String(typed.dropFirst()).trimmingCharacters(in: .whitespaces)) : typed
        mode = sinks ? .deboss : .emboss
    }

    /// Sets how far it goes, beside a choice of which way: a size without a sign leaves that as it is.
    public mutating func setSize(_ text: String) {
        let way = mode
        setHeight(text)
        if mode == .emboss { mode = way }
    }

    /// The height as a signed size: negative for a deboss, which is what a drag handle shows and sets.
    public var signedHeight: String {
        guard mode == .deboss else { return height }
        // One number or name takes the sign as it is; a sum needs brackets around it.
        return height.contains(where: { "+-*/^()".contains($0) }) ? "-(\(height))" : "-\(height)"
    }

    /// "(a + b)" as "a + b", but "(a) * (b)" as it is.
    private static func withoutBrackets(_ text: String) -> String {
        guard text.hasPrefix("("), text.hasSuffix(")") else { return text }
        var depth = 0
        for (i, c) in text.enumerated() {
            if c == "(" { depth += 1 } else if c == ")" { depth -= 1 }
            if depth == 0, i < text.count - 1 { return text }
        }
        return withoutBrackets(String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces))
    }
}

/// Connected sketch curves used as a path (sweep, pipe) or a rib's centre line.
public struct CurveRef: Codable, Hashable, Sendable {
    public var sketch: FeatureID
    public var curves: [EntityID]
    public init(sketch: FeatureID, curves: [EntityID]) { self.sketch = sketch; self.curves = curves }
}

/// A revolve axis: an origin axis, one of the sketch's own axes, or a line in the sketch.
public enum AxisRef: Codable, Hashable, Sendable {
    case x, y, z
    /// The sketch's horizontal / vertical axis through its origin.
    case sketchX, sketchY
    case line(EntityID)
}

public struct RevolveFeature: Codable, Hashable, Sendable {
    public var sketch: FeatureID
    public var profiles: [ProfileRef]
    public var axis: AxisRef
    public var angle: String
    public var operation: BodyOperation
    public var target: FeatureID?
    public init(sketch: FeatureID, profiles: [ProfileRef], axis: AxisRef, angle: String = "360 deg",
                operation: BodyOperation = .newBody, target: FeatureID? = nil) {
        self.sketch = sketch; self.profiles = profiles; self.axis = axis; self.angle = angle
        self.operation = operation; self.target = target
    }
}

public struct SweepFeature: Codable, Hashable, Sendable {
    public var sketch: FeatureID
    public var profiles: [ProfileRef]
    public var path: CurveRef
    public var operation: BodyOperation
    public var target: FeatureID?
    /// The bodies a Join, Cut or Intersect works on, picked in the Inspector; it wins over `target`. Nil = automatic,
    /// as for an extrude: a cut goes through every body it reaches, a join or intersect works on `target` or else the
    /// newest body. A join with several bodies merges them into the first one.
    public var targets: [FeatureID]?
    /// How far the profile turns about the path from its start to its end, an angle expression, spread evenly along the path.
    /// Nil (or zero) is the plain sweep, which keeps the profile as it was set against the path.
    public var twist: String?
    public init(sketch: FeatureID, profiles: [ProfileRef], path: CurveRef, operation: BodyOperation = .newBody,
                target: FeatureID? = nil, twist: String? = nil) {
        self.sketch = sketch; self.profiles = profiles; self.path = path; self.operation = operation; self.target = target
        self.twist = twist
    }
}

/// One cross-section of a loft: a profile in a sketch.
public struct LoftSection: Codable, Hashable, Sendable {
    public var sketch: FeatureID
    public var profile: ProfileRef
    public init(sketch: FeatureID, profile: ProfileRef) { self.sketch = sketch; self.profile = profile }
}

public struct LoftFeature: Codable, Hashable, Sendable {
    public var sections: [LoftSection]
    /// Straight sides between sections instead of smooth ones.
    public var ruled: Bool
    /// A centerline for the loft to follow, drawn in a sketch that crosses the profiles: an open chain of curves that runs from
    /// the first profile to the last. The shape then bends along it instead of taking the shortest way between the profiles
    /// (and `ruled` is not used: a loft along a path is always smooth). Nil = a plain loft.
    public var path: CurveRef?
    public var operation: BodyOperation
    public var target: FeatureID?
    public init(sections: [LoftSection], ruled: Bool = false, path: CurveRef? = nil, operation: BodyOperation = .newBody,
                target: FeatureID? = nil) {
        self.sections = sections; self.ruled = ruled; self.path = path; self.operation = operation; self.target = target
    }
}

/// A profile swept along a straight line while it turns about that line and slides sideways: a twisted bar, a propeller or
/// turbine blade, a screw-like vase. The profile (drawn in `sketch`) is the section where the sweep starts; along the way it
/// turns by an angle that goes from `startAngle` to `endAngle` and moves by (`shiftU`, `shiftV`) in the sketch's own x and y.
/// Join, cut or intersect it with a body to shape it further: a twisted plate intersected with an extruded outline is a blade.
public struct TwistSweepFeature: Codable, Hashable, Sendable {
    public var sketch: FeatureID
    public var profiles: [ProfileRef]
    /// How far it runs, along the sketch's normal (against it when `flipped`).
    public var distance: String
    public var flipped: Bool
    /// The turn at the start and at the end of the run, counter-clockwise seen from the sketch's front. At the start the profile
    /// is turned by `startAngle` from where it was drawn.
    public var startAngle: String
    public var endAngle: String
    /// How the turn is spread along the run: 1 is evenly; above 1 it comes late (flat at the start, steep at the end), below 1 early.
    public var curve: String
    /// How far the profile has slid by the end, in the sketch's x and y (a lean or a rise along the run).
    public var shiftU: String
    public var shiftV: String
    /// The point of the sketch the profile turns about, in the sketch's x and y; nil is the middle of the profile.
    public var pivotU: String?
    public var pivotV: String?
    public var operation: BodyOperation
    public var target: FeatureID?
    /// The bodies a Join, Cut or Intersect works on (see `SweepFeature.targets`).
    public var targets: [FeatureID]?
    public init(sketch: FeatureID, profiles: [ProfileRef], distance: String = "20 mm", flipped: Bool = false,
                startAngle: String = "0 deg", endAngle: String = "90 deg", curve: String = "1", shiftU: String = "0 mm",
                shiftV: String = "0 mm", pivotU: String? = nil, pivotV: String? = nil, operation: BodyOperation = .newBody,
                target: FeatureID? = nil) {
        self.sketch = sketch; self.profiles = profiles; self.distance = distance; self.flipped = flipped
        self.startAngle = startAngle; self.endAngle = endAngle; self.curve = curve; self.shiftU = shiftU; self.shiftV = shiftV
        self.pivotU = pivotU; self.pivotV = pivotV; self.operation = operation; self.target = target
    }
}

/// A thin wall grown from an open sketch curve until it meets the body, thickened across the sketch plane.
public struct RibFeature: Codable, Hashable, Sendable {
    public var path: CurveRef
    public var thickness: String
    /// Body to add the rib to. Nil = the body the rib adds the most to (the newest one wins a tie).
    public var target: FeatureID?
    public init(path: CurveRef, thickness: String = "2 mm", target: FeatureID? = nil) {
        self.path = path; self.thickness = thickness; self.target = target
    }
}

public enum HoleKind: String, Codable, Hashable, Sendable, CaseIterable {
    case simple = "Simple", counterbore = "Counterbore", countersink = "Countersink"
}

/// A drilled hole on a flat face, at (u, v) in the face's plane frame.
public struct HoleFeature: Codable, Hashable, Sendable, PlacedOnFace {
    public var face: FaceRef
    public var u: String
    public var v: String
    public var fromPart: Bool?
    public var kind: HoleKind
    public var diameter: String
    /// Depth of the full diameter; nil = through all.
    public var depth: String?
    /// Drill point angle; "0 deg" = flat bottom.
    public var tipAngle: String
    public var headDiameter: String
    public var headDepth: String
    public var headAngle: String
    /// The screw a ready-made hole was picked for ("M3"), so Add Bolt puts that one in: a wide M3 hole is as wide as a narrow M4 one. Nil
    /// for any other hole, and in older files. It changes nothing that is built.
    public var screw: String?
    /// The ready-made hole it was made from ("magnet-6x2"), for the list of what to buy. Nil for any other, and in older files.
    public var hardware: String?
    public init(face: FaceRef, u: String, v: String, kind: HoleKind = .simple, diameter: String = "5 mm",
                depth: String? = "10 mm", tipAngle: String = "118 deg", headDiameter: String = "9 mm",
                headDepth: String = "3 mm", headAngle: String = "90 deg") {
        self.face = face; self.u = u; self.v = v; self.kind = kind; self.diameter = diameter; self.depth = depth
        self.tipAngle = tipAngle; self.headDiameter = headDiameter; self.headDepth = headDepth; self.headAngle = headAngle
    }
}

public enum PrimitiveKind: String, Codable, Hashable, Sendable, CaseIterable {
    case box = "Box", cylinder = "Cylinder", sphere = "Sphere", torus = "Torus", coil = "Coil"
}

/// A box, cylinder, sphere, torus or coil standing on a plane, centred at (u, v) in the plane's frame.
/// Sizes each kind uses: box width, length, height · cylinder diameter, height · sphere diameter ·
/// torus diameter, tube · coil diameter, tube (section), pitch, turns.
public struct PrimitiveFeature: Codable, Hashable, Sendable {
    public var kind: PrimitiveKind
    public var plane: PlaneRef
    public var u: String
    public var v: String
    public var width: String
    public var length: String
    public var height: String
    public var diameter: String
    public var tube: String
    public var pitch: String
    public var turns: String
    public var operation: BodyOperation
    public var target: FeatureID?
    public init(kind: PrimitiveKind, plane: PlaneRef, u: String = "0 mm", v: String = "0 mm", width: String = "20 mm",
                length: String = "20 mm", height: String = "20 mm", diameter: String = "20 mm", tube: String = "4 mm",
                pitch: String = "6 mm", turns: String = "4", operation: BodyOperation = .newBody, target: FeatureID? = nil) {
        self.kind = kind; self.plane = plane; self.u = u; self.v = v; self.width = width; self.length = length
        self.height = height; self.diameter = diameter; self.tube = tube; self.pitch = pitch; self.turns = turns
        self.operation = operation; self.target = target
    }
}

/// A round pipe along a path; `wall` makes it hollow.
public struct PipeFeature: Codable, Hashable, Sendable {
    public var path: CurveRef
    public var diameter: String
    public var wall: String?
    public var operation: BodyOperation
    public var target: FeatureID?
    public init(path: CurveRef, diameter: String = "5 mm", wall: String? = nil, operation: BodyOperation = .newBody,
                target: FeatureID? = nil) {
        self.path = path; self.diameter = diameter; self.wall = wall; self.operation = operation; self.target = target
    }
}

public enum Axis3: String, Codable, Hashable, Sendable, CaseIterable {
    case x = "X", y = "Y", z = "Z"
}

/// Moves and turns bodies and sketches: first turned by (rx, ry, rz) about axes parallel to X, Y and Z
/// through the pivot (the middle of what moves, unless a pivot point is set), in that order, then moved by (dx, dy, dz). A moved sketch is moved
/// for the features after this one. `arrow` and `rotating` say which value the drag handle's typed
/// field sets: the distance along `arrow`, or, when `rotating`, the turn about it.
public struct MoveFeature: Codable, Hashable, Sendable {
    public var bodies: [FeatureID]
    public var sketches: [FeatureID]
    public var dx: String
    public var dy: String
    public var dz: String
    public var rx: String
    public var ry: String
    public var rz: String
    public var arrow: Axis3
    public var rotating: Bool
    /// The point (in world coordinates, before the move) the turns are about. All three or none: none means
    /// the middle of what moves.
    public var pivotX: String?
    public var pivotY: String?
    public var pivotZ: String?
    /// For a move of sketches alone: the bodies and features made from those sketches anywhere in the timeline follow the
    /// move (true, the default), or only what comes after it (false, as files from before this choice behave).
    public var carry: Bool
    public init(bodies: [FeatureID], sketches: [FeatureID] = [], dx: String = "0 mm", dy: String = "0 mm",
                dz: String = "0 mm", rx: String = "0 deg", ry: String = "0 deg", rz: String = "0 deg",
                arrow: Axis3 = .x, rotating: Bool = false, pivot: [String]? = nil, carry: Bool = true) {
        self.bodies = bodies; self.sketches = sketches; self.dx = dx; self.dy = dy; self.dz = dz
        self.rx = rx; self.ry = ry; self.rz = rz; self.arrow = arrow; self.rotating = rotating
        self.carry = carry; self.pivot = pivot
    }

    /// The pivot point as three expressions, or nil for the middle of what moves.
    public var pivot: [String]? {
        get { if let x = pivotX, let y = pivotY, let z = pivotZ { return [x, y, z] } else { return nil } }
        set { pivotX = newValue?[0]; pivotY = newValue?[1]; pivotZ = newValue?[2] }
    }

    private enum CodingKeys: String, CodingKey { case bodies, sketches, dx, dy, dz, rx, ry, rz, arrow, rotating, pivotX, pivotY, pivotZ, carry }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bodies = try c.decode([FeatureID].self, forKey: .bodies)
        sketches = try c.decodeIfPresent([FeatureID].self, forKey: .sketches) ?? []  // older files move bodies only
        dx = try c.decode(String.self, forKey: .dx)
        dy = try c.decode(String.self, forKey: .dy)
        dz = try c.decode(String.self, forKey: .dz)
        rx = try c.decodeIfPresent(String.self, forKey: .rx) ?? "0 deg"  // older files only move
        ry = try c.decodeIfPresent(String.self, forKey: .ry) ?? "0 deg"
        rz = try c.decodeIfPresent(String.self, forKey: .rz) ?? "0 deg"
        arrow = try c.decode(Axis3.self, forKey: .arrow)
        rotating = try c.decodeIfPresent(Bool.self, forKey: .rotating) ?? false
        pivotX = try c.decodeIfPresent(String.self, forKey: .pivotX)  // older files turn about the middle
        pivotY = try c.decodeIfPresent(String.self, forKey: .pivotY)
        pivotZ = try c.decodeIfPresent(String.self, forKey: .pivotZ)
        carry = try c.decodeIfPresent(Bool.self, forKey: .carry) ?? false  // older files move the sketch only from here on
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(bodies, forKey: .bodies)
        if !sketches.isEmpty { try c.encode(sketches, forKey: .sketches) }
        try c.encode(dx, forKey: .dx)
        try c.encode(dy, forKey: .dy)
        try c.encode(dz, forKey: .dz)
        // Older versions of the app read files that don't turn anything; keep them that way.
        if [rx, ry, rz] != ["0 deg", "0 deg", "0 deg"] { try c.encode(rx, forKey: .rx); try c.encode(ry, forKey: .ry); try c.encode(rz, forKey: .rz) }
        try c.encode(arrow, forKey: .arrow)
        if rotating { try c.encode(rotating, forKey: .rotating) }
        if let pivot { try c.encode(pivot[0], forKey: .pivotX); try c.encode(pivot[1], forKey: .pivotY); try c.encode(pivot[2], forKey: .pivotZ) }
        try c.encode(carry, forKey: .carry)
    }

    /// The distance along an axis, or the turn about it, as stored.
    public func distance(_ a: Axis3) -> String { a == .x ? dx : a == .y ? dy : dz }
    public func turn(_ a: Axis3) -> String { a == .x ? rx : a == .y ? ry : rz }
}

/// Which of a plane's own axes (through its origin) a construction plane turns about.
public enum PlaneAxis: String, Codable, Hashable, Sendable, CaseIterable {
    case horizontal = "Horizontal", vertical = "Vertical"
}

/// How far a drawn construction plane reaches from its origin along its own axes, in mm. Only the
/// drawing: a plane is endless to everything that sketches on it or mirrors across it.
public struct PlaneExtent: Codable, Hashable, Sendable {
    public var uMin: Double, uMax: Double, vMin: Double, vMax: Double
    public init(uMin: Double, uMax: Double, vMin: Double, vMax: Double) {
        self.uMin = uMin; self.uMax = uMax; self.vMin = vMin; self.vMax = vMax
    }
    /// A square centred on the origin.
    public init(side: Double) { self.init(uMin: -side / 2, uMax: side / 2, vMin: -side / 2, vMax: side / 2) }
}

/// A construction plane: another plane (an origin plane, a flat face or another construction
/// plane) turned about one of its axes, then moved along its normal.
public struct PlaneFeature: Codable, Hashable, Sendable {
    /// The plane it starts from. Not used when `along` is set.
    public var base: PlaneRef
    public var offset: String
    public var angle: String
    public var axis: PlaneAxis
    /// The size it is drawn at, once an edge has been dragged; until then a square sized to the model.
    /// Changing it rebuilds nothing (see `CADDocument.ignoringPresentation`).
    public var extent: PlaneExtent?
    /// Set: the plane starts square to a sketch path, at a point along it, instead of on `base`. `offset` (along
    /// the path's direction there) and `angle` still apply on top, so a path plane can be nudged or tilted.
    public var along: PlanePath?
    /// Set: `base` is turned by `angle` about this axis or edge (instead of about its own x or y axis), then moved
    /// `offset` along its new normal. `axis` is not used.
    public var turn: PlaneTurn?
    public init(base: PlaneRef, offset: String = "10 mm", angle: String = "0 deg", axis: PlaneAxis = .horizontal,
                extent: PlaneExtent? = nil, along: PlanePath? = nil, turn: PlaneTurn? = nil) {
        self.base = base; self.offset = offset; self.angle = angle; self.axis = axis; self.extent = extent; self.along = along
        self.turn = turn
    }
    /// A plane turned by `angle` from `base` about `axis` (an origin axis, a straight or circular edge, or a round face).
    public init(base: PlaneRef, turnedBy angle: String, about turn: PlaneTurn, offset: String = "0 mm") {
        self.init(base: base, offset: offset, angle: angle, turn: turn)
    }
    /// A plane square to `path`, `position` of the way along it (0 = start, 1 = end).
    public init(along path: CurveRef, position: String = "0.5", offset: String = "0 mm", angle: String = "0 deg") {
        self.init(base: .xy, offset: offset, angle: angle, along: PlanePath(path: path, position: position))
    }
}

/// How a construction plane is turned from its base: about an axis (an origin axis, an edge of a body, or the axis of a round
/// face). With `directionOnly`, only the axis's direction counts: it is projected onto the base plane and the plane pivots about
/// a point on the base, (`pivotU`, `pivotV`) in the base's own frame, or the base's origin when there is none.
public struct PlaneTurn: Codable, Hashable, Sendable {
    public var axis: PatternAxis
    public var directionOnly: Bool
    public var pivotU: String?
    public var pivotV: String?
    public init(axis: PatternAxis, directionOnly: Bool = false, pivotU: String? = nil, pivotV: String? = nil) {
        self.axis = axis; self.directionOnly = directionOnly; self.pivotU = pivotU; self.pivotV = pivotV
    }
}

/// Where a construction plane stands on a path of sketch curves: square to the path, so the plane's normal is the
/// path's direction there. Its x axis lies in the path sketch's plane (sideways to the path) and its y axis is the
/// sketch's normal.
public struct PlanePath: Codable, Hashable, Sendable {
    public var path: CurveRef
    /// How far along the path, as a fraction of its length (an expression without a unit): 0 is the start, 1 the end.
    /// Outside 0…1 it is held at the nearest end.
    public var position: String
    public init(path: CurveRef, position: String = "0.5") { self.path = path; self.position = position }
}

/// Mirrors bodies across a plane, or along a line: an origin axis or a straight edge. Along a line, the
/// mirror plane contains the line and stands square to the plane the line lies in (for an edge, its first
/// flat face; for the X and Y axes the floor; for the Z axis the XZ plane), so the copy is a true mirror
/// image. When `line` is set, `plane` is not used. Join adds each mirrored copy to its body; New Body keeps
/// the copies as a body of their own.
public struct MirrorFeature: Codable, Hashable, Sendable {
    public var bodies: [FeatureID]
    public var plane: PlaneRef
    public var operation: BodyOperation
    /// The axis or edge to mirror along instead of across `plane`.
    public var line: PatternAxis?
    public init(bodies: [FeatureID], plane: PlaneRef = .yz, operation: BodyOperation = .join, line: PatternAxis? = nil) {
        self.bodies = bodies; self.plane = plane; self.operation = operation; self.line = line
    }
}

/// A direction or axis for patterns: an origin axis, a straight edge of a body (or, to go round, a circular edge:
/// the axis through its centre), or a round face (the axis of the cylinder).
public enum PatternAxis: Codable, Hashable, Sendable {
    case x, y, z
    case edge(EdgeRef)
    case cylinder(FaceRef)
}

public enum PatternKind: String, Codable, Hashable, Sendable, CaseIterable {
    case linear = "Linear", circular = "Circular"
}

/// A curve a pattern's copies follow, instead of going straight: sketch curves joined end to end, or a body's edge.
public struct PatternPath: Codable, Hashable, Sendable {
    public enum Source: Codable, Hashable, Sendable {
        case curves(CurveRef)
        case edge(EdgeRef)
    }
    public var source: Source
    /// True: the copies share out the path (to its far end, or all the way round a closed one).
    /// False: they stand `spacing` apart, measured along it.
    public var spread: Bool
    /// True: each copy turns as the path does. False: copies keep the original's orientation.
    public var turns: Bool
    public init(_ source: Source, spread: Bool = true, turns: Bool = true) {
        self.source = source; self.spread = spread; self.turns = turns
    }
}

/// Copies bodies in a row (linear: `spacing` apart along `axis`) or around an axis (circular:
/// spread over `spacing` degrees, 360 = all the way round). `count` includes the original.
///
/// With `features` set it repeats those features instead of bodies: each copy of a projection, cut, join or hole is
/// laid again, moved or turned the same way, with the same operation on the same bodies. `bodies` and `operation`
/// are not used then.
public struct PatternFeature: Codable, Hashable, Sendable {
    public var kind: PatternKind
    public var bodies: [FeatureID]
    public var axis: PatternAxis
    public var count: String
    public var spacing: String
    public var operation: BodyOperation
    /// The features to repeat (nil = repeat `bodies`). Files from before feature patterns existed have none.
    public var features: [FeatureID]?
    /// Copies follow this path (the kind is linear then, and `axis` is not used). Nil = straight or around.
    public var along: PatternPath?
    public init(kind: PatternKind, bodies: [FeatureID], axis: PatternAxis = .x, count: String = "3",
                spacing: String? = nil, operation: BodyOperation = .join, features: [FeatureID]? = nil, along: PatternPath? = nil) {
        self.along = along
        self.kind = kind; self.bodies = bodies; self.axis = axis; self.count = count
        self.spacing = spacing ?? (kind == .linear ? "20 mm" : "360 deg"); self.operation = operation
        self.features = features
    }
}

/// Hollows a body: the picked faces are removed (left open) and the rest becomes walls.
public struct ShellFeature: Codable, Hashable, Sendable {
    public var body: FeatureID
    public var faces: [FaceRef]
    public var thickness: String
    /// Walls grow into the body (true) or out of it.
    public var inside: Bool
    public init(body: FeatureID, faces: [FaceRef], thickness: String = "2 mm", inside: Bool = true) {
        self.body = body; self.faces = faces; self.thickness = thickness; self.inside = inside
    }
}

/// Leans faces over by a draft angle, as a mould needs: each picked face keeps the line where it meets the
/// `fixed` face (a flat face of the same body) and tilts away from it, so the body gets narrower the further
/// it goes from that face. A negative angle leans them the other way and widens it.
public struct DraftFeature: Codable, Hashable, Sendable {
    public var body: FeatureID
    /// The faces to lean.
    public var faces: [FaceRef]
    /// The flat face that stays put: its plane is the one the faces pivot about, and its inward normal is the pull
    /// direction. Nil when the model offered none (the feature then says what is missing).
    public var fixed: FaceRef?
    public var angle: String
    public init(body: FeatureID, faces: [FaceRef], fixed: FaceRef?, angle: String = "5 deg") {
        self.body = body; self.faces = faces; self.fixed = fixed; self.angle = angle
    }
}

/// Divides bodies into new bodies along a plane, a face or a sketch profile. A plane or a flat face cuts all the way
/// through (it runs on without end); a curved face cuts only where it is. A body the tool doesn't cross stays as it
/// is. The pieces of a body come in a fixed order: the first keeps the body's identity, the rest are bodies of
/// their own.
public struct SplitFeature: Codable, Hashable, Sendable {
    public enum Tool: Codable, Hashable, Sendable {
        /// An origin plane or a construction plane.
        case plane(PlaneRef)
        /// A face of a body: its plane when it is flat, the face itself when it is curved.
        case face(FaceRef)
        /// A profile of a sketch, by the id of the sketch: the plane the sketch lies on.
        case profile(FeatureID)
        /// No cut: each separate solid of the body becomes a body of its own (Split into Parts).
        case parts
    }
    public var bodies: [FeatureID]
    public var tool: Tool
    public init(bodies: [FeatureID], tool: Tool) { self.bodies = bodies; self.tool = tool }
}

/// Lays a body on the floor (the XY plane, z = 0, with Z up): turns it so the picked flat face looks straight down,
/// then lets it drop until that face sits flush. The face stays where it is sideways.
/// `alongside` are other bodies (the ones in the same browser folder) that turn and drop with it, as one piece.
public struct LayOnFloorFeature: Codable, Hashable, Sendable {
    public var face: FaceRef
    public var alongside: [FeatureID]
    public init(face: FaceRef, alongside: [FeatureID] = []) { self.face = face; self.alongside = alongside }

    private enum CodingKeys: String, CodingKey { case face, alongside }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        face = try c.decode(FaceRef.self, forKey: .face)
        alongside = try c.decodeIfPresent([FeatureID].self, forKey: .alongside) ?? []  // older files lay one body
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(face, forKey: .face)
        if !alongside.isEmpty { try c.encode(alongside, forKey: .alongside) }
    }
}

/// Combines bodies: joins the tool bodies to the target, cuts them out of it, or keeps only where
/// they overlap. The tool bodies are used up unless `keepTools` is set.
public struct CombineFeature: Codable, Hashable, Sendable {
    public var target: FeatureID
    public var tools: [FeatureID]
    /// Join, Cut or Intersect (New Body isn't offered).
    public var operation: BodyOperation
    public var keepTools: Bool
    public init(target: FeatureID, tools: [FeatureID], operation: BodyOperation = .join, keepTools: Bool = false) {
        self.target = target; self.tools = tools; self.operation = operation; self.keepTools = keepTools
    }
}

/// Scales sketches and bodies evenly. Sketches scale about their own origins; the features after it see the
/// scaled sketches, while a sketch itself stays as it was drawn, so its dimensions and this factor stay editable.
/// Bodies scale about the middle of their bounding box (all the bodies together, so their layout scales too).
public struct ScaleFeature: Codable, Hashable, Sendable {
    public var sketches: [FeatureID]
    public var bodies: [FeatureID]
    /// Plain number, or an expression: "2", "width / 40".
    public var factor: String
    /// For a scale of sketches alone: what was made from them anywhere in the timeline follows (true), or only what comes after.
    public var carry: Bool
    public init(sketches: [FeatureID] = [], bodies: [FeatureID] = [], factor: String = "1", carry: Bool = true) {
        self.sketches = sketches; self.bodies = bodies; self.factor = factor; self.carry = carry
    }

    private enum CodingKeys: String, CodingKey { case sketches, bodies, factor, carry }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sketches = try c.decode([FeatureID].self, forKey: .sketches)
        bodies = try c.decodeIfPresent([FeatureID].self, forKey: .bodies) ?? []  // older files scale sketches only
        factor = try c.decode(String.self, forKey: .factor)
        carry = try c.decodeIfPresent(Bool.self, forKey: .carry) ?? false  // older files scale the sketch only from here on
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(sketches, forKey: .sketches)
        if !bodies.isEmpty { try c.encode(bodies, forKey: .bodies) }
        try c.encode(factor, forKey: .factor)
        try c.encode(carry, forKey: .carry)
    }
}

/// Rotates bodies about an axis (parallel to X, Y or Z) through the middle of their bounding box.
public struct RotateFeature: Codable, Hashable, Sendable {
    public var bodies: [FeatureID]
    public var axis: Axis3
    public var angle: String
    public init(bodies: [FeatureID], axis: Axis3 = .z, angle: String = "0 deg") {
        self.bodies = bodies; self.axis = axis; self.angle = angle
    }
}

/// How a chamfer is measured.
public enum ChamferMode: String, Codable, CaseIterable, Sendable {
    /// The same distance from the edge on both faces.
    case equalDistance
    /// A distance on one face, and the angle the chamfer makes with it.
    case distanceAngle
    /// A distance on each face.
    case twoDistances

    public var title: String {
        switch self {
        case .equalDistance: return "Equal Distance Chamfer"
        case .distanceAngle: return "Distance and Angle Chamfer"
        case .twoDistances: return "Two Distance Chamfer"
        }
    }

    /// The title under its icon in the toolbar.
    public var shortTitle: String {
        switch self {
        case .equalDistance: return "Equal Distance"
        case .distanceAngle: return "Distance and Angle"
        case .twoDistances: return "Two Distance"
        }
    }

    /// What the second value is: an angle, a length, or nothing.
    public var secondKind: UnitKind? {
        switch self {
        case .equalDistance: return nil
        case .distanceAngle: return .angle
        case .twoDistances: return .length
        }
    }
}

/// Fillet (size = radius) or chamfer (size = distance) on a set of edges, and on every edge
/// around a set of faces (found again at each rebuild, so they follow the face as it changes).
/// A chamfer can also be measured two ways (`mode`): `size` is then the distance on one face, and
/// `second` the distance on the other face or the angle to the first.
public struct EdgeFeature: Codable, Hashable, Sendable {
    public var edges: [EdgeRef]
    public var faces: [FaceRef]
    public var size: String
    public var mode: ChamferMode
    /// The chamfer's second distance or angle (see `mode`); empty for an equal-distance chamfer.
    public var second: String
    /// The first distance goes on the other of the edge's two faces. Without it: on the picked face when
    /// faces were picked, else on the face with the smaller name.
    public var flipped: Bool
    /// A fillet that curves the other way: a quarter-round scoop on a convex edge, a bead on a concave one, the arc
    /// centred on the edge (so it meets the faces at a crease, not tangent). Fillets only.
    public var concave: Bool

    public init(edges: [EdgeRef], faces: [FaceRef] = [], size: String, mode: ChamferMode = .equalDistance, second: String = "",
                flipped: Bool = false, concave: Bool = false) {
        self.edges = edges; self.faces = faces; self.size = size; self.mode = mode; self.second = second; self.flipped = flipped
        self.concave = concave
    }

    /// Switches how the chamfer is measured. The second value starts afresh when what it measures changes
    /// (a length or an angle): the first distance again, or 45 degrees.
    public mutating func setMode(_ new: ChamferMode) {
        guard new != mode else { return }
        let changesKind = new.secondKind != mode.secondKind
        mode = new
        guard changesKind else { return }
        switch new {
        case .equalDistance: second = ""
        case .twoDistances: second = size
        case .distanceAngle: second = "45 deg"
        }
    }

    private enum CodingKeys: String, CodingKey { case edges, faces, size, mode, second, flipped, concave }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        edges = try c.decode([EdgeRef].self, forKey: .edges)
        faces = try c.decodeIfPresent([FaceRef].self, forKey: .faces) ?? []  // older files: edges only
        size = try c.decode(String.self, forKey: .size)
        mode = try c.decodeIfPresent(ChamferMode.self, forKey: .mode) ?? .equalDistance
        second = try c.decodeIfPresent(String.self, forKey: .second) ?? ""
        flipped = try c.decodeIfPresent(Bool.self, forKey: .flipped) ?? false
        concave = try c.decodeIfPresent(Bool.self, forKey: .concave) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(edges, forKey: .edges)
        if !faces.isEmpty { try c.encode(faces, forKey: .faces) }
        try c.encode(size, forKey: .size)
        if mode != .equalDistance { try c.encode(mode, forKey: .mode) }
        if !second.isEmpty { try c.encode(second, forKey: .second) }
        if flipped { try c.encode(flipped, forKey: .flipped) }
        if concave { try c.encode(concave, forKey: .concave) }
    }
}

/// A body read from a STEP or STL file. The file's contents are kept in the document, so the part
/// rebuilds without the original file. Its faces are named by their place in the file.
public struct ImportFeature: Codable, Hashable, Sendable {
    /// The name of the file it came from, for showing only.
    public var fileName: String
    /// The STEP or STL file's contents.
    public var data: Data
    /// What its faces are called, in the file's order, when that is known: a linked part keeps the names they have in its original
    /// ("plate.end"), so the steps after it still find them when a new version lists its faces in another order. Nil: named by place.
    public var faceNames: [String]?
    /// The part it is a copy of, when it can follow it (see `PartLink`).
    public var link: PartLink?
    public init(fileName: String, data: Data, faceNames: [String]? = nil, link: PartLink? = nil) {
        self.fileName = fileName; self.data = data; self.faceNames = faceNames; self.link = link
    }
}

/// Where a linked part was taken from, and which version. The shape itself is in the import step, so a part opens in full without
/// the original; this only says where to look for a newer one.
public struct PartLink: Codable, Hashable, Sendable {
    /// Where the original is, "~" for the home folder.
    public var path: String
    /// The same from the folder this part is saved in, so moving both files together keeps the link. Nil until this part is saved.
    public var relativePath: String?
    /// The body in the original.
    public var body: FeatureID
    /// The version taken: a mark of the file as it was, byte for byte, and one of its design alone (a changed colour or picture
    /// is no new version).
    public var fileMark: String
    public var designMark: String
    public init(path: String, relativePath: String? = nil, body: FeatureID, fileMark: String, designMark: String) {
        self.path = path; self.relativePath = relativePath; self.body = body; self.fileMark = fileMark; self.designMark = designMark
    }
}

/// A reference image (a canvas) lying on a plane or flat face, centred at (u, v) in the plane's frame.
/// It is for tracing and measuring against, and builds nothing. The image's file is kept in the
/// document, so the part opens without the original.
public struct ImageFeature: Codable, Hashable, Sendable {
    public var plane: PlaneRef
    /// The name of the file it came from, for showing only.
    public var fileName: String
    /// The image file's contents (PNG, JPEG, HEIC…).
    public var data: Data
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var u: String
    public var v: String
    /// Width across the plane's x axis; the height follows the picture's proportions.
    public var width: String
    /// Turn about the centre, counter-clockwise as the plane is seen.
    public var angle: String
    /// 0 (see-through) to 1 (solid). Changing it rebuilds nothing (see `CADDocument.ignoringPresentation`).
    public var opacity: Double
    public init(plane: PlaneRef, fileName: String, data: Data, pixelWidth: Int, pixelHeight: Int, u: String = "0 mm",
                v: String = "0 mm", width: String = "100 mm", angle: String = "0 deg", opacity: Double = 0.5) {
        self.plane = plane; self.fileName = fileName; self.data = data
        self.pixelWidth = max(pixelWidth, 1); self.pixelHeight = max(pixelHeight, 1)
        self.u = u; self.v = v; self.width = width; self.angle = angle; self.opacity = min(max(opacity, 0), 1)
    }
    /// Height over width.
    public var aspect: Double { Double(pixelHeight) / Double(pixelWidth) }
}

public struct Feature: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: Codable, Hashable, Sendable {
        case sketch(SketchFeature)
        case extrude(ExtrudeFeature)
        case fillet(EdgeFeature)
        case chamfer(EdgeFeature)
        case revolve(RevolveFeature)
        case sweep(SweepFeature)
        case loft(LoftFeature)
        case twistSweep(TwistSweepFeature)
        case rib(RibFeature)
        case hole(HoleFeature)
        case bolt(BoltFeature)
        case snapLid(SnapLidFeature)
        case hinge(HingeFeature)
        case screwPost(ScrewPostFeature)
        case printShape(PrintShapeFeature)
        case thread(ThreadFeature)
        case primitive(PrimitiveFeature)
        case pipe(PipeFeature)
        case move(MoveFeature)
        case rotate(RotateFeature)
        case scale(ScaleFeature)
        case combine(CombineFeature)
        case split(SplitFeature)
        case layOnFloor(LayOnFloorFeature)
        case plane(PlaneFeature)
        case mirror(MirrorFeature)
        case pattern(PatternFeature)
        case shell(ShellFeature)
        case draft(DraftFeature)
        case project(ProjectFeature)
        case importBody(ImportFeature)
        case image(ImageFeature)
    }
    public var id: FeatureID
    public var name: String
    public var suppressed: Bool
    public var kind: Kind

    public init(id: FeatureID = IDs.make(), name: String, suppressed: Bool = false, _ kind: Kind) {
        self.id = id; self.name = name; self.suppressed = suppressed; self.kind = kind
    }

    public var typeName: String {
        switch kind {
        case .sketch: return "Sketch"
        case .extrude: return "Extrude"
        case .fillet: return "Fillet"
        case .chamfer: return "Chamfer"
        case .revolve: return "Revolve"
        case .sweep: return "Sweep"
        case .loft: return "Loft"
        case .twistSweep: return "Twist Sweep"
        case .rib: return "Rib"
        case .hole: return "Hole"
        case .bolt: return "Bolt"
        case .snapLid: return "Snap Lid"
        case .hinge: return "Hinge"
        case .screwPost: return "Screw Post"
        case .printShape(let p): return p.style.title
        case .thread: return "Thread"
        case .primitive(let p): return p.kind.rawValue
        case .pipe: return "Pipe"
        case .move: return "Move"
        case .rotate: return "Rotate"
        case .scale: return "Scale"
        case .combine: return "Combine"
        case .split: return "Split"
        case .layOnFloor: return "Lay on Floor"
        case .plane: return "Plane"
        case .mirror: return "Mirror"
        case .pattern(let p): return p.kind == .linear ? "Pattern" : "Circular Pattern"
        case .shell: return "Shell"
        case .draft: return "Draft"
        case .project: return "Project"
        case .importBody(let i): return i.link == nil ? "Import" : "Linked Part"
        case .image: return "Canvas"
        }
    }

    /// Sketches this feature is built from (they are hidden once used, as in other CAD tools).
    public var sketchesUsed: [FeatureID] {
        switch kind {
        case .sketch, .fillet, .chamfer, .hole, .bolt, .snapLid, .hinge, .screwPost, .printShape, .thread, .primitive, .move, .rotate, .scale, .combine, .plane, .mirror, .pattern,
             .shell, .draft, .importBody, .image, .layOnFloor: return []
        case .split(let f): if case .profile(let sketch) = f.tool { return [sketch] } else { return [] }
        case .project(let p): return [p.sketch]
        case .extrude(let e): return e.face == nil ? [e.sketch] : []
        case .revolve(let r): return [r.sketch]
        case .sweep(let s): return [s.sketch, s.path.sketch]
        case .loft(let l): return l.sections.map(\.sketch) + (l.path.map { [$0.sketch] } ?? [])
        case .twistSweep(let t): return [t.sketch]
        case .rib(let r): return [r.path.sketch]
        case .pipe(let p): return [p.path.sketch]
        }
    }

    /// Whether the feature makes a new body (rather than changing an existing one).
    public var createsBody: Bool {
        switch kind {
        case .extrude(let e): return e.operation == .newBody
        case .revolve(let r): return r.operation == .newBody
        case .sweep(let s): return s.operation == .newBody
        case .loft(let l): return l.operation == .newBody
        case .twistSweep(let t): return t.operation == .newBody
        case .primitive(let p): return p.operation == .newBody
        case .pipe(let p): return p.operation == .newBody
        case .mirror(let m): return m.operation == .newBody
        case .pattern(let p): return p.operation == .newBody
        case .importBody, .bolt, .snapLid: return true
        case .sketch, .fillet, .chamfer, .rib, .hole, .hinge, .screwPost, .printShape, .thread, .move, .rotate, .scale, .combine, .split, .layOnFloor, .plane, .shell, .draft, .project, .image: return false
        }
    }
}

/// A body's colour in the viewport: 8-bit sRGB, saved as "#RRGGBB" so files stay readable.
public struct BodyColor: Codable, Hashable, Sendable {
    public var red: UInt8
    public var green: UInt8
    public var blue: UInt8

    public init(red: UInt8, green: UInt8, blue: UInt8) { self.red = red; self.green = green; self.blue = blue }

    /// From components in 0...1 (clamped).
    public init(red: Double, green: Double, blue: Double) {
        func byte(_ v: Double) -> UInt8 { UInt8((min(max(v, 0), 1) * 255).rounded()) }
        self.init(red: byte(red), green: byte(green), blue: byte(blue))
    }

    /// From "#RRGGBB" or "RRGGBB"; nil if it isn't one.
    public init?(hex: String) {
        let digits = hex.hasPrefix("#") ? hex.dropFirst() : Substring(hex)
        guard digits.count == 6, digits.allSatisfy(\.isHexDigit), let v = UInt32(digits, radix: 16) else { return nil }
        self.init(red: UInt8(v >> 16 & 0xFF), green: UInt8(v >> 8 & 0xFF), blue: UInt8(v & 0xFF))
    }

    public var hex: String {
        "#" + [red, green, blue].map { b in
            let s = String(b, radix: 16, uppercase: true)
            return s.count < 2 ? "0" + s : s
        }.joined()
    }

    /// Components in 0...1.
    public var components: (red: Double, green: Double, blue: Double) {
        (Double(red) / 255, Double(green) / 255, Double(blue) / 255)
    }

    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let c = BodyColor(hex: text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not a #RRGGBB colour: \(text)"))
        }
        self = c
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(hex)
    }
}

/// What a body is made of in the Render view. Without one a body is plain, lit by its colour alone; the colour still
/// tints a material (the plastic's colour, the metal's colour, the glass's tint, the wood's base shade).
public enum BodyMaterial: String, Codable, CaseIterable, Hashable, Sendable {
    case plastic, metal, glass, wood

    /// Whether the material has a roughness to set (plastic from glossy to matte, metal from polished to brushed).
    public var hasRoughness: Bool { self == .plastic || self == .metal }
    /// The roughness a material has until one is set, 0 (a mirror) to 1 (matte).
    public var defaultRoughness: Double {
        switch self {
        case .plastic: return 0.35
        case .metal: return 0.2
        case .glass, .wood: return 0.5
        }
    }
}

/// What one face looks like when it differs from its body: any part left nil is the body's own. Faces are named by
/// the persistent names of the kernel ("plate.end"), so a look stays on its face through rebuilds.
public struct FaceAppearance: Codable, Hashable, Sendable {
    public var color: BodyColor?
    public var material: BodyMaterial?
    public var roughness: Double?
    /// True when the face is plain though its body has a material (a nil `material` follows the body).
    public var plain: Bool?
    public init(color: BodyColor? = nil, material: BodyMaterial? = nil, roughness: Double? = nil, plain: Bool? = nil) {
        self.color = color; self.material = material; self.roughness = roughness; self.plain = plain
    }
    /// Nothing of its own: the face looks like its body.
    public var isEmpty: Bool { color == nil && material == nil && roughness == nil && plain != true }
}

/// A folder in the browser. Folders hold bodies, sketches, planes and canvases, and other folders.
public struct BrowserFolder: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// The folder this one is in; nil at the top of the browser.
    public var parent: String?

    public init(id: String = UUID().uuidString, name: String, parent: String? = nil) {
        self.id = id; self.name = name; self.parent = parent
    }
}

extension CodingUserInfoKey {
    /// PNG bytes for `CADDocument` to store as its thumbnail when encoding.
    public static let cadThumbnail = CodingUserInfoKey(rawValue: "io.github.pneumothorax6125.dimensions.thumbnail")!
}

public struct CADDocument: Codable, Hashable, Sendable {
    public static let formatVersion = 1
    public var version: Int = CADDocument.formatVersion
    public var parameters: [Parameter] = []
    public var features: [Feature] = []
    /// Timeline marker: only the first `rollback` features are regenerated. Nil = all.
    public var rollback: Int?
    /// Bodies and sketches hidden in the viewport, by the id of the feature that made them.
    public var hidden: Set<FeatureID> = []
    /// Bodies and sketches locked against picking and editing, by the id of the feature that made them.
    public var locked: Set<FeatureID> = []
    /// Names given to bodies, by the id of the feature that made them (others are "Body1", "Body2"…).
    public var bodyNames: [FeatureID: String] = [:]
    /// Colours given to bodies, by the id of the feature that made them (others use the default).
    public var bodyColors: [FeatureID: BodyColor] = [:]
    /// Materials given to bodies, by the id of the feature that made them (others are plain).
    public var bodyMaterials: [FeatureID: BodyMaterial] = [:]
    /// The filament line each body was given ("PETG HF"), for its weight.
    public var bodyFilaments: [FeatureID: String] = [:]
    /// How rough a plastic or metal body is, 0 (polished) to 1 (matte), by the id of the feature that made it; others have their material's own.
    public var bodyRoughness: [FeatureID: Double] = [:]
    /// How much of a body shows in the normal view: 1 solid (the default, not stored), less lets what is behind it show through.
    public var bodyOpacity: [FeatureID: Double] = [:]
    /// Faces with a colour, material or roughness of their own, by the id of their body and then the face's persistent name.
    public var faceAppearance: [FeatureID: [String: FaceAppearance]] = [:]
    /// Folders the user made in the browser, with their sub-folders (a folder lists its parent).
    public var folders: [BrowserFolder] = []
    /// The folder each body, sketch, plane or canvas sits in, by the id of the feature that made it. Anything
    /// not listed (or listed under a folder that no longer exists) stays in its usual group.
    public var folderOf: [FeatureID: String] = [:]
    /// The order the user gave bodies and sketches in the browser by dragging; items not listed come after, in their usual order.
    public var browserOrder: [FeatureID] = []
    /// Folders the user made in the Parameters list, and the folder each parameter sits in, by its name.
    public var parameterFolders: [BrowserFolder] = []
    public var parameterFolderOf: [String: String] = [:]
    /// The molds made around bodies in the Mold workspace. Not features: they live beside the timeline and follow their body.
    public var molds: [MoldSetup] = []
    /// The splits made in the Split workspace: a body cut into pieces that fit a printer, with connectors. Not features either.
    public var printSplits: [PrintSplit] = []
    /// Versions of the design: named sets of parameter values to switch between (see DesignVariants.swift).
    public var variants: [DesignVariant] = []
    /// The part's strength tests, each on one body with its held faces and weights. Not features: they change nothing that is built.
    public var stressTests: [StressSetup] = []
    /// How the part's moving pieces are checked (Test ▸ Motion). Changes nothing that is built, either.
    public var motion = MotionSetup()
    /// Bodies that stand for real things the part is made round (the pencil in its stand, a cable): they count when looking for
    /// clashes, but are never exported or printed.
    public var referenceBodies: Set<FeatureID> = []
    /// Pieces of a body that are part of the print although the body they came from is a reference.
    public var printedPieces: Set<FeatureID> = []
    /// Print ▸ Turn on bed: how far the part is turned about the vertical on the printer's bed (degrees, anticlockwise seen from
    /// above). Print placement only, like a slicer's: the model is not changed, and nothing is rebuilt.
    public var printTurn: Double = 0
    /// Print ▸ This Side Down: the flat face of a body the user put on the bed, by the body. A body without one is put down on its
    /// best side. Print placement only, too.
    public var printDown: [FeatureID: String] = [:]
    /// For each body the face that has to look good when it is printed (Print ▸ Compare Sides).
    public var printGoodFaces: [FeatureID: String] = [:]
    /// Print ▸ Print settings: what the user chose for this part; the rest is as picked in Bambu Studio.
    public var printChoices = PrintChoices()
    /// How many of each body are printed, where they lie on the plates and how far the printing is.
    public var printPlan = PrintPlan()
    /// Print ▸ Test Piece: the spots that have to fit, and how their test pieces fitted. They change nothing that is built.
    public var fitSpots: [FitSpot] = []
    /// File ▸ Drawing With Sizes: the sizes the user added to the page and the automatic ones taken off. They change nothing that is built.
    public var drawing = DrawingSheet()

    public init(parameters: [Parameter] = [], features: [Feature] = []) {
        self.parameters = parameters; self.features = features
    }

    private enum CodingKeys: String, CodingKey { case version, parameters, features, rollback, hidden, locked, bodyNames, bodyColors, bodyMaterials, bodyFilaments, bodyRoughness, bodyOpacity, faceAppearance, folders, folderOf, browserOrder, parameterFolders, parameterFolderOf, molds, printSplits, variants, stressTests, motion, referenceBodies, printedPieces, printTurn, printDown, printGoodFaces, printChoices, printPlan, fitSpots, drawing, thumbnail }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        parameters = try c.decodeIfPresent([Parameter].self, forKey: .parameters) ?? []
        features = try c.decodeIfPresent([Feature].self, forKey: .features) ?? []
        rollback = try c.decodeIfPresent(Int.self, forKey: .rollback)
        hidden = try c.decodeIfPresent(Set<FeatureID>.self, forKey: .hidden) ?? []  // older files have none
        locked = try c.decodeIfPresent(Set<FeatureID>.self, forKey: .locked) ?? []
        bodyNames = try c.decodeIfPresent([FeatureID: String].self, forKey: .bodyNames) ?? [:]
        bodyColors = try c.decodeIfPresent([FeatureID: BodyColor].self, forKey: .bodyColors) ?? [:]
        bodyMaterials = try c.decodeIfPresent([FeatureID: BodyMaterial].self, forKey: .bodyMaterials) ?? [:]
        bodyFilaments = try c.decodeIfPresent([FeatureID: String].self, forKey: .bodyFilaments) ?? [:]
        bodyRoughness = try c.decodeIfPresent([FeatureID: Double].self, forKey: .bodyRoughness) ?? [:]
        bodyOpacity = try c.decodeIfPresent([FeatureID: Double].self, forKey: .bodyOpacity) ?? [:]
        faceAppearance = try c.decodeIfPresent([FeatureID: [String: FaceAppearance]].self, forKey: .faceAppearance) ?? [:]
        folders = try c.decodeIfPresent([BrowserFolder].self, forKey: .folders) ?? []
        folderOf = try c.decodeIfPresent([FeatureID: String].self, forKey: .folderOf) ?? [:]
        browserOrder = try c.decodeIfPresent([FeatureID].self, forKey: .browserOrder) ?? []
        parameterFolders = try c.decodeIfPresent([BrowserFolder].self, forKey: .parameterFolders) ?? []
        parameterFolderOf = try c.decodeIfPresent([String: String].self, forKey: .parameterFolderOf) ?? [:]
        molds = try c.decodeIfPresent([MoldSetup].self, forKey: .molds) ?? []
        printSplits = try c.decodeIfPresent([PrintSplit].self, forKey: .printSplits) ?? []
        variants = try c.decodeIfPresent([DesignVariant].self, forKey: .variants) ?? []
        stressTests = try c.decodeIfPresent([StressSetup].self, forKey: .stressTests) ?? []
        motion = try c.decodeIfPresent(MotionSetup.self, forKey: .motion) ?? MotionSetup()
        referenceBodies = try c.decodeIfPresent(Set<FeatureID>.self, forKey: .referenceBodies) ?? []
        printedPieces = try c.decodeIfPresent(Set<FeatureID>.self, forKey: .printedPieces) ?? []
        printTurn = try c.decodeIfPresent(Double.self, forKey: .printTurn) ?? 0
        printDown = try c.decodeIfPresent([FeatureID: String].self, forKey: .printDown) ?? [:]
        printGoodFaces = try c.decodeIfPresent([FeatureID: String].self, forKey: .printGoodFaces) ?? [:]
        printChoices = try c.decodeIfPresent(PrintChoices.self, forKey: .printChoices) ?? PrintChoices()
        printPlan = try c.decodeIfPresent(PrintPlan.self, forKey: .printPlan) ?? PrintPlan()
        fitSpots = try c.decodeIfPresent([FitSpot].self, forKey: .fitSpots) ?? []
        drawing = try c.decodeIfPresent(DrawingSheet.self, forKey: .drawing) ?? DrawingSheet()
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(parameters, forKey: .parameters)
        try c.encode(features, forKey: .features)
        try c.encodeIfPresent(rollback, forKey: .rollback)
        if !hidden.isEmpty { try c.encode(hidden.sorted(), forKey: .hidden) }  // sorted: stable files
        if !locked.isEmpty { try c.encode(locked.sorted(), forKey: .locked) }
        if !bodyNames.isEmpty { try c.encode(bodyNames, forKey: .bodyNames) }  // sorted keys when encoded()
        if !bodyColors.isEmpty { try c.encode(bodyColors, forKey: .bodyColors) }
        if !bodyMaterials.isEmpty { try c.encode(bodyMaterials, forKey: .bodyMaterials) }
        if !bodyFilaments.isEmpty { try c.encode(bodyFilaments, forKey: .bodyFilaments) }
        if !bodyRoughness.isEmpty { try c.encode(bodyRoughness, forKey: .bodyRoughness) }
        if !bodyOpacity.isEmpty { try c.encode(bodyOpacity, forKey: .bodyOpacity) }
        if !faceAppearance.isEmpty { try c.encode(faceAppearance, forKey: .faceAppearance) }
        if !folders.isEmpty { try c.encode(folders, forKey: .folders) }
        if !folderOf.isEmpty { try c.encode(folderOf, forKey: .folderOf) }
        if !browserOrder.isEmpty { try c.encode(browserOrder, forKey: .browserOrder) }
        if !parameterFolders.isEmpty { try c.encode(parameterFolders, forKey: .parameterFolders) }
        if !parameterFolderOf.isEmpty { try c.encode(parameterFolderOf, forKey: .parameterFolderOf) }
        if !molds.isEmpty { try c.encode(molds, forKey: .molds) }
        if !printSplits.isEmpty { try c.encode(printSplits, forKey: .printSplits) }
        if !variants.isEmpty { try c.encode(variants, forKey: .variants) }
        if !stressTests.isEmpty { try c.encode(stressTests, forKey: .stressTests) }
        if motion != MotionSetup() { try c.encode(motion, forKey: .motion) }
        if !referenceBodies.isEmpty { try c.encode(referenceBodies.sorted(), forKey: .referenceBodies) }
        if !printedPieces.isEmpty { try c.encode(printedPieces.sorted(), forKey: .printedPieces) }
        if printTurn != 0 { try c.encode(printTurn, forKey: .printTurn) }
        if !printDown.isEmpty { try c.encode(printDown, forKey: .printDown) }
        if !printGoodFaces.isEmpty { try c.encode(printGoodFaces, forKey: .printGoodFaces) }
        if !printChoices.isEmpty { try c.encode(printChoices, forKey: .printChoices) }
        if !printPlan.isEmpty { try c.encode(printPlan, forKey: .printPlan) }
        if !fitSpots.isEmpty { try c.encode(fitSpots, forKey: .fitSpots) }
        if !drawing.isEmpty { try c.encode(drawing, forKey: .drawing) }
        // A picture of the part for Finder's Quick Look; given when saving, never part of the design itself.
        if let png = encoder.userInfo[.cadThumbnail] as? Data { try c.encode(png, forKey: .thumbnail) }
    }

    /// The same design with visibility, names, colours and materials ignored: changing those needs no rebuild.
    public var ignoringPresentation: CADDocument {
        var d = self
        d.hidden = []
        d.locked = []
        d.bodyNames = [:]
        d.bodyColors = [:]
        d.bodyMaterials = [:]
        d.bodyFilaments = [:]
        d.bodyRoughness = [:]
        d.bodyOpacity = [:]
        d.faceAppearance = [:]
        d.folders = []
        d.folderOf = [:]
        d.browserOrder = []
        d.parameterFolders = []
        d.parameterFolderOf = [:]
        d.molds = []  // a mold is worked out from the finished model, after it: changing one rebuilds no feature
        d.printSplits = []  // and so is a split
        d.stressTests = []  // strength tests are run on the finished body, too
        d.motion = MotionSetup()  // and so is the motion check
        d.referenceBodies = []
        d.printedPieces = []
        d.printTurn = 0  // where it sits on the bed is only for printing
        d.printDown = [:]
        d.printGoodFaces = [:]
        d.printChoices = PrintChoices()
        d.printPlan = PrintPlan()
        d.fitSpots = []
        d.drawing = DrawingSheet()
        d.variants = []  // a version only matters once applied, as parameter values
        for i in d.features.indices {
            d.features[i].name = ""
            if case .image(var f) = d.features[i].kind { f.opacity = 1; d.features[i].kind = .image(f) }
            if case .plane(var f) = d.features[i].kind { f.extent = nil; d.features[i].kind = .plane(f) }
            if case .importBody(var f) = d.features[i].kind, f.link != nil { f.link = nil; d.features[i].kind = .importBody(f) }
        }
        return d
    }

    public var activeFeatures: ArraySlice<Feature> { features.prefix(rollback ?? features.count) }

    /// Adds a feature where the timeline marker is: before the features the marker has rolled back, and
    /// at the end (with the marker still there) when it hasn't.
    public mutating func insertAtMarker(_ feature: Feature) {
        if let r = rollback, r < features.count {
            features.insert(feature, at: r)
            rollback = r + 1
        } else {
            features.append(feature)
            rollback = nil  // a marker at the end is no marker; left set, it would hide the new feature
        }
    }

    /// Adds a new feature the way the tools do: where the timeline marker is, and hiding the sketches it is built
    /// from. The one place this rule lives, for the interface and for anything else that creates features.
    public mutating func addFeature(_ feature: Feature) {
        insertAtMarker(feature)
        hidden.formUnion(feature.sketchesUsed)
    }

    public func index(of id: FeatureID) -> Int? { features.firstIndex { $0.id == id } }

    /// Next free "<base><n>" name, e.g. "Fillet3".
    public func nextName(_ base: String) -> String {
        var n = 1
        while features.contains(where: { $0.name == "\(base)\(n)" }) { n += 1 }
        return "\(base)\(n)"
    }

    /// The file's bytes. `thumbnail` (PNG) is stored in the file for the Quick Look extensions; it is not part of the design.
    public func encoded(thumbnail: Data? = nil) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let thumbnail { enc.userInfo[.cadThumbnail] = thumbnail }
        return try enc.encode(self)
    }

    /// The picture stored in a file's bytes (PNG), if it has one. Reads nothing else, so it is cheap.
    public static func thumbnail(in data: Data) -> Data? {
        struct Picture: Decodable { var thumbnail: Data? }
        return (try? JSONDecoder().decode(Picture.self, from: data))?.thumbnail
    }

    /// A file made by a version newer than this one, in words for the alert (AppKit shows a `LocalizedError`'s own).
    public struct NewerFileError: Error, LocalizedError, Equatable {
        public var version: Int
        public var errorDescription: String? { "This part was made by a newer version of Dimensions." }
        public var recoverySuggestion: String? { "Update Dimensions, then open it again. Nothing in the file was changed." }
    }

    public static func decode(_ data: Data) throws -> CADDocument {
        // The version is read first, by itself: a step this version doesn't know would otherwise fail before it was looked at.
        struct Version: Decodable { var version: Int }
        if let v = try? JSONDecoder().decode(Version.self, from: data).version, v > formatVersion { throw NewerFileError(version: v) }
        return try JSONDecoder().decode(CADDocument.self, from: data)
    }
}

// MARK: - Demo document

extension CADDocument {
    /// A plate with a centred hole, a pin hole cut from a sketch on its top face,
    /// two filleted corners and a chamfered top edge — all driven by parameters.
    public static func demo() -> CADDocument {
        var doc = CADDocument()
        doc.parameters = [
            Parameter("width", "60 mm"),
            Parameter("depth", "40 mm"),
            Parameter("thickness", "10 mm"),
            Parameter("hole_d", "depth / 4", comment: "follows depth"),
            Parameter("pin_d", "6 mm"),
            Parameter("corner_r", "5 mm"),
            Parameter("edge_chamfer", "1.5 mm"),
        ]

        // Sketch 1 on XY: rectangle anchored at the origin + centred hole.
        var s1 = Sketch()
        let rect = s1.addRectangle(0, 0, 60, 40, lineIDs: ["L0", "L1", "L2", "L3"])
        s1.constrain(.coincident(rect.corners[0], "origin"))
        s1.dimension(.length("L0"), "width")
        s1.dimension(.length("L1"), "depth")
        let c = s1.addPoint(30, 20)
        s1.addCircle(center: c, radius: 5, id: "C0")
        s1.dimension(.diameter("C0"), "hole_d")
        s1.dimension(.horizontalDistance("origin", c), "width / 2")
        s1.dimension(.verticalDistance("origin", c), "depth / 2")
        let base = Feature(id: "base", name: "Base Sketch", .sketch(SketchFeature(plane: .xy, sketch: s1)))

        let plate = Feature(id: "plate", name: "Plate", .extrude(ExtrudeFeature(
            sketch: "base", profiles: [ProfileRef(curves: ["C0", "L0", "L1", "L2", "L3"])],
            extent: .distance("thickness"))))

        // Sketch 2 on the plate's top face (persistent name "plate.end").
        var s2 = Sketch()
        let q = s2.addPoint(12, 20)
        s2.addCircle(center: q, radius: 3, id: "C1")
        s2.dimension(.diameter("C1"), "pin_d")
        s2.dimension(.horizontalDistance("origin", q), "width * 0.2")
        s2.dimension(.verticalDistance("origin", q), "depth / 2")
        let pinSketch = Feature(id: "pinsk", name: "Pin Sketch",
                                .sketch(SketchFeature(plane: .face(FaceRef(body: "plate", face: "plate.end")), sketch: s2)))

        let pin = Feature(id: "pin", name: "Pin Hole", .extrude(ExtrudeFeature(
            sketch: "pinsk", profiles: [ProfileRef(curves: ["C1"])], extent: .distance("2 * thickness"),
            flipped: true, operation: .cut, target: "plate")))

        let corners = Feature(id: "corners", name: "Corner Fillets", .fillet(EdgeFeature(
            edges: [EdgeRef(body: "plate", edge: "plate.side.L0|plate.side.L1"),
                    EdgeRef(body: "plate", edge: "plate.side.L2|plate.side.L3")],
            size: "corner_r")))

        let chamfer = Feature(id: "topedge", name: "Top Chamfer", .chamfer(EdgeFeature(
            edges: [EdgeRef(body: "plate", edge: "plate.end|plate.side.L3")], size: "edge_chamfer")))

        doc.features = [base, plate, pinSketch, pin, corners, chamfer]
        return doc
    }
}

// MARK: browser folders

extension CADDocument {
    /// The folders directly inside `parent` (nil: at the top), in the order they were made.
    public func subfolders(of parent: String?) -> [BrowserFolder] {
        folders.filter { $0.parent == parent }
    }

    public func folder(_ id: String) -> BrowserFolder? { folders.first { $0.id == id } }

    /// The folder an item sits in, if it has one that still exists.
    public func folder(of item: FeatureID) -> String? {
        guard let f = folderOf[item], folders.contains(where: { $0.id == f }) else { return nil }
        return f
    }

    /// The folder and every folder inside it, however deep.
    public func folderTree(_ id: String) -> Set<String> {
        var found: Set<String> = [id]
        var queue = [id]
        while let next = queue.popLast() {
            for child in folders where child.parent == next && found.insert(child.id).inserted { queue.append(child.id) }
        }
        return found
    }

    /// The other items in the folder `item` sits in (and in the folders inside it); empty when it is in no folder.
    public func folderMates(of item: FeatureID) -> [FeatureID] {
        guard let home = folder(of: item) else { return [] }
        return items(inTree: home).filter { $0 != item }
    }

    /// The items in the folder and in every folder inside it.
    public func items(inTree id: String) -> [FeatureID] {
        let tree = folderTree(id)
        return folderOf.filter { tree.contains($0.value) }.map(\.key).sorted()
    }

    /// How many folders deep this one is (0 at the top).
    public func depth(of id: String) -> Int {
        var n = 0, at = folder(id)?.parent
        while let p = at, n < folders.count { n += 1; at = folder(p)?.parent }
        return n
    }

    /// Next free "Folder", "Folder 2", ... name.
    public func nextFolderName() -> String {
        var n = 1
        func name(_ n: Int) -> String { n == 1 ? "Folder" : "Folder \(n)" }
        while folders.contains(where: { $0.name == name(n) }) { n += 1 }
        return name(n)
    }

    /// Makes a folder inside `parent` (nil: at the top) and returns its id.
    @discardableResult
    public mutating func addFolder(named name: String? = nil, in parent: String? = nil) -> String {
        let f = BrowserFolder(name: name ?? nextFolderName(), parent: parent.flatMap { folder($0) == nil ? nil : $0 })
        folders.append(f)
        return f.id
    }

    /// Puts items into a folder (nil: back in their usual group).
    public mutating func move(_ items: [FeatureID], toFolder id: String?) {
        for item in items {
            if let id, folder(id) != nil { folderOf[item] = id } else { folderOf[item] = nil }
        }
    }

    /// Puts a folder inside another (nil: at the top). Refused, with false, into itself or one of its own folders.
    @discardableResult
    public mutating func moveFolder(_ id: String, into parent: String?) -> Bool {
        guard let i = folders.firstIndex(where: { $0.id == id }) else { return false }
        if let parent, folder(parent) == nil || folderTree(id).contains(parent) { return false }
        folders[i].parent = parent
        return true
    }

    /// `ids` in the order the user gave them by dragging; ids never dragged keep their order and come last.
    public func ordered(_ ids: [FeatureID]) -> [FeatureID] {
        guard !browserOrder.isEmpty else { return ids }
        var rank: [FeatureID: Int] = [:]
        for (i, id) in browserOrder.enumerated() { rank[id] = i }
        return ids.enumerated().sorted {
            let a = rank[$0.element] ?? Int.max, b = rank[$1.element] ?? Int.max
            return a != b ? a < b : $0.offset < $1.offset
        }.map(\.element)
    }

    /// Puts `moved` where `target` is among `siblings` (the ids listed together): after it when they come from above,
    /// before it when they come from below, so dragging to the first or last row works.
    public mutating func reorder(_ moved: [FeatureID], onto target: FeatureID, among siblings: [FeatureID]) {
        let list = ordered(siblings)
        guard let t = list.firstIndex(of: target), !moved.contains(target) else { return }
        let block = list.filter(moved.contains)
        guard let first = block.first, let from = list.firstIndex(of: first) else { return }
        var rest = list.filter { !block.contains($0) }
        guard let at = rest.firstIndex(of: target) else { return }
        rest.insert(contentsOf: block, at: at + (from < t ? 1 : 0))
        browserOrder = browserOrder.filter { !rest.contains($0) } + rest
    }

    /// Removes a folder. What it held (items and folders) moves up into the folder it was in.
    public mutating func removeFolder(_ id: String) {
        guard let f = folder(id) else { return }
        for i in folders.indices where folders[i].parent == id { folders[i].parent = f.parent }
        for (item, home) in folderOf where home == id { folderOf[item] = f.parent }
        folders.removeAll { $0.id == id }
    }
}

// MARK: parameter folders

extension CADDocument {
    /// The parameter folders directly inside `parent` (nil: at the top), in the order they were made.
    public func parameterSubfolders(of parent: String?) -> [BrowserFolder] {
        parameterFolders.filter { $0.parent == parent }
    }

    public func parameterFolder(_ id: String) -> BrowserFolder? { parameterFolders.first { $0.id == id } }

    /// The folder a parameter sits in, if it has one that still exists.
    public func parameterFolder(of name: String) -> String? {
        guard let f = parameterFolderOf[name], parameterFolders.contains(where: { $0.id == f }) else { return nil }
        return f
    }

    /// The folder and every folder inside it, however deep.
    public func parameterFolderTree(_ id: String) -> Set<String> {
        var found: Set<String> = [id]
        var queue = [id]
        while let next = queue.popLast() {
            for child in parameterFolders where child.parent == next && found.insert(child.id).inserted { queue.append(child.id) }
        }
        return found
    }

    /// Makes a parameter folder inside `parent` (nil: at the top) and returns its id.
    @discardableResult
    public mutating func addParameterFolder(in parent: String? = nil) -> String {
        var n = 1
        func name(_ n: Int) -> String { n == 1 ? "Folder" : "Folder \(n)" }
        while parameterFolders.contains(where: { $0.name == name(n) }) { n += 1 }
        let f = BrowserFolder(name: name(n), parent: parent.flatMap { parameterFolder($0) == nil ? nil : $0 })
        parameterFolders.append(f)
        return f.id
    }

    /// Puts parameters into a folder (nil: back at the top).
    public mutating func move(parameters names: [String], toFolder id: String?) {
        for name in names where parameters.contains(where: { $0.name == name }) {
            if let id, parameterFolder(id) != nil { parameterFolderOf[name] = id } else { parameterFolderOf[name] = nil }
        }
    }

    /// Puts a parameter folder inside another (nil: at the top). Refused, with false, into itself or one of its own folders.
    @discardableResult
    public mutating func moveParameterFolder(_ id: String, into parent: String?) -> Bool {
        guard let i = parameterFolders.firstIndex(where: { $0.id == id }) else { return false }
        if let parent, parameterFolder(parent) == nil || parameterFolderTree(id).contains(parent) { return false }
        parameterFolders[i].parent = parent
        return true
    }

    /// Removes a folder. What it held (parameters and folders) moves up into the folder it was in.
    public mutating func removeParameterFolder(_ id: String) {
        guard let f = parameterFolder(id) else { return }
        for i in parameterFolders.indices where parameterFolders[i].parent == id { parameterFolders[i].parent = f.parent }
        for (name, home) in parameterFolderOf where home == id { parameterFolderOf[name] = f.parent }
        parameterFolders.removeAll { $0.id == id }
    }

    /// The parameters in a folder and in every folder inside it.
    public func parameterNames(inTree id: String) -> [String] {
        let tree = parameterFolderTree(id)
        return parameters.map(\.name).filter { name in parameterFolder(of: name).map(tree.contains) ?? false }
    }
}
