// Swift wrappers around the DimensionsKernel C API. Handles are released in deinit.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CKernel
import Foundation
import simd

public struct KernelError: Error, CustomStringConvertible, Sendable {
    public var message: String
    public init(message: String) { self.message = message }
    public var description: String { message }
    /// A file was refused because it would have had a hole: the message names the face, and that is worth showing as it is.
    public var isOpenMesh: Bool { message.contains("can't be cut into triangles") }
    static func last(_ context: String) -> KernelError {
        let msg = String(cString: sk_last_error())
        return KernelError(message: msg.isEmpty ? context : "\(context): \(msg)")
    }
}

/// Version of the OpenCASCADE Technology the kernel is built on, e.g. "8.0.1".
public let occtVersion = String(cString: sk_occt_version())

/// A plane frame in world space (mm).
public struct Frame: Sendable, Equatable {
    public var origin: SIMD3<Double>
    public var normal: SIMD3<Double>
    public var xAxis: SIMD3<Double>
    public var yAxis: SIMD3<Double> {
        SIMD3(normal.y * xAxis.z - normal.z * xAxis.y, normal.z * xAxis.x - normal.x * xAxis.z,
              normal.x * xAxis.y - normal.y * xAxis.x)
    }
    public init(origin: SIMD3<Double>, normal: SIMD3<Double>, xAxis: SIMD3<Double>) {
        self.origin = origin; self.normal = normal; self.xAxis = xAxis
    }
    public func point(_ u: Double, _ v: Double) -> SIMD3<Double> { origin + u * xAxis + v * yAxis }

    /// The same plane with its x axis level and its y axis upward, as the view (Z up) shows it; a
    /// level plane keeps x along world X. The origin planes are already this way.
    public var upright: Frame {
        func unit(_ v: SIMD3<Double>) -> SIMD3<Double> { v / (v * v).sum().squareRoot() }
        let n = unit(normal)
        var x = SIMD3(-n.y, n.x, 0)  // Z × n: level, square to the normal
        if (x * x).sum() < 1e-12 { x = SIMD3(1, 0, 0) - n.x * n }  // a level plane: world X, kept in the plane
        return Frame(origin: origin, normal: n, xAxis: unit(x))
    }

    public static let xy = Frame(origin: .zero, normal: SIMD3(0, 0, 1), xAxis: SIMD3(1, 0, 0))
    public static let xz = Frame(origin: .zero, normal: SIMD3(0, -1, 0), xAxis: SIMD3(1, 0, 0))
    public static let yz = Frame(origin: .zero, normal: SIMD3(1, 0, 0), xAxis: SIMD3(0, 1, 0))

    var c: SKFrame {
        SKFrame(ox: origin.x, oy: origin.y, oz: origin.z, nx: normal.x, ny: normal.y, nz: normal.z,
                xx: xAxis.x, xy: xAxis.y, xz: xAxis.z)
    }
    init(_ f: SKFrame) {
        self.init(origin: SIMD3(f.ox, f.oy, f.oz), normal: SIMD3(f.nx, f.ny, f.nz), xAxis: SIMD3(f.xx, f.xy, f.xz))
    }
}

/// Kernel objects are immutable once built and the kernel arena is thread-safe,
/// so wrappers can be handed between the regeneration task and the UI.
public final class KSketch: @unchecked Sendable {
    let handle: SKHandle
    public let frame: Frame

    public init(frame: Frame) throws {
        handle = sk_sketch_new(frame.c)
        self.frame = frame
        if handle == 0 { throw KernelError.last("sketch") }
    }
    deinit { sk_release(handle) }

    public func addLine(_ tag: String, _ a: SIMD2<Double>, _ b: SIMD2<Double>) throws {
        guard sk_sketch_add_line(handle, tag, a.x, a.y, b.x, b.y) else { throw KernelError.last("line \(tag)") }
    }
    public func addCircle(_ tag: String, center: SIMD2<Double>, radius: Double) throws {
        guard sk_sketch_add_circle(handle, tag, center.x, center.y, radius) else { throw KernelError.last("circle \(tag)") }
    }
    /// A quadratic (3 points) or cubic (4 points) Bézier curve.
    public func addBezier(_ tag: String, _ points: [SIMD2<Double>]) throws {
        let flat = points.flatMap { [$0.x, $0.y] }
        guard sk_sketch_add_bezier(handle, tag, flat, Int32(points.count)) else { throw KernelError.last("curve \(tag)") }
    }

    public func addArc(_ tag: String, center: SIMD2<Double>, radius: Double, from a0: Double, to a1: Double) throws {
        guard sk_sketch_add_arc(handle, tag, center.x, center.y, radius, a0, a1) else { throw KernelError.last("arc \(tag)") }
    }

    public struct Region: Sendable {
        public var index: Int
        public var tags: String
        public var area: Double
        public var sample: SIMD2<Double>
    }

    /// Whether a sketch point lies inside a region (not on its edge, not in a hole in it).
    public func regionContains(_ index: Int, _ p: SIMD2<Double>) -> Bool {
        sk_sketch_region_contains(handle, Int32(index), p.x, p.y)
    }

    /// Splits the plane by the curves; returns the closed regions.
    public func buildRegions() throws -> [Region] {
        let n = sk_sketch_build_regions(handle)
        guard n >= 0 else { throw KernelError.last("profile detection") }
        return (0..<Int(n)).map { i in
            var u = 0.0, v = 0.0
            _ = sk_sketch_region_sample(handle, Int32(i), &u, &v)
            return Region(index: i, tags: String(cString: sk_sketch_region_tags(handle, Int32(i))),
                          area: sk_sketch_region_area(handle, Int32(i)), sample: SIMD2(u, v))
        }
    }

    /// Triangulated region for display and picking.
    public func regionMesh(_ region: Int, deflection: Double = 0.05) throws -> Mesh {
        guard let m = sk_sketch_region_tessellate(handle, Int32(region), deflection) else {
            throw KernelError.last("region tessellation")
        }
        defer { sk_mesh_free(m) }
        return Mesh(m.pointee, faceNames: [], edgeNames: [])
    }

    /// A path through the curves with these ids (they must connect end to end).
    public func path(_ curves: [String]) throws -> KPath {
        let h = withCStrings(curves) { sk_sketch_path(handle, $0, Int32(curves.count)) }
        guard h != 0 else { throw KernelError.last("path") }
        return KPath(handle: h)
    }

    public func profile(_ region: Int) throws -> KProfile {
        let h = sk_sketch_region_profile(handle, Int32(region))
        guard h != 0 else { throw KernelError.last("profile") }
        return KProfile(handle: h)
    }
}

public final class KProfile: @unchecked Sendable {
    let handle: SKHandle
    init(handle: SKHandle) { self.handle = handle }
    deinit { sk_release(handle) }
}

public final class KPath: @unchecked Sendable {
    let handle: SKHandle
    init(handle: SKHandle) { self.handle = handle }
    deinit { sk_release(handle) }
}

public enum KPrimitive: Sendable {
    case box(width: Double, length: Double, height: Double)
    case cylinder(diameter: Double, height: Double)
    case sphere(diameter: Double)
    case torus(diameter: Double, tube: Double)
    case coil(diameter: Double, section: Double, pitch: Double, turns: Double)
}

/// A round face (see KBody.faceCylinder): the axis from the end a thread starts at, going along the face.
public struct KCylinder: Sendable, Equatable {
    public var start: SIMD3<Double>
    public var direction: SIMD3<Double>
    public var radius: Double
    public var length: Double
    /// The wall of a hole (material outside it), not the side of a shaft.
    public var isHole: Bool
}

public enum KHole: Sendable {
    case simple
    case counterbore(diameter: Double, depth: Double)
    case countersink(diameter: Double, angle: Double)
}

/// What a measured piece of a body is (see `KMeasure`).
public enum KGeometry: Sendable, Equatable {
    case other, body, plane, cylinder, cone, sphere, torus, line, circle, arc
}

/// A face, an edge or a whole body, measured: its size, and the geometry that sets it apart (a plane's
/// normal, a hole's radius and axis, a straight edge's ends). Lengths in mm, angles in radians.
public struct KMeasure: Sendable, Equatable {
    public var geometry: KGeometry
    /// A body's or face's area, an edge's length.
    public var size: Double
    /// A body's volume.
    public var volume: Double
    /// The length of all the edges around a face.
    public var perimeter: Double
    /// A round piece's radius (a cone's at its start, a torus's major radius).
    public var radius: Double
    /// A torus's tube radius, a cone's radius at its other end.
    public var radius2: Double
    /// The angle an arc spans, or half a cone's opening.
    public var angle: Double
    /// A cylinder's or cone's length along its axis.
    public var length: Double
    /// A circle's, arc's, sphere's or torus's centre; for a cylinder or cone a point on its axis.
    public var center: SIMD3<Double>?
    /// A plane's normal out of the material; the axis of a cylinder, cone or torus; a line's direction; a circle's normal.
    public var direction: SIMD3<Double>?
    /// Where an edge starts and ends.
    public var ends: (start: SIMD3<Double>, end: SIMD3<Double>)?
    /// The centre of mass.
    public var centroid: SIMD3<Double>
    public var bounds: (min: SIMD3<Double>, max: SIMD3<Double>)

    /// The size along each world axis.
    public var extent: SIMD3<Double> { bounds.max - bounds.min }

    public static func == (a: KMeasure, b: KMeasure) -> Bool {
        a.geometry == b.geometry && a.size == b.size && a.volume == b.volume && a.perimeter == b.perimeter && a.radius == b.radius
            && a.radius2 == b.radius2 && a.angle == b.angle && a.length == b.length && a.center == b.center
            && a.direction == b.direction && a.ends?.start == b.ends?.start && a.ends?.end == b.ends?.end
            && a.centroid == b.centroid && a.bounds.min == b.bounds.min && a.bounds.max == b.bounds.max
    }

    init(_ m: SKMeasure) {
        func v(_ a: (Double, Double, Double)) -> SIMD3<Double> { SIMD3(a.0, a.1, a.2) }
        switch m.geom {
        case Int32(SK_GEOM_BODY.rawValue): geometry = .body
        case Int32(SK_GEOM_PLANE.rawValue): geometry = .plane
        case Int32(SK_GEOM_CYLINDER.rawValue): geometry = .cylinder
        case Int32(SK_GEOM_CONE.rawValue): geometry = .cone
        case Int32(SK_GEOM_SPHERE.rawValue): geometry = .sphere
        case Int32(SK_GEOM_TORUS.rawValue): geometry = .torus
        case Int32(SK_GEOM_LINE.rawValue): geometry = .line
        case Int32(SK_GEOM_CIRCLE.rawValue): geometry = .circle
        case Int32(SK_GEOM_ARC.rawValue): geometry = .arc
        default: geometry = .other
        }
        size = m.size; volume = m.volume; perimeter = m.perimeter; radius = m.radius; radius2 = m.radius2
        angle = m.angle; length = m.length
        center = m.hasCenter ? v(m.center) : nil
        direction = m.hasDirection ? v(m.direction) : nil
        ends = m.hasEnds ? (v(m.start), v(m.end)) : nil
        centroid = v(m.centroid)
        bounds = (SIMD3(m.bounds.0, m.bounds.1, m.bounds.2), SIMD3(m.bounds.3, m.bounds.4, m.bounds.5))
    }
}

/// Something on a body to measure: the whole body, one face or one edge (by persistent name).
public enum KPiece: Sendable, Hashable {
    case body
    case face(String)
    case edge(String)
}

/// The shortest distance between two pieces, and the points on each that are that far apart.
public struct KDistance: Sendable, Equatable {
    public var distance: Double
    public var a: SIMD3<Double>
    public var b: SIMD3<Double>
}

public final class KBody: @unchecked Sendable {
    let handle: SKHandle
    /// The body this one is a turned and shifted copy of, and how it went there: the picture of it needs no drawing anew.
    private let movedFrom: (body: KBody, turn: simd_quatd, shift: SIMD3<Double>)?

    init(handle: SKHandle) { self.handle = handle; movedFrom = nil }

    /// `body` after `turn` and then `shift`.
    private init(handle: SKHandle, moved body: KBody, turn: simd_quatd, shift: SIMD3<Double>) {
        self.handle = handle
        movedFrom = body.movedFrom.map { ($0.body, (turn * $0.turn).normalized, turn.act($0.shift) + shift) } ?? (body, turn, shift)
    }

    private static func wrap(_ h: SKHandle, _ context: String, moved body: KBody, turn: simd_quatd, shift: SIMD3<Double>) throws -> KBody {
        guard h != 0 else { throw KernelError.last(context) }
        return KBody(handle: h, moved: body, turn: turn, shift: shift)
    }
    deinit { sk_release(handle) }

    /// Answers about this body that cost a boolean-sized amount of work but never change (a body is never
    /// edited once built): where a drag handle goes, which the viewport asks for on every frame.
    private let memoLock = NSLock()
    private var memo: [String: Result<Any, KernelError>] = [:]

    func memoized<T>(_ key: String, _ compute: () throws -> T) throws -> T {
        memoLock.lock()
        let hit = memo[key]
        memoLock.unlock()
        let result: Result<Any, KernelError>
        if let hit {
            result = hit
        } else {
            result = Result { try compute() as Any }.mapError { $0 as? KernelError ?? KernelError(message: "\($0)") }
            memoLock.lock()
            memo[key] = result
            memoLock.unlock()
        }
        return try result.get() as! T
    }

    static func wrap(_ h: SKHandle, _ context: String) throws -> KBody {
        guard h != 0 else { throw KernelError.last(context) }
        return KBody(handle: h)
    }

    /// `startOffset` carries the profile that far along `d` first (an extrude that starts on another plane).
    public static func extrude(_ profiles: [KProfile], direction d: SIMD3<Double>, distance: Double,
                               back: Double = 0, taper: Double = 0, startOffset: Double = 0, featureID: String) throws -> KBody {
        let hs = profiles.map(\.handle)
        return try wrap(sk_extrude_from(hs, Int32(hs.count), d.x, d.y, d.z, startOffset, distance, back, taper, featureID), "extrude")
    }

    public static func revolve(_ profiles: [KProfile], axisOrigin o: SIMD3<Double>, axisDirection d: SIMD3<Double>,
                               angle: Double, featureID: String) throws -> KBody {
        let hs = profiles.map(\.handle)
        return try wrap(sk_revolve(hs, Int32(hs.count), o.x, o.y, o.z, d.x, d.y, d.z, angle, featureID), "revolve")
    }

    /// `twist` (radians) turns the profile about the path, evenly along it; zero is the plain sweep.
    public static func sweep(_ profiles: [KProfile], along path: KPath, twist: Double = 0, sections: Int = 0, featureID: String) throws -> KBody {
        let hs = profiles.map(\.handle)
        if abs(twist) > 1e-9 || sections > 0 { return try wrap(sk_sweep_twisted(hs, Int32(hs.count), path.handle, twist, Int32(sections), featureID), "sweep") }
        return try wrap(sk_sweep(hs, Int32(hs.count), path.handle, featureID), "sweep")
    }

    public static func pipe(along path: KPath, diameter: Double, wall: Double, featureID: String) throws -> KBody {
        try wrap(sk_pipe(path.handle, diameter, wall, featureID), "pipe")
    }

    public static func loft(_ profiles: [KProfile], ruled: Bool, featureID: String) throws -> KBody {
        let hs = profiles.map(\.handle)
        return try wrap(sk_loft(hs, Int32(hs.count), ruled, featureID), "loft")
    }

    /// A loft that follows `path` between the first profile and the last (a centerline loft).
    public static func loft(_ profiles: [KProfile], along path: KPath, featureID: String) throws -> KBody {
        let hs = profiles.map(\.handle)
        return try wrap(sk_loft_along(hs, Int32(hs.count), path.handle, featureID), "loft")
    }

    /// Sweeps profiles along a straight line while turning them about it (`pivot`, or each profile's own middle when nil)
    /// and sliding them by `shift` over the whole length: after the fraction t of `distance` a profile has turned by
    /// `startAngle + (endAngle - startAngle) * t^power` (radians). Smooth, through `sections + 1` copies of the profile.
    public static func twistSweep(_ profiles: [KProfile], direction d: SIMD3<Double>, distance: Double, pivot: SIMD3<Double>?,
                                  startAngle: Double, endAngle: Double, power: Double = 1, shift: SIMD3<Double> = .zero,
                                  sections: Int, ruled: Bool = false, featureID: String) throws -> KBody {
        let hs = profiles.map(\.handle)
        let p = pivot ?? .zero
        return try wrap(sk_twist_sweep(hs, Int32(hs.count), d.x, d.y, d.z, distance, pivot != nil, p.x, p.y, p.z, startAngle, endAngle,
                                       power, shift.x, shift.y, shift.z, Int32(sections), ruled, featureID), "twist sweep")
    }

    public func rib(along path: KPath, thickness: Double, featureID: String) throws -> KBody {
        try KBody.wrap(sk_rib(handle, path.handle, thickness, featureID), "rib")
    }

    /// The solid to cut for a hole whose top centre is the frame origin, drilled against the normal.
    public static func hole(at frame: Frame, _ kind: KHole, diameter: Double, depth: Double, tipAngle: Double,
                            featureID: String) throws -> KBody {
        let h: SKHandle
        switch kind {
        case .simple:
            h = sk_hole(frame.c, SK_HOLE_SIMPLE, diameter, depth, tipAngle, 0, 0, 0, featureID)
        case .counterbore(let d, let depth2):
            h = sk_hole(frame.c, SK_HOLE_COUNTERBORE, diameter, depth, tipAngle, d, depth2, 0, featureID)
        case .countersink(let d, let angle):
            h = sk_hole(frame.c, SK_HOLE_COUNTERSINK, diameter, depth, tipAngle, d, 0, angle, featureID)
        }
        return try wrap(h, "hole")
    }

    /// A primitive standing on the frame's plane, centred at its origin.
    public static func primitive(_ p: KPrimitive, on frame: Frame, featureID: String) throws -> KBody {
        let h: SKHandle
        switch p {
        case .box(let w, let l, let height): h = sk_primitive(SK_BOX, frame.c, w, l, height, 0, featureID)
        case .cylinder(let d, let height): h = sk_primitive(SK_CYLINDER, frame.c, d, 0, height, 0, featureID)
        case .sphere(let d): h = sk_primitive(SK_SPHERE, frame.c, d, 0, 0, 0, featureID)
        case .torus(let d, let tube): h = sk_primitive(SK_TORUS, frame.c, d, tube, 0, 0, featureID)
        case .coil(let d, let section, let pitch, let turns): h = sk_primitive(SK_COIL, frame.c, d, section, pitch, turns, featureID)
        }
        return try wrap(h, "primitive")
    }

    public func translated(_ d: SIMD3<Double>) throws -> KBody {
        try KBody.wrap(sk_translate(handle, d.x, d.y, d.z), "move", moved: self, turn: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), shift: d)
    }

    public func rotated(about origin: SIMD3<Double>, axis a: SIMD3<Double>, angle: Double) throws -> KBody {
        let h = sk_rotate(handle, origin.x, origin.y, origin.z, a.x, a.y, a.z, angle)
        guard simd_length(a) > 1e-12 else { return try KBody.wrap(h, "rotate") }
        let turn = simd_quatd(angle: angle, axis: simd_normalize(a))
        return try KBody.wrap(h, "rotate", moved: self, turn: turn, shift: origin - turn.act(origin))
    }

    /// The body enlarged or shrunk evenly by `factor` about a point. Face and edge names are kept.
    public func scaled(by factor: Double, about origin: SIMD3<Double>) throws -> KBody {
        try KBody.wrap(sk_scale(handle, origin.x, origin.y, origin.z, factor), "scale")
    }

    /// Copies for mirror and pattern features, with every face name prefixed so the copies' faces
    /// stay distinct from the original's when they're joined.
    public func translatedCopy(_ d: SIMD3<Double>, prefix: String) throws -> KBody {
        try KBody.wrap(sk_translate_copy(handle, d.x, d.y, d.z, prefix), "pattern")
    }

    public func rotatedCopy(about origin: SIMD3<Double>, axis a: SIMD3<Double>, angle: Double, prefix: String) throws -> KBody {
        try KBody.wrap(sk_rotate_copy(handle, origin.x, origin.y, origin.z, a.x, a.y, a.z, angle, prefix), "pattern")
    }

    public func mirroredCopy(through origin: SIMD3<Double>, normal n: SIMD3<Double>, prefix: String) throws -> KBody {
        try KBody.wrap(sk_mirror_copy(handle, origin.x, origin.y, origin.z, n.x, n.y, n.z, prefix), "mirror")
    }

    /// Hollows the body: the faces are removed and the rest becomes walls `thickness` thick.
    /// `sharp`: walls grown outwards keep sharp corners instead of rounding them by the wall's thickness.
    public func shell(removing faces: [String], thickness: Double, inside: Bool, sharp: Bool = false, featureID: String) throws -> KBody {
        try withCStrings(faces) { try KBody.wrap(sk_shell(handle, $0, Int32(faces.count), thickness, inside, sharp, featureID), "shell") }
    }

    /// Leans faces by a draft angle (radians) about the plane of the flat face `fixed`, which stays put (see sk_draft).
    public func draft(faces: [String], fixed: String, angle: Double, featureID: String) throws -> KBody {
        try withCStrings(faces) { try KBody.wrap(sk_draft(handle, $0, Int32(faces.count), fixed, angle, featureID), "draft") }
    }

    /// The pieces a plane cuts this body into (the plane runs on without end), in a fixed order: along `normal`, then by
    /// position. A single piece comes back when the plane misses the body. Names are kept; the cut faces are "<featureID>.split".
    public func split(planeThrough origin: SIMD3<Double>, normal: SIMD3<Double>, featureID: String) throws -> [KBody] {
        try splitPieces("split") { out, max in
            sk_split(handle, 0, nil, origin.x, origin.y, origin.z, normal.x, normal.y, normal.z, featureID, out, max)
        }
    }

    /// The cut a plane makes through this body, as a body of edges only: its `edgeNames` are the section curves, each
    /// named after the face of this body it lies on ("#2", "#3"... where a face is cut in several places). The edge
    /// helpers (`edgeEnds`, `edgeCircle`, `edgeSamples`) work on it. Throws when the plane misses the body.
    public func section(planeThrough origin: SIMD3<Double>, normal: SIMD3<Double>, featureID: String = "section") throws -> KBody {
        try KBody.wrap(sk_body_section(handle, origin.x, origin.y, origin.z, normal.x, normal.y, normal.z, featureID), "section")
    }

    /// The pieces the face `face` of `tool` cuts this body into, the face as it is (curved faces don't run on).
    public func split(byFace face: String, of tool: KBody, featureID: String) throws -> [KBody] {
        try splitPieces("split") { out, max in sk_split(handle, tool.handle, face, 0, 0, 0, 0, 0, 1, featureID, out, max) }
    }

    /// Everything straight under its faces that look down (against `up`) and lie above `point`, down to there and a little on.
    func under(point: SIMD3<Double>, up: SIMD3<Double>) throws -> KBody {
        try KBody.wrap(sk_under(handle, [point.x, point.y, point.z], [up.x, up.y, up.z]), "under")
    }

    /// The separate solids this body is made of, biggest first (the biggest keeps the body's identity). One part comes
    /// back when the body is all in one piece.
    public func splitIntoParts(featureID: String) throws -> [KBody] {
        try splitPieces("split") { out, max in sk_split_parts(handle, featureID, out, max) }
    }

    /// Whether the body is several loose pieces.
    public var hasLooseParts: Bool { (try? memoized("hasLooseParts") { try splitIntoParts(featureID: "probe").count > 1 }) ?? false }

    private func splitPieces(_ context: String, _ call: (UnsafeMutablePointer<SKHandle>, Int32) -> Int32) throws -> [KBody] {
        var handles = [SKHandle](repeating: 0, count: 64)
        let n = Int(handles.withUnsafeMutableBufferPointer { call($0.baseAddress!, 64) })
        guard n > 0 else { throw KernelError.last(context) }
        return handles.prefix(n).map { KBody(handle: $0) }
    }

    /// The relief made by projecting profiles onto this body along `direction` (see sk_project_relief): a solid that
    /// follows the surface, `height` thick, standing out of it when positive and going into it when negative. `faces`
    /// are the faces to project onto (every face when empty). `origin` and `normal` give a point on the surface where
    /// the first patch is and the way the surface faces there. With `wrap`, round faces get the profiles unrolled onto
    /// them at their true size instead of thrown on from the side.
    public func projectRelief(_ profiles: [KProfile], onto faces: [String], direction d: SIMD3<Double>, height: Double, wrap: Bool = false,
                              featureID: String) throws -> (body: KBody, origin: SIMD3<Double>, normal: SIMD3<Double>) {
        let hs = profiles.map(\.handle)
        var out = [Double](repeating: 0, count: 6)
        func project(_ names: UnsafePointer<UnsafePointer<CChar>?>?) throws -> KBody {
            try KBody.wrap(sk_project_relief(handle, names, Int32(faces.count), hs, Int32(hs.count), d.x, d.y, d.z, height, wrap, featureID, &out),
                           "project")
        }
        let made = faces.isEmpty ? try project(nil) : try withCStrings(faces) { try project($0) }
        return (made, SIMD3(out[0], out[1], out[2]), SIMD3(out[3], out[4], out[5]))
    }

    /// A straight edge's line (a point on it and its direction); throws for a curved edge.
    public func edgeLine(_ edge: String) throws -> (origin: SIMD3<Double>, direction: SIMD3<Double>) {
        var o = [Double](repeating: 0, count: 6)
        guard sk_body_edge_line(handle, edge, &o) else { throw KernelError.last("edge direction") }
        return (SIMD3(o[0], o[1], o[2]), SIMD3(o[3], o[4], o[5]))
    }

    /// A straight edge's two ends; throws for a curved edge.
    public func edgeEnds(_ edge: String) throws -> (start: SIMD3<Double>, end: SIMD3<Double>) {
        var o = [Double](repeating: 0, count: 6)
        guard sk_body_edge_ends(handle, edge, &o) else { throw KernelError.last("edge ends") }
        return (SIMD3(o[0], o[1], o[2]), SIMD3(o[3], o[4], o[5]))
    }

    /// A circular edge, a full circle or an arc: its center, the axis it runs counter-clockwise about from `start` to
    /// `end`, its radius and its ends; throws for any other edge.
    public func edgeCircle(_ edge: String) throws -> (center: SIMD3<Double>, axis: SIMD3<Double>, radius: Double,
                                                     start: SIMD3<Double>, end: SIMD3<Double>, isFull: Bool) {
        var o = [Double](repeating: 0, count: 14)
        guard sk_body_edge_circle(handle, edge, &o) else { throw KernelError.last("edge circle") }
        return (SIMD3(o[0], o[1], o[2]), SIMD3(o[3], o[4], o[5]), o[6], SIMD3(o[7], o[8], o[9]), SIMD3(o[10], o[11], o[12]), o[13] != 0)
    }

    /// Any edge sampled at `n + 1` evenly spaced parameters: a point and the derivative with respect to the parameter
    /// (running 0 to 1) at each, so a Hermite spline through them follows the edge.
    public func edgeSamples(_ edge: String, count n: Int) throws -> [(point: SIMD3<Double>, tangent: SIMD3<Double>)] {
        var o = [Double](repeating: 0, count: (n + 1) * 6)
        guard sk_body_edge_sample(handle, edge, Int32(n), &o) else { throw KernelError.last("edge samples") }
        return (0...n).map { (SIMD3(o[$0 * 6], o[$0 * 6 + 1], o[$0 * 6 + 2]), SIMD3(o[$0 * 6 + 3], o[$0 * 6 + 4], o[$0 * 6 + 5])) }
    }

    /// Cuts a thread into a round face (see sk_thread); `length` nil = the whole face.
    /// `starts`: ridges side by side. `form`: a trapezoid's slopes and depth; `offset`: how much larger than nominal `majorDiameter` is on
    /// the radius, which a trapezoid keeps clear on its slopes too.
    public func thread(face: String, majorDiameter: Double, pitch: Double, length: Double?, flipped: Bool, leftHanded: Bool,
                       linedUp: Bool = true, starts: Int = 1, form: ThreadFeature.Form? = nil, offset: Double = 0, featureID: String) throws -> KBody {
        try threads(faces: [face], majorDiameters: [majorDiameter], pitches: [pitch], length: length, flipped: flipped, leftHanded: leftHanded,
                    linedUp: linedUp, starts: starts, forms: [form], offsets: [offset], featureID: featureID)
    }

    /// Cuts threads into several round faces of this body at once (see sk_thread_many): much quicker than one face after
    /// the other, but it fails when the threads would reach each other. The first face's new faces are named after
    /// `featureID`, the others' "<featureID>.2", "<featureID>.3"...
    public func threads(faces: [String], majorDiameters: [Double], pitches: [Double], length: Double?, flipped: Bool,
                        leftHanded: Bool, linedUp: Bool = true, starts: Int = 1, forms: [ThreadFeature.Form?] = [], offsets: [Double] = [],
                        featureID: String) throws -> KBody {
        precondition(faces.count == majorDiameters.count && faces.count == pitches.count)
        // Slope, depth and offset of each face's thread; a depth of 0 is the 60° shape.
        let shapes = faces.indices.flatMap { i -> [Double] in
            guard forms.indices.contains(i), let form = forms[i] else { return [0, 0, 0] }
            return [form.flank, form.depth, offsets.indices.contains(i) ? offsets[i] : 0]
        }
        return try withCStrings(faces) {
            try KBody.wrap(sk_thread_many(handle, Int32(faces.count), $0, majorDiameters, pitches, length ?? 0, flipped,
                                          leftHanded, linedUp, Int32(starts), shapes, featureID), "thread")
        }
    }

    public func boolean(_ tool: KBody, _ op: SKBooleanOp) throws -> KBody {
        try KBody.wrap(sk_boolean(handle, tool.handle, op), "boolean")
    }

    public func fillet(edges: [String], radius: Double, featureID: String) throws -> KBody {
        try withCStrings(edges) { try KBody.wrap(sk_fillet(handle, $0, Int32(edges.count), radius, featureID), "fillet") }
    }

    /// A fillet that curves the other way (a scoop on a convex edge, a bead on a concave one); see sk_fillet_concave.
    public func concaveFillet(edges: [String], radius: Double, featureID: String) throws -> KBody {
        try withCStrings(edges) { try KBody.wrap(sk_fillet_concave(handle, $0, Int32(edges.count), radius, featureID), "fillet") }
    }

    public func chamfer(edges: [String], distance: Double, featureID: String) throws -> KBody {
        try withCStrings(edges) { try KBody.wrap(sk_chamfer(handle, $0, Int32(edges.count), distance, featureID), "chamfer") }
    }

    /// A chamfer measured on each side. The first distance is on `faces[i]` (when that is one of the edge's two
    /// faces, else on the one with the smaller name), the second on the other: a second distance, or an angle.
    public func chamfer(edges: [String], faces: [String], mode: ChamferMode, first: Double, second: Double, flipped: Bool,
                        featureID: String) throws -> KBody {
        precondition(edges.count == faces.count)
        let raw: SKChamferMode = mode == .twoDistances ? SK_CHAMFER_TWO_DISTANCES : mode == .distanceAngle ? SK_CHAMFER_DISTANCE_ANGLE : SK_CHAMFER_EQUAL
        return try withCStrings(edges) { e in
            try withCStrings(faces) { f in
                try KBody.wrap(sk_chamfer_ex(handle, e, f, Int32(edges.count), raw, first, second, flipped, featureID), "chamfer")
            }
        }
    }

    /// The smallest radius of a rounded corner that an equal-distance chamfer along these edges (and the edges that
    /// continue them) would shrink, e.g. a plate's rounded corners under a chamfered top edge. A chamfer that big
    /// can't be built. Nil when no corner limits it.
    public func chamferLimit(edges: [String]) -> Double? {
        guard !edges.isEmpty else { return nil }
        return try? memoized("chamferLimit \(edges.joined(separator: "|"))") { () throws -> Double in
            var limit = 0.0
            guard withCStrings(edges, { sk_edge_round_limit(handle, $0, Int32(edges.count), &limit) }) else {
                throw KernelError(message: "no limit")
            }
            return limit
        }
    }

    /// Where a chamfer's drag handles go on an edge: its midpoint, the directions across the two faces away from
    /// the edge (the first is the one the first distance is measured on) and that face's outward normal.
    public func chamferHandle(_ edge: String, face: String = "", flipped: Bool = false)
        throws -> (origin: SIMD3<Double>, first: SIMD3<Double>, second: SIMD3<Double>, normal: SIMD3<Double>) {
        try memoized("chamferHandle \(edge)|\(face)|\(flipped)") {
            var o = [Double](repeating: 0, count: 12)
            guard sk_body_chamfer_handle(handle, edge, face, flipped, &o) else { throw KernelError.last("chamfer handle") }
            return (SIMD3(o[0], o[1], o[2]), SIMD3(o[3], o[4], o[5]), SIMD3(o[6], o[7], o[8]), SIMD3(o[9], o[10], o[11]))
        }
    }

    public var faceNames: [String] {
        (0..<Int(max(sk_body_face_count(handle), 0))).map { String(cString: sk_body_face_name(handle, Int32($0))) }
    }
    public var edgeNames: [String] {
        (0..<Int(max(sk_body_edge_count(handle), 0))).map { String(cString: sk_body_edge_name(handle, Int32($0))) }
    }
    public func hasFace(_ name: String) -> Bool { sk_body_find_face(handle, name) >= 0 }
    public func hasEdge(_ name: String) -> Bool { sk_body_find_edge(handle, name) >= 0 }

    /// A flat face as a profile, for extruding it.
    public func faceProfile(_ name: String) throws -> KProfile {
        let h = sk_body_face_profile(handle, name)
        guard h != 0 else { throw KernelError.last("face profile") }
        return KProfile(handle: h)
    }

    /// Everything inside a flat face's outer edge, or (`opening`) inside the largest hole in it, moved outwards by `offset` (negative: in).
    public func faceOutline(_ name: String, opening: Bool = false, offset: Double = 0) throws -> KProfile {
        let h = sk_body_face_outline(handle, name, opening, offset)
        guard h != 0 else { throw KernelError.last("face outline") }
        return KProfile(handle: h)
    }

    /// The area of the largest hole in a flat face; 0 when it has none.
    public func faceOpening(_ name: String) -> Double {
        (try? memoized("faceOpening \(name)") { sk_body_face_opening(handle, name) }) ?? 0
    }

    public func faceCenter(_ name: String) throws -> SIMD3<Double> {
        var o = [Double](repeating: 0, count: 3)
        guard sk_body_face_center(handle, name, &o) else { throw KernelError.last("face centre") }
        return SIMD3(o[0], o[1], o[2])
    }

    /// The middle of a face's outline: the centre of the area inside its outer edge, so holes
    /// already in the face don't pull it aside.
    public func faceOutlineCenter(_ name: String) throws -> SIMD3<Double> {
        var o = [Double](repeating: 0, count: 3)
        guard sk_body_face_outline_center(handle, name, &o) else { throw KernelError.last("face centre") }
        return SIMD3(o[0], o[1], o[2])
    }

    public func faceFrame(_ name: String) throws -> Frame {
        var f = SKFrame()
        guard sk_body_face_frame(handle, name, &f) else { throw KernelError.last("sketch plane") }
        return Frame(f)
    }

    /// The plane a hole's (u, v) are measured in: a flat face's own frame, or for a curved face the tangent plane at the
    /// point of its surface nearest the middle of its outline.
    public func faceTangentFrame(_ name: String) throws -> Frame {
        var f = SKFrame()
        guard sk_body_face_tangent_frame(handle, name, &f) else { throw KernelError.last("face frame") }
        return Frame(f)
    }

    /// Where a ray first meets a face.
    public func faceHit(_ name: String, origin: SIMD3<Double>, direction: SIMD3<Double>) -> SIMD3<Double>? {
        var o = [origin.x, origin.y, origin.z], d = [direction.x, direction.y, direction.z], out = [Double](repeating: 0, count: 3)
        guard sk_body_face_hit(handle, name, &o, &d, &out) else { return nil }
        return SIMD3(out[0], out[1], out[2])
    }

    /// A hole's frame at (u, v) of the face's tangent frame, lying on the surface (on a curved face, with the surface's own
    /// normal there), and how far the surface rises above the frame's plane within `reach` of the centre.
    public func holeFrame(_ name: String, u: Double, v: Double, reach: Double) throws -> (frame: Frame, lift: Double) {
        var f = SKFrame(), lift = 0.0
        guard sk_body_hole_frame(handle, name, u, v, reach, &f, &lift) else { throw KernelError.last("hole position") }
        return (Frame(f), lift)
    }

    /// A round face: its axis from the end a thread starts at, radius, length, and whether it's a hole.
    /// `anyEnd`: for when it doesn't matter which end that is.
    public func faceCylinder(_ name: String, flipped: Bool = false, anyEnd: Bool = false) throws -> KCylinder {
        // Remembered: it asks the body what lies beyond each end of the face, which takes long on a threaded one.
        try memoized("faceCylinder \(name)|\(flipped)|\(anyEnd)") {
            var o = [Double](repeating: 0, count: 9)
            guard sk_body_face_cylinder(handle, name, flipped, anyEnd, &o) else { throw KernelError.last("round face") }
            return KCylinder(start: SIMD3(o[0], o[1], o[2]), direction: SIMD3(o[3], o[4], o[5]), radius: o[6], length: o[7],
                             isHole: o[8] > 0.5)
        }
    }

    /// Names of the edges around a face (seams left out).
    public func faceEdges(_ name: String) throws -> [String] {
        try indices("face edges") { sk_body_face_edges(handle, name, $0, $1) }
            .compactMap { sk_body_edge_name(handle, $0).map { String(cString: $0) } }
    }

    /// Edges with no corner to round or bevel, because the faces beside them run smoothly into each other: the lines where a
    /// round meets a flat side. Indices into `edgeNames`, as in a mesh's `segmentEdge`, in ascending order.
    public var smoothEdges: [Int] {
        (try? memoized("smoothEdges") { try indices("smooth edges") { sk_body_smooth_edges(handle, $0, $1) }.map(Int.init) }) ?? []
    }

    /// Names of the faces on either side of an edge.
    public func edgeFaces(_ edge: String) throws -> [String] {
        try indices("edge faces") { sk_body_edge_faces(handle, edge, $0, $1) }
            .compactMap { sk_body_face_name(handle, $0).map { String(cString: $0) } }
    }

    /// Names of the edges in the loop of `face` that runs through `edge` (seams left out).
    public func loopEdges(face: String, edge: String) throws -> [String] {
        try indices("edge loop") { sk_body_loop_edges(handle, face, edge, $0, $1) }
            .compactMap { sk_body_edge_name(handle, $0).map { String(cString: $0) } }
    }

    /// Calls a kernel query that fills an index buffer, growing it if the answer doesn't fit.
    private func indices(_ what: String, _ query: (UnsafeMutablePointer<Int32>, Int32) -> Int32) throws -> [Int32] {
        var out = [Int32](repeating: 0, count: 256)
        var n = Int(out.withUnsafeMutableBufferPointer { query($0.baseAddress!, Int32($0.count)) })
        guard n >= 0 else { throw KernelError.last(what) }
        if n > out.count {
            out = [Int32](repeating: 0, count: n)
            n = Int(out.withUnsafeMutableBufferPointer { query($0.baseAddress!, Int32($0.count)) })
        }
        return Array(out.prefix(n))
    }

    /// Where a fillet/chamfer drag handle goes on an edge: its midpoint and the growth direction.
    public func edgeHandle(_ edge: String) throws -> (origin: SIMD3<Double>, direction: SIMD3<Double>) {
        try memoized("edgeHandle \(edge)") {
            var o = [Double](repeating: 0, count: 6)
            guard sk_body_edge_handle(handle, edge, &o) else { throw KernelError.last("edge handle") }
            return (SIMD3(o[0], o[1], o[2]), SIMD3(o[3], o[4], o[5]))
        }
    }

    /// Measures the whole body, a face or an edge.
    public func measure(_ piece: KPiece = .body) throws -> KMeasure {
        var m = SKMeasure()
        let ok: Bool
        switch piece {
        case .body: ok = sk_measure_element(handle, false, nil, &m)
        case .face(let name): ok = sk_measure_element(handle, true, name, &m)
        case .edge(let name): ok = sk_measure_element(handle, false, name, &m)
        }
        guard ok else { throw KernelError.last("measure") }
        return KMeasure(m)
    }

    /// The shortest distance from a piece of this body to a piece of another (or the same) body.
    public func distance(_ piece: KPiece, to other: KBody, _ otherPiece: KPiece) throws -> KDistance {
        // (A gear beside a plain housing takes as long: every tooth with every edge.)
        if piece == .body, otherPiece == .body, twistedEdges * other.twistedEdges > 8 || max(twistedEdges, other.twistedEdges) * min(edgeNames.count, other.edgeNames.count) > 400,
           let quick = drawnDistance(to: other) { return quick }
        return try exactDistance(piece, to: other, otherPiece)
    }

    /// Where this body and another come nearest, when that is less than `gap` mm: quick, from what is drawn, then brought onto the true faces.
    /// Nil when they are further apart, or when it can't be told that way.
    public func nearest(to other: KBody, within gap: Double) -> KDistance? {
        guard let a = bounds, let b = other.bounds, simd_reduce_max(simd_max(a.min - b.max, b.min - a.max)) < gap,
              let d = drawnDistance(to: other), d.distance < gap else { return nil }
        return d
    }

    /// At least how far this body and another are apart, from what is drawn alone (each within 0.05 mm of the real thing): a hundred times
    /// quicker than the true distance. Nil when it can't be told that way. It doesn't say whether one is inside the other.
    public func drawnRoom(to other: KBody) -> Double? {
        guard let a = searchTree(), let b = other.searchTree(), let d = MeshGap.nearest(a, b, slack: 0).first?.distance else { return nil }
        return d - 0.1
    }

    /// The edges that are neither straight nor round: a thread's, a gear tooth's. The exact distance takes every two of them in turn, most of a
    /// second each.
    private var twistedEdges: Int {
        (try? memoized("twistedEdges") { edgeNames.reduce(0) { $0 + ((try? measure(.edge($1)))?.geometry == .other ? 1 : 0) } }) ?? 0
    }

    /// The distance between two bodies found on their drawn meshes, then brought onto their true faces at the few places that could be
    /// the nearest. Nil when it can't be told that way.
    /// `refining` is told of each place that has to be brought onto the true faces, which is what takes the time.
    func drawnDistance(to other: KBody, refining: () -> Void = {}) -> KDistance? {
        guard let a = searchTree(), let b = other.searchTree() else { return nil }
        let mine = faceNames, theirs = other.faceNames
        var best: KDistance?, seen: [MeshGap.Near] = []
        // Two flat faces straight opposite each other are as far apart as their planes. So is all that ends on those planes: the lower edge
        // of every tooth of a gear above a floor.
        var flat: [(n: SIMD3<Double>, a: SIMD3<Double>, b: SIMD3<Double>)] = []
        let places = MeshGap.nearest(a, b, slack: 0.1), first = places.first?.distance ?? 0
        for place in places.prefix(while: { $0.distance < first + 1e-4 }) where place.distance > 1e-3 {
            guard let fa = try? faceFrame(mine[place.faceA]), let fb = try? other.faceFrame(theirs[place.faceB]), simd_dot(fa.normal, fb.normal) < -1 + 1e-9
            else { continue }
            let gap = simd_dot(fb.origin - fa.origin, fa.normal)
            guard gap > 0, abs(gap - place.distance) < 1e-4, simd_length(place.b - place.a - gap * fa.normal) < 1e-3 else { continue }
            flat.append((fa.normal, fa.origin, fb.origin))
            if gap < best?.distance ?? .infinity { best = KDistance(distance: gap, a: place.a, b: place.a + gap * fa.normal) }
        }
        for place in places {
            guard !flat.contains(where: { abs(simd_dot(place.a - $0.a, $0.n)) < 1e-4 && abs(simd_dot(place.b - $0.b, $0.n)) < 1e-4 }) else { continue }
            // On a line where faces meet it is one place for each of them.
            guard !seen.contains(where: { simd_distance($0.a, place.a) < 1e-4 && simd_distance($0.b, place.b) < 1e-4 }) else { continue }
            guard seen.count < 12 else { break }
            seen.append(place)
            refining()
            var o = [place.a.x, place.a.y, place.a.z], out = [Double](repeating: 0, count: 7)
            guard sk_near_distance(handle, mine[place.faceA], other.handle, theirs[place.faceB], &o, &out) else { return nil }
            if out[0] < best?.distance ?? .infinity {
                best = KDistance(distance: out[0], a: SIMD3(out[1], out[2], out[3]), b: SIMD3(out[4], out[5], out[6]))
            }
            if out[0] < 1e-7 { break }
        }
        return best
    }

    /// Its drawn triangles, sorted for looking up what is near. A body that was only moved uses the other's, moved along.
    private func searchTree() -> MeshGap.Placed? {
        func made(_ body: KBody) -> MeshGap.Tree? {
            (try? body.memoized("searchTree") { () throws -> MeshGap.Tree? in MeshGap.tree(of: try body.viewMesh()) }) ?? nil
        }
        if let from = movedFrom, from.body.faceNames == faceNames {
            return made(from.body).map { .init(tree: $0, turn: from.turn, shift: from.shift) }
        }
        return made(self).map { .init(tree: $0) }
    }

    /// `distance`, worked out edge by edge and face by face, whatever that takes.
    func exactDistance(_ piece: KPiece, to other: KBody, _ otherPiece: KPiece) throws -> KDistance {
        func parts(_ p: KPiece) -> (isFace: Bool, name: String?) {
            switch p {
            case .body: return (false, nil)
            case .face(let n): return (true, n)
            case .edge(let n): return (false, n)
            }
        }
        let (fa, na) = parts(piece), (fb, nb) = parts(otherPiece)
        var o = [Double](repeating: 0, count: 7)
        guard sk_measure_distance(handle, fa, na, other.handle, fb, nb, &o) else { throw KernelError.last("distance") }
        return KDistance(distance: o[0], a: SIMD3(o[1], o[2], o[3]), b: SIMD3(o[4], o[5], o[6]))
    }

    // Remembered like the handles above: the inspector asks again on every redraw, and the volume of a threaded body
    // is an integral over its helical faces.
    public var volume: Double { (try? measuredVolume()) ?? 0 }
    /// The volume, for a caller that has to tell "nothing there" from "can't be measured".
    public func measuredVolume() throws -> Double {
        try memoized("volume") {
            var v = 0.0
            guard sk_body_measure_volume(handle, &v) else { throw KernelError.last("volume") }
            return v
        }
    }
    /// Nothing left of it (what a cut that removes the whole body, or a common of bodies that don't meet, returns).
    /// Quicker than `volume <= 1e-9` for a body with many faces, which is all it is used for.
    public var isEmpty: Bool { (try? memoized("isEmpty") { sk_body_is_empty(handle) }) ?? true }
    public var isValid: Bool { (try? memoized("isValid") { sk_body_is_valid(handle) }) ?? false }
    /// Where it only touches itself along a line, if it does: nothing to the kernel's own check, and nothing a printer can make.
    public var selfTouch: SIMD3<Double>? {
        (try? memoized("selfTouch") { () throws -> SIMD3<Double>? in
            let m = try viewMesh()
            return SelfTouch.place(
                positions: stride(from: 0, to: m.positions.count, by: 3).map { SIMD3(Double(m.positions[$0]), Double(m.positions[$0 + 1]), Double(m.positions[$0 + 2])) },
                triangles: stride(from: 0, to: m.indices.count, by: 3).map { SIMD3(m.indices[$0], m.indices[$0 + 1], m.indices[$0 + 2]) })
        }) ?? nil
    }
    /// A shape that can be printed, exported and tested: valid, and not only touching itself somewhere.
    public var isSound: Bool { isValid && selfTouch == nil }
    public var bounds: (min: SIMD3<Double>, max: SIMD3<Double>)? {
        try? memoized("bounds") { () throws -> (min: SIMD3<Double>, max: SIMD3<Double>) in
            var b = [Double](repeating: 0, count: 6)
            guard sk_body_bounds(handle, &b) else { throw KernelError(message: "no bounds") }
            return (SIMD3(b[0], b[1], b[2]), SIMD3(b[3], b[4], b[5]))
        }
    }

    public func tessellate(linearDeflection: Double = 0.05, angularDeflection: Double = 0.35) throws -> Mesh {
        guard let m = sk_body_tessellate(handle, linearDeflection, angularDeflection) else {
            throw KernelError.last("tessellation")
        }
        defer { sk_mesh_free(m) }
        return Mesh(m.pointee, faceNames: faceNames, edgeNames: edgeNames)
    }

    /// The mesh to look at: about 50 pieces to a full circle, so that a round edge has no corners from near by either.
    /// Kept, and for a body that was only moved it is the other's mesh moved along (a thread takes a second to draw).
    public func viewMesh() throws -> Mesh {
        try memoized("viewMesh") {
            if let from = movedFrom {
                let names = faceNames, edges = edgeNames, was = try from.body.viewMesh()
                if was.faceNames == names, was.edgeNames.count == edges.count {
                    return was.moved(turn: from.turn, shift: from.shift, faceNames: names, edgeNames: edges)
                }
            }
            return try tessellate(angularDeflection: 0.12)
        }
    }

    /// Reads a STEP file's contents into one body with all its solids. Faces are named
    /// "<featureID>.face<n>" by their place in the file.
    public static func importSTEP(_ data: Data, featureID: String) throws -> KBody {
        try data.withUnsafeBytes { buf in
            try wrap(sk_import_step(buf.baseAddress?.assumingMemoryBound(to: CChar.self), buf.count, featureID), "STEP import")
        }
    }

    /// Reads an STL file's contents into one body in mm. The mesh must be watertight; its coplanar
    /// triangles are merged into single faces, which are named like a STEP import's.
    public static func importSTL(_ data: Data, featureID: String) throws -> KBody {
        try data.withUnsafeBytes { buf in
            try wrap(sk_import_stl(buf.baseAddress?.assumingMemoryBound(to: CChar.self), buf.count, featureID), "STL import")
        }
    }

    /// The most triangles an STL import takes; see `simplifySTL` for bringing a bigger mesh down to it.
    public static let maxSTLTriangles = Int(SK_STL_MAX_TRIANGLES)

    /// How many triangles an STL file (binary or ASCII) holds, or nil if these bytes aren't one.
    public static func stlTriangleCount(_ data: Data) -> Int? {
        let n = data.withUnsafeBytes { buf in
            sk_stl_triangle_count(buf.baseAddress?.assumingMemoryBound(to: CChar.self), buf.count)
        }
        return n < 0 ? nil : n
    }

    /// An STL file with about `triangles` triangles in place of its own, as a binary STL. Flat areas and sharp
    /// edges stay as they were; curved surfaces get coarser. It can end up with more than asked for if the mesh
    /// can't be reduced further without folding it over.
    public static func simplifySTL(_ data: Data, toTriangles triangles: Int) throws -> Data {
        var size = 0
        let out = data.withUnsafeBytes { buf in
            sk_stl_simplify(buf.baseAddress?.assumingMemoryBound(to: CChar.self), buf.count, Int32(clamping: triangles), &size)
        }
        guard let out else { throw KernelError.last("STL simplify") }
        defer { sk_buffer_free(out) }
        return Data(bytes: out, count: size)
    }

    /// How far `simplifySTL` has got, 0 to 1; read from another thread while it runs.
    public static var simplifyProgress: Double { sk_stl_simplify_progress() }

    /// Whether these bytes are an STL file rather than a STEP file: binary STL has its triangle count at byte 80 and
    /// a length to match, ASCII STL starts with "solid".
    public static func looksLikeSTL(_ data: Data) -> Bool {
        if data.count >= 84 {
            let n = (0..<4).reduce(0) { $0 | Int(data[data.startIndex + 80 + $1]) << (8 * $1) }
            if data.count == 84 + 50 * n { return true }
        }
        let head = String(decoding: data.prefix(256), as: UTF8.self)
        return !head.contains("ISO-10303") && head.drop(while: \.isWhitespace).lowercased().hasPrefix("solid")
    }

    /// Reads a STEP or STL file's contents into a body, whichever it is.
    public static func importModel(_ data: Data, featureID: String) throws -> KBody {
        looksLikeSTL(data) ? try importSTL(data, featureID: featureID) : try importSTEP(data, featureID: featureID)
    }

    /// The same body with its faces called `names`, one for each in the order of `faceNames`.
    public func namingFaces(_ names: [String], featureID: String) throws -> KBody {
        try withCStrings(names) { try KBody.wrap(sk_name_faces(handle, $0, Int32(names.count), featureID), "face names") }
    }

    public static func exportSTEP(_ bodies: [KBody], to url: URL) throws {
        let hs = bodies.map(\.handle)
        guard sk_export_step(hs, Int32(hs.count), url.path) else { throw KernelError.last("STEP export") }
    }
    public static func exportSTL(_ bodies: [KBody], to url: URL, deflection: Double = 0.02) throws {
        let hs = bodies.map(\.handle)
        guard sk_export_stl(hs, Int32(hs.count), url.path, deflection) else { throw KernelError.last("STL export") }
    }
}

/// Plain-array tessellation of a body, ready to upload to the GPU.
public struct Mesh: Sendable {
    public var positions: [Float]      // xyz per vertex
    public var normals: [Float]        // xyz per vertex
    public var indices: [UInt32]       // 3 per triangle
    public var triangleFace: [UInt32]  // face index per triangle
    public var segments: [Float]       // 6 per edge segment
    public var segmentEdge: [UInt32]   // edge index per segment
    public var faceNames: [String]
    public var edgeNames: [String]
    /// A face the triangles don't cover: fine to look at, but a file made of the mesh would have a hole there.
    public var openFace: String?

    public static let empty = Mesh(positions: [], normals: [], indices: [], triangleFace: [], segments: [],
                                   segmentEdge: [], faceNames: [], edgeNames: [])

    public init(positions: [Float], normals: [Float], indices: [UInt32], triangleFace: [UInt32], segments: [Float],
                segmentEdge: [UInt32], faceNames: [String], edgeNames: [String]) {
        self.positions = positions; self.normals = normals; self.indices = indices; self.triangleFace = triangleFace
        self.segments = segments; self.segmentEdge = segmentEdge; self.faceNames = faceNames; self.edgeNames = edgeNames
    }

    init(_ s: SKMesh, faceNames: [String], edgeNames: [String]) {
        func array<T>(_ p: UnsafeMutablePointer<T>?, _ n: Int) -> [T] {
            p.map { Array(UnsafeBufferPointer(start: $0, count: n)) } ?? []
        }
        positions = array(s.positions, Int(s.vertexCount) * 3)
        normals = array(s.normals, Int(s.vertexCount) * 3)
        indices = array(s.indices, Int(s.triangleCount) * 3)
        triangleFace = array(s.triangleFace, Int(s.triangleCount))
        segments = array(s.segments, Int(s.segmentCount) * 6)
        segmentEdge = array(s.segmentEdge, Int(s.segmentCount))
        self.faceNames = faceNames
        self.edgeNames = edgeNames
        if s.openFace > 0, Int(s.openFace) <= faceNames.count { openFace = faceNames[Int(s.openFace) - 1] }
    }
}

/// Calls `body` with a C array of C strings that stays valid for the duration of the call.
func withCStrings<R>(_ strings: [String], _ body: (UnsafePointer<UnsafePointer<CChar>?>) throws -> R) rethrows -> R {
    let dups: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) }
    defer { dups.forEach { free($0) } }
    let ptrs: [UnsafePointer<CChar>?] = dups.map { $0.map { UnsafePointer($0) } }
    return try ptrs.withUnsafeBufferPointer { try body($0.baseAddress!) }
}
