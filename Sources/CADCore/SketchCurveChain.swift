// A run of smooth Bézier curves drawn point by point (the Curve tool): the chain being built and
// the layout of its handles.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The curves drawn so far by one run of the Curve tool, and the points they pass through.
public struct CurveChain: Sendable, Equatable {
    public struct Segment: Sendable, Equatable {
        public var curve: EntityID
        public var control1: EntityID
        public var control2: EntityID
        public init(curve: EntityID, control1: EntityID, control2: EntityID) {
            self.curve = curve; self.control1 = control1; self.control2 = control2
        }
    }

    /// The points the curve passes through, in order.
    public var anchors: [EntityID]
    /// `segments[i]` runs from `anchors[i]` to the next anchor (the first one again when closed).
    public var segments: [Segment] = []
    /// A handle the user pulled out at an anchor (forward; the way back mirrors it). Anchors without
    /// one are smoothed automatically.
    public var pulled: [EntityID: SIMD2<Double>] = [:]
    /// The last curve came back to the first point.
    public var closed = false

    public init(anchors: [EntityID]) { self.anchors = anchors }

    /// The handle points and curves: what snapping should leave alone while the chain grows.
    public var owned: Set<EntityID> {
        Set(segments.flatMap { [$0.curve, $0.control1, $0.control2] })
    }
}

extension Sketch {
    /// Whether everything the chain refers to is still in the sketch (it isn't after an undo).
    public func contains(_ chain: CurveChain) -> Bool {
        chain.anchors.allSatisfy { point($0) != nil }
            && chain.segments.allSatisfy { point($0.control1) != nil && point($0.control2) != nil && curve($0.curve) != nil }
    }

    /// Puts every handle of the chain where its smooth shape wants it.
    public mutating func layOutHandles(of chain: CurveChain) {
        let positions = chain.anchors.compactMap { position($0) }
        guard positions.count == chain.anchors.count else { return }
        let handles = Bezier.smoothHandles(through: positions, pulled: chain.anchors.map { chain.pulled[$0] },
                                           closed: chain.closed)
        for (segment, h) in zip(chain.segments, handles) {
            place(segment.control1, h.0)
            place(segment.control2, h.1)
        }
    }

    /// The smooth curves whose points are all pinned by sizes of their own ("p.p1.x", "p.p1.y", … for the curves "p.1", "p.2", …:
    /// a spline written with parameters). When the sizes move the points, the handles go along. A curve with a handle that was moved
    /// by hand, or that something else holds, is left alone.
    func pinnedChains() -> [CurveChain] {
        let sizes = Set(dimensions.map(\.id))
        let held = Set(constraints.flatMap { Sketch.references($0.kind) } + dimensions.flatMap { Sketch.references($0.kind) })
        var out: [CurveChain] = []
        for first in curves where first.id.hasSuffix(".1") {
            let name = first.id.dropLast(2)
            guard sizes.contains("\(name).p1.x"), case .bezier(let start, _, _, _) = first.geometry else { continue }
            var chain = CurveChain(anchors: [start])
            while !chain.closed, let c = curve("\(name).\(chain.segments.count + 1)"), case .bezier(let a, let c1, let c2, let b) = c.geometry,
                  a == chain.anchors.last {
                chain.segments.append(.init(curve: c.id, control1: c1, control2: c2))
                if b == start { chain.closed = true } else { chain.anchors.append(b) }
            }
            let controls = chain.segments.flatMap { [$0.control1, $0.control2] }
            guard (1...chain.anchors.count).allSatisfy({ sizes.contains("\(name).p\($0).x") && sizes.contains("\(name).p\($0).y") }),
                  held.isDisjoint(with: controls) else { continue }
            var smooth = self
            smooth.layOutHandles(of: chain)
            let asDrawn = controls.allSatisfy { id in
                guard let a = position(id), let b = smooth.position(id) else { return false }
                return vlen(a - b) < 1e-6
            }
            if asDrawn { out.append(chain) }
        }
        return out
    }

    private mutating func place(_ id: EntityID, _ p: SIMD2<Double>) {
        guard let i = points.firstIndex(where: { $0.id == id }) else { return }
        points[i].x = p.x
        points[i].y = p.y
    }

    /// Adds the next curve of a chain, from its last anchor to `end` (a snap: an existing point, a spot
    /// on a curve, or free), and lays out the handles again. Coming back to the first anchor of a chain
    /// of at least three closes it smoothly. `pulled` is the handle dragged out at `end`. Returns the
    /// chain, and whether it goes on (false once it has met existing geometry or closed).
    public mutating func extendCurve(_ chain: CurveChain, to end: SketchSnap, pulled: SIMD2<Double>?) -> (chain: CurveChain, continues: Bool) {
        var chain = chain
        guard let last = chain.anchors.last else { return (chain, false) }
        let closing = chain.anchors.count >= 3 && end.point == chain.anchors.first
        let b = resolve(end)
        let c1 = addPoint(0, 0), c2 = addPoint(0, 0)
        let curve = addBezier(start: last, control1: c1, control2: c2, end: b)
        chain.segments.append(.init(curve: curve, control1: c1, control2: c2))
        let meets = end.point != nil || end.curve != nil || end.model != nil
        if closing {
            chain.closed = true
        } else {
            chain.anchors.append(b)
            if !meets, let pulled { chain.pulled[b] = pulled }
        }
        layOutHandles(of: chain)
        return (chain, !closing && !meets)
    }
}
