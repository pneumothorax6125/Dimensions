// The gap at a spot that has to fit (Print ▸ Test Piece): which body goes with the clicked face, how much room there is on each side,
// and which parameter of the design, if any, is that room.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import simd

/// What fits at a clicked face.
public struct FitGap: Sendable, Equatable {
    /// Whether the clicked face is on the part that goes in, or on the one it goes into.
    public enum Side: Sendable { case opening, insert, unknown }

    /// The body on the other side, and its face there.
    public var other: FeatureID
    public var otherFace: String
    /// The gap on each side, mm (less than nothing where the two overlap); nil when it can't be told.
    public var each: Double?
    public var side = Side.unknown
    public var isRound = false
    /// For a fit between flat sides: the faces across from the clicked one.
    public var across: (own: String, other: String)?
    /// The two only lie against each other there: nothing slides.
    public var onlyRests = false

    public static func == (a: FitGap, b: FitGap) -> Bool {
        a.other == b.other && a.otherFace == b.otherFace && a.each == b.each && a.side == b.side && a.isRound == b.isRound
            && a.across?.own == b.across?.own && a.across?.other == b.across?.other && a.onlyRests == b.onlyRests
    }
}

public enum FitFinder {
    /// Parts further apart than this (mm, on one side) don't fit into each other; and how far two may overlap that are pressed together.
    static let reach = 1.5, overlap = 0.5

    struct Flat {
        var name: String
        var normal: SIMD3<Double>
        var point: SIMD3<Double>
        func along(_ n: SIMD3<Double>, from p: SIMD3<Double>) -> Double { simd_dot(point - p, n) }
    }

    static func flats(of body: KBody) -> [Flat] {
        body.faceNames.compactMap { name in
            guard let m = try? body.measure(.face(name)), m.geometry == .plane, let n = m.direction else { return nil }
            return Flat(name: name, normal: simd_normalize(n), point: m.centroid)
        }
    }

    /// Whether two level faces `d` apart lie over each other, at least in part.
    private static func faceEachOther(_ a: KBody, _ fa: String, _ b: KBody, _ fb: String, _ d: Double) -> Bool {
        guard let found = try? a.distance(.face(fa), to: b, .face(fb)) else { return false }
        return abs(found.distance - abs(d)) < 1e-3
    }

    /// How much of the way round a round face goes, 0 to 1.
    static func share(_ body: KBody, _ face: String, _ c: KCylinder) -> Double {
        guard c.radius > 0, c.length > 0, let area = try? body.measure(.face(face)).size else { return 0 }
        return area / (2 * .pi * c.radius * c.length)
    }

    /// What goes with `face` of `body`. `others`: the bodies it can be. Nil when nothing is near.
    public static func gap(at face: String, of body: KBody, others: [(id: FeatureID, body: KBody)]) -> FitGap? {
        guard let m = try? body.measure(.face(face)) else { return nil }
        let near = others.filter { o in
            guard let b = PrintLayout.tightBounds(o.body) else { return false }
            return (0..<3).allSatisfy { b.min[$0] <= m.bounds.max[$0] + reach && b.max[$0] >= m.bounds.min[$0] - reach }
        }
        guard !near.isEmpty else { return nil }
        if m.geometry == .cylinder, let found = round(face, of: body, near) { return found }
        if m.geometry == .plane, let n = m.direction, let found = flat(Flat(name: face, normal: simd_normalize(n), point: m.centroid), of: body, near) {
            return found
        }
        return nearest(face, of: body, near)
    }

    /// A shaft in a hole. The gap is half of what the one is wider, wherever the shaft was drawn in the hole.
    private static func round(_ face: String, of body: KBody, _ others: [(id: FeatureID, body: KBody)]) -> FitGap? {
        guard let c = try? body.faceCylinder(face) else { return nil }
        let whole = share(body, face, c) > 0.55
        var best: FitGap?
        for o in others {
            for name in o.body.faceNames {
                guard let m = try? o.body.measure(.face(name)), m.geometry == .cylinder, let d = try? o.body.faceCylinder(name),
                      d.isHole != c.isHole, abs(simd_dot(d.direction, c.direction)) > 0.99999 else { continue }
                let room = c.isHole ? c.radius - d.radius : d.radius - c.radius
                guard room > -overlap, room < reach, abs(room) < abs(best?.each ?? .infinity) else { continue }
                let between = d.start - c.start, along = simd_dot(between, c.direction)
                let apart = simd_length(between - along * c.direction)
                // Round corners of a pocket and what goes in need not share their middle: then the radii say nothing.
                guard apart < (whole && share(o.body, name, d) > 0.55 ? max(room, 0) + 0.5 : 0.01) else { continue }
                let end = along + simd_dot(d.direction, c.direction) * d.length
                guard min(max(along, end), c.length) - max(min(along, end), 0) > 0.05 else { continue }  // one beside the other
                best = FitGap(other: o.id, otherFace: name, each: room, side: c.isHole ? .opening : .insert, isRound: true)
            }
        }
        return best
    }

    /// A flat side against a flat side. With another pair across from it, as a block in a pocket has, the gap is half of both together:
    /// the block may have been drawn against one side.
    private static func flat(_ own: Flat, of body: KBody, _ others: [(id: FeatureID, body: KBody)]) -> FitGap? {
        func fits(_ g: Double) -> Bool { g > -overlap && g < reach }
        var best: (gap: Double, id: FeatureID, body: KBody, flats: [Flat], face: Flat)?
        for o in others {
            let all = flats(of: o.body)
            for f in all where simd_dot(f.normal, own.normal) < -0.99999 {
                let g = f.along(own.normal, from: own.point)
                guard fits(g), abs(g) < abs(best?.gap ?? .infinity), faceEachOther(body, own.name, o.body, f.name, g) else { continue }
                best = (g, o.id, o.body, all, f)
            }
        }
        guard let best else { return nil }
        var out = FitGap(other: best.id, otherFace: best.face.name, each: best.gap)
        var nearest = Double.infinity
        for a in flats(of: body) where simd_dot(a.normal, own.normal) < -0.99999 {
            let there = a.along(own.normal, from: own.point)
            guard abs(there) > 0.4, abs(there) < nearest else { continue }
            for b in best.flats where simd_dot(b.normal, own.normal) > 0.99999 {
                let g = there - b.along(own.normal, from: own.point)
                guard fits(g), faceEachOther(body, a.name, best.body, b.name, g) else { continue }
                nearest = abs(there)
                out.across = (a.name, b.name)
                out.each = (best.gap + g) / 2
                out.side = there > 0 ? .opening : .insert
            }
        }
        out.onlyRests = out.across == nil && abs(best.gap) < 0.005
        return out
    }

    /// Any other shape: the body that comes nearest, and how near. Where they touch the gap can't be told.
    private static func nearest(_ face: String, of body: KBody, _ others: [(id: FeatureID, body: KBody)]) -> FitGap? {
        var best: FitGap?
        for o in others {
            for name in o.body.faceNames {
                guard let d = try? body.distance(.face(face), to: o.body, .face(name)).distance, d < reach, d < best?.each ?? .infinity else { continue }
                best = FitGap(other: o.id, otherFace: name, each: d)
            }
        }
        if let d = best?.each, d < 0.005 { best?.each = nil }
        return best
    }

    // MARK: which parameter it is

    /// What can be done about a gap in the design.
    public enum Remedy: Sendable, Equatable {
        /// One parameter is the gap, or twice the gap: its new value, and the other bodies that change with it.
        case parameter(name: String, from: Double, to: Double, alsoChanges: [FeatureID])
        /// No parameter is it.
        case unclear
        /// These all move it.
        case several([String])
        /// This one is it, but is worked out from others.
        case worked(String)
    }

    /// Finds the parameter that is the gap at `face`. It has to have the gap's size now, or twice that (the room on both sides
    /// together), and the gap has to come out as wanted when it is given its new value, with every step still building. Anything short of
    /// that is not changed: a pocket's width moves its wall too, but is not the gap.
    public static func remedy(in doc: CADDocument, face: FaceRef, gap now: FitGap, to target: Double, skipping references: Set<FeatureID> = []) -> Remedy {
        guard let each = now.each else { return .unclear }
        let base = Regenerator.regenerate(doc)
        var found: [(name: String, from: Double, to: Double, typed: Bool, after: RegenResult)] = []
        for p in doc.parameters where p.unit == .length {
            guard let value = base.parameters.values[p.name]?.value else { continue }
            for times in [1.0, 2.0] where abs(value - times * each) < 5e-4 {
                let to = (target * times * 10000).rounded() / 10000
                var changed = doc
                changed.setParameterExpression(p.name, formatDimension(to, kind: .length), values: base.parameters)
                let after = Regenerator.regenerate(changed)
                guard Set(after.errors.keys).isSubset(of: base.errors.keys), let body = after.body(face.body), let other = after.body(now.other),
                      let new = gap(at: face.face, of: body, others: [(now.other, other)])?.each, abs(new - target) < 1e-3 else { continue }
                let typed = (try? Expressions.value(of: p.expression, kind: .length) { _ in throw ExpressionError("a formula") }) != nil
                found.append((p.name, value, to, typed, after))
                break
            }
        }
        guard let first = found.first else { return .unclear }
        guard found.count == 1 else { return .several(found.map(\.name)) }
        guard first.typed else { return .worked(first.name) }
        let also = base.bodies.filter { b in
            guard b.id != face.body, b.id != now.other, !references.contains(b.id), let a = first.after.body(b.id) else { return false }
            guard let x = PrintLayout.tightBounds(b.body), let y = PrintLayout.tightBounds(a) else { return true }
            return abs(b.body.volume - a.volume) > 1e-4 || simd_distance(x.min, y.min) > 1e-4 || simd_distance(x.max, y.max) > 1e-4
        }
        return .parameter(name: first.name, from: first.from, to: first.to, alsoChanges: also.map(\.id))
    }
}
