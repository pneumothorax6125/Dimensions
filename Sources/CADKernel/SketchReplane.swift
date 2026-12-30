// Putting a sketch on another flat face or plane: the drawing keeps its sizes and constraints, and the steps made from it follow.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import simd

public enum SketchReplane {
    /// A sketch as it was last built, for one that can't be built any more.
    public struct Drawn: Sendable {
        public var plane: PlaneRef
        public var built: SketchResult
        public init(plane: PlaneRef, built: SketchResult) { self.plane = plane; self.built = built }
    }

    /// Why a sketch can't go there.
    public enum Refusal: Error, Equatable, Sendable {
        case notFlat
        /// Made from the sketch itself, by this step.
        case madeFromSketch(FeatureID)
        /// Made by this step, which comes after the sketch.
        case later(FeatureID)
        /// The face isn't there yet where the sketch is in the timeline.
        case notThereYet
        case missing
    }

    public struct Moved: Sendable {
        public var document: CADDocument
        /// The edges it had brought in that can't follow any more: they are plain lines now.
        public var lost: [SketchProjection]
    }

    /// The part with the sketch on `target`. `drawn` is used when the sketch can't be built as it is; `cache` must be the caller's own,
    /// as it is left holding the part up to the sketch.
    ///
    /// Where the drawing lands: straight above or below its old place when the new face looks the same way and is there; with its
    /// numbers unchanged from one origin plane to another; else in the middle of the face, or of the part on a plane. It always lies
    /// upright as seen from outside.
    public static func move(_ id: FeatureID, to target: PlaneRef, in doc: CADDocument, drawn: Drawn? = nil,
                            cache: RegenCache? = nil) throws -> Moved {
        guard let i = doc.index(of: id), case .sketch(let old) = doc.features[i].kind else { throw Refusal.missing }
        try checkOrder(of: target, for: id, at: i, in: doc)
        // The part as it is when the sketch is made.
        var before = doc
        before.rollback = i + 1
        let r = Regenerator.regenerate(before, cache: cache)
        try checkFace(target, for: id, at: i, in: doc, r)

        var sf = SketchFeature(plane: target, sketch: old.sketch)
        let plane: Frame
        do { plane = try Regenerator.sketchFrame(sf, r) } catch { throw target.onFace == nil ? Refusal.missing : Refusal.notFlat }
        let known = r.sketches[id] ?? (drawn?.plane == old.plane ? drawn?.built : nil)
        if target == old.plane, r.sketches[id] != nil { return Moved(document: doc, lost: []) }  // it is there already
        if let known { adopt(known.solved, in: &sf.sketch) }

        func uv(_ p: SIMD3<Double>) -> SIMD2<Double> { SIMD2(simd_dot(p - plane.origin, plane.xAxis), simd_dot(p - plane.origin, plane.yAxis)) }
        var plain = sf
        plain.sketch.projections = []  // their lines and fixed points stay
        let middle = middle(of: known ?? (try? Regenerator.sketch(plain, r)), else: plain.sketch)
        var stays = false
        if let was = known?.frame, abs(simd_dot(was.normal, plane.normal)) > 0.9999, lands(was.point(middle.x, middle.y), on: target, plane, r) {
            stays = simd_dot(was.normal, plane.normal) > 0 && simd_dot(was.xAxis, plane.xAxis) > 0.9999
            sf.zeroPoint = stays ? uv(was.origin) : uv(was.point(middle.x, middle.y)) - middle
        } else if old.plane.onFace == nil, target.onFace == nil, r.bodies.isEmpty || !(old.plane.isFaceOrPlane || target.isFaceOrPlane) {
            sf.zeroPoint = old.zeroPoint
        } else {
            let place: SIMD3<Double>
            if let face = target.onFace, let body = r.body(face.body) {
                place = (try? body.faceOutlineCenter(face.face)) ?? plane.origin
            } else {
                place = middleOfBodies(r) ?? plane.origin
            }
            sf.zeroPoint = uv(place) - middle
        }
        if let zero = sf.zeroPoint, simd_length(zero) < 1e-9 { sf.zeroPoint = nil }

        // Edges it had brought in: followed while the drawing is where it was over them, plain lines otherwise.
        var lost = sf.sketch.projections
        if stays, !lost.isEmpty {
            let stale = Regenerator.staleProjections(sf.sketch, frame: try Regenerator.sketchFrame(sf, r), r)
            lost.removeAll { !stale.contains($0.id) }
        }
        let gone = Set(lost.map(\.id))
        sf.sketch.projections.removeAll { gone.contains($0.id) }

        var out = doc
        out.features[i].kind = .sketch(sf)
        for k in out.features.indices where k > i {
            follow(&out.features[k], id, from: old.plane, to: target, plane, at: i, in: doc, r)
        }
        return Moved(document: out, lost: lost)
    }

    // MARK: what can be picked

    private static func checkOrder(of target: PlaneRef, for id: FeatureID, at i: Int, in doc: CADDocument) throws {
        let maker: FeatureID
        switch target {
        case .xy, .xz, .yz: return
        case .face(let face): maker = face.body
        case .plane(let plane): maker = plane
        }
        guard let j = doc.index(of: maker) else { throw Refusal.missing }
        if j > i { throw refusal(maker, for: id, in: doc) }
    }

    /// Whether the face is there already where the sketch is made, and flat.
    private static func checkFace(_ target: PlaneRef, for id: FeatureID, at i: Int, in doc: CADDocument, _ r: RegenResult) throws {
        guard let face = target.onFace else { return }
        guard let body = r.body(face.body), body.faceNames.contains(face.face) else {
            // A face has the name of the step that made it in front.
            if let maker = doc.features.dropFirst(i + 1).first(where: { face.face.hasPrefix("\($0.id).") }) { throw refusal(maker.id, for: id, in: doc) }
            throw Refusal.notThereYet
        }
        guard (try? body.faceFrame(face.face)) != nil else { throw Refusal.notFlat }
    }

    private static func refusal(_ maker: FeatureID, for id: FeatureID, in doc: CADDocument) -> Refusal {
        var from: Set<FeatureID> = [id]  // what is made from the sketch; a step comes after what it is made from
        for f in doc.features where !f.references.isDisjoint(with: from) { from.insert(f.id) }
        return from.contains(maker) ? .madeFromSketch(maker) : .later(maker)
    }

    // MARK: where the drawing lands

    /// Puts the points and circles where they were last built: the stored ones can be from before a parameter changed.
    private static func adopt(_ solved: Sketch, in sketch: inout Sketch) {
        let points = Dictionary(solved.points.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for k in sketch.points.indices {
            if let p = points[sketch.points[k].id] { sketch.points[k].x = p.x; sketch.points[k].y = p.y }
        }
        for k in sketch.curves.indices {
            if case .circle(let c, _) = sketch.curves[k].geometry, case .circle(_, let radius)? = solved.curve(sketch.curves[k].id)?.geometry {
                sketch.curves[k].geometry = .circle(center: c, radius: radius)
            }
        }
    }

    /// The middle of what is drawn, in the sketch's own x and y: its areas and curves, without construction lines while there are others.
    private static func middle(of built: SketchResult?, else sketch: Sketch) -> SIMD2<Double> {
        var low = SIMD2(repeating: Double.infinity), high = -low
        func add(_ p: SIMD2<Double>) { low = simd_min(low, p); high = simd_max(high, p) }
        if let built {
            let f = built.frame
            for mesh in built.regionMeshes {
                for k in stride(from: 0, to: mesh.positions.count - 2, by: 3) {
                    let p = SIMD3(Double(mesh.positions[k]), Double(mesh.positions[k + 1]), Double(mesh.positions[k + 2])) - f.origin
                    add(SIMD2(simd_dot(p, f.xAxis), simd_dot(p, f.yAxis)))
                }
            }
        }
        let drawing = built?.solved ?? sketch
        let real = drawing.curves.filter { !$0.construction }
        for c in real.isEmpty ? drawing.curves : real {
            if case .circle(let m, let radius) = c.geometry, let p = drawing.point(m)?.position {
                add(p - SIMD2(radius, radius)); add(p + SIMD2(radius, radius))
            } else {
                for end in ends(of: c) { if let p = drawing.point(end)?.position { add(p) } }
            }
        }
        if low.x > high.x { for p in drawing.points where p.id != "origin" { add(p.position) } }
        return low.x > high.x ? .zero : (low + high) / 2
    }

    /// The points a curve goes through.
    private static func ends(of curve: SketchCurve) -> [EntityID] {
        switch curve.geometry {
        case .line(let a, let b), .arc(_, let a, let b), .bezier(let a, _, _, let b): [a, b]
        case .circle(let c, _), .ellipse(let c, _, _): [c]
        }
    }

    /// Whether a place, carried straight onto the plane, is over the face. A plane goes on for ever.
    private static func lands(_ p: SIMD3<Double>, on target: PlaneRef, _ plane: Frame, _ r: RegenResult) -> Bool {
        guard let face = target.onFace else { return true }
        guard let box = try? r.body(face.body)?.measure(.face(face.face)).bounds else { return false }
        let q = p - simd_dot(p - plane.origin, plane.normal) * plane.normal
        return (0..<3).allSatisfy { q[$0] > box.min[$0] - 1e-4 && q[$0] < box.max[$0] + 1e-4 }
    }

    private static func middleOfBodies(_ r: RegenResult) -> SIMD3<Double>? {
        let boxes = r.bodies.compactMap(\.body.bounds)
        guard let first = boxes.first else { return nil }
        let all = boxes.dropFirst().reduce(first) { (simd_min($0.min, $1.min), simd_max($0.max, $1.max)) }
        return (all.min + all.max) / 2
    }

    // MARK: the steps made from it

    /// A step made from the sketch works on the body the sketch is on now, and a cut still goes into it.
    private static func follow(_ step: inout Feature, _ id: FeatureID, from old: PlaneRef, to target: PlaneRef, _ plane: Frame, at i: Int,
                               in doc: CADDocument, _ r: RegenResult) {
        func gone(_ body: FeatureID) -> Bool { r.body(body) == nil && (doc.index(of: body) ?? -1) < i }
        func turn(_ operation: BodyOperation, _ one: inout FeatureID?, _ several: inout [FeatureID]?) {
            guard operation != .newBody else { return }
            let now = target.onFace?.body, was = old.onFace?.body
            if let bodies = several {
                var kept: [FeatureID] = []
                for b in bodies.compactMap({ now != nil && (gone($0) || $0 == was) ? now : gone($0) ? nil : $0 }) where !kept.contains(b) { kept.append(b) }
                several = kept.isEmpty ? nil : kept
            } else if let now {
                if one != nil || operation != .cut { one = now }  // a cut without a body of its own goes through all it meets
            } else if let body = one, gone(body) {
                one = nil
            }
        }
        /// Into the face, or towards the part from a plane it would miss it from; a join stands on a face.
        func way(_ operation: BodyOperation, _ flipped: Bool, _ one: FeatureID?, _ several: [FeatureID]?) -> Bool {
            let takes = operation == .cut || operation == .intersect
            if target.onFace != nil { return old.onFace == nil ? takes : flipped }
            guard takes else { return flipped }
            let bodies = several ?? one.map { [$0] } ?? r.bodies.map(\.id)
            func reach(_ way: SIMD3<Double>) -> Double {
                var far = -Double.infinity
                for box in bodies.compactMap({ r.body($0)?.bounds }) {
                    for c in 0..<8 {
                        let corner = SIMD3(c & 1 == 0 ? box.min.x : box.max.x, c & 2 == 0 ? box.min.y : box.max.y, c & 4 == 0 ? box.min.z : box.max.z)
                        far = max(far, simd_dot(corner - plane.origin, way))
                    }
                }
                return far
            }
            let ahead = flipped ? -plane.normal : plane.normal
            return reach(ahead) < 1e-4 && reach(-ahead) > 1e-4 ? !flipped : flipped
        }
        switch step.kind {
        case .extrude(var e) where e.sketch == id && e.face == nil:
            turn(e.operation, &e.target, &e.targets)
            switch e.extent {
            case .toFace, .twoSides: break  // these say themselves where they end
            default: e.flipped = way(e.operation, e.flipped, e.target, e.targets)
            }
            step.kind = .extrude(e)
        case .twistSweep(var t) where t.sketch == id:
            turn(t.operation, &t.target, &t.targets)
            t.flipped = way(t.operation, t.flipped, t.target, t.targets)
            step.kind = .twistSweep(t)
        case .revolve(var v) where v.sketch == id:
            var several: [FeatureID]?
            turn(v.operation, &v.target, &several)
            step.kind = .revolve(v)
        case .sweep(var s) where s.sketch == id:
            turn(s.operation, &s.target, &s.targets)
            step.kind = .sweep(s)
        default: break
        }
    }
}

extension PlaneRef {
    /// The face this is, if it is one.
    var onFace: FaceRef? { if case .face(let face) = self { face } else { nil } }
}
