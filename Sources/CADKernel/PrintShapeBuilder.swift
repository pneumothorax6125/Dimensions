// Builds the Print Shapes (CADCore/PrintShapes.swift). Each is one solid cut from the part or joined to it, so a hundred honeycomb holes are
// one cut and a pattern can repeat the whole thing.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CKernel
import Foundation
import simd

/// A place in the print where the printer has to wait for a nut to be put in.
public struct NutPause: Equatable, Sendable {
    public var feature: FeatureID
    public var body: FeatureID
    /// The middle of the pocket's roof, in the design.
    public var roof: SIMD3<Double>
    /// The way the pocket is open while it prints.
    public var up: SIMD3<Double>
    public var screw: String?
}

enum PrintShapeBuilder {
    /// How far a stem goes into the face it stands on, so that they are one.
    static let sunk = 0.4
    /// More holes or grooves than this take the kernel minutes.
    static let most = 400

    static func text(_ v: Double) -> String { SnapLidBuilder.mm(v) }

    /// Closed shapes, each a row of corners, pushed into one solid.
    static func solid(_ shapes: [[SIMD2<Double>]], on frame: Frame, along d: SIMD3<Double>, distance: Double, id: String) throws -> KBody {
        let sketch = try KSketch(frame: frame)
        for (s, shape) in shapes.enumerated() {
            for i in shape.indices { try sketch.addLine("s\(s)l\(i)", shape[i], shape[(i + 1) % shape.count]) }
        }
        let profiles = try sketch.buildRegions().map { try sketch.profile($0.index) }
        guard !profiles.isEmpty else { throw KernelError(message: "there is nothing to make at these sizes") }
        return try KBody.extrude(profiles, direction: d, distance: distance, featureID: id)
    }

    static func hexagon(at c: SIMD2<Double>, across: Double) -> [SIMD2<Double>] {
        // A corner at the top: on an upright wall the holes need no support.
        (0..<6).map { k in c + across / 3.0.squareRoot() * SIMD2(cos(.pi / 6 + Double(k) * .pi / 3), sin(.pi / 6 + Double(k) * .pi / 3)) }
    }

    /// The edges of a flat face as short straight pieces, in the frame's own two directions.
    static func rim(of face: String, on body: KBody, in frame: Frame) throws -> [(a: SIMD2<Double>, b: SIMD2<Double>)] {
        let edges = Set(try body.faceEdges(face)), mesh = try body.tessellate(linearDeflection: 0.05)
        func point(_ i: Int) -> SIMD2<Double> {
            let d = SIMD3(Double(mesh.segments[i]), Double(mesh.segments[i + 1]), Double(mesh.segments[i + 2])) - frame.origin
            return SIMD2(simd_dot(d, frame.xAxis), simd_dot(d, frame.yAxis))
        }
        return mesh.segmentEdge.indices.compactMap { s in
            edges.contains(mesh.edgeNames[Int(mesh.segmentEdge[s])]) ? (point(6 * s), point(6 * s + 3)) : nil
        }
    }

    static func distance(_ p: SIMD2<Double>, _ s: (a: SIMD2<Double>, b: SIMD2<Double>)) -> Double {
        let d = s.b - s.a, l = simd_length_squared(d)
        return simd_distance(p, s.a + (l < 1e-12 ? 0 : min(max(simd_dot(p - s.a, d) / l, 0), 1)) * d)
    }

    static func inside(_ p: SIMD2<Double>, _ rim: [(a: SIMD2<Double>, b: SIMD2<Double>)]) -> Bool {
        rim.reduce(false) { odd, s in
            (s.a.y > p.y) != (s.b.y > p.y) && p.x < s.a.x + (p.y - s.a.y) / (s.b.y - s.a.y) * (s.b.x - s.a.x) ? !odd : odd
        }
    }
}

extension Regenerator {
    /// How thick the part is under a point of a flat face: how far the next face behind it is.
    public static func thickness(of body: KBody, under face: String, at p: SIMD3<Double>) -> Double? {
        guard let frame = try? body.faceFrame(face) else { return nil }
        let n = simd_normalize(frame.normal), from = p + 0.01 * n
        return body.faceNames.filter { $0 != face }.compactMap { body.faceHit($0, origin: from, direction: -n).map { simd_dot(p - $0, n) } }.filter { $0 > 0.02 }.min()
    }

    /// The nuts that are put in while it prints, one for each pocket that was built.
    public static func nutPauses(in document: CADDocument, _ r: RegenResult) -> [NutPause] {
        document.activeFeatures.compactMap { f in
            guard case .printShape(let s) = f.kind, s.style == .nutPocket, !f.suppressed, r.errors[f.id] == nil,
                  let before = r.featureInputs[f.id]?[s.face.body], let at = try? nutPocket(s, before, r.parameters) else { return nil }
            return NutPause(feature: f.id, body: s.face.body, roof: at.roof, up: at.up, screw: s.screw)
        }
    }

    /// Where a nut's pocket is: the middle of its roof, and the way up along the hole.
    private static func nutPocket(_ f: PrintShapeFeature, _ body: KBody, _ p: ParameterValues) throws -> (roof: SIMD3<Double>, up: SIMD3<Double>, radius: Double) {
        guard let hole = try? body.faceCylinder(f.face.face), hole.isHole else { throw KernelError(message: "a nut's pocket goes in a round hole: click the wall of one") }
        let cover = try p.value(of: f.depth, kind: .length), height = try p.value(of: f.gap, kind: .length)
        let axis = simd_normalize(hole.direction), rising = simd_dot(axis, wayUp(f)) >= 0
        let up = rising ? axis : -axis, top = rising ? hole.start + hole.length * axis : hole.start
        guard cover >= 0.4, height >= 0.5 else { throw KernelError(message: "the nut needs at least 0.4 mm of plastic over it, and a pocket at least 0.5 mm high") }
        guard cover + height + 0.4 <= hole.length + 1e-6 else {
            throw KernelError(message: "the hole is only \(PrintShapeBuilder.text(hole.length)) mm deep, too little for the nut and the plastic over it: \(PrintShapeBuilder.text(cover + height + 0.4)) mm is needed")
        }
        return (top - cover * up, up, hole.radius)
    }

    private static func wayUp(_ f: PrintShapeFeature) -> SIMD3<Double> {
        guard f.up.count == 3 else { return SIMD3(0, 0, 1) }
        let d = SIMD3(f.up[0], f.up[1], f.up[2])
        return simd_length(d) > 1e-9 ? simd_normalize(d) : SIMD3(0, 0, 1)
    }

    static func printShape(_ f: PrintShapeFeature, _ feature: Feature, _ r: inout RegenResult) throws {
        typealias B = PrintShapeBuilder
        func mm(_ s: String) throws -> Double { try r.parameters.value(of: s, kind: .length) }
        guard let i = r.bodies.firstIndex(where: { $0.id == f.face.body }) else { throw KernelError(message: "the part this was made on is missing") }
        let body = r.bodies[i].body, name = f.face.face
        guard body.hasFace(name) else { throw KernelError(message: "the face this was made on is missing") }
        func flat() throws -> (frame: Frame, n: SIMD3<Double>) {
            guard let frame = try? body.faceFrame(name) else { throw KernelError(message: "this needs a flat face") }
            return (frame, simd_normalize(frame.normal))
        }

        let tool: KBody, operation: BodyOperation
        switch f.style {
        case .teardrop:
            guard let hole = try? body.faceCylinder(name), hole.isHole else { throw KernelError(message: "a teardrop goes on a round hole: click the wall of one") }
            let up = wayUp(f), axis = simd_normalize(hole.direction), roof = up - simd_dot(up, axis) * axis
            guard simd_length(roof) > 0.3 else { throw KernelError(message: "this hole points up when it prints, so it needs no pointed roof") }
            // Every stretch of the hole gets the roof, where something else cuts it in two.
            var pieces: KBody?
            for other in body.faceNames {
                guard let c = try? body.faceCylinder(other), c.isHole, abs(c.radius - hole.radius) < 1e-4, abs(simd_dot(simd_normalize(c.direction), axis)) > 0.99999 else { continue }
                let off = c.start - hole.start
                guard simd_length(off - simd_dot(off, axis) * axis) < 1e-3 else { continue }
                let d = simd_normalize(c.direction), y = simd_normalize(roof), s = c.radius / 2.0.squareRoot()
                // yAxis is normal × xAxis, so that the point is at +y.
                let frame = Frame(origin: c.start, normal: d, xAxis: simd_cross(y, d))
                let piece = try B.solid([[SIMD2(-s, s), SIMD2(s, s), SIMD2(0, 2 * s)]], on: frame, along: d, distance: c.length, id: feature.id)
                pieces = try pieces?.boolean(piece, SK_FUSE) ?? piece
            }
            guard let pieces else { throw KernelError(message: "the hole is missing") }
            tool = pieces; operation = .cut

        case .bridge:
            let (_, n) = try flat(), t = try mm(f.depth)
            guard body.faceOpening(name) > 0 else { throw KernelError(message: "a bridge layer goes on the ledge inside a counterbored hole: a flat ring with a smaller hole in it") }
            guard t >= 0.05, t <= 2 else { throw KernelError(message: "the bridge layer has to be between 0.05 and 2 mm thick") }
            tool = try KBody.extrude([body.faceOutline(name, opening: true)], direction: -n, distance: t, featureID: feature.id)
            operation = .join

        case .grip:
            let pitch = try mm(f.gap), deep = try mm(f.depth), edge = max(0, try mm(f.margin))
            guard deep >= 0.1 else { throw KernelError(message: "the grooves have to be at least 0.1 mm deep") }
            guard pitch >= 2 * deep + 0.2 else { throw KernelError(message: "the grooves run into each other: put them at least \(B.text(2 * deep + 0.2)) mm apart, or make them less deep") }
            // One groove, as seen from its end: 45° sides, and a little above the surface so that it comes out clean.
            func groove(_ at: (Double, Double) -> SIMD2<Double>) -> [SIMD2<Double>] { [at(-deep, 0), at(-deep, 0.5), at(deep, 0.5), at(deep, 0), at(0, -deep)] }
            if let c = try? body.faceCylinder(name) {
                guard !c.isHole else { throw KernelError(message: "grip grooves go on the outside of a round part, not in a hole") }
                let count = Int((2 * .pi * c.radius / pitch).rounded(.down)), d = simd_normalize(c.direction), long = c.length - 2 * edge
                guard count >= 3, count <= B.most else { throw KernelError(message: count < 3 ? "the part is too thin for grooves this far apart" : "that is \(count) grooves: put them further apart") }
                guard long >= 0.5 else { throw KernelError(message: "the smooth edges leave no room for the grooves") }
                // Flush with the end when nothing is left smooth.
                let x = abs(d.z) < 0.9 ? simd_normalize(simd_cross(SIMD3(0, 0, 1), d)) : simd_normalize(simd_cross(SIMD3(0, 1, 0), d))
                let grooves = (0..<count).map { k -> [SIMD2<Double>] in
                    let a = 2 * .pi * Double(k) / Double(count), out = SIMD2(cos(a), sin(a)), side = SIMD2(-sin(a), cos(a))
                    // The middle of a groove's mouth is on the circle; its sides start a hair under it, which the 0.5 mm above covers.
                    return groove { s, h in (c.radius + h) * out + s * side }
                }
                tool = try B.solid(grooves, on: Frame(origin: c.start + edge * d, normal: d, xAxis: x), along: d, distance: long, id: feature.id)
            } else {
                let (frame0, n) = try flat(), frame = frame0.upright, rim = try B.rim(of: name, on: body, in: frame)
                guard let lo = rim.map({ simd_min($0.a, $0.b) }).reduce(nil, { a, b in a.map { simd_min($0, b) } ?? b }),
                      let hi = rim.map({ simd_max($0.a, $0.b) }).reduce(nil, { a, b in a.map { simd_max($0, b) } ?? b }) else { throw KernelError(message: "the face is empty") }
                let wide = hi.x - lo.x - 2 * edge - 2 * deep, count = Int((max(wide, 0) / pitch).rounded(.down)) + 1
                guard wide > 0, hi.y - lo.y > 2 * edge else { throw KernelError(message: "the smooth edges leave no room for the grooves") }
                guard count <= B.most else { throw KernelError(message: "that is \(count) grooves: put them further apart") }
                let first = (lo.x + hi.x) / 2 - Double(count - 1) / 2 * pitch
                // Seen along the grooves: x across the face, y out of it.
                let end = Frame(origin: frame.point(0, lo.y), normal: -frame.yAxis, xAxis: frame.xAxis)
                let all = try B.solid((0..<count).map { k in groove { s, h in SIMD2(first + Double(k) * pitch + s, h) } }, on: end, along: frame.yAxis, distance: hi.y - lo.y, id: feature.id)
                let field = try KBody.extrude([body.faceOutline(name, offset: -edge)], direction: n, distance: 1, featureID: "\(feature.id).field")
                    .boolean(KBody.extrude([body.faceOutline(name, offset: -edge)], direction: -n, distance: deep + 1, featureID: "\(feature.id).under"), SK_FUSE)
                tool = try all.boolean(field, SK_COMMON)
            }
            operation = .cut

        case .honeycomb:
            let (frame0, n) = try flat(), frame = frame0.upright
            let across = try mm(f.size), wall = try mm(f.gap), edge = try mm(f.margin), deep = try mm(f.depth)
            guard across >= 1, wall >= 0.4, deep >= 0.1 else { throw KernelError(message: "the holes have to be at least 1 mm wide, with walls of at least 0.4 mm between them") }
            let rim = try B.rim(of: name, on: body, in: frame), corner = across / 3.0.squareRoot(), pitch = across + wall, row = pitch * 3.0.squareRoot() / 2
            guard let lo = rim.map({ simd_min($0.a, $0.b) }).reduce(nil, { a, b in a.map { simd_min($0, b) } ?? b }),
                  let hi = rim.map({ simd_max($0.a, $0.b) }).reduce(nil, { a, b in a.map { simd_max($0, b) } ?? b }) else { throw KernelError(message: "the face is empty") }
            let middle = (lo + hi) / 2, columns = Int((hi.x - lo.x) / pitch / 2) + 1, rows = Int((hi.y - lo.y) / row / 2) + 1
            guard (2 * columns + 1) * (2 * rows + 1) <= 4 * B.most else { throw KernelError(message: "that is too many holes: make them wider") }
            var holes: [[SIMD2<Double>]] = []
            for j in -rows...rows {
                for k in -columns...columns {
                    let c = middle + SIMD2((Double(k) + (j % 2 == 0 ? 0 : 0.5)) * pitch, Double(j) * row)
                    // Only whole holes: a half one at the edge would leave slivers.
                    guard B.inside(c, rim), rim.allSatisfy({ B.distance(c, $0) >= corner + edge - 1e-6 }) else { continue }
                    holes.append(B.hexagon(at: c, across: across))
                }
            }
            guard !holes.isEmpty else { throw KernelError(message: "no hole fits on this face: make the holes or the solid edge smaller") }
            guard holes.count <= B.most else { throw KernelError(message: "that is \(holes.count) holes: make them wider") }
            tool = try B.solid(holes, on: Frame(origin: frame.origin + 0.5 * n, normal: n, xAxis: frame.xAxis), along: -n, distance: deep + 0.51, id: feature.id)
            operation = .cut

        case .lattice:
            let (frame0, n) = try flat(), frame = frame0.upright
            let side = try mm(f.size), strut = try mm(f.gap), edge = try mm(f.margin), deep = try mm(f.depth)
            guard side >= 3, strut >= 0.4, deep >= 0.1 else { throw KernelError(message: "the triangles have to be at least 3 mm long, with struts of at least 0.4 mm between them") }
            let rim = try B.rim(of: name, on: body, in: frame)
            guard let lo = rim.map({ simd_min($0.a, $0.b) }).reduce(nil, { a, b in a.map { simd_min($0, b) } ?? b }),
                  let hi = rim.map({ simd_max($0.a, $0.b) }).reduce(nil, { a, b in a.map { simd_max($0, b) } ?? b }) else { throw KernelError(message: "the face is empty") }
            // The struts' middles make a net of triangles; each hole is one of them, smaller by half a strut all round.
            let pitch = side + strut * 3.0.squareRoot(), row = pitch * 3.0.squareRoot() / 2, corner = side / 3.0.squareRoot()
            let middle = (lo + hi) / 2, columns = Int((hi.x - lo.x) / pitch / 2) + 2, rows = Int((hi.y - lo.y) / row / 2) + 1
            guard (2 * columns + 1) * (2 * rows + 1) * 2 <= 4 * B.most else { throw KernelError(message: "that is too many triangles: make them longer") }
            func fits(_ t: [SIMD2<Double>]) -> Bool {
                let sides = t.indices.map { (a: t[$0], b: t[($0 + 1) % 3]) }
                return t.allSatisfy { p in B.inside(p, rim) && rim.allSatisfy { B.distance(p, $0) >= edge - 1e-6 } }
                    && rim.allSatisfy { r in !B.inside(r.a, sides) && sides.allSatisfy { B.distance(r.a, $0) >= edge - 1e-6 } }
            }
            var holes: [[SIMD2<Double>]] = []
            for j in -rows...rows {
                for k in -columns...columns {
                    let start = middle + SIMD2((Double(k) + (j % 2 == 0 ? 0 : 0.5)) * pitch, Double(j) * row)
                    // One with its point up, standing on this row, and one hanging from the next.
                    for (c, turn) in [(start + SIMD2(0, -row / 6), 0.5 * Double.pi), (start + SIMD2(pitch / 2, row / 6), -0.5 * Double.pi)] {
                        let t = (0..<3).map { c + corner * SIMD2(cos(turn + 2 * .pi * Double($0) / 3), sin(turn + 2 * .pi * Double($0) / 3)) }
                        if fits(t) { holes.append(t) }
                    }
                }
            }
            guard !holes.isEmpty else { throw KernelError(message: "no triangle fits on this face: make the triangles or the solid edge smaller") }
            guard holes.count <= B.most else { throw KernelError(message: "that is \(holes.count) triangles: make them longer") }
            tool = try B.solid(holes, on: Frame(origin: frame.origin + 0.5 * n, normal: n, xAxis: frame.xAxis), along: -n, distance: deep + 0.51, id: feature.id)
            operation = .cut

        case .livingHinge:
            let (frame, n) = try flat(), wide = try mm(f.size), web = try mm(f.depth), at = try place(of: f, on: body, r.parameters)
            guard wide >= 0.5, web >= 0.1 else { throw KernelError(message: "the strip has to be at least 0.5 mm wide and 0.1 mm thick") }
            guard let thick = thickness(of: body, under: name, at: frame.point(at.x, at.y)) else { throw KernelError(message: "there is no plate under this point to bend") }
            guard thick > web + 0.2 else { throw KernelError(message: "the plate is \(B.text(thick)) mm thick, and the strip has to be thinner than that") }
            let rim = try B.rim(of: name, on: body, in: frame), far = rim.map { max(simd_length($0.a), simd_length($0.b)) }.max() ?? 0
            let half = wide / 2, reach = 2 * far + simd_length(at) + 1
            let strip = [SIMD2(-half, -reach), SIMD2(half, -reach), SIMD2(half, reach), SIMD2(-half, reach)].map { at + (f.turned ? SIMD2($0.y, $0.x) : $0) }
            let slot = try B.solid([strip], on: Frame(origin: frame.origin, normal: n, xAxis: frame.xAxis), along: -n, distance: thick - web, id: feature.id)
            // Only as far as this face goes, not through what stands beside it.
            tool = try slot.boolean(KBody.extrude([body.faceOutline(name)], direction: -n, distance: thick, featureID: "\(feature.id).field"), SK_COMMON)
            operation = .cut

        case .ball, .socket:
            let (frame, n) = try flat(), uv = try place(of: f, on: body, r.parameters), at = frame.point(uv.x, uv.y), ball = try mm(f.size)
            guard ball >= 4 else { throw KernelError(message: "a ball under 4 mm breaks off: make it bigger") }
            func rod(_ d: Double, _ from: Double, _ to: Double, _ id: String) throws -> KBody {
                try KBody.primitive(.cylinder(diameter: d, height: to - from), on: Frame(origin: at + from * n, normal: n, xAxis: frame.xAxis), featureID: id)
            }
            func sphere(_ d: Double, at height: Double, _ id: String) throws -> KBody {
                let made = try KBody.primitive(.sphere(diameter: d), on: Frame(origin: at, normal: n, xAxis: frame.xAxis), featureID: id)
                guard let b = made.bounds else { return made }
                return try made.translated(at + height * n - (b.min + b.max) / 2)
            }
            let made: KBody, foot: Double
            if f.style == .ball {
                let neck = try mm(f.depth)
                guard neck >= 0 else { throw KernelError(message: "the neck can't be shorter than nothing") }
                // The neck is 0.6 of the ball, and meets it where the ball is that wide.
                foot = 0.6 * ball
                let middle = neck + 0.4 * ball
                made = try rod(foot, -B.sunk, middle, feature.id).boolean(sphere(ball, at: middle, "\(feature.id).ball"), SK_FUSE)
            } else {
                let gap = try mm(f.gap), wall = try mm(f.depth)
                guard gap >= 0, wall >= 0.8 else { throw KernelError(message: "the socket's wall has to be at least 0.8 mm thick") }
                let hollow = ball / 2 + gap, middle = wall + hollow, top = middle + 0.4 * ball / 2
                foot = 2 * (hollow + wall)
                var cup = try rod(foot, -B.sunk, top, feature.id).boolean(sphere(2 * hollow, at: middle, "\(feature.id).hollow"), SK_CUT)
                // Two slots across, so that the four fingers give way when the ball is pushed in.
                let slot = max(1, ball / 8), from = middle - ball / 4
                let level = Frame(origin: at + from * n, normal: n, xAxis: frame.xAxis)
                for (w, l) in [(slot, foot + 2), (foot + 2, slot)] {
                    cup = try cup.boolean(KBody.primitive(.box(width: w, length: l, height: top - from + 1), on: level, featureID: "\(feature.id).slot"), SK_CUT)
                }
                made = cup
            }
            let base = try rod(foot, -B.sunk, 0, "\(feature.id).foot")
            guard try body.boolean(base, SK_COMMON).volume > 0.98 * base.volume else {
                throw KernelError(message: "it would hang over the edge or over a hole. Put it at least \(B.text(foot / 2)) mm from the edge, on solid plastic")
            }
            tool = made; operation = .join

        case .nutPocket:
            let pocket = try nutPocket(f, body, r.parameters), across = try mm(f.size), height = try mm(f.gap)
            guard across / 2 > pocket.radius + 0.1 else { throw KernelError(message: "the pocket is no wider than the hole, so the nut would fall through") }
            let x = abs(pocket.up.z) < 0.9 ? simd_normalize(simd_cross(SIMD3(0, 0, 1), pocket.up)) : simd_normalize(simd_cross(SIMD3(0, 1, 0), pocket.up))
            tool = try B.solid([B.hexagon(at: .zero, across: across)], on: Frame(origin: pocket.roof - height * pocket.up, normal: pocket.up, xAxis: x), along: pocket.up, distance: height, id: feature.id)
            guard try body.boolean(tool, SK_COMMON).volume > 0.98 * (tool.volume - .pi * pocket.radius * pocket.radius * height) else {
                throw KernelError(message: "the pocket would come out at the side of the part: there has to be plastic all round the nut")
            }
            operation = .cut

        default:  // the mounts
            let frame = try flat().frame, sizes = r.parameters, uv = try place(of: f, on: body, sizes)
            (tool, operation) = try PrintMountBuilder(f, on: body, frame: frame, at: frame.point(uv.x, uv.y), id: feature.id) { try sizes.value(of: f[$0], kind: .length) }.make()
        }
        r.featureInputs[feature.id] = [f.face.body: body]
        try combine(tool, operation, target: f.face.body, feature, &r)
    }
}
