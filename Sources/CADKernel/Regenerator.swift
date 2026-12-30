// Replays a document's timeline through the kernel. This is what makes Dimensions parametric:
// change any parameter or feature, call regenerate, and every downstream feature is rebuilt.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CKernel
import Foundation
import simd

public struct SketchResult: Sendable {
    public var frame: Frame
    /// The sketch after solving (point positions satisfy constraints and dimensions).
    public var solved: Sketch
    public var solve: SolveResult
    public var regions: [KSketch.Region]
    /// Triangulated regions (same order as `regions`) for display and profile picking.
    public var regionMeshes: [Mesh]
    let kernelSketch: KSketch
}

extension SketchResult {
    /// The text a region is made of: every curve round it (and in it) is a contour of that one text, whose tags are
    /// "<text id>#<contour>" (see Regenerator.sketchResult). Nil for a region that has other curves too.
    public func text(ofRegion index: Int) -> SketchText? {
        guard regions.indices.contains(index) else { return nil }
        var owner: Substring?
        for tag in regions[index].tags.split(separator: ",") {
            guard let hash = tag.firstIndex(of: "#") else { return nil }
            let id = tag[..<hash]
            if let owner, owner != id { return nil }
            owner = id
        }
        guard let owner else { return nil }
        return solved.texts.first { $0.id == owner }
    }

    /// The regions of a text that are its letters, as indexes into `regions`: the ink, without the counters (the
    /// inside of an O or a B is a region of its own, which a letter must not fill). A region is ink when an odd
    /// number of the text's contours enclose it.
    public func letterRegions(of text: SketchText, parameters: ParameterValues) -> [Int] {
        let contours = text.contours(in: solved, parameters: parameters).map { contour in
            contour.flatMap { TextOutline.flatten($0) }
        }
        func enclosing(_ p: SIMD2<Double>) -> Int {
            contours.filter { polygon in
                var inside = false
                var j = polygon.count - 1
                for i in polygon.indices {
                    let a = polygon[i], b = polygon[j]
                    if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
                    j = i
                }
                return inside
            }.count
        }
        return regions.indices.filter { text.id == self.text(ofRegion: $0)?.id && enclosing(regions[$0].sample) % 2 == 1 }
    }

    /// World-space box around the sketch's profiles (or its points, when it has none).
    public var bounds: (min: SIMD3<Double>, max: SIMD3<Double>)? {
        var points: [SIMD3<Double>] = regionMeshes.flatMap { m in
            stride(from: 0, to: m.positions.count, by: 3).map {
                SIMD3(Double(m.positions[$0]), Double(m.positions[$0 + 1]), Double(m.positions[$0 + 2]))
            }
        }
        if points.isEmpty { points = solved.points.filter { $0.id != "origin" }.map { frame.point($0.x, $0.y) } }
        guard let first = points.first else { return nil }
        return points.dropFirst().reduce((first, first)) { (simd_min($0.0, $1), simd_max($0.1, $1)) }
    }
}

public struct BodyResult: Sendable, Identifiable {
    /// Id of the feature that created the body (stable across regenerations).
    public var id: FeatureID
    public var name: String
    public var body: KBody

    public init(id: FeatureID, name: String, body: KBody) { self.id = id; self.name = name; self.body = body }
}

/// Where a reference image lies: its middle and axes (x along the picture's top edge, y up it, both
/// already turned by the feature's angle) and its size, in mm.
public struct ImagePlacement: Sendable, Equatable {
    public var frame: Frame
    public var width: Double
    public var height: Double

    /// The corners in world space: top left, top right, bottom right, bottom left, as the picture reads.
    public var corners: [SIMD3<Double>] {
        let x = frame.xAxis * (width / 2), y = frame.yAxis * (height / 2)
        return [frame.origin - x + y, frame.origin + x + y, frame.origin + x - y, frame.origin - x - y]
    }
}

/// A tool solid a feature combined into the model, as it went in.
public struct ToolRecord: Sendable {
    public var tool: KBody
    public var operation: BodyOperation
    /// The bodies it was asked to work on; nil = automatic (a cut goes through every body it reaches).
    public var targets: [FeatureID]?
}

public struct RegenResult: Sendable {
    public var parameters: ParameterValues = ParameterValues()
    public var sketches: [FeatureID: SketchResult] = [:]
    /// Bodies in creation order.
    public var bodies: [BodyResult] = []
    /// Per-feature errors; a failed feature is skipped and later features keep going.
    public var errors: [FeatureID: String] = [:]
    /// Cuts and holes that built but took nothing away: they reach no body. Not errors, so a part with one opens and rebuilds as before.
    public internal(set) var idleCuts: Set<FeatureID> = []
    /// The cuts that did take something away. A step can cut several times (each face it pulls, each copy of a pattern).
    var workingCuts: Set<FeatureID> = []
    /// For fillets/chamfers: the bodies as they were just before the feature (keyed by body id),
    /// so drag handles can sit on edges that the feature itself rounds away.
    public var edgeFeatureInputs: [FeatureID: [FeatureID: KBody]] = [:]
    /// For face extrudes and holes: the body as it was before, so the handle can sit on the original
    /// face (and a hole finds that face's centre); for moves, rotates and patterns: the bodies they take.
    public var featureInputs: [FeatureID: [FeatureID: KBody]] = [:]
    /// For moves: the sketches as they were before, so the handle can sit where they were.
    public var sketchInputs: [FeatureID: [FeatureID: SketchResult]] = [:]
    /// Names given to bodies (the rest are "Body1", "Body2"…).
    public var bodyNames: [FeatureID: String] = [:]
    /// Construction planes, by the id of their Plane feature.
    public var planes: [FeatureID: Frame] = [:]
    /// Reference images, by the id of their Canvas feature.
    public var images: [FeatureID: ImagePlacement] = [:]
    /// For extrudes that start on a face: how far that plane lies from the sketch plane along the sketch's normal,
    /// so the handle can sit on it (the face itself may be gone once the extrude has joined it).
    public var extrudeStarts: [FeatureID: Double] = [:]
    /// For joins, cuts and intersects: the bodies the feature actually worked on (a cut skips bodies it doesn't reach),
    /// so the Inspector can show what an automatic choice came to.
    public var affectedBodies: [FeatureID: [FeatureID]] = [:]
    /// For projections: a point on the surface where the first profile landed and the way the surface faces
    /// there, for the height handle.
    public var projectionHandles: [FeatureID: (origin: SIMD3<Double>, normal: SIMD3<Double>)] = [:]
    /// For features that join, cut or intersect a tool solid into bodies (projections, cuts, joins, holes…): the solid and
    /// how it went in, so a feature pattern can lay copies of it again.
    public var toolRecords: [FeatureID: ToolRecord] = [:]
    /// Where each hinge came to be.
    public internal(set) var hinges: [FeatureID: HingeInfo] = [:]
    /// What each bolt came to.
    public var bolts: [FeatureID: BoltInfo] = [:]
    /// The bodies that are bought bolts, nuts and washers: no cut or join picks one of its own accord.
    public internal(set) var boltBodies: Set<FeatureID> = []
    /// Copies of bolts made together with a copy of the part they are in: that part's copy.
    var copiedInto: [FeatureID: FeatureID] = [:]
    /// Which bolt each bought body belongs to, for the bolt check.
    var boltPieces: [FeatureID: BoltPiece] = [:]
    /// Bolts copied by themselves into one body: what went into it, and the body that made, to tell whether it was changed since.
    var fusedBolts: [FeatureID: (whole: KBody, parts: [(piece: BoltPiece, shape: KBody)])] = [:]
    /// The document's bodies that stand for real things: a bolt's hole does not go through them.
    var referenceBodies: Set<FeatureID> = []

    /// The newest body that can be worked on: not a bolt.
    var newest: Int? { bodies.lastIndex { !boltBodies.contains($0.id) } }
    /// The name of the next body when it has none of its own; bolts have names of their own and don't count.
    /// Counted from how many there are, but never a name in use: Body1 joined into Body2 leaves one body, called Body2.
    var nextBodyName: String {
        var n = bodies.count { !boltBodies.contains($0.id) } + 1
        while bodies.contains(where: { $0.name == "Body\(n)" }) { n += 1 }
        return "Body\(n)"
    }
    /// What a body this feature makes is called: the name given to the body, else the one given to the feature ("Lower arm"), else the next
    /// "Body3". A feature that was never named has its tool's name, with a number or without.
    func bodyName(from feature: Feature) -> String {
        if let own = bodyNames[feature.id] { return own }
        let name = feature.name.trimmingCharacters(in: .whitespaces)
        let isTools = name.count < 2 || name.wholeMatch(of: #/[^\d]*[^\s\d]\d+/#) != nil
            || [feature.typeName.lowercased(), "pattern", "solid", "body"].contains(name.lowercased())
        guard !isTools else { return nextBodyName }
        var n = 1
        while bodies.contains(where: { $0.name == (n == 1 ? name : "\(name) \(n)") }) { n += 1 }
        return n == 1 ? name : "\(name) \(n)"
    }
    public var duration: TimeInterval = 0
    /// How many threads, and features that were slow last time, a progressive rebuild or a drag preview left out (see
    /// `Regenerator.regenerate(progressiveThreads:slowFeatureSeconds:)`); 0 for a full one.
    public var threadsLeftOut = 0
    /// The fillets built so far (feature name and radius), so a shell that fails can say which rounded
    /// edge its walls can't follow.
    public var rounds: [(feature: String, radius: Double)] = []
    /// The rounds made on each body, in order, with the body before and after each: what a Hollow needs to put them on
    /// after itself when it can't be built under them.
    var roundSteps: [FeatureID: [(id: FeatureID, before: KBody, after: KBody, edges: [String], radius: Double)]] = [:]

    public func body(_ id: FeatureID) -> KBody? { bodies.first { $0.id == id }?.body }

    public init() {}
}

/// What a rebuild had after each feature, keyed by everything that led up to it, so the next
/// rebuild can pick up at the first feature that changed (dragging a size near the end of the
/// timeline then rebuilds only that feature and what follows).
public final class RegenCache: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshots: [(key: Int, result: RegenResult)] = []
    /// How long each feature took the last time it was built, in seconds.
    private var seconds: [FeatureID: TimeInterval] = [:]
    public init() {}

    /// Holds what `other` holds now, from then on apart from it: for trying a change on the side.
    public convenience init(startingFrom other: RegenCache) {
        self.init()
        take(from: other)
    }

    /// Holds what `other` holds, instead of its own.
    public func take(from other: RegenCache) {
        let (theirs, times) = other.lock.withLock { (other.snapshots, other.seconds) }
        lock.withLock { snapshots = theirs; seconds = times }
    }

    func note(_ id: FeatureID, seconds: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        self.seconds[id] = seconds
    }

    fileprivate func seconds(of id: FeatureID) -> TimeInterval? {
        lock.lock(); defer { lock.unlock() }
        return seconds[id]
    }

    /// The snapshots that still hold: those whose keys match, from the start of the timeline.
    fileprivate func valid(for keys: [Int]) -> [(key: Int, result: RegenResult)] {
        lock.lock(); defer { lock.unlock() }
        var n = 0
        while n < keys.count, n < snapshots.count, snapshots[n].key == keys[n] { n += 1 }
        return Array(snapshots.prefix(n))
    }

    fileprivate func store(_ snapshots: [(key: Int, result: RegenResult)]) {
        lock.lock(); defer { lock.unlock() }
        self.snapshots = snapshots
    }
}

/// Bodies read from STEP and STL files, so a rebuild (after any parameter change, say) doesn't read the
/// same file again. Kernel bodies never change once built, so sharing them is safe.
final class ImportCache: @unchecked Sendable {
    static let shared = ImportCache()
    private let lock = NSLock()
    private var bodies: [FeatureID: (data: Data, faceNames: [String]?, body: KBody)] = [:]

    func body(_ data: Data, featureID: FeatureID, faceNames: [String]? = nil) throws -> KBody {
        lock.lock()
        if let hit = bodies[featureID], hit.data == data, hit.faceNames == faceNames { lock.unlock(); return hit.body }
        lock.unlock()
        var body = try KBody.importModel(data, featureID: featureID)
        // Names that don't fit the file (it was changed by hand) are left alone: its faces are then named by place, as in any import.
        if let faceNames, faceNames.count == body.faceNames.count {
            body = try body.namingFaces(faceNames.map { "\(featureID).\($0)" }, featureID: featureID)
        }
        lock.lock(); defer { lock.unlock() }
        if bodies.count >= 16 { bodies.removeAll() }  // many imports (several open parts): start over
        bodies[featureID] = (data, faceNames, body)
        return body
    }
}

public enum Regenerator {
    /// `progress` is told before each feature that has to be built (not those the cache still holds):
    /// how many are done, how many there are to build, and the one about to be.
    ///
    /// `draftAfter`: for a preview that is rebuilt over and over while a handle is dragged. The threads that come after
    /// that feature are left out (a thread is the slowest thing to build, a third of a second or more, and a drag
    /// only needs the shape); the rebuild that follows the drop puts them back. Their results are kept apart in the
    /// cache, so a full rebuild never picks up one without its thread.
    ///
    /// `progressiveThreads`: for a rebuild that will be followed by a full one. When the threads that have to be built
    /// (those from the first changed feature on) are expected to take at least this many seconds (the time they took
    /// last, or a second if they never have), they are left out, so the model can be shown at once and the threads put
    /// in by the full rebuild. `threadsLeftOut` on the result tells whether any were.
    ///
    /// `slowFeatureSeconds`: both of the above also leave out any other feature that took at least this long the last time it
    /// was built, the same way (a feature not yet built is not counted slow).
    public static func regenerate(_ doc: CADDocument, cache: RegenCache? = nil, draftAfter: FeatureID? = nil,
                                  progressiveThreads: TimeInterval? = nil, slowFeatureSeconds: TimeInterval = 0.3,
                                  progress: (@Sendable (_ done: Int, _ total: Int, _ feature: Feature) -> Void)? = nil) -> RegenResult {
        let start = Date()
        var r = RegenResult()
        let parameters = ParameterEvaluator.evaluate(doc.parameters)
        r.parameters = parameters
        r.bodyNames = doc.bodyNames

        // Each feature's key covers the body names, every feature up to it, and the values of the parameters it
        // reads (so editing a parameter only rebuilds from the first feature that uses it).
        let features = Array(doc.activeFeatures)
        var hasher = Hasher()
        hasher.combine(doc.bodyNames)
        if features.contains(where: { switch $0.kind { case .bolt, .snapLid, .hinge, .screwPost, .printShape: true; default: false } }) {
            r.referenceBodies = doc.referenceBodies
            hasher.combine(doc.referenceBodies)
        }
        let base = hasher.finalize()
        var parameterWords: [String: Set<String>] = [:]
        for p in doc.parameters { parameterWords[p.name] = ParameterDependencies.words(in: p.expression) }
        let draftFrom = draftAfter.flatMap { id in features.firstIndex { $0.id == id } }
        var omitFrom: Int?
        // Threads, and any other feature that took `slowFeatureSeconds` or more the last time it was built (a twist sweep
        // cut through a bore takes most of a second), can wait. Sketches, planes and pictures are never left out: what is
        // built on them would fail.
        func waits(_ f: Feature) -> Bool {
            switch f.kind {
            case .thread: return true
            case .sketch, .plane, .image: return false
            default: return (cache?.seconds(of: f.id)).map { $0 >= slowFeatureSeconds } ?? false
            }
        }
        func leftOut(_ index: Int, _ f: Feature) -> Bool {
            guard waits(f) else { return false }
            if let draftFrom, index > draftFrom { return true }
            if let omitFrom, index >= omitFrom { return true }
            return false
        }
        // Moves and scales of sketches alone that carry what was made from the sketch: they take effect as soon as the last
        // sketch they hold exists, ahead of their place in the timeline, so bodies built from those sketches earlier follow.
        // `carriedAfter[i]` are the ones that run right after feature i, in timeline order; `carriedEarly` are their own slots.
        var carriedAfter: [Int: [Int]] = [:]
        var carriedEarly = Set<Int>()
        var lastAnchor: [FeatureID: Int] = [:]
        for (j, f) in features.enumerated() where !f.suppressed {
            let ids: [FeatureID]
            switch f.kind {
            case .move(let m): ids = m.carry && m.bodies.isEmpty ? m.sketches : []
            case .scale(let s): ids = s.carry && s.bodies.isEmpty ? s.sketches : []
            default: continue
            }
            let anchors = ids.compactMap { id in features.firstIndex { $0.id == id && !$0.suppressed } }
            // Every sketch must be there before it; and two transforms of one sketch keep their order.
            guard !ids.isEmpty, anchors.count == ids.count, let anchor = anchors.max(), anchor < j,
                  ids.allSatisfy({ (lastAnchor[$0] ?? 0) <= anchor }) else { continue }
            for id in ids { lastAnchor[id] = anchor }
            carriedAfter[anchor, default: []].append(j)
            carriedEarly.insert(j)
        }
        func featureHash(_ f: Feature) -> Int {
            var own = Hasher()
            own.combine(f)
            return own.finalize()
        }
        /// What a feature's key takes from its parameters: the values of the ones it reads.
        func combineParameters(of f: Feature, featureHash: Int, into h: inout Hasher) {
            guard !parameterWords.isEmpty else { return }
            let words = ParameterDependencies.shared.words(of: f, hash: featureHash)
            for name in ParameterDependencies.closure(of: words, inputs: parameterWords) {
                h.combine(name)
                if let q = r.parameters.values[name] {
                    h.combine(q.value.bitPattern); h.combine(q.length); h.combine(q.angle)
                } else {
                    h.combine(r.parameters.errors[name] ?? "")
                }
            }
        }
        func makeKeys() -> [Int] {
            var keys: [Int] = []
            var previous = base
            if !carriedEarly.isEmpty {  // what they do reaches back to the sketches: any change to them starts the rebuild over
                var h = Hasher()
                h.combine(base)
                for j in carriedEarly.sorted() {
                    let fh = featureHash(features[j])
                    h.combine(fh)
                    combineParameters(of: features[j], featureHash: fh, into: &h)
                }
                previous = h.finalize()
            }
            for (index, f) in features.enumerated() {
                let fh = featureHash(f)
                var h = Hasher()
                h.combine(previous)
                h.combine(fh)
                if leftOut(index, f) { h.combine("draft") }
                combineParameters(of: f, featureHash: fh, into: &h)
                previous = h.finalize()
                keys.append(previous)
            }
            return keys
        }
        var keys = makeKeys()
        if let threshold = progressiveThreads, let cache {
            let changed = cache.valid(for: keys).count
            let expected = features.indices.filter { $0 >= changed && !features[$0].suppressed }.reduce(0.0) { sum, i in
                guard waits(features[i]) else { return sum }
                return sum + (cache.seconds(of: features[i].id) ?? 1)  // a thread never built: about a second
            }
            if expected > 0, expected >= threshold {
                omitFrom = changed
                keys = makeKeys()
            }
        }
        // Pick up after the last feature that hasn't changed since the previous rebuild.
        var snapshots = cache?.valid(for: keys) ?? []
        if let last = snapshots.last {
            r = last.result
            r.parameters = parameters  // the snapshot's values may be from before an edit that nothing there reads
        }
        let first = snapshots.count

        for (index, feature) in features.enumerated() where index >= first {
            defer { if cache != nil { snapshots.append((keys[index], r)) } }
            // The moves and scales that carry the sketches of this feature run when it is done (before its snapshot is taken).
            defer {
                for j in carriedAfter[index] ?? [] {
                    let moved = features[j]
                    do {
                        switch moved.kind {
                        case .move(let m): try move(m, moved, &r)
                        case .scale(let s): try scale(s, moved, &r)
                        default: break
                        }
                    } catch {
                        r.errors[moved.id] = "\(error)"
                    }
                }
            }
            if carriedEarly.contains(index) { continue }  // already done, where its sketches were made
            guard !feature.suppressed else { continue }
            if leftOut(index, feature) { r.threadsLeftOut += 1; continue }
            progress?(index - first, features.count - first, feature)
            let began = Date()
            do {
                switch feature.kind {
                case .sketch(let f): r.sketches[feature.id] = try sketch(f, r)
                case .extrude(let f): try extrude(f, feature, &r)
                case .fillet(let f): try edgeFeature(f, feature, fillet: true, &r)
                case .chamfer(let f): try edgeFeature(f, feature, fillet: false, &r)
                case .revolve(let f): try revolve(f, feature, &r)
                case .sweep(let f): try sweep(f, feature, &r)
                case .loft(let f): try loft(f, feature, &r)
                case .twistSweep(let f): try twistSweep(f, feature, &r)
                case .rib(let f): try rib(f, feature, &r)
                case .hole(let f): try hole(f, feature, &r)
                case .bolt(let f): try bolt(f, feature, &r)
                case .snapLid(let f): try snapLid(f, feature, &r)
                case .hinge(let f): try hinge(f, feature, &r)
                case .screwPost(let f): try screwPost(f, feature, &r)
                case .printShape(let f): try printShape(f, feature, &r)
                case .thread(let f): try thread(f, feature, &r)
                case .primitive(let f): try primitive(f, feature, &r)
                case .pipe(let f): try pipe(f, feature, &r)
                case .move(let f): try move(f, feature, &r)
                case .rotate(let f): try rotate(f, feature, &r)
                case .scale(let f): try scale(f, feature, &r)
                case .combine(let f): try combine(f, feature, &r)
                case .plane(let f): r.planes[feature.id] = try plane(f, r)
                case .mirror(let f): try mirror(f, feature, &r)
                case .pattern(let f): try pattern(f, feature, &r)
                case .shell(let f): try shell(f, feature, &r)
                case .draft(let f): try draft(f, feature, &r)
                case .split(let f): try split(f, feature, &r)
                case .layOnFloor(let f): try layOnFloor(f, feature, &r)
                case .project(let f): try project(f, feature, &r)
                case .importBody(let f): try importBody(f, feature, &r)
                case .image(let f): r.images[feature.id] = try image(f, &r)
                }
            } catch {
                r.errors[feature.id] = "\(error)"
            }
            cache?.note(feature.id, seconds: Date().timeIntervalSince(began))
        }
        cache?.store(snapshots)
        r.duration = Date().timeIntervalSince(start)
        return r
    }

    /// Bodies of a finished rebuild whose shape has a flaw (see `KBody.isSound`), each with the step that brought it in. A step
    /// can build without an error and still leave one, which shows only when the part is printed, exported or worked on.
    public static func flaws(in doc: CADDocument, built r: RegenResult) -> [FeatureID: FeatureID] {
        let faulty = r.bodies.filter { !$0.body.isEmpty && !$0.body.isSound }.map(\.id)
        guard !faulty.isEmpty else { return [:] }
        var out: [FeatureID: FeatureID] = [:], doc = doc
        let cache = RegenCache()
        for n in 1...max(doc.activeFeatures.count, 1) where out.count < faulty.count {
            doc.rollback = n
            let step = regenerate(doc, cache: cache)
            for id in faulty where out[id] == nil {
                if let body = step.body(id), !body.isSound, let feature = doc.activeFeatures.last { out[id] = feature.id }
            }
        }
        return out
    }

    /// Why a new lid, hinge or post can't be made on the bodies there are, or nil when it can: asked before it goes in the design, so that a
    /// refusal changes nothing. `doc` has the parameters it uses already.
    public static func refusal(of feature: Feature, in doc: CADDocument, on result: RegenResult) -> String? {
        var r = result
        r.parameters = ParameterEvaluator.evaluate(doc.parameters)
        r.referenceBodies = doc.referenceBodies
        do {
            switch feature.kind {
            case .snapLid(let f): try snapLid(f, feature, &r)
            case .hinge(let f): try hinge(f, feature, &r)
            case .screwPost(let f): try screwPost(f, feature, &r)
            case .printShape(let f): try printShape(f, feature, &r)
            case .chamfer(let f): try edgeFeature(f, feature, fillet: false, &r)
            default: break
            }
            return nil
        } catch {
            return "\(error)"
        }
    }

    // MARK: features

    public static func resolvePlane(_ plane: PlaneRef, _ r: RegenResult) throws -> Frame {
        switch plane {
        case .xy: return .xy
        case .xz: return .xz
        case .yz: return .yz
        case .face(let ref):
            guard let body = r.body(ref.body) else { throw KernelError(message: "the body this sketch is on is missing") }
            return try body.faceFrame(ref.face)
        case .plane(let id):
            guard let frame = r.planes[id] else { throw KernelError(message: "the construction plane failed or is missing") }
            return frame
        }
    }

    // MARK: construction planes, mirror, pattern, shell

    /// `v` turned by `angle` about the unit axis `k` (Rodrigues).
    static func turned(_ v: SIMD3<Double>, about k: SIMD3<Double>, by angle: Double) -> SIMD3<Double> {
        v * cos(angle) + simd_cross(k, v) * sin(angle) + k * simd_dot(k, v) * (1 - cos(angle))
    }

    public static func plane(_ f: PlaneFeature, _ r: RegenResult) throws -> Frame {
        let base = try f.along.map { try pathFrame($0, r) } ?? resolvePlane(f.base, r)
        let angle = try r.parameters.value(of: f.angle, kind: .angle)
        let offset = try r.parameters.value(of: f.offset, kind: .length)
        if let turn = f.turn { return try turned(base, by: angle, about: turn, offset: offset, r) }
        let k = simd_normalize(f.axis == .horizontal ? base.xAxis : base.yAxis)
        let normal = simd_normalize(turned(base.normal, about: k, by: angle))
        let x = simd_normalize(turned(base.xAxis, about: k, by: angle))
        return Frame(origin: base.origin + offset * normal, normal: normal, xAxis: x)
    }

    /// `base` turned by `angle` (radians) about an axis, then moved `offset` along its new normal. With `directionOnly` the axis is
    /// projected onto the base and the pivot is a point of the base: (pivotU, pivotV) in its frame, or its origin.
    static func turned(_ base: Frame, by angle: Double, about turn: PlaneTurn, offset: Double, _ r: RegenResult) throws -> Frame {
        let axis = try line(turn.axis, r)
        let n = simd_normalize(base.normal)
        var pivot = axis.origin, k = simd_normalize(axis.direction)
        if turn.directionOnly {
            k -= simd_dot(k, n) * n
            guard simd_length(k) > 1e-6 else {
                throw KernelError(message: "the axis stands square to the base plane, so it has no direction along it · pick an axis that runs along the plane")
            }
            k = simd_normalize(k)
            let u = try turn.pivotU.map { try r.parameters.value(of: $0, kind: .length) } ?? 0
            let v = try turn.pivotV.map { try r.parameters.value(of: $0, kind: .length) } ?? 0
            pivot = base.point(u, v)
        }
        let normal = simd_normalize(turned(n, about: k, by: angle))
        let x = simd_normalize(turned(base.xAxis, about: k, by: angle))
        let origin = pivot + turned(base.origin - pivot, about: k, by: angle)
        return Frame(origin: origin + offset * normal, normal: normal, xAxis: x)
    }

    /// The plane square to a sketch path, at a point along it: the origin on the path, the normal along the path
    /// there, the x axis sideways in the path sketch's plane and the y axis the sketch's normal.
    public static func pathFrame(_ along: PlanePath, _ r: RegenResult) throws -> Frame {
        let sk: SketchResult
        do { sk = try sketchResult(along.path.sketch, r) }
        catch { throw KernelError(message: "the sketch with the path is missing or failed") }
        let fraction = try r.parameters.value(of: along.position, kind: .none)
        let place: SketchPathLocator.Location
        do { place = try SketchPathLocator(curves: along.path.curves, in: sk.solved).location(at: fraction) }
        catch let e as SketchPathError { throw KernelError(message: e.description) }
        let tangent = simd_normalize(place.tangent.x * sk.frame.xAxis + place.tangent.y * sk.frame.yAxis)
        let side = simd_normalize(simd_cross(sk.frame.normal, tangent))
        return Frame(origin: sk.frame.point(place.point.x, place.point.y), normal: tangent, xAxis: side)
    }

    /// A pattern's direction or axis: a point on it and its unit direction.
    public static func line(_ axis: PatternAxis, _ r: RegenResult) throws -> (origin: SIMD3<Double>, direction: SIMD3<Double>) {
        switch axis {
        case .x: return (.zero, SIMD3(1, 0, 0))
        case .y: return (.zero, SIMD3(0, 1, 0))
        case .z: return (.zero, SIMD3(0, 0, 1))
        case .edge(let e):
            guard let body = r.body(e.body) else { throw KernelError(message: "the body with the axis edge is missing") }
            if let l = try? body.edgeLine(e.edge) { return (l.origin, simd_normalize(l.direction)) }
            // A circular edge: the axis goes through its centre, square to it.
            guard let c = try? body.edgeCircle(e.edge) else { throw KernelError(message: "the axis edge is neither straight nor circular") }
            return (c.center, simd_normalize(c.axis))
        case .cylinder(let f):
            guard let body = r.body(f.body), body.hasFace(f.face) else { throw KernelError(message: "the round face that gives the axis is missing") }
            let m = try body.measure(.face(f.face))
            // A flat face gives the line through its middle, square to it (the top of a box: its vertical middle line).
            if m.geometry == .plane, let direction = m.direction {
                // The middle of its outline, not its centre of mass: a notch in the face must not move the axis.
                return ((m.bounds.min + m.bounds.max) / 2, simd_normalize(direction))
            }
            guard m.geometry == .cylinder, let center = m.center, let direction = m.direction else {
                throw KernelError(message: "the face that gives the axis is no longer round or flat")
            }
            return (center, simd_normalize(direction))
        }
    }

    /// Adds copies to their bodies (Join), or gathers them into one new body.
    static func place(_ copies: [(index: Int, copy: KBody)], _ operation: BodyOperation, _ feature: Feature,
                      _ r: inout RegenResult) throws {
        if operation == .newBody {
            // Bolts copied along with a part stay bodies of their own ("m~b~1"): in the part's copy they would fill its hole and be printed.
            func isBolt(_ c: (index: Int, copy: KBody)) -> Bool { r.boltBodies.contains(r.bodies[c.index].id) }
            let parts = copies.filter { !isBolt($0) }, bolts = copies.filter(isBolt)
            let main = parts.isEmpty ? bolts : parts
            guard var all = main.first?.copy else { return }
            for c in main.dropFirst() { all = try all.boolean(c.copy, SK_FUSE) }
            let name = r.bodyNames[feature.id] ?? (parts.isEmpty ? r.bodies[main[0].index].name : r.bodyName(from: feature))
            r.bodies.append(BodyResult(id: feature.id, name: name, body: all))
            if parts.isEmpty {
                r.boltBodies.insert(feature.id)
                let known = main.compactMap { c in r.boltPieces[r.bodies[c.index].id].map { (piece: $0, shape: c.copy) } }
                if known.count == main.count { r.fusedBolts[feature.id] = (all, known) }
                return
            }
            let sources = Set(parts.map { r.bodies[$0.index].id })
            var made: [Int: Int] = [:]
            for c in bolts {
                made[c.index, default: 0] += 1
                let source = r.bodies[c.index], id = "\(feature.id)~\(source.id)~\(made[c.index]!)"
                r.bodies.append(BodyResult(id: id, name: r.bodyNames[id] ?? source.name, body: c.copy))
                r.boltBodies.insert(id)
                r.boltPieces[id] = r.boltPieces[source.id]
                if sources.contains(where: { r.fastened(source.id, $0) }) { r.copiedInto[id] = feature.id }
            }
        } else {
            for c in copies { r.bodies[c.index].body = try r.bodies[c.index].body.boolean(c.copy, SK_FUSE) }
        }
    }

    /// The plane a mirror along a line uses: it contains the line and stands square to the plane the line lies in.
    /// The X axis lies in the floor (so the plane is XZ, which swaps front and back), the Y axis too (YZ, left
    /// and right), the Z axis in the XZ plane (so YZ); an edge lies in its first flat face, or else the floor
    /// (or, for an upright edge, the XZ plane).
    public static func mirrorPlane(along line: PatternAxis, _ r: RegenResult) throws -> Frame {
        func plane(through origin: SIMD3<Double>, direction: SIMD3<Double>, lyingIn n: SIMD3<Double>) -> Frame {
            let normal = simd_normalize(simd_cross(simd_normalize(direction), simd_normalize(n)))
            return Frame(origin: origin, normal: normal, xAxis: simd_normalize(direction))
        }
        switch line {
        case .x: return plane(through: .zero, direction: SIMD3(1, 0, 0), lyingIn: SIMD3(0, 0, 1))
        case .y: return plane(through: .zero, direction: SIMD3(0, 1, 0), lyingIn: SIMD3(0, 0, 1))
        case .z: return plane(through: .zero, direction: SIMD3(0, 0, 1), lyingIn: SIMD3(0, 1, 0))
        case .edge(let e):
            guard let body = r.body(e.body) else { throw KernelError(message: "the body with the mirror edge is missing") }
            let l = try body.edgeLine(e.edge)
            let direction = simd_normalize(l.direction)
            var reference: SIMD3<Double>?
            for face in (try? body.edgeFaces(e.edge)) ?? [] {
                if let frame = try? body.faceFrame(face), abs(simd_dot(simd_normalize(frame.normal), direction)) < 0.999 {
                    reference = frame.normal
                    break
                }
            }
            let floor = abs(direction.z) < 0.999 ? SIMD3<Double>(0, 0, 1) : SIMD3<Double>(0, 1, 0)
            return plane(through: l.origin, direction: direction, lyingIn: reference ?? floor)
        case .cylinder:
            throw KernelError(message: "a mirror goes along a straight edge or an axis, not a round face")
        }
    }

    static func mirror(_ f: MirrorFeature, _ feature: Feature, _ r: inout RegenResult) throws {
        let frame = try f.line.map { try mirrorPlane(along: $0, r) } ?? resolvePlane(f.plane, r)
        let indices = try transformInputs(f.bodies, feature, &r)
        let copies = try indices.map { i in
            (i, try r.bodies[i].body.mirroredCopy(through: frame.origin, normal: frame.normal, prefix: "\(feature.id)."))
        }
        try place(copies, f.operation, feature, &r)
    }

    static func pattern(_ f: PatternFeature, _ feature: Feature, _ r: inout RegenResult) throws {
        let n = Int(try r.parameters.value(of: f.count, kind: .none).rounded())
        guard n >= 1, n <= 500 else { throw KernelError(message: "the number of copies must be between 1 and 500") }
        if let sources = f.features { try patternFeatures(f, sources, n: n, feature, &r); return }
        let indices = try transformInputs(f.bodies, feature, &r)
        let moves = try patternMoves(f, n: n, of: indices.map { r.bodies[$0].body }, r)
        var copies: [(index: Int, copy: KBody)] = []
        for (k, move) in zip(1..., moves) {
            for i in indices { copies.append((i, try move(r.bodies[i].body, "\(feature.id).\(k)."))) }
        }
        try place(copies, f.operation, feature, &r)
    }

    /// Repeats features: for every copy, the tool solid each source feature combined into the model is moved or turned
    /// like a body would be, and goes in the same way (cut, join or intersect, into the same bodies).
    static func patternFeatures(_ f: PatternFeature, _ sources: [FeatureID], n: Int, _ feature: Feature, _ r: inout RegenResult) throws {
        guard !sources.isEmpty else { throw KernelError(message: "There is no step to repeat. Pick one again.") }
        var records: [(id: FeatureID, record: ToolRecord)] = []
        // A bolt repeats with its hole; one in a hole there already has no cut of its own.
        let bolts = sources.compactMap { id in r.bolts[id].map { (id: id, bodies: $0.bodies.compactMap { b in r.bodies.first { $0.id == b } }) } }
        for id in sources {
            if let bolt = r.bolts[id], !bolt.cuts { continue }
            guard let record = r.toolRecords[id] else {
                throw KernelError(message: "A step it repeats has failed, is turned off, or makes a body of its own. "
                                  + "Repeat projections, cuts, joins and holes; to repeat a body, pick the body.")
            }
            records.append((id, record))
        }
        let moves = try patternMoves(f, n: n, of: records.map(\.record.tool) + (records.isEmpty ? bolts.flatMap(\.bodies).map(\.body) : []), r)
        for (k, move) in zip(1..., moves) {
            for (id, record) in records {
                let copy = try move(record.tool, "\(feature.id).\(id).\(k).")
                var targets = record.targets
                // A bolt's copy may stand in other parts than the first did: those it runs through are drilled like them.
                if let known = targets, let shank = bolts.first(where: { $0.id == id })?.bodies.first(where: { $0.id == id }) {
                    let more = try runThrough(move(shank.body, "\(feature.id).\(id).\(k).shank."), besides: known, r)
                    targets = known + more
                    r.bolts[id]?.holds.formUnion(more)
                }
                try combine(copy, record.operation, targets: targets, feature, &r)
            }
            for bolt in bolts {
                for b in bolt.bodies {
                    // "p~b~2", and its nut "p~b~2~nut~1".
                    let id = "\(feature.id)~\(bolt.id)~\(k)" + b.id.dropFirst(bolt.id.count)
                    r.bodies.append(BodyResult(id: id, name: r.bodyNames[id] ?? b.name, body: try move(b.body, "\(feature.id).\(bolt.id).\(k).")))
                    r.boltBodies.insert(id)
                    r.boltPieces[id] = r.boltPieces[b.id]
                }
            }
        }
    }

    /// The parts, not bought and not only there to look at, that a bolt standing here runs into.
    static func runThrough(_ bolt: KBody, besides known: [FeatureID], _ r: RegenResult) throws -> [FeatureID] {
        guard let box = bolt.bounds else { return [] }
        return try r.bodies.filter { b in
            guard !known.contains(b.id), !r.boltBodies.contains(b.id), !r.referenceBodies.contains(rootBody(b.id)),
                  let c = b.body.bounds, overlaps(c, box) else { return false }
            let common = try b.body.boolean(bolt, SK_COMMON)
            return !common.isEmpty && common.volume > 0.01
        }.map(\.id)
    }

    /// Makes one copy of a body, its face names prefixed.
    typealias PatternMove = (_ body: KBody, _ prefix: String) throws -> KBody

    /// One move for each copy after the original (copies 1 ..< n). `sources` are what is being repeated: a path
    /// needs to know where they stand.
    static func patternMoves(_ f: PatternFeature, n: Int, of sources: [KBody], _ r: RegenResult) throws -> [PatternMove] {
        let p = r.parameters
        let copies = 1..<max(n, 1)
        if let along = f.along { return try pathMoves(along, f.spacing, n: n, of: sources, r) }
        let axis = try line(f.axis, r)
        if f.kind == .linear {
            let spacing = try p.value(of: f.spacing, kind: .length)
            return copies.map { k in { try $0.translatedCopy(axis.direction * spacing * Double(k), prefix: $1) } }
        }
        let total = try p.value(of: f.spacing, kind: .angle)
        // All the way round: n equal steps; less: the last copy lands at the end of the angle.
        let step = abs(abs(total) - 2 * .pi) < 1e-9 ? total / Double(n) : total / Double(max(n - 1, 1))
        return copies.map { k in { try $0.rotatedCopy(about: axis.origin, axis: axis.direction, angle: step * Double(k), prefix: $1) } }
    }

    /// Copies following a path. The original stays where it is and counts as standing at the point of the path nearest
    /// to it; each copy is moved by how far the path has gone from there (and turned as much as it has turned), so
    /// whatever offset the original has from the path, its copies have too.
    static func pathMoves(_ along: PatternPath, _ spacingText: String, n: Int, of sources: [KBody],
                          _ r: RegenResult) throws -> [PatternMove] {
        guard n > 1 else { return [] }
        var track = try PatternTrack(along.source, r)
        guard let middle = center(of: sources) else { throw KernelError(message: "there is nothing to repeat") }
        var start = track.distance(nearest: middle)
        // An open path runs away from the original: towards whichever end is farther.
        if !track.closed, start > track.length / 2 { track.reversed = true; start = track.length - start }
        let step: Double
        if along.spread {
            step = track.closed ? track.length / Double(n) : (track.length - start) / Double(n - 1)
        } else {
            step = try r.parameters.value(of: spacingText, kind: .length)
            let last = start + step * Double(n - 1)
            let fits = track.closed ? abs(step) * Double(n - 1) < track.length - 1e-6 : last > -1e-6 && last < track.length + 1e-6
            guard fits else {
                throw KernelError(message: "The copies don't fit on the path: use fewer, set them closer, or spread them over the path.")
            }
        }
        guard abs(step) > 1e-6 else { throw KernelError(message: "There is no room on the path for the copies.") }
        let origin = track.at(start)
        var turn = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
        var tangent = origin.tangent, here = start
        return (1..<n).map { k in
            // The turn is carried along the path in small steps, so a path in space does not twist the copies.
            let to = start + step * Double(k)
            let steps = 64
            for i in 1...steps {
                let next = track.at(here + (to - here) * Double(i) / Double(steps)).tangent
                turn = simd_quatd(from: tangent, to: next) * turn
                tangent = next
            }
            here = to
            let offset = track.at(to).point - origin.point
            let rotation = turn.normalized
            let sine = simd_length(rotation.imag)
            guard along.turns, sine > 1e-9 else { return { try $0.translatedCopy(offset, prefix: $1) } }
            let axis = rotation.imag / sine, angle = 2 * atan2(sine, rotation.real)
            return { try $0.rotatedCopy(about: origin.point, axis: axis, angle: angle, prefix: $1).translatedCopy(offset, prefix: "") }
        }
    }

    static func shell(_ f: ShellFeature, _ feature: Feature, _ r: inout RegenResult) throws {
        guard let i = r.bodies.firstIndex(where: { $0.id == f.body }) else {
            throw KernelError(message: "The body to shell is missing. Pick the faces to leave open again.")
        }
        // Recorded first, so the thickness handle still shows when the wall can't be built.
        r.featureInputs[feature.id, default: [:]][f.body] = r.bodies[i].body
        let thickness = try r.parameters.value(of: f.thickness, kind: .length)
        guard thickness > 1e-9 else { throw KernelError(message: "The wall thickness must be more than zero.") }
        let faces = f.faces.filter { $0.body == f.body }.map(\.face)
        let body = r.bodies[i].body
        let before = body.volume
        var kernelReason = ""
        var shelled: KBody?
        do { shelled = try body.shell(removing: faces, thickness: thickness, inside: f.inside, featureID: feature.id) }
        catch { kernelReason = "\(error)" }
        // Walls too thick for the body can come back as the unchanged body instead of an error.
        if let made = shelled {
            let after = made.volume
            if f.inside ? after < before - 1e-6 && after > 1e-6 : after > 1e-6 && grew(made, from: body, by: thickness) {
                r.bodies[i].body = made
                return
            }
        }
        if let made = shellUnderRounds(body, steps: r.roundSteps[f.body] ?? [], removing: faces, thickness: thickness, inside: f.inside, id: feature.id) {
            r.bodies[i].body = made
            return
        }
        throw KernelError(message: shellFailure(body, thickness: thickness, inside: f.inside, rounds: r.rounds, kernel: kernelReason))
    }

    /// Whether walls were put round a body: it reaches further out on some side. Its volume says nothing, because the walls alone are
    /// left, and thin ones hold less than the body did (they were taken for a failure).
    static func grew(_ made: KBody, from body: KBody, by thickness: Double) -> Bool {
        guard let new = made.exactBounds, let old = body.exactBounds else { return made.volume > body.volume + 1e-6 }
        return max(simd_reduce_max(new.max - old.max), simd_reduce_max(old.min - new.min)) > thickness / 2
    }

    /// A body whose last steps were rounds, hollowed as it was before them and rounded afterwards, outside as it was and inside
    /// by the wall less (or more, in a hollow corner), which is the same shape. The kernel can't offset many rounds on curved
    /// faces, but it can offset the faces themselves. Nil when the body is not that, or this can't be built either.
    static func shellUnderRounds(_ body: KBody, steps: [(id: FeatureID, before: KBody, after: KBody, edges: [String], radius: Double)],
                                 removing faces: [String], thickness: Double, inside: Bool, id: FeatureID) -> KBody? {
        var base = body, rounds: [(id: FeatureID, before: KBody, after: KBody, edges: [String], radius: Double)] = []
        for step in steps.reversed() where step.after === base {
            rounds.insert(step, at: 0)
            base = step.before
        }
        guard !rounds.isEmpty, faces.allSatisfy(base.hasFace) else { return nil }
        // Walls that would meet in the middle don't fit, whatever the kernel makes of them.
        if inside, let box = base.exactBounds, thickness * 2 >= simd_reduce_min(box.max - box.min) - 1e-6 { return nil }
        do {
            var out = try base.shell(removing: faces, thickness: thickness, inside: inside, sharp: !inside, featureID: id)
            guard out.isValid, inside ? out.volume < base.volume - 1e-6 : grew(out, from: base, by: thickness) else { return nil }
            for step in rounds {
                // An edge of the opening is gone with it, so its round can't be put back.
                guard try !step.edges.contains(where: { try step.before.edgeFaces($0).contains(where: faces.contains) }) else { return nil }
                let bulges = step.after.volume < step.before.volume
                let other = step.radius + (bulges == inside ? -thickness : thickness)
                let old = Set(step.before.faceNames)
                let picked = try step.edges.map { try step.before.edgeSamples($0, count: 24).map(\.point) }
                // The new faces' edges that run beside a rounded one, a wall's thickness away from it (more at a corner).
                let beside = try out.edgeNames.filter { edge in
                    guard try out.edgeFaces(edge).allSatisfy({ !old.contains($0) && $0.hasPrefix(id + ".") }) else { return false }
                    let points = try out.edgeSamples(edge, count: 8).map(\.point)
                    return picked.contains { line in
                        points.allSatisfy { p in
                            let near = zip(line, line.dropFirst()).map { a, b -> Double in
                                let ab = b - a, t = simd_length_squared(ab) > 0 ? min(max(simd_dot(p - a, ab) / simd_length_squared(ab), 0), 1) : 0
                                return simd_distance(p, a + t * ab)
                            }.min() ?? .infinity
                            return near > 0.9 * thickness && near < 3 * thickness
                        }
                    }
                }
                guard !beside.isEmpty else { return nil }
                if other > 1e-3 { out = try out.fillet(edges: beside, radius: other, featureID: "\(id).\(step.id)") }
                out = try out.fillet(edges: step.edges, radius: step.radius, featureID: step.id)
            }
            return out.isValid ? out : nil
        } catch {
            return nil
        }
    }

    static func draft(_ f: DraftFeature, _ feature: Feature, _ r: inout RegenResult) throws {
        guard let i = r.bodies.firstIndex(where: { $0.id == f.body }) else {
            throw KernelError(message: "The body to draft is missing. Pick the faces to draft again.")
        }
        // Recorded first, so the angle handle still shows when the draft can't be built.
        r.featureInputs[feature.id, default: [:]][f.body] = r.bodies[i].body
        let angle = try r.parameters.value(of: f.angle, kind: .angle)
        guard abs(angle) > 1e-9 else { return }  // a draft of nothing leaves the body as it is
        guard abs(angle) < 89.9 * .pi / 180 else { throw KernelError(message: "A draft angle has to be less than 90 degrees.") }
        let faces = f.faces.filter { $0.body == f.body }.map(\.face)
        guard !faces.isEmpty else { throw KernelError(message: "There are no faces to draft. Pick the faces again.") }
        guard let fixed = f.fixed, fixed.body == f.body else {
            throw KernelError(message: "Pick the flat face that stays put: the drafted faces lean away from it.")
        }
        do {
            r.bodies[i].body = try r.bodies[i].body.draft(faces: faces, fixed: fixed.face, angle: angle,
                                                          featureID: feature.id)
        } catch {
            // The other way round often works (a positive angle that would cut through the far side of the body is
            // a negative one that grows it), so say so rather than leave the user guessing.
            let otherWay = (try? r.bodies[i].body.draft(faces: faces, fixed: fixed.face, angle: -angle, featureID: feature.id)) != nil
            let hint = otherWay
                ? "Leaning the other way (\(UnitKind.angle.format(-angle))) works: a positive angle narrows the body away from the face that stays put, a negative one widens it."
                : "Try a smaller angle, other faces, or a different face to stay put."
            throw KernelError(message: "Draft couldn't lean these faces by \(UnitKind.angle.format(angle)): \("\(error)".replacingOccurrences(of: "draft: ", with: "")). " + hint)
        }
    }

    /// What a split cuts with: a plane that runs on without end, or a curved face of a body as it is.
    enum SplitTool {
        case plane(origin: SIMD3<Double>, normal: SIMD3<Double>)
        case curved(body: FeatureID, face: String)
    }

    /// The id of piece number `k` (1, 2…) that a split of `body` leaves besides the one that keeps the body's own id.
    /// The body it came from is the part before the first "~" (see `rootBody`).
    public static func splitPieceID(of body: FeatureID, by feature: FeatureID, _ k: Int) -> FeatureID { "\(body)~\(feature)~\(k)" }

    /// The body a piece of a split came from, however many times it has been split; the body's own id for the rest.
    public static func rootBody(_ id: FeatureID) -> FeatureID { String(id.prefix { $0 != "~" }) }

    /// The rounds each piece of a cut body has, as if the body had been cut first and its pieces rounded after: the body before
    /// each round is cut the same way. Without it a piece could not be hollowed under its rounds (see `shellUnderRounds`).
    static func roundsOfPieces(_ pieces: [KBody], of whole: KBody, steps: [(id: FeatureID, before: KBody, after: KBody, edges: [String], radius: Double)],
                               cut: (KBody) throws -> [KBody]) -> [[(id: FeatureID, before: KBody, after: KBody, edges: [String], radius: Double)]] {
        var out = pieces.map { _ in [(id: FeatureID, before: KBody, after: KBody, edges: [String], radius: Double)]() }
        var base = whole, now = pieces
        func middle(_ body: KBody) -> SIMD3<Double> { body.exactBounds.map { ($0.min + $0.max) / 2 } ?? .init(repeating: .infinity) }
        for step in steps.reversed() where step.after === base {
            base = step.before
            guard let earlier = try? cut(step.before), earlier.count == pieces.count else { break }
            for k in pieces.indices {
                let at = middle(now[k])
                guard let same = earlier.min(by: { simd_distance(middle($0), at) < simd_distance(middle($1), at) }) else { continue }
                let there = Set(same.edgeNames), edges = step.edges.filter(there.contains)
                guard !edges.isEmpty else { continue }  // this round is on another piece
                out[k].insert((step.id, same, now[k], edges, step.radius), at: 0)
                now[k] = same
            }
        }
        return out
    }

    static func split(_ f: SplitFeature, _ feature: Feature, _ r: inout RegenResult) throws {
        let tool: SplitTool?, what: String
        switch f.tool {
        case .parts:
            tool = nil; what = "parts"
        case .plane(let ref):
            let frame = try resolvePlane(ref, r)
            tool = .plane(origin: frame.origin, normal: frame.normal); what = "plane"
        case .profile(let id):
            let frame = try sketchResult(id, r).frame
            tool = .plane(origin: frame.origin, normal: frame.normal); what = "profile's plane"
        case .face(let ref):
            guard let body = r.body(ref.body) else { throw KernelError(message: "The body with the face to cut with is missing. Pick the face again.") }
            if let frame = try? body.faceFrame(ref.face) {
                tool = .plane(origin: frame.origin, normal: frame.normal); what = "face's plane"
            } else {
                tool = .curved(body: ref.body, face: ref.face); what = "face"
            }
        }
        guard !f.bodies.isEmpty else { throw KernelError(message: "There are no bodies to cut apart. Pick the bodies again.") }
        var cutAny = false
        for id in f.bodies {
            guard let i = r.bodies.firstIndex(where: { $0.id == id }) else {
                throw KernelError(message: "A body to cut apart is missing. Pick the bodies again.")
            }
            let whole = r.bodies[i].body
            r.featureInputs[feature.id, default: [:]][id] = whole
            let cut: (KBody) throws -> [KBody]
            switch tool {
            case nil:
                cut = { try $0.splitIntoParts(featureID: feature.id) }
            case .plane(let origin, let normal)?:
                cut = { try $0.split(planeThrough: origin, normal: normal, featureID: feature.id) }
            case .curved(let toolBody, let face)?:
                guard toolBody != id, let toolShape = r.body(toolBody) else { continue }  // a body can't cut itself
                cut = { try $0.split(byFace: face, of: toolShape, featureID: feature.id) }
            }
            let pieces: [KBody]
            do {
                pieces = try cut(whole)
            } catch {
                throw KernelError(message: "\(r.bodies[i].name) couldn't be cut apart:\("\(error)".replacingOccurrences(of: "split: ", with: "")).")
            }
            guard pieces.count > 1 else { continue }  // the tool misses this one: it stays as it is
            cutAny = true
            let parent = r.bodies[i]
            r.bodies[i].body = pieces[0]
            let rounds = roundsOfPieces(pieces, of: whole, steps: r.roundSteps[id] ?? [], cut: cut)
            r.roundSteps[id] = rounds[0]
            for (k, piece) in pieces.enumerated().dropFirst() {
                let pieceID = splitPieceID(of: id, by: feature.id, k)
                r.roundSteps[pieceID] = rounds[k]
                let name = r.bodyNames[pieceID] ?? (parent.name.wholeMatch(of: #/Body\d+/#) == nil ? "\(parent.name) \(k + 1)" : r.nextBodyName)
                r.bodies.insert(BodyResult(id: pieceID, name: name, body: piece), at: i + k)
            }
        }
        if !cutAny, tool == nil {
            throw KernelError(message: "\(f.bodies.count == 1 ? "The body is" : "None of the bodies is") made of a single part, so there is nothing to separate.")
        }
        if !cutAny {
            throw KernelError(message: "The \(what) doesn't cut through \(f.bodies.count == 1 ? "the body" : "any of the bodies"). "
                              + "Pick another \(what == "face" ? "face" : "plane or face"), or move the bodies.")
        }
    }

    /// Why walls of this thickness couldn't be built, as plainly as can be told.
    static func shellFailure(_ body: KBody, thickness: Double, inside: Bool, rounds: [(feature: String, radius: Double)],
                             kernel: String) -> String {
        func mm(_ x: Double) -> String { formatDimension(x, kind: .length) }
        let t = mm(thickness)
        if inside, let box = body.exactBounds {
            let size = box.max - box.min
            let narrowest = min(size.x, size.y, size.z)
            if thickness * 2 >= narrowest - 1e-6 {
                return "A \(t) wall doesn't fit: the body is only \(mm(narrowest)) across at its narrowest, "
                    + "so walls on both sides can be at most \(mm(narrowest / 2)) thick."
            }
        }
        if let tight = rounds.filter({ $0.radius <= thickness + 1e-9 }).min(by: { $0.radius < $1.radius }) {
            return "\(tight.feature) rounds an edge with a \(mm(tight.radius)) radius, no bigger than the \(t) wall. "
                + "A wall can't follow a corner tighter than it is thick, which is the likely reason. "
                + "Use a thinner wall, or move the shell earlier in the timeline, before the fillets."
        }
        var text = "The walls couldn't be built at \(t). Rounded, slanted or very small details can stop an offset like this: "
            + "try a thinner wall, open a different face, or shell earlier in the timeline, before fillets, chamfers and threads."
        let detail = kernel.replacingOccurrences(of: "shell: ", with: "")
        if !detail.isEmpty, !detail.hasPrefix("shell failed") { text += " (Kernel: \(detail))" }
        return text
    }

    /// Projects sketch profiles onto a body and raises them out of its surface or cuts them into it.
    static func project(_ f: ProjectFeature, _ feature: Feature, _ r: inout RegenResult) throws {
        guard let i = r.bodies.firstIndex(where: { $0.id == f.target }) else {
            throw KernelError(message: "The body to project onto is missing. Pick it again.")
        }
        let sk = try sketchResult(f.sketch, r)
        let profiles = try Self.profiles(f.profiles, in: sk)
        let height = try r.parameters.value(of: f.height, kind: .length)
        guard height > 1e-9 else { throw KernelError(message: "The height must be more than zero.") }
        let direction = f.flipped ? -sk.frame.normal : sk.frame.normal
        let faces = f.faces.filter { $0.body == f.target }.map(\.face)
        let target = r.bodies[i].body
        for face in faces where !target.hasFace(face) {
            throw KernelError(message: "A face it projects onto is gone. Pick the faces again.")
        }
        let relief: (body: KBody, origin: SIMD3<Double>, normal: SIMD3<Double>)
        func attempt(_ direction: SIMD3<Double>) throws -> (body: KBody, origin: SIMD3<Double>, normal: SIMD3<Double>) {
            try target.projectRelief(profiles, onto: faces, direction: direction,
                                     height: f.mode == .emboss ? height : -height,
                                     wrap: f.wrap ?? false, featureID: feature.id)
        }
        do {
            do {
                relief = try attempt(direction)
            } catch let error as KernelError where error.message.contains("nothing to project onto") {
                // Nothing lay that way: it may lie the other way (the sketch is on the far side), so that is tried
                // before the user is told to flip it.
                relief = try attempt(-direction)
            }
        } catch let error as KernelError where error.message.contains("nothing to project onto") {
            throw KernelError(message: "Nothing to project onto: no face that faces the sketch is under the profiles. "
                              + "Move the sketch so it sits in front of the body, over the face it should land on.")
        }
        r.projectionHandles[feature.id] = (relief.origin, relief.normal)
        try combine(relief.body, f.mode == .emboss ? .join : .cut, target: f.target, feature, &r)
    }

    /// Reads a STEP or STL file's contents into a body, the way an Import feature does, and keeps it
    /// for the rebuild that follows (so a file can be checked before it's added).
    public static func importedBody(_ data: Data, featureID: FeatureID, faceNames: [String]? = nil) throws -> KBody {
        try ImportCache.shared.body(data, featureID: featureID, faceNames: faceNames)
    }

    static func importBody(_ f: ImportFeature, _ feature: Feature, _ r: inout RegenResult) throws {
        let body = try importedBody(f.data, featureID: feature.id, faceNames: f.faceNames)
        r.bodies.append(BodyResult(id: feature.id, name: r.bodyName(from: feature), body: body))
    }

    /// Where a reference image lies on its plane. Like a sketch on a face, it reads upright as the view shows the plane.
    static func image(_ f: ImageFeature, _ r: inout RegenResult) throws -> ImagePlacement {
        let plane = try resolvePlane(f.plane, r)
        let base = f.plane.isFaceOrPlane ? plane.upright : plane
        let p = r.parameters
        let u = try p.value(of: f.u, kind: .length), v = try p.value(of: f.v, kind: .length)
        let width = try p.value(of: f.width, kind: .length)
        let angle = try p.value(of: f.angle, kind: .angle)
        guard width > 1e-9 else { throw KernelError(message: "The image's width must be more than zero.") }
        let normal = simd_normalize(base.normal)
        let x = simd_normalize(turned(base.xAxis, about: normal, by: angle))
        return ImagePlacement(frame: Frame(origin: base.point(u, v), normal: normal, xAxis: x), width: width, height: width * f.aspect)
    }

    /// Where a sketch lies: its plane, with upright axes unless it's from before they were (see
    /// SketchFeature.uprightAxes).
    public static func sketchFrame(_ f: SketchFeature, _ r: RegenResult) throws -> Frame {
        let plane = try resolvePlane(f.plane, r)
        var frame = f.plane.isFaceOrPlane && f.uprightAxes == true ? plane.upright : plane
        if let zero = f.zeroPoint { frame.origin = frame.point(zero.x, zero.y) }
        return frame
    }

    static func sketch(_ f: SketchFeature, _ r: RegenResult) throws -> SketchResult {
        let frame = try sketchFrame(f, r)
        var values: [EntityID: Double] = [:]
        for d in f.sketch.dimensions {
            do { values[d.id] = try r.parameters.value(of: d.expression, kind: d.unitKind) }
            catch { throw KernelError(message: "dimension '\(d.expression)': \(error)") }
        }
        var solved = f.sketch
        try followProjections(&solved, frame: frame, r)
        if solved.constrainsPatternCopies { solved.refreshGenerated(r.parameters) }  // a copy that is held to something must stand where its pattern puts it
        let solve = SketchSolver.solveLocally(&solved, dimensionValues: values)  // a changed parameter moves only what it drives
        guard solve.status == .solved else {
            let diagnosis = SketchSolver.diagnose(f.sketch, dimensionValues: values)
            if let names = f.sketch.conflictText(diagnosis.conflicting) {
                throw KernelError(message: "sketch cannot satisfy its constraints: \(names) cannot all hold (residual \(solve.maxResidual))")
            }
            throw KernelError(message: "sketch cannot satisfy its constraints (residual \(solve.maxResidual))")
        }
        if let problem = solved.refreshGenerated(r.parameters).values.sorted().first {
            throw KernelError(message: problem)
        }
        return try sketchResult(solved, solve: solve, frame: frame, parameters: r.parameters)
    }

    /// A circular edge of a body as it lands in a sketch frame: an arc running counter-clockwise from `start` to `end`,
    /// or a full circle through `start`. Nil when the edge isn't circular or isn't seen straight on (a circle turned
    /// to the plane lands as an ellipse or a line, which a projection doesn't carry).
    public static func roundEdgeSnap(_ body: KBody, edge: EdgeRef, frame: Frame) -> ModelSnap? {
        guard let c = try? body.edgeCircle(edge.edge), abs(simd_dot(c.axis, frame.normal)) > 1 - 1e-8 else { return nil }
        func local(_ w: SIMD3<Double>) -> SIMD2<Double> {
            SIMD2(simd_dot(w - frame.origin, frame.xAxis), simd_dot(w - frame.origin, frame.yAxis))
        }
        // Counter-clockwise about the edge's axis is clockwise on the sketch when the axis points into it.
        let flip = simd_dot(c.axis, frame.normal) < 0
        let a = local(c.start), b = local(c.end)
        let (start, end) = c.isFull ? (a, a) : flip ? (b, a) : (a, b)
        return ModelSnap(edge: edge, start: start, end: end, center: local(c.center), isFullCircle: c.isFull)
    }

    /// Any curved edge as it lands in a sketch frame (looked at along the frame's normal): cubic Bézier pieces laid end
    /// to end as start, two handles, start of the next piece, ... and the last end. Through points of the edge with its
    /// own tangents, so a tilted circle, a spline or a helix comes out true to a hair. `pieces` nil picks as many as
    /// the bending needs. Nil when the edge can't be sampled or lands as a point.
    public static func curveChain(_ body: KBody, edge: EdgeRef, frame: Frame, pieces: Int? = nil) -> [SIMD2<Double>]? {
        func local(_ w: SIMD3<Double>) -> SIMD2<Double> { SIMD2(simd_dot(w, frame.xAxis), simd_dot(w, frame.yAxis)) }
        func sample(_ n: Int) -> [(p: SIMD2<Double>, t: SIMD2<Double>)]? {
            guard let raw = try? body.edgeSamples(edge.edge, count: n) else { return nil }
            return raw.map { (local($0.point - frame.origin), local($0.tangent)) }
        }
        var n = pieces ?? 0
        if n == 0 {
            guard let rough = sample(64) else { return nil }
            var turning = 0.0
            for i in 1..<rough.count {
                let a = rough[i - 1].t, b = rough[i].t
                guard simd_length(a) > 1e-9, simd_length(b) > 1e-9 else { continue }
                turning += abs(atan2(a.x * b.y - a.y * b.x, simd_dot(a, b)))
            }
            n = min(48, max(3, Int((turning / (Double.pi / 8)).rounded(.up))))
        }
        guard var s = sample(n) else { return nil }
        var length = 0.0
        for i in 1..<s.count { length += simd_length(s[i].p - s[i - 1].p) }
        guard length > 1e-6 else { return nil }
        if simd_length(s[0].p - s[n].p) < 1e-7 { s[n].p = s[0].p }
        var out: [SIMD2<Double>] = []
        for i in 0..<n {
            out.append(s[i].p)
            out.append(s[i].p + s[i].t / Double(3 * n))
            out.append(s[i + 1].p - s[i + 1].t / Double(3 * n))
        }
        out.append(s[n].p)
        return out
    }

    /// A curve of another sketch as it lands in a sketch frame (looked at along the frame's normal), for a projection:
    /// `edge` names the sketch (as its body) and the curve. A line lands as a line. A circle or an arc on a plane parallel to
    /// the frame's lands as itself (with a `center`); seen edge-on it lands, like an ellipse seen edge-on, as the straight
    /// stretch it covers; at any other angle, and for a Bézier, as Bézier pieces (`chain`). `pieces` asks for a chain of that
    /// many pieces and `straight` for a straight stretch, to refresh a projection as the kind it was made as. Nil when the
    /// curve is gone, lands as a point, or can't land as the kind asked for.
    public static func sketchCurveSnap(_ source: SketchResult, edge: EdgeRef, frame: Frame, pieces: Int? = nil,
                                       straight: Bool = false) -> ModelSnap? {
        let s = source.solved
        guard let c = s.curve(edge.edge) else { return nil }
        func local(_ p: SIMD2<Double>) -> SIMD2<Double> {
            let w = source.frame.point(p.x, p.y) - frame.origin
            return SIMD2(simd_dot(w, frame.xAxis), simd_dot(w, frame.yAxis))
        }
        let facing = simd_dot(source.frame.normal, frame.normal)
        // A turning curve: center + major·cos t + minor·sin t for t from t0 to t1, in the source sketch.
        var turn: (center: SIMD2<Double>, major: SIMD2<Double>, minor: SIMD2<Double>, t0: Double, t1: Double)?
        switch c.geometry {
        case .line(let a, let b):
            guard pieces == nil, let pa = s.position(a), let pb = s.position(b), simd_distance(local(pa), local(pb)) > 1e-6 else { return nil }
            return ModelSnap(edge: edge, start: local(pa), end: local(pb))
        case .bezier:
            let poles = s.pointIDs(of: c).compactMap { s.position($0) }.map(local)
            guard !straight, pieces ?? 1 == 1, poles.count == 4, poles.contains(where: { simd_distance($0, poles[0]) > 1e-6 }) else { return nil }
            return ModelSnap(edge: edge, start: poles[0], end: poles[3], chain: poles)
        case .circle(let center, let radius):
            guard let pc = s.position(center) else { return nil }
            if abs(facing) > 1 - 1e-8, pieces == nil, !straight {
                let at = local(pc + SIMD2(radius, 0))
                return ModelSnap(edge: edge, start: at, end: at, center: local(pc), isFullCircle: true)
            }
            turn = (pc, SIMD2(radius, 0), SIMD2(0, radius), 0, 2 * .pi)
        case .arc(let center, let a, let b):
            guard let pc = s.position(center), let pa = s.position(a), let pb = s.position(b) else { return nil }
            if abs(facing) > 1 - 1e-8, pieces == nil, !straight {
                // Counter-clockwise in its own sketch is clockwise in this one when the two face opposite ways.
                let (start, end) = facing < 0 ? (pb, pa) : (pa, pb)
                return ModelSnap(edge: edge, start: local(start), end: local(end), center: local(pc))
            }
            let radius = simd_length(pa - pc), t0 = atan2(pa.y - pc.y, pa.x - pc.x)
            var t1 = atan2(pb.y - pc.y, pb.x - pc.x)
            if t1 <= t0 + 1e-12 { t1 += 2 * .pi }
            turn = (pc, SIMD2(radius, 0), SIMD2(0, radius), t0, t1)
        case .ellipse(let center, let major, let minor):
            guard let pc = s.position(center), let pm = s.position(major), let pn = s.position(minor) else { return nil }
            turn = (pc, pm - pc, pn - pc, 0, 2 * .pi)
        }
        guard let turn else { return nil }
        let middle = local(turn.center), ex = local(turn.center + turn.major) - middle, ey = local(turn.center + turn.minor) - middle
        func at(_ t: Double) -> SIMD2<Double> { middle + ex * cos(t) + ey * sin(t) }
        let closed = turn.t1 - turn.t0 > 2 * .pi - 1e-9
        if abs(facing) < 1e-8, pieces == nil {
            // Edge-on: everything falls on one line. The stretch it covers runs between the two extremes along that line.
            let along = simd_length(ex) >= simd_length(ey) ? ex : ey
            guard simd_length(along) > 1e-9 else { return nil }
            let u = simd_normalize(along), a = simd_dot(ex, u), b = simd_dot(ey, u)
            var stops = [turn.t0, turn.t1]
            for k in -2...2 {
                let t = atan2(b, a) + Double(k) * .pi
                if t > turn.t0, t < turn.t1 { stops.append(t) }
            }
            let reach = stops.map { a * cos($0) + b * sin($0) }
            guard let low = reach.min(), let high = reach.max(), high - low > 1e-6 else { return nil }
            return ModelSnap(edge: edge, start: middle + u * low, end: middle + u * high)
        }
        guard !straight else { return nil }
        let sweep = turn.t1 - turn.t0
        let n = pieces ?? min(48, max(3, Int((sweep / (Double.pi / 8)).rounded(.up))))
        var chain: [SIMD2<Double>] = []
        for i in 0..<n {
            let ta = turn.t0 + sweep * Double(i) / Double(n), tb = turn.t0 + sweep * Double(i + 1) / Double(n)
            let da = (ey * cos(ta) - ex * sin(ta)) * sweep, db = (ey * cos(tb) - ex * sin(tb)) * sweep
            chain.append(at(ta))
            chain.append(at(ta) + da / Double(3 * n))
            chain.append(at(tb) - db / Double(3 * n))
        }
        chain.append(closed ? chain[0] : at(turn.t1))
        return ModelSnap(edge: edge, start: chain[0], end: chain[chain.count - 1], chain: chain)
    }

    /// Puts a sketch's projected model edges (and projected curves of other sketches) where they are now, so geometry tied
    /// to them follows.
    public static func followProjections(_ sketch: inout Sketch, frame: Frame, _ r: RegenResult) throws {
        let cuts = SectionCache()
        for p in sketch.projections { try followProjection(p, in: &sketch, frame: frame, r, cuts: cuts) }
    }

    /// The projections that can't follow the model any more: their edge is gone, or no longer the same kind of edge.
    public static func staleProjections(_ sketch: Sketch, frame: Frame, _ r: RegenResult) -> Set<EntityID> {
        var scratch = sketch
        let cuts = SectionCache()
        return Set(sketch.projections.filter { (try? followProjection($0, in: &scratch, frame: frame, r, cuts: cuts)) == nil }.map(\.id))
    }

    /// The edge names of a projection made by Intersect start with this; the rest is the name of the section curve (see
    /// `KBody.section`), which is the name of the face of the body it lies on.
    public static let sectionPrefix = "section:"

    /// The cut of bodies by one plane, made once per rebuild however many curves of it the sketch follows.
    final class SectionCache {
        private var cuts: [String: KBody?] = [:]
        func cut(_ id: String, of body: KBody, frame: Frame) -> KBody? {
            if let hit = cuts[id] { return hit }
            let made = try? body.section(planeThrough: frame.origin, normal: frame.normal)
            cuts[id] = .some(made)
            return made
        }
    }

    /// What cutting a body with a sketch's plane gives, as projections can bring it in: one snap for every curve of the
    /// cut that has some length in the sketch (a straight one, a circle or arc, or any other curve as Bézier pieces), named
    /// `sectionPrefix` + the section curve's name. Empty when the plane misses the body.
    public static func sectionSnaps(of body: KBody, id: String, frame: Frame) -> [ModelSnap] {
        guard let cut = try? body.section(planeThrough: frame.origin, normal: frame.normal) else { return [] }
        return cut.edgeNames.compactMap { name in
            let inner = EdgeRef(body: id, edge: name)
            guard var snap = sectionSnap(cut, inner, frame: frame) else { return nil }
            snap.edge = EdgeRef(body: id, edge: sectionPrefix + name)
            return snap
        }
    }

    /// One curve of a section as a snap (see `sectionSnaps`): nil for one that lands as a point.
    static func sectionSnap(_ cut: KBody, _ edge: EdgeRef, frame: Frame) -> ModelSnap? {
        if let e = try? cut.edgeEnds(edge.edge) {
            func local(_ w: SIMD3<Double>) -> SIMD2<Double> { SIMD2(simd_dot(w - frame.origin, frame.xAxis), simd_dot(w - frame.origin, frame.yAxis)) }
            let a = local(e.start), b = local(e.end)
            return simd_distance(a, b) > 1e-6 ? ModelSnap(edge: edge, start: a, end: b) : nil
        }
        if let round = roundEdgeSnap(cut, edge: edge, frame: frame) { return round }
        if let chain = curveChain(cut, edge: edge, frame: frame) { return ModelSnap(edge: edge, start: chain[0], end: chain[chain.count - 1], chain: chain) }
        return nil
    }

    /// Puts one projection where its edge (or sketch curve) is now; throws when that edge can't be found.
    static func followProjection(_ p: SketchProjection, in sketch: inout Sketch, frame: Frame, _ r: RegenResult,
                                 cuts: SectionCache = SectionCache()) throws {
        func place(_ id: EntityID, _ uv: SIMD2<Double>) {
            guard let i = sketch.points.firstIndex(where: { $0.id == id }) else { return }
            sketch.points[i].x = uv.x; sketch.points[i].y = uv.y; sketch.points[i].fixed = true
        }
        // A curve of another sketch: the "body" is that sketch (a sketch makes no body, so the two can't be confused).
        if r.body(p.edge.body) == nil, let source = r.sketches[p.edge.body] {
            guard let snap = sketchCurveSnap(source, edge: p.edge, frame: frame, pieces: p.chainPoints.map { ($0.count - 1) / 3 },
                                             straight: p.chainPoints == nil && p.center == nil) else {
                throw KernelError(message: "a projected sketch curve is gone, or no longer lands in this sketch the way it did (project it again)")
            }
            if let ids = p.chainPoints {
                guard let chain = snap.chain, chain.count == ids.count else {
                    throw KernelError(message: "a projected sketch curve no longer lands in this sketch the way it did (project it again)")
                }
                for (id, q) in zip(ids, chain) { place(id, q) }
            } else if let center = p.center {
                guard let mid = snap.center else {
                    throw KernelError(message: "a projected circle's sketch no longer faces this sketch (project it again)")
                }
                place(center, mid); place(p.start, snap.start); place(p.end, snap.end)
                if let i = sketch.curves.firstIndex(where: { $0.id == p.line }), case .circle(let c, _) = sketch.curves[i].geometry {
                    sketch.curves[i].geometry = .circle(center: c, radius: simd_length(snap.start - mid))
                }
            } else {
                place(p.start, snap.start); place(p.end, snap.end)
            }
            return
        }
        guard var body = r.body(p.edge.body) else {
            throw KernelError(message: "the body with the projected edge \(p.edge.edge) is missing")
        }
        var edge = p.edge
        if edge.edge.hasPrefix(sectionPrefix) {
            // A curve where the sketch plane cuts the body (Intersect): the same piece of the cut, found by the face it lies on.
            guard let cut = cuts.cut(edge.body, of: body, frame: frame) else {
                throw KernelError(message: "the sketch plane no longer cuts the body \(edge.body)")
            }
            body = cut
            edge = EdgeRef(body: edge.body, edge: String(edge.edge.dropFirst(sectionPrefix.count)))
        }
        if let ids = p.chainPoints {
            guard let chain = curveChain(body, edge: edge, frame: frame, pieces: (ids.count - 1) / 3), chain.count == ids.count else {
                throw KernelError(message: "projected edge not found or no longer curved the same way: \(edge.edge)")
            }
            for (id, q) in zip(ids, chain) { place(id, q) }
            return
        }
        if let center = p.center {
            guard let snap = roundEdgeSnap(body, edge: edge, frame: frame), let mid = snap.center else {
                throw KernelError(message: "projected edge not found or no longer circular: \(edge.edge)")
            }
            place(center, mid); place(p.start, snap.start); place(p.end, snap.end)
            if let i = sketch.curves.firstIndex(where: { $0.id == p.line }), case .circle(let c, _) = sketch.curves[i].geometry {
                sketch.curves[i].geometry = .circle(center: c, radius: simd_length(snap.start - mid))
            }
            return
        }
        guard let ends = try? body.edgeEnds(edge.edge) else {
            throw KernelError(message: "projected edge not found: \(edge.edge)")
        }
        func local(_ w: SIMD3<Double>) -> SIMD2<Double> { SIMD2(simd_dot(w - frame.origin, frame.xAxis), simd_dot(w - frame.origin, frame.yAxis)) }
        place(p.start, local(ends.start)); place(p.end, local(ends.end))
    }

    /// A solved sketch's profiles on a plane.
    static func sketchResult(_ solved: Sketch, solve: SolveResult, frame: Frame, parameters: ParameterValues) throws -> SketchResult {
        let ks = try KSketch(frame: frame)
        for c in solved.curves where !c.construction { try add(c, of: solved, to: ks) }
        // Text: every letter contour's pieces share a tag, so a letter is one profile.
        for t in solved.texts {
            for (n, contour) in t.contours(in: solved, parameters: parameters).enumerated() {
                let tag = "\(t.id)#\(n)"
                for seg in contour {
                    if seg.count == 2 { try ks.addLine(tag, seg[0], seg[1]) } else { try ks.addBezier(tag, seg) }
                }
            }
        }
        let regions = try ks.buildRegions()
        let meshes = regions.map { (try? ks.regionMesh($0.index)) ?? Mesh.empty }
        return SketchResult(frame: frame, solved: solved, solve: solve, regions: regions, regionMeshes: meshes,
                            kernelSketch: ks)
    }

    static func sketchResult(_ id: FeatureID, _ r: RegenResult) throws -> SketchResult {
        guard let sk = r.sketches[id] else { throw KernelError(message: "its sketch failed or is missing") }
        return sk
    }

    /// A reference to a region of a built sketch, which finds it again after the sketch has changed or moved.
    public static func reference(to region: KSketch.Region, in sk: SketchResult) -> ProfileRef {
        ProfileRef(curves: region.tags.split(separator: ",").map(String.init), hintU: region.sample.x, hintV: region.sample.y,
                   sides: sides(of: region, in: sk))
    }

    /// Which side of its straight and round curves a region lies on (see `ProfileRef.sides`).
    static func sides(of region: KSketch.Region, in sk: SketchResult) -> [EntityID: Bool] {
        var out: [EntityID: Bool] = [:]
        func at(_ id: EntityID) -> SIMD2<Double>? { sk.solved.point(id).map { SIMD2($0.x, $0.y) } }
        for id in region.tags.split(separator: ",").map(String.init) {
            switch sk.solved.curve(id)?.geometry {
            case .line(let a, let b)?:
                guard let a = at(a), let b = at(b) else { continue }
                let along = b - a, to = region.sample - a
                out[id] = along.x * to.y - along.y * to.x > 0
            case .circle(let c, let radius)?:
                if let c = at(c) { out[id] = vlength(region.sample - c) < radius }
            case .arc(let c, let start, _)?:
                if let c = at(c), let start = at(start) { out[id] = vlength(region.sample - c) < vlength(start - c) }
            default: continue
            }
        }
        return out
    }

    /// Writes down which side of its curves every older reference means, while `result` still shows the sketches as they were
    /// picked. Only where it matters: several regions with the same curves.
    public static func learnSides(_ doc: inout CADDocument, from result: RegenResult) {
        for i in doc.features.indices {
            func learned(_ refs: [ProfileRef], _ sketch: FeatureID) -> [ProfileRef] {
                guard refs.contains(where: { $0.sides == nil }), let sk = result.sketches[sketch] else { return refs }
                return zip(refs, regions(refs, in: sk)).map { ref, region in
                    guard ref.sides == nil, let region, region.tags == ref.tagString, sk.regions.filter({ $0.tags == region.tags }).count > 1 else { return ref }
                    return reference(to: region, in: sk)
                }
            }
            switch doc.features[i].kind {
            case .extrude(var f): f.profiles = learned(f.profiles, f.sketch); doc.features[i].kind = .extrude(f)
            case .project(var f): f.profiles = learned(f.profiles, f.sketch); doc.features[i].kind = .project(f)
            case .revolve(var f): f.profiles = learned(f.profiles, f.sketch); doc.features[i].kind = .revolve(f)
            case .sweep(var f): f.profiles = learned(f.profiles, f.sketch); doc.features[i].kind = .sweep(f)
            case .twistSweep(var f): f.profiles = learned(f.profiles, f.sketch); doc.features[i].kind = .twistSweep(f)
            case .loft(var f):
                f.sections = f.sections.map { var s = $0; s.profile = learned([s.profile], s.sketch)[0]; return s }
                doc.features[i].kind = .loft(f)
            default: continue
            }
        }
    }

    /// The region a profile reference means, as the sketch is now. Sketch edits change the curves
    /// around a region all the time (rounding a corner adds an arc, trimming splits a line,
    /// redrawing gives new ids), so an exact match comes first (of several with the same curves the one on
    /// the same side of them, then the nearest to where it was picked), then the region that kept most of its
    /// curves (of several, one on the same side of them, then the one that contains the point that was picked:
    /// a shape drawn inside the region often covers that point, and is not what was picked), then, when none is left
    /// of them to speak of, the region that contains the point; nil if nothing is close.
    public static func region(_ ref: ProfileRef, in sk: SketchResult) -> KSketch.Region? { region(ref, in: sk, taken: []) }

    /// `taken`: regions other references of the same feature mean already, by index, left to them while there is another.
    private static func region(_ ref: ProfileRef, in sk: SketchResult, taken: Set<Int>) -> KSketch.Region? {
        let hint = SIMD2(ref.hintU, ref.hintV)
        var same = sk.regions.filter { $0.tags == ref.tagString }
        if same.count > 1 {
            let free = same.filter { !taken.contains($0.index) }
            if !free.isEmpty { same = free }
            if let sides = ref.sides {
                let fits = same.map { r in sides.count { self.sides(of: r, in: sk)[$0.key] == $0.value } }, most = fits.max() ?? 0
                same = zip(same, fits).filter { $0.1 == most }.map(\.0)
            }
        }
        if let exact = same.min(by: { vlength($0.sample - hint) < vlength($1.sample - hint) }) { return exact }
        // Regions never overlap, so at most one contains the picked point.
        let around = sk.regions.first { sk.kernelSketch.regionContains($0.index, hint) }
        let wanted = Set(ref.curves)
        let shared = sk.regions.map { r -> (kept: Int, overlap: Double) in
            let tags = Set(r.tags.split(separator: ",").map(String.init)), kept = tags.intersection(wanted).count
            return (kept, Double(kept) / Double(max(tags.union(wanted).count, 1)))
        }
        guard let most = shared.map(\.kept).max(), most > 0 else { return around }
        /// How good a match a region with that many of the curves is: the first number that differs decides.
        func rank(_ r: KSketch.Region, _ overlap: Double) -> (Int, Int, Int, Double, Double) {
            let same = ref.sides.map { sides in let now = self.sides(of: r, in: sk); return sides.count { now[$0.key] == $0.value } } ?? 0
            return (taken.contains(r.index) ? 0 : 1, same, r.index == around?.index ? 1 : 0, overlap, -vlength(r.sample - hint))
        }
        let ranked = zip(sk.regions, shared).filter { $0.1.kept == most }.map { (region: $0.0, overlap: $0.1.overlap, rank: rank($0.0, $0.1.overlap)) }
        guard let best = ranked.max(by: { $0.rank < $1.rank }) else { return around }
        // Kept by a curve or two of many, it may be another shape altogether.
        if best.region.index == around?.index || best.overlap >= 1.0 / 3 || 2 * most >= wanted.count { return best.region }
        return around
    }

    /// The regions several references of one feature mean: two with the same curves never mean the same one while there are two.
    static func regions(_ refs: [ProfileRef], in sk: SketchResult) -> [KSketch.Region?] {
        var taken = Set<Int>()
        return refs.map { ref in
            let found = region(ref, in: sk, taken: taken)
            if let found { taken.insert(found.index) }
            return found
        }
    }

    static func profiles(_ refs: [ProfileRef], in sk: SketchResult) throws -> [KProfile] {
        var used = Set<Int>()  // two old profiles can now be one region (the line between them was deleted)
        return try regions(refs, in: sk).compactMap { region in
            guard let region else {
                throw KernelError(message: "a profile it used no longer exists · double-click it in the timeline to pick again")
            }
            guard used.insert(region.index).inserted else { return nil }
            return try sk.kernelSketch.profile(region.index)
        }
    }

    /// A path through sketch curves (construction curves included), from the solved sketch.
    static func path(_ ref: CurveRef, _ r: RegenResult) throws -> (path: KPath, frame: Frame) {
        let sk = try sketchResult(ref.sketch, r)
        let ks = try KSketch(frame: sk.frame)
        for id in ref.curves {
            guard let c = sk.solved.curve(id) else { throw KernelError(message: "a path curve was deleted from its sketch") }
            try add(c, of: sk.solved, to: ks)
        }
        return (try ks.path(ref.curves), sk.frame)
    }

    static func add(_ c: SketchCurve, of solved: Sketch, to ks: KSketch) throws {
        switch c.geometry {
        case .line(let a, let b):
            guard let pa = solved.point(a), let pb = solved.point(b) else { return }
            try ks.addLine(c.id, pa.position, pb.position)
        case .circle(let center, let radius):
            guard let pc = solved.point(center) else { return }
            try ks.addCircle(c.id, center: pc.position, radius: radius)
        case .arc(let center, let s, let e):
            guard let pc = solved.point(center), let ps = solved.point(s), let pe = solved.point(e) else { return }
            let a0 = atan2(ps.y - pc.y, ps.x - pc.x), a1 = atan2(pe.y - pc.y, pe.x - pc.x)
            try ks.addArc(c.id, center: pc.position, radius: vlength(ps.position - pc.position), from: a0, to: a1)
        case .bezier:
            let poles = solved.pointIDs(of: c).compactMap { solved.point($0)?.position }
            guard poles.count == 4 else { return }
            try ks.addBezier(c.id, poles)
        case .ellipse(let center, let major, let minor):
            guard let pc = solved.point(center), let pu = solved.point(major), let pv = solved.point(minor) else { return }
            // Four cubic Béziers, a quarter turn each. An affine image of a circle's Béziers is the ellipse's, so
            // the handles are taken in the ellipse's own frame; they share the curve's tag, so it is one profile.
            let o = pc.position, u = pu.position - o, v = pv.position - o
            let k = 4.0 / 3.0 * tan(.pi / 8)  // handle length for a quarter turn of a unit circle
            func point(_ t: Double) -> SIMD2<Double> { o + u * cos(t) + v * sin(t) }
            func slope(_ t: Double) -> SIMD2<Double> { -u * sin(t) + v * cos(t) }
            for quarter in 0..<4 {
                let t0 = Double(quarter) * .pi / 2, t1 = t0 + .pi / 2
                try ks.addBezier(c.id, [point(t0), point(t0) + slope(t0) * k, point(t1) - slope(t1) * k, point(t1)])
            }
        }
    }

    /// Adds a feature's solid as a new body, or joins/cuts/intersects it with the target body.
    static func combine(_ tool: KBody, _ operation: BodyOperation, target: FeatureID?, _ feature: Feature,
                        _ r: inout RegenResult) throws {
        // A target that is gone falls back to the newest body, as it always did.
        var targets: [FeatureID]?
        if let target {
            targets = [r.bodies.contains { $0.id == target } ? target : r.newest.map { r.bodies[$0].id } ?? target]
        }
        try combine(tool, operation, targets: targets, feature, &r)
    }

    /// As above for a list of bodies to work on; nil = automatic (a cut goes through every body it reaches, a join
    /// or intersect takes the newest body). A join with several bodies merges them, and the tool, into the first.
    static func combine(_ tool: KBody, _ operation: BodyOperation, targets: [FeatureID]?, _ feature: Feature,
                        _ r: inout RegenResult) throws {
        if operation == .newBody {
            r.bodies.append(BodyResult(id: feature.id, name: r.bodyName(from: feature), body: tool))
            return
        }
        r.toolRecords[feature.id] = ToolRecord(tool: tool, operation: operation, targets: targets)
        let verb = operation.rawValue.lowercased()
        var chosen: [Int]
        if let targets {
            chosen = r.bodies.indices.filter { targets.contains(r.bodies[$0].id) }
            guard !chosen.isEmpty else {
                throw KernelError(message: targets.isEmpty ? "pick the bodies to \(verb)" : "the bodies to \(verb) are missing")
            }
        } else if operation == .cut {
            guard !r.bodies.isEmpty else { throw KernelError(message: "no body to cut") }
            chosen = r.bodies.indices.filter { !r.boltBodies.contains(r.bodies[$0].id) }
        } else {
            guard let newest = r.newest else { throw KernelError(message: "no body to \(verb)") }
            chosen = [newest]
        }
        switch operation {
        case .cut:
            guard let tb = tool.bounds else { return }
            chosen = chosen.filter { i in r.bodies[i].body.bounds.map { overlaps($0, tb) } ?? false }
            for i in chosen {
                let whole = r.bodies[i].body
                let cut = try whole.boolean(tool, SK_CUT)
                if cut.isEmpty { throw KernelError(message: "the cut removes all of \(r.bodies[i].name)") }
                if tookAway(cut, from: whole) { r.workingCuts.insert(feature.id) }
                r.bodies[i].body = cut
            }
            if r.workingCuts.contains(feature.id) { r.idleCuts.remove(feature.id) } else { r.idleCuts.insert(feature.id) }
            r.affectedBodies[feature.id] = chosen.map { r.bodies[$0].id }
        case .intersect:
            for i in chosen {
                let common = try r.bodies[i].body.boolean(tool, SK_COMMON)
                if common.isEmpty { throw KernelError(message: "the new shape doesn't overlap \(r.bodies[i].name)") }
                r.bodies[i].body = common
            }
            r.affectedBodies[feature.id] = chosen.map { r.bodies[$0].id }
        default:
            let first = chosen[0]
            var joined = try r.bodies[first].body.boolean(tool, SK_FUSE)
            for i in chosen.dropFirst() { joined = try joined.boolean(r.bodies[i].body, SK_FUSE) }
            r.bodies[first].body = joined
            r.affectedBodies[feature.id] = chosen.map { r.bodies[$0].id }
            for i in chosen.dropFirst().reversed() { r.bodies.remove(at: i) }
        }
    }

    /// Whether a cut took anything away: a tool that only touches the body leaves it as it was. The volume takes long on a threaded
    /// body, so it is measured only when the faces don't tell.
    static func tookAway(_ cut: KBody, from whole: KBody) -> Bool {
        cut.faceNames.count != whole.faceNames.count || cut.volume < whole.volume - 1e-6
    }

    static func extrude(_ f: ExtrudeFeature, _ feature: Feature, _ r: inout RegenResult) throws {
        /// One thing to extrude: profiles on a plane, and the body (for a face) it grows on.
        struct Job { var profiles: [KProfile]; var normal: SIMD3<Double>; var planeOrigin: SIMD3<Double>; var body: FeatureID? }
        var jobs: [Job] = []
        if f.face != nil {
            // Every face is read before any is pulled: the first join changes the body the others are read from.
            var inputs: [FeatureID: KBody] = [:]
            for face in f.allFaces {
                guard let body = r.body(face.body) else { throw KernelError(message: "the body with that face is missing") }
                inputs[face.body] = inputs[face.body] ?? body
                let frame = try body.faceFrame(face.face)
                jobs.append(Job(profiles: [try body.faceProfile(face.face)], normal: frame.normal, planeOrigin: frame.origin, body: face.body))
            }
            r.featureInputs[feature.id] = inputs  // the faces move once extruded; the handle stays on the inputs
        } else {
            let sk = try sketchResult(f.sketch, r)
            jobs = [Job(profiles: try Self.profiles(f.profiles, in: sk), normal: sk.frame.normal, planeOrigin: sk.frame.origin, body: nil)]
        }

        let p = r.parameters
        var tools: [(KBody, FeatureID?)] = []
        for job in jobs {
            let normal = job.normal, planeOrigin = job.planeOrigin
            let dir = f.flipped ? -normal : normal
            var origin = planeOrigin  // where the extrude starts: the sketch plane, or the face it starts from
            var startOffset = 0.0  // along `dir`, from the sketch plane to the face the extrude starts on
            if let ref = f.start, f.face == nil {
                guard let body = r.body(ref.body) else { throw KernelError(message: "the body with the face to start from is missing") }
                let face: Frame
                do { face = try body.faceFrame(ref.face) } catch { throw KernelError(message: "the face to start from is gone or isn't flat") }
                guard abs(simd_dot(face.normal, normal)) > 0.9999 else {
                    throw KernelError(message: "the face to start from isn't parallel to the sketch")
                }
                startOffset = simd_dot(face.origin - planeOrigin, dir)
                origin += dir * startOffset
                r.extrudeStarts[feature.id] = simd_dot(face.origin - planeOrigin, normal)
            }
            var distance: Double, back: Double
            switch f.extent {
            case .distance(let d): distance = try p.value(of: d, kind: .length); back = 0
            case .symmetric(let d): distance = try p.value(of: d, kind: .length) / 2; back = distance
            case .twoSides(let d, let b): distance = try p.value(of: d, kind: .length); back = try p.value(of: b, kind: .length)
            case .throughAll:
                // Past the farthest corner of any body, measured along the direction.
                let boxes = r.bodies.compactMap { $0.body.bounds }
                guard !boxes.isEmpty else { throw KernelError(message: "there's no body to go through") }
                var far = 0.0
                for b in boxes {
                    for c in 0..<8 {
                        let corner = SIMD3(c & 1 == 0 ? b.min.x : b.max.x, c & 2 == 0 ? b.min.y : b.max.y, c & 4 == 0 ? b.min.z : b.max.z)
                        far = max(far, simd_dot(corner - origin, dir))
                    }
                }
                guard far > 1e-4 else { throw KernelError(message: "every body is behind the sketch · flip the direction") }  // boxes carry a hair of tolerance
                distance = far + 1; back = 0
            case .toFace(let ref):
                guard let body = r.body(ref.body) else { throw KernelError(message: "the body with the face to extrude to is missing") }
                let face: Frame
                do { face = try body.faceFrame(ref.face) } catch { throw KernelError(message: "the face to extrude to is gone or isn't flat") }
                guard abs(simd_dot(face.normal, normal)) > 0.9999 else {
                    throw KernelError(message: "the face to extrude to isn't parallel to the sketch")
                }
                distance = simd_dot(face.origin - origin, dir); back = 0
                guard distance > 1e-9 else { throw KernelError(message: "the face is behind the sketch · flip the direction") }
            }
            let taper = try f.taper.map { try p.value(of: $0, kind: .angle) } ?? 0
            guard abs(taper) < 89.0 * .pi / 180 else { throw KernelError(message: "the taper angle must be under 90°") }
            tools.append((try KBody.extrude(job.profiles, direction: dir, distance: distance, back: back, taper: taper,
                                            startOffset: startOffset, featureID: feature.id), job.body))
        }
        let oneBody = Set(tools.compactMap(\.1)).count <= 1
        for (tool, body) in tools {
            if let targets = f.targets {
                try combine(tool, f.operation, targets: targets, feature, &r)
            } else {
                try combine(tool, f.operation, target: oneBody ? (f.target ?? body) : body, feature, &r)
            }
        }
    }

    /// The revolve axis in world space.
    public static func axis(_ a: AxisRef, sketch sk: SketchResult) throws -> (origin: SIMD3<Double>, direction: SIMD3<Double>) {
        switch a {
        case .x: return (.zero, SIMD3(1, 0, 0))
        case .y: return (.zero, SIMD3(0, 1, 0))
        case .z: return (.zero, SIMD3(0, 0, 1))
        case .sketchX: return (sk.frame.origin, sk.frame.xAxis)
        case .sketchY: return (sk.frame.origin, sk.frame.yAxis)
        case .line(let id):
            guard let (a, b) = sk.solved.lineEnds(id) else { throw KernelError(message: "the axis line was deleted") }
            let pa = sk.frame.point(a.x, a.y), pb = sk.frame.point(b.x, b.y)
            let d = pb - pa, len = (d * d).sum().squareRoot()
            guard len > 1e-9 else { throw KernelError(message: "the axis line has no length") }
            return (pa, d / len)
        }
    }

    static func revolve(_ f: RevolveFeature, _ feature: Feature, _ r: inout RegenResult) throws {
        let sk = try sketchResult(f.sketch, r)
        let profiles = try profiles(f.profiles, in: sk)
        let ax = try axis(f.axis, sketch: sk)
        let angle = try r.parameters.value(of: f.angle, kind: .angle)
        let tool = try KBody.revolve(profiles, axisOrigin: ax.origin, axisDirection: ax.direction, angle: angle,
                                     featureID: feature.id)
        try combine(tool, f.operation, target: f.target, feature, &r)
    }

    static func sweep(_ f: SweepFeature, _ feature: Feature, _ r: inout RegenResult) throws {
        let sk = try sketchResult(f.sketch, r)
        let profiles = try profiles(f.profiles, in: sk)
        let twist = try f.twist.map { try r.parameters.value(of: $0, kind: .angle) } ?? 0
        let tool = try KBody.sweep(profiles, along: try path(f.path, r).path, twist: twist, featureID: feature.id)
        if let targets = f.targets {
            try combine(tool, f.operation, targets: targets, feature, &r)
        } else {
            try combine(tool, f.operation, target: f.target, feature, &r)
        }
    }

    static func loft(_ f: LoftFeature, _ feature: Feature, _ r: inout RegenResult) throws {
        guard f.sections.count >= 2 else { throw KernelError(message: "a loft needs at least two profiles") }
        let profiles = try f.sections.map { s in try Self.profiles([s.profile], in: try sketchResult(s.sketch, r))[0] }
        let tool = if let along = f.path {
            try KBody.loft(profiles, along: try path(along, r).path, featureID: feature.id)
        } else {
            try KBody.loft(profiles, ruled: f.ruled, featureID: feature.id)
        }
        try combine(tool, f.operation, target: f.target, feature, &r)
    }

    static func twistSweep(_ f: TwistSweepFeature, _ feature: Feature, _ r: inout RegenResult) throws {
        let sk = try sketchResult(f.sketch, r)
        let profiles = try profiles(f.profiles, in: sk)
        let p = r.parameters
        let distance = try p.value(of: f.distance, kind: .length)
        guard distance > 1e-9 else { throw KernelError(message: "the length of a twist sweep has to be more than zero") }
        let start = try p.value(of: f.startAngle, kind: .angle), end = try p.value(of: f.endAngle, kind: .angle)
        let curve = try p.value(of: f.curve, kind: .none)
        guard curve > 1e-6, curve < 1e6 else { throw KernelError(message: "the twist curve has to be more than zero (1 turns evenly)") }
        let shift = try p.value(of: f.shiftU, kind: .length) * sk.frame.xAxis + p.value(of: f.shiftV, kind: .length) * sk.frame.yAxis
        var pivot: SIMD3<Double>?
        if f.pivotU != nil || f.pivotV != nil {
            pivot = sk.frame.point(try f.pivotU.map { try p.value(of: $0, kind: .length) } ?? 0,
                                   try f.pivotV.map { try p.value(of: $0, kind: .length) } ?? 0)
        }
        // A section about every 3° of turn is smooth enough that the loft through them is not visibly faceted.
        let sections = min(max(Int((abs(end - start) * 180 / .pi / 3).rounded(.up)), 8), 80)
        // The turn is always about the sketch's normal, so a positive angle is counter-clockwise seen from the sketch's front
        // whichever way the sweep runs; a flipped sweep just goes the other way along the normal.
        let tool = try KBody.twistSweep(profiles, direction: sk.frame.normal, distance: f.flipped ? -distance : distance, pivot: pivot,
                                        startAngle: start, endAngle: end, power: curve, shift: shift, sections: sections,
                                        featureID: feature.id)
        if let targets = f.targets {
            try combine(tool, f.operation, targets: targets, feature, &r)
        } else {
            try combine(tool, f.operation, target: f.target, feature, &r)
        }
    }

    static func targetIndex(_ target: FeatureID?, _ r: RegenResult) throws -> Int {
        guard let i = target.flatMap({ t in r.bodies.firstIndex { $0.id == t } }) ?? r.newest
        else { throw KernelError(message: "there is no body to add it to") }
        return i
    }

    /// Grows the rib on its target body. Without a target it goes on the body the rib adds the most to: the newest
    /// body is not necessarily the one the line was drawn against (a lid made after the box it closes), and a body
    /// the line cannot reach is simply not a candidate.
    static func rib(_ f: RibFeature, _ feature: Feature, _ r: inout RegenResult) throws {
        let candidates = f.target != nil ? [try targetIndex(f.target, r)] : r.bodies.indices.reversed().filter { !r.boltBodies.contains(r.bodies[$0].id) }
        guard !candidates.isEmpty else { throw KernelError(message: "there is no body to add it to") }
        let thickness = try r.parameters.value(of: f.thickness, kind: .length)
        let path = try path(f.path, r).path
        var best: (index: Int, body: KBody, gain: Double)?
        var failures: [(body: String, reason: String)] = []
        for i in candidates {
            do {
                let grown = try r.bodies[i].body.rib(along: path, thickness: thickness, featureID: feature.id)
                let gain = grown.volume - r.bodies[i].body.volume
                if best == nil || gain > best!.gain * (1 + 1e-9) { best = (i, grown, gain) }
            } catch {
                let text = (error as? KernelError)?.message ?? "\(error)"
                failures.append((r.bodies[i].name, text.hasPrefix("rib: ") ? String(text.dropFirst(5)) : text))
            }
        }
        guard let best else {
            // With a target there is one reason; without one, each body says why the line does not close it off.
            if failures.count == 1 { throw KernelError(message: failures[0].reason) }
            throw KernelError(message: "the line closes off none of the bodies. "
                              + failures.map { "\($0.body): \($0.reason)" }.joined(separator: " · "))
        }
        r.bodies[best.index].body = best.body
    }

    /// Where a hole's top centre is: (u, v) in its face's frame, drilling against the face normal.
    /// On a finished build pass the hole's feature id: its face is then taken as it was before the cut, because the
    /// cut can merge it with a coplanar neighbour and leave the finished body without a face of that name.
    public static func holeFrame(_ f: HoleFeature, _ r: RegenResult, before id: FeatureID? = nil) throws -> Frame {
        try holeFrameAndLift(f, r, before: id, reach: 0).frame
    }

    /// The hole's frame on its face (on a curved face, on the surface with the normal there) and how far a curved surface
    /// rises above the frame's plane within `reach`.
    static func holeFrameAndLift(_ f: HoleFeature, _ r: RegenResult, before id: FeatureID? = nil, reach: Double) throws -> (frame: Frame, lift: Double) {
        guard let body = id.flatMap({ r.featureInputs[$0]?[f.face.body] }) ?? r.body(f.face.body) else {
            throw KernelError(message: "the body with the hole's face is missing")
        }
        let at = try place(of: f, on: body, r.parameters)
        return try body.holeFrame(f.face.face, u: at.x, v: at.y, reach: reach)
    }

    /// Where on its face a step is, in the face's own (u, v).
    public static func place(of f: some PlacedOnFace, on body: KBody, _ p: ParameterValues) throws -> SIMD2<Double> {
        let at = SIMD2(try p.value(of: f.u, kind: .length), try p.value(of: f.v, kind: .length))
        guard f.fromPart == true else { return at }
        let frame = try body.faceFrame(f.face.face)
        return at - SIMD2((frame.origin * frame.xAxis).sum(), (frame.origin * frame.yAxis).sum())
    }

    static func hole(_ f: HoleFeature, _ feature: Feature, _ r: inout RegenResult) throws {
        guard let i = r.bodies.firstIndex(where: { $0.id == f.face.body }) else {
            throw KernelError(message: "the body with the hole's face is missing")
        }
        let p = r.parameters
        var reach = try p.value(of: f.diameter, kind: .length) / 2
        if f.kind != .simple { reach = max(reach, try p.value(of: f.headDiameter, kind: .length) / 2) }
        // On a curved face the tool starts `lift` above the surface point, so a concave surface leaves no skin over it.
        let (frame0, lift) = try holeFrameAndLift(f, r, reach: reach)
        var frame = frame0
        frame.origin += lift * frame.normal
        let depth: Double
        if let d = f.depth {
            depth = try p.value(of: d, kind: .length) + lift
        } else if let b = r.bodies[i].body.bounds {  // through all: longer than the body is wide
            let d = b.max - b.min
            depth = (d * d).sum().squareRoot() * 2 + 1 + lift
        } else {
            throw KernelError(message: "the body is empty")
        }
        let kind: KHole
        switch f.kind {
        case .simple: kind = .simple
        case .counterbore: kind = .counterbore(diameter: try p.value(of: f.headDiameter, kind: .length),
                                               depth: try p.value(of: f.headDepth, kind: .length) + lift)
        case .countersink:
            let angle = try p.value(of: f.headAngle, kind: .angle)
            kind = .countersink(diameter: try p.value(of: f.headDiameter, kind: .length) + 2 * lift * tan(angle / 2), angle: angle)
        }
        let tip = f.depth == nil ? 0 : try p.value(of: f.tipAngle, kind: .angle)
        let tool = try KBody.hole(at: frame, kind, diameter: try p.value(of: f.diameter, kind: .length), depth: depth,
                                  tipAngle: tip, featureID: feature.id)
        // The face as it was before the cut: its centre doesn't move with the hole (see the move dot).
        let whole = r.bodies[i].body
        r.featureInputs[feature.id] = [f.face.body: whole]
        r.bodies[i].body = try whole.boolean(tool, SK_CUT)
        // A part made smaller can leave the hole beside it.
        if tookAway(r.bodies[i].body, from: whole) { r.workingCuts.insert(feature.id) } else { r.idleCuts.insert(feature.id) }
        r.toolRecords[feature.id] = ToolRecord(tool: tool, operation: .cut, targets: [f.face.body])  // so a pattern can repeat it
    }

    static func thread(_ f: ThreadFeature, _ feature: Feature, _ r: inout RegenResult) throws {
        let length = try f.length.map { try r.parameters.value(of: $0, kind: .length) }
        if let length, length <= 0 { throw KernelError(message: "the thread length must be positive") }
        if f.faces.count > 1, !f.plain, threadTogether(f, feature, length: length, &r) { return }
        for (n, face) in f.faces.enumerated() {
            var spec = f.spec(at: n)
            guard let i = r.bodies.firstIndex(where: { $0.id == face.body }) else {
                throw KernelError(message: "the body with the thread's face is missing")
            }
            // A hole whose diameter comes from a parameter can change size under the thread: when the stored size no
            // longer suits the face, the thread is fitted to the face's present diameter instead of failing.
            if let cylinder = try? r.bodies[i].body.faceCylinder(face.face, flipped: f.flipped),
               let stored = try? f.size(of: spec, r.parameters),
               !ThreadFit.suits(stored, radius: cylinder.radius, isHole: cylinder.isHole),
               // Only a face that has drifted from its size; a plainly wrong pick (M20 on a Ø8 shaft) is still an error.
               (0.5...2).contains(2 * cylinder.radius / stored.diameter) {
                spec = ThreadSpec.suggested(forDiameter: 2 * cylinder.radius, hole: cylinder.isHole)
            }
            let size: ThreadSize
            do { size = try f.size(of: spec, r.parameters) } catch { throw KernelError(message: "\(error)") }
            let diameter = try f.modeledDiameter(of: size, r.parameters)
            let form: ThreadFeature.Form?
            do { form = try f.form(pitch: size.pitch, r.parameters) } catch { throw KernelError(message: "\(error)") }
            if diameter <= size.pitch * 1.2 { throw KernelError(message: "the tolerance offset leaves the thread too thin") }
            // The body as it was: the faces (and so the length handle) are found on it.
            if r.featureInputs[feature.id]?[face.body] == nil {
                r.featureInputs[feature.id, default: [:]][face.body] = r.bodies[i].body
            }
            // The first face names its new faces after the feature, the rest "<id>.2", "<id>.3"...
            let body = r.bodies[i].body
            if f.plain {
                r.bodies[i].body = try plainThread(body, face.face, diameter: diameter, depth: form?.depth ?? 0.613435 * size.pitch, length: length, flipped: f.flipped,
                                                   id: n == 0 ? feature.id : "\(feature.id).\(n + 1)")
                continue
            }
            do {
                r.bodies[i].body = try body.thread(face: face.face, majorDiameter: diameter, pitch: size.pitch,
                                                   length: length, flipped: f.flipped, leftHanded: f.leftHanded, linedUp: f.linedUp,
                                                   starts: f.starts, form: form, offset: (diameter - size.diameter) / 2,
                                                   featureID: n == 0 ? feature.id : "\(feature.id).\(n + 1)")
            } catch let error as KernelError {
                throw KernelError(message: error.message + threadSizeHint(f, spec, size, body: body, face: face.face, length: length, r))
            }
        }
    }

    /// `ThreadFeature.plain`: the threaded length as a plain round face, a rod's at the thread's root and a hole's at its major diameter. The
    /// new face is named after the feature, as a thread's are.
    private static func plainThread(_ body: KBody, _ face: String, diameter: Double, depth: Double, length: Double?, flipped: Bool,
                                    id: String) throws -> KBody {
        let round = try body.faceCylinder(face, flipped: flipped)
        let along = min(length ?? round.length, round.length)
        let across = simd_cross(round.direction, abs(round.direction.x) < 0.9 ? SIMD3(1, 0, 0) : SIMD3(0, 1, 0))
        let frame = Frame(origin: round.start, normal: round.direction, xAxis: simd_normalize(across))
        func rod(_ d: Double, _ id: String) throws -> KBody { try KBody.primitive(.cylinder(diameter: d, height: along), on: frame, featureID: id) }
        if round.isHole {
            return diameter > 2 * round.radius + 0.01 ? try body.boolean(rod(diameter, id), SK_CUT) : body
        }
        // (The root of a metric thread lies 0.61 of its pitch in.)
        let root = min(diameter, 2 * round.radius) - 2 * depth
        guard root > 0.5 else { return body }
        return try body.boolean(rod(2 * round.radius + 0.1, "\(id).outside").boolean(rod(root, id), SK_CUT), SK_CUT)
    }

    /// All of the feature's faces in one go, when they are on one body: a thread is mostly the time it takes to go through
    /// the whole body, so one pass for the four holes of a feature takes about as long as one for a single hole. False
    /// when it can't be done (the faces are on different bodies, the threads reach each other, a size or a thread
    /// fails); nothing has then been changed, and the faces are threaded one at a time, which also tells what is wrong.
    private static func threadTogether(_ f: ThreadFeature, _ feature: Feature, length: Double?, _ r: inout RegenResult) -> Bool {
        guard let first = f.faces.first, f.faces.allSatisfy({ $0.body == first.body }),
              let i = r.bodies.firstIndex(where: { $0.id == first.body }) else { return false }
        var diameters: [Double] = [], pitches: [Double] = [], forms: [ThreadFeature.Form?] = [], offsets: [Double] = []
        for n in f.faces.indices {
            guard let size = try? f.size(of: f.spec(at: n), r.parameters), let form = try? f.form(pitch: size.pitch, r.parameters) as ThreadFeature.Form??,
                  let diameter = try? f.modeledDiameter(of: size, r.parameters), diameter > size.pitch * 1.2 else { return false }
            forms.append(form)
            offsets.append((diameter - size.diameter) / 2)
            diameters.append(diameter)
            pitches.append(size.pitch)
        }
        let body = r.bodies[i].body
        guard let threaded = try? body.threads(faces: f.faces.map(\.face), majorDiameters: diameters, pitches: pitches, length: length,
                                               flipped: f.flipped, leftHanded: f.leftHanded, linedUp: f.linedUp,
                                               starts: f.starts, forms: forms, offsets: offsets, featureID: feature.id) else { return false }
        // The body as it was: the faces (and so the length handle) are found on it.
        if r.featureInputs[feature.id]?[first.body] == nil { r.featureInputs[feature.id, default: [:]][first.body] = body }
        r.bodies[i].body = threaded
        return true
    }

    /// For a thread that couldn't be built: other sizes that do build on the same face (a thread can fail at one
    /// size and not at the next), found by trying the nearest ones. Empty when none is found.
    private static func threadSizeHint(_ f: ThreadFeature, _ spec: ThreadSpec, _ size: ThreadSize, body: KBody, face: String, length: Double?,
                                       _ r: RegenResult) -> String {
        guard let cylinder = try? body.faceCylinder(face, flipped: f.flipped) else { return "" }
        let radius = cylinder.radius
        // The sizes the kernel accepts for this face (see sk_thread), nearest first, the same standard before others.
        let candidates = ThreadStandard.allCases.flatMap { standard in standard.sizes.map { (standard, $0) } }
            .filter { standard, s in
                let rMajor = s.diameter / 2, rMinor = s.minorDiameter / 2
                let fits = cylinder.isHole ? (radius > rMinor * 0.8 && radius < rMajor * 1.1)
                                           : (radius > rMajor * 0.8 && radius < rMajor * 1.25)
                return fits && !(standard == spec.standard && s.name == size.name)
            }
            .sorted { a, b in
                if (a.0 == spec.standard) != (b.0 == spec.standard) { return a.0 == spec.standard }
                return abs(a.1.diameter - size.diameter) < abs(b.1.diameter - size.diameter)
            }
        var working: [String] = []
        for (standard, candidate) in candidates.prefix(4) where working.count < 3 {
            guard let diameter = try? f.modeledDiameter(of: candidate, r.parameters),
                  diameter > candidate.pitch * 1.2,
                  (try? body.thread(face: face, majorDiameter: diameter, pitch: candidate.pitch, length: length,
                                    flipped: f.flipped, leftHanded: f.leftHanded, featureID: "hint")) != nil else { continue }
            let label = candidate.label(standard)
            working.append(standard == spec.standard || standard.isInch ? label : "\(label) (\(standard.rawValue))")
        }
        guard !working.isEmpty else { return "" }
        return ". Sizes that work on this face: " + working.joined(separator: ", ") + "."
    }

    /// The frame a primitive stands on: its plane, moved to (u, v).
    public static func primitiveFrame(_ f: PrimitiveFeature, _ r: RegenResult) throws -> Frame {
        let plane = try resolvePlane(f.plane, r)
        let u = try r.parameters.value(of: f.u, kind: .length), v = try r.parameters.value(of: f.v, kind: .length)
        return Frame(origin: plane.point(u, v), normal: plane.normal, xAxis: plane.xAxis)
    }

    static func primitive(_ f: PrimitiveFeature, _ feature: Feature, _ r: inout RegenResult) throws {
        let p = r.parameters
        func len(_ s: String) throws -> Double { try p.value(of: s, kind: .length) }
        let shape: KPrimitive
        switch f.kind {
        case .box: shape = .box(width: try len(f.width), length: try len(f.length), height: try len(f.height))
        case .cylinder: shape = .cylinder(diameter: try len(f.diameter), height: try len(f.height))
        case .sphere: shape = .sphere(diameter: try len(f.diameter))
        case .torus: shape = .torus(diameter: try len(f.diameter), tube: try len(f.tube))
        case .coil: shape = .coil(diameter: try len(f.diameter), section: try len(f.tube), pitch: try len(f.pitch),
                                  turns: try p.value(of: f.turns, kind: .none))
        }
        let tool = try KBody.primitive(shape, on: try primitiveFrame(f, r), featureID: feature.id)
        try combine(tool, f.operation, target: f.target, feature, &r)
    }

    public static func direction(_ a: Axis3) -> SIMD3<Double> {
        switch a {
        case .x: return SIMD3(1, 0, 0)
        case .y: return SIMD3(0, 1, 0)
        case .z: return SIMD3(0, 0, 1)
        }
    }

    /// The middle of the bounding box around several bodies.
    public static func center(of bodies: [KBody], sketches: [SketchResult] = []) -> SIMD3<Double>? {
        let boxes = bodies.compactMap(\.bounds) + sketches.compactMap(\.bounds)
        guard let first = boxes.first else { return nil }
        let lo = boxes.dropFirst().reduce(first.min) { simd_min($0, $1.min) }
        let hi = boxes.dropFirst().reduce(first.max) { simd_max($0, $1.max) }
        return (lo + hi) / 2
    }

    /// The bodies a move or rotate works on, recorded as they were before it (for its drag handle).
    static func transformInputs(_ ids: [FeatureID], _ feature: Feature, _ r: inout RegenResult, verb: String = "moves") throws -> [Int] {
        let indices = try ids.map { id in
            guard let i = r.bodies.firstIndex(where: { $0.id == id }) else { throw KernelError(message: "a body it \(verb) is missing") }
            return i
        }
        guard !indices.isEmpty else { throw KernelError(message: "no body to \(verb.dropLast())") }
        for i in indices { r.featureInputs[feature.id, default: [:]][r.bodies[i].id] = r.bodies[i].body }
        return indices
    }

    static func move(_ f: MoveFeature, _ feature: Feature, _ r: inout RegenResult) throws {
        let p = r.parameters
        let d = SIMD3(try p.value(of: f.dx, kind: .length), try p.value(of: f.dy, kind: .length), try p.value(of: f.dz, kind: .length))
        let turn = SIMD3(try p.value(of: f.rx, kind: .angle), try p.value(of: f.ry, kind: .angle), try p.value(of: f.rz, kind: .angle))
        // Turns are about the pivot point if one is set, else the middle of what moves, as it was before this feature.
        let inputSketches = try f.sketches.map { id -> SketchResult in
            guard let sk = r.sketches[id] else { throw KernelError(message: "a sketch it moves failed or is missing") }
            return sk
        }
        let inputBodies = f.bodies.compactMap { id in r.bodies.first { $0.id == id }?.body }
        let pivot = try pivot(of: f, parameters: p, middle: center(of: inputBodies, sketches: inputSketches))
        let matrix = rotationMatrix(turn)
        for (id, sk) in zip(f.sketches, inputSketches) {
            r.sketchInputs[feature.id, default: [:]][id] = sk
            var frame = sk.frame
            frame.origin = pivot + matrix * (frame.origin - pivot) + d
            frame.normal = matrix * frame.normal
            frame.xAxis = matrix * frame.xAxis
            r.sketches[id] = try sketchResult(sk.solved, solve: sk.solve, frame: frame, parameters: p)
        }
        if f.bodies.isEmpty && !f.sketches.isEmpty { return }
        for i in try transformInputs(f.bodies, feature, &r) {
            var body = r.bodies[i].body
            for (axis, angle) in [(Axis3.x, turn.x), (.y, turn.y), (.z, turn.z)] where abs(angle) > 1e-12 {
                body = try body.rotated(about: pivot, axis: direction(axis), angle: angle)
            }
            r.bodies[i].body = abs(d.x) + abs(d.y) + abs(d.z) > 0 ? try body.translated(d) : body
        }
    }

    /// Where a move turns: its pivot point, or the middle of what it moves.
    public static func pivot(of f: MoveFeature, parameters p: ParameterValues, middle: SIMD3<Double>?) throws -> SIMD3<Double> {
        guard let e = f.pivot else { return middle ?? .zero }
        return SIMD3(try p.value(of: e[0], kind: .length), try p.value(of: e[1], kind: .length), try p.value(of: e[2], kind: .length))
    }

    /// Turning about X, then Y, then Z (all fixed world axes), as one matrix.
    public static func rotationMatrix(_ turn: SIMD3<Double>) -> simd_double3x3 {
        func about(_ a: SIMD3<Double>, _ t: Double) -> simd_double3x3 { simd_double3x3(simd_quatd(angle: t, axis: a)) }
        return about(SIMD3(0, 0, 1), turn.z) * about(SIMD3(0, 1, 0), turn.y) * about(SIMD3(1, 0, 0), turn.x)
    }

    static func scale(_ f: ScaleFeature, _ feature: Feature, _ r: inout RegenResult) throws {
        let p = r.parameters
        let k = try p.value(of: f.factor, kind: .none)
        guard k > 1e-9 else { throw KernelError(message: "the scale factor must be more than zero") }
        guard !f.sketches.isEmpty || !f.bodies.isEmpty else { throw KernelError(message: "nothing to scale") }
        for id in f.sketches {
            guard let sk = r.sketches[id] else { throw KernelError(message: "a sketch it scales failed or is missing") }
            r.sketchInputs[feature.id, default: [:]][id] = sk
            r.sketches[id] = try sketchResult(sk.solved.scaled(by: k, parameters: p), solve: sk.solve, frame: sk.frame, parameters: p)
        }
        // Bodies grow about the middle of them all, as they were before this feature.
        guard !f.bodies.isEmpty else { return }
        let indices = try transformInputs(f.bodies, feature, &r, verb: "scales")
        guard let pivot = center(of: indices.map { r.bodies[$0].body }) else { throw KernelError(message: "the body is empty") }
        for i in indices { r.bodies[i].body = try r.bodies[i].body.scaled(by: k, about: pivot) }
    }

    /// The turn that brings a face looking along `normal` to look straight down, about the shortest way: as an axis
    /// and an angle (nil when it already does). A face looking straight up has no shortest way; it turns about X.
    static func turnToFaceDown(_ normal: SIMD3<Double>) -> (axis: SIMD3<Double>, angle: Double)? {
        let n = normal / (normal * normal).sum().squareRoot()
        let down = SIMD3<Double>(0, 0, -1)
        let cosine = max(-1, min(1, (n * down).sum()))
        let side = SIMD3(n.y * down.z - n.z * down.y, n.z * down.x - n.x * down.z, n.x * down.y - n.y * down.x)
        let sine = (side * side).sum().squareRoot()
        if sine < 1e-9 { return cosine > 0 ? nil : (SIMD3(1, 0, 0), .pi) }
        return (side / sine, atan2(sine, cosine))
    }

    static func layOnFloor(_ f: LayOnFloorFeature, _ feature: Feature, _ r: inout RegenResult) throws {
        guard let i = r.bodies.firstIndex(where: { $0.id == f.face.body }) else {
            throw KernelError(message: "the body to lay on the floor is missing. Pick the face again")
        }
        let whole = r.bodies[i].body
        guard let frame = try? whole.faceFrame(f.face.face), let pivot = try? whole.faceOutlineCenter(f.face.face) else {
            throw KernelError(message: "only a flat face can lie on the floor. Pick a flat face")
        }
        // Turned about the middle of the face, which then drops straight down to the floor. Bodies that go along
        // (the others in its folder) make the same turn and drop, so they keep their places against it.
        let turn = turnToFaceDown(frame.normal)
        let drop = abs(pivot.z) > 1e-12 ? SIMD3(0, 0, -pivot.z) : nil
        func lay(_ body: KBody) throws -> KBody {
            var body = body
            if let turn { body = try body.rotated(about: pivot, axis: turn.axis, angle: turn.angle) }
            if let drop { body = try body.translated(drop) }
            return body
        }
        let along = f.alongside.filter { $0 != f.face.body }.compactMap { id in r.bodies.firstIndex { $0.id == id } }
        r.bodies[i].body = try lay(whole)
        for j in along { r.bodies[j].body = try lay(r.bodies[j].body) }
    }

    static func combine(_ f: CombineFeature, _ feature: Feature, _ r: inout RegenResult) throws {
        guard let t = r.bodies.firstIndex(where: { $0.id == f.target }) else { throw KernelError(message: "the target body is missing") }
        let tools = f.tools.filter { $0 != f.target }
        guard !tools.isEmpty else { throw KernelError(message: "pick at least one body to combine with the target") }
        var body = r.bodies[t].body
        for id in tools {
            guard let tool = r.body(id) else { throw KernelError(message: "a tool body is missing") }
            body = try body.boolean(tool, f.operation == .cut ? SK_CUT : f.operation == .intersect ? SK_COMMON : SK_FUSE)
        }
        if f.operation != .join, body.isEmpty {
            throw KernelError(message: f.operation == .cut ? "the cut removes the whole body" : "the bodies don't overlap")
        }
        r.bodies[t].body = body
        if !f.keepTools { r.bodies.removeAll { tools.contains($0.id) } }
    }

    static func rotate(_ f: RotateFeature, _ feature: Feature, _ r: inout RegenResult) throws {
        let angle = try r.parameters.value(of: f.angle, kind: .angle)
        let indices = try transformInputs(f.bodies, feature, &r)
        guard let c = center(of: indices.map { r.bodies[$0].body }) else { throw KernelError(message: "the body is empty") }
        for i in indices { r.bodies[i].body = try r.bodies[i].body.rotated(about: c, axis: direction(f.axis), angle: angle) }
    }

    static func pipe(_ f: PipeFeature, _ feature: Feature, _ r: inout RegenResult) throws {
        let p = r.parameters
        let wall = try f.wall.map { try p.value(of: $0, kind: .length) } ?? 0
        let tool = try KBody.pipe(along: try path(f.path, r).path, diameter: try p.value(of: f.diameter, kind: .length),
                                  wall: wall, featureID: feature.id)
        try combine(tool, f.operation, target: f.target, feature, &r)
    }

    static func edgeFeature(_ f: EdgeFeature, _ feature: Feature, fillet: Bool, _ r: inout RegenResult) throws {
        // Group edges per body, keeping order.
        var order: [FeatureID] = []
        var byBody: [FeatureID: [String]] = [:]
        // The face an edge came with (a picked face's edges), where a chamfer measures its first distance.
        var pickedFace: [FeatureID: [String: String]] = [:]
        func add(_ body: FeatureID, _ edge: String, from face: String? = nil) {
            if byBody[body] == nil { order.append(body) }
            if byBody[body]?.contains(edge) != true { byBody[body, default: []].append(edge) }
            if let face, pickedFace[body]?[edge] == nil { pickedFace[body, default: [:]][edge] = face }
        }
        for e in f.edges { add(e.body, e.edge) }
        // A face stands for every edge around it, as the face is now.
        for face in f.faces {
            guard let b = r.body(face.body) else { throw KernelError(message: "body is missing") }
            for edge in try b.faceEdges(face.face) { add(face.body, edge, from: face.face) }
        }
        // Record the inputs first, so the drag handle still shows when the size is invalid.
        for bodyID in order {
            if let b = r.body(bodyID) { r.edgeFeatureInputs[feature.id, default: [:]][bodyID] = b }
        }
        let size = try r.parameters.value(of: f.size, kind: .length)
        // A chamfer measured two ways has a second value: a distance on the other face, or an angle.
        var second = 0.0
        if !fillet, let kind = f.mode.secondKind { second = try r.parameters.value(of: f.second, kind: kind) }
        for bodyID in order {
            guard let i = r.bodies.firstIndex(where: { $0.id == bodyID }) else {
                throw KernelError(message: "body is missing")
            }
            let edges = byBody[bodyID]!
            let b = r.bodies[i].body
            let faces = edges.map { pickedFace[bodyID]?[$0] ?? "" }
            func round(_ scale: Double) throws -> KBody {
                if fillet && f.concave { return try b.concaveFillet(edges: edges, radius: size * scale, featureID: feature.id) }
                if fillet { return try b.fillet(edges: edges, radius: size * scale, featureID: feature.id) }
                if f.mode == .equalDistance { return try b.chamfer(edges: edges, distance: size * scale, featureID: feature.id) }
                // A second distance scales with the first; an angle stays what it is.
                return try b.chamfer(edges: edges, faces: faces, mode: f.mode, first: size * scale,
                                     second: f.mode == .twoDistances ? second * scale : second, flipped: f.flipped, featureID: feature.id)
            }
            do {
                r.bodies[i].body = try round(1)
            } catch {
                // Two rounds that use up a whole face (half its width each, as on a 2 mm strip with 1 mm) leave
                // nothing between them, which the kernel can't build. A hair under that works and leaves a
                // sliver about 0.00002 mm wide; if that fails too, the size really is too large.
                guard let nudged = try? round(1 - 1e-5) else { throw error }
                r.bodies[i].body = nudged
            }
            if fillet, !f.concave { r.roundSteps[bodyID, default: []].append((feature.id, b, r.bodies[i].body, edges, size)) }
        }
        if fillet { r.rounds.append((feature.name, size)) }
    }
}

func overlaps(_ a: (min: SIMD3<Double>, max: SIMD3<Double>), _ b: (min: SIMD3<Double>, max: SIMD3<Double>)) -> Bool {
    let eps = 1e-6
    return a.min.x <= b.max.x + eps && b.min.x <= a.max.x + eps && a.min.y <= b.max.y + eps && b.min.y <= a.max.y + eps
        && a.min.z <= b.max.z + eps && b.min.z <= a.max.z + eps
}

@inline(__always) func vlength(_ v: SIMD2<Double>) -> Double { (v.x * v.x + v.y * v.y).squareRoot() }
