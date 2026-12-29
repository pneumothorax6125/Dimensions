// Runs a stress test: the bodies it takes in, each meshed by Netgen, glued where their faces touch, held and pushed as set
// up, solved together, and each one's safety margin in its own filament.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import CADStress
import simd

/// A finished stress test.
struct StressOutcome: @unchecked Sendable {
    /// One body of the test and how it stands.
    struct Part: Sendable {
        var id: FeatureID
        var name: String
        var material: PrintMaterial
        /// Its nodes and boundary faces in the joined mesh.
        var nodes: Range<Int>
        var faces: Range<UInt32>
        var margin: Double
        var layerMargin: Double
        /// The smaller of the two: a printed part gives way at whichever comes first.
        var leastMargin: Double { min(margin, layerMargin) }
        /// The same, against what its filament keeps under a weight that stays on.
        func margin(longTerm: Bool) -> Double { leastMargin * StressPanel.heldFraction(longTerm: longTerm, material: material) }
        /// The normal of its print layers, in the part as modelled: up from the bed as the export lays it (see
        /// `PrintLayout.bestDown`), unless the test is given another.
        var layersUp = SIMD3<Double>(0, 0, 1)
        /// MPa, the largest stress right where it is held fast: approximate (it grows as the mesh gets finer), and left out
        /// of the margins.
        var heldStress = 0.0
        /// MPa, the largest reading right in a sharp inner corner, which has no limit either: left out too (see `StressCorners`).
        var cornerStress = 0.0
        /// N, what its own holds push back with: the share of the load it carries to where it is fixed (nil: not held,
        /// it passes its load on through glue).
        var carried: SIMD3<Double>?
        /// The load tape on its held faces would carry, shown when the test says they are taped (StressSetup.tape). Nil when
        /// not held, or the held faces don't lie flat.
        var tape: TapeCheck.Load?
    }

    var result: StressResult
    var mesh: TetMesh
    var parts: [Part]
    /// How many times the load before the most worked spot (in any body) reaches its filament's strength.
    var margin: Double { parts.map(\.margin).min() ?? .infinity }
    /// The same for the print layers (pulled apart or slid along each other), where prints split first; infinite when
    /// nothing works them. Each body's layers lie as it will print (`Part.layersUp`).
    var layerMargin: Double { parts.map(\.layerMargin).min() ?? .infinity }
    /// The body with the least margin.
    var weakest: Part? { parts.min { $0.leastMargin < $1.leastMargin } }
    /// The margin the app says, everywhere it says one: the smaller of the two, cut for a weight that stays on.
    func margin(longTerm: Bool) -> Double { weakest?.margin(longTerm: longTerm) ?? .infinity }
    /// The weakest body's filament.
    var material: PrintMaterial { weakest?.material ?? parts[0].material }
    /// It bends more than 5 % of its size, all bodies together or any one on its own: past where a straight-line answer
    /// can be trusted.
    var bendsTooFar: Bool
    /// Held or pushed faces the bodies no longer have.
    var missingFaces: Int
    /// The tested bodies' size corner to corner, together, mm.
    var diagonal: Double
    /// Pairs of faces glued because they touch (or a thread sits in its bore).
    var glued: Int
    /// The threads were meshed untwisted (straight), which is all a mesher can take in a few seconds.
    var threadsStraight = false
    /// Touching joints that are pulled apart: the glue holds them, but a part resting on another lets go unless it is glued
    /// or screwed there. The two bodies' names and the pull across the joint (N). A thread in its bore isn't counted.
    var pulledApart: [(a: String, b: String, newtons: Double)] = []
    /// The walls and infill it was tested with; nil: as solid plastic.
    var fill: PrintFill?
    /// They came from Bambu Studio, rather than being the usual ones.
    var fillKnown = true
    /// Bodies that were hidden and so left out, though they lie against the tested ones.
    var leftOut: [String] = []
    /// Bought bodies taken in as steel, and whether pins turning in holes or faces only pressing on each other carry some of the load.
    var steel: [String] = []
    var jointed = false
    /// Nothing held it: its loads cancel out (a clamp).
    var balanced = false
    /// N, what it takes to move the pushed faces as far as the test asks (a push by a distance).
    var neededForce: Double?
    /// The mesh node worked hardest in the weakest body, away from where it is held fast: where it gives way first.
    var weakestNode: Int?
    /// That spot is at a sharp inner corner, which a round would ease.
    var weakestInCorner = false
    /// That spot is in the sparse infill, not in the walls: thicker plastic elsewhere does less for it than more infill.
    var weakestInInfill = false
    /// The mesh nodes left out of the layers' margin: where it is held fast, and right in a sharp inner corner.
    var heldNodes: Set<Int> = []
    /// The layer directions the user chose in Print (This Side Down), as the run was given them.
    var pickedUps: [FeatureID: SIMD3<Double>] = [:]
    /// The faces it was fixed at and pushed on, and whether it was taken to stand on the desk (see DeskHold).
    var held: Set<FaceRef> = [], pushed: Set<FaceRef> = []
    var onDesk = false
    /// Standing on the desk: how far (mm) what presses it down is inside the outline of its feet, when that is so little that
    /// a nudge would tip it over.
    var deskRoom: Double?

    /// The part (body) node `k` belongs to.
    func part(ofNode k: Int) -> Part? { parts.first { $0.nodes.contains(k) } }
}

enum StressRun {
    /// `bodies`: every body of the document, with its filament; the test takes in those it needs. `bought`: those of them that are bought
    /// (bolts, bearings, rods) and so are steel. `threads`: the features that cut or grow threads (Thread, Twist Sweep); a thread and the bore it screws into are glued across their clearance.
    /// `straightThreads`: the bodies were built with those threads untwisted (see `straightThreads(_:)`), and the result says so.
    /// `fill`: the print's walls and infill; nil tests solid plastic. `onDesk`: the held faces are feet standing on a desk,
    /// which pushes back but never pulls; it throws `.tipsOver` or `.liftsOff` when the part would not stand.
    static func run(_ setup: StressSetup, bodies: [(body: BodyResult, filament: String?)], bought: Set<FeatureID> = [], threads: Set<FeatureID> = [],
                    straightThreads: Bool = false, layersUp: [FeatureID: SIMD3<Double>] = [:], bed: SIMD3<Double>? = nil,
                    fill: PrintFill? = nil, onDesk: Bool = false, ticket: MeshTicket? = nil,
                    progress: ((Double) -> Void)? = nil) throws -> StressOutcome {
        // Two passes but on Coarse: the second meshes finer round where the first found the most stress (an inner corner,
        // a hole, a hook's bend), which a mesh fine only at the holds and loads cuts short.
        let passes = setup.size == .coarse ? 1.0 : 2.0
        func step(_ pass: Double) -> (Double) -> Void { { p in progress?((pass + p) / passes) } }
        let printer = bed ?? Preferences.printerVolume
        // The layers as each body will print: as the export lays it, unless the test says otherwise. Worked out once a body.
        var knownUps = layersUp
        func up(_ id: FeatureID) -> SIMD3<Double> {
            if let known = knownUps[id] { return known }
            if bought.contains(id) { return SIMD3(0, 0, 1) }  // it has no layers
            let up = bodies.first { $0.body.id == id }.map { Self.layersUp(of: $0.body.body, bed: printer) } ?? SIMD3(0, 0, 1)
            knownUps[id] = up
            return up
        }
        var needed: Double?
        /// Solved, checked for a part that is free to swing, and with a push by a distance brought to that distance.
        func solved(_ prepared: Prepared, pass: Double) throws -> StressResult {
            var result: StressResult
            do {
                result = try StressSolver.solve(prepared.model, progress: { step(pass)(0.2 + 0.8 * $0) }, stop: { ticket?.isCancelled == true })
            } catch StressError.unstable where prepared.jointed {
                let pushed = setup.pushes.first?.faces.first?.body
                throw StressError.swings((prepared.parts.first { $0.id == pushed } ?? prepared.parts[0]).name)
            }
            if prepared.jointed, StressSolver.hangingByATrace(prepared.model, result) > 0.5 {
                func moves(_ p: StressOutcome.Part) -> Double { p.nodes.reduce(0) { max($0, simd_length(result.displacement[$1])) } }
                throw StressError.swings(prepared.parts.max { moves($0) < moves($1) }?.name ?? "")
            }
            result = infillJudged(result, prepared, fill, up: up)
            guard let push = setup.pushes.first, push.byDistance else { return result }
            let (moved, way) = prepared.moved(by: result)
            guard moved > 1e-9, simd_length(way) > 0 else { throw StressError.distanceMeetsNothing }
            needed = push.newtons * push.amount / moved
            return result.scaled(by: push.amount / moved)
        }
        var prepared = try prepare(setup, bodies: bodies, bought: bought, threads: threads, fill: fill, onDesk: onDesk, up: up, ticket: ticket,
                                   progress: { step(0)(0.2 * $0) })
        var result = try solved(prepared, pass: 0)
        let ups = prepared.parts.map { up($0.id) }
        if passes > 1 {
            let hot = hotSpots(result, prepared, ups: ups)
            if !hot.isEmpty {
                do {
                    let finer = try prepare(setup, bodies: bodies, bought: bought, threads: threads, finerAt: hot, fill: fill, onDesk: onDesk, up: up,
                                            ticket: ticket,
                                            progress: { step(1)(0.2 * $0) })
                    result = try solved(finer, pass: 1)
                    prepared = finer
                } catch StressError.tooDetailed {
                    // Too many elements made finer: the first pass's answer stands.
                }
            }
        }
        let model = prepared.model
        var parts = prepared.parts
        // Where a face is held fast the stress at its edges grows without limit as the mesh gets finer: the margins go by
        // the rest of the part, and that spot's stress is kept apart.
        let held = model.heldZone(), zone = held.union(prepared.cornerNodes), layerZone = held.union(prepared.layerCornerNodes)
        for (k, part) in parts.enumerated() {
            let up = ups[k]
            parts[k].layersUp = up
            parts[k].cornerStress = part.nodes.lazy.filter { prepared.cornerNodes.contains($0) && !held.contains($0) }
                .map { part.material.equivalent(result.nodeStress[$0]) }.max() ?? 0
            let worst = result.peak({ part.material.equivalent($0) }, nodes: part.nodes, outside: zone)
            let demand = result.peak({ layerDemand($0, up: up) }, nodes: part.nodes, outside: layerZone).away
            parts[k].margin = part.material.strength / max(worst.away, 1e-12)
            parts[k].heldStress = part.nodes.lazy.filter(held.contains).map { part.material.equivalent(result.nodeStress[$0]) }.max() ?? 0
            parts[k].layerMargin = demand > 1e-12 ? part.material.strength * part.material.layerFactor / demand : .infinity
            parts[k].carried = prepared.holdOf[k].map { result.holdReactions[$0] }
            // Worked out for every held part, so that ticking the tape choice needs no new run; shown only when it is ticked.
            if !onDesk, let h = prepared.holdOf[k], case .faces(let held) = model.holds[h].nodes, h < result.holdMoments.count {
                let wanted = Set(held), nodes = model.mesh.nodes
                let tris = model.mesh.boundary.filter { wanted.contains($0.face) }.map { t in (0..<3).map { nodes[Int(t.n[$0])] } }
                parts[k].tape = TapeCheck.load(force: result.holdReactions[h], moment: result.holdMoments[h], about: .zero,
                                               triangles: tris)
            }
        }
        // The one spot the result is about: where the smaller of its two margins comes from.
        let weakestNode = parts.min { $0.leastMargin < $1.leastMargin }.flatMap { part -> Int? in
            let byLayers = part.layerMargin < part.margin, out = byLayers ? layerZone : zone
            let away = part.nodes.filter { !out.contains($0) }
            return (away.isEmpty ? Array(part.nodes) : away).map {
                ($0, byLayers ? layerDemand(result.nodeStress[$0], up: part.layersUp) : part.material.equivalent(result.nodeStress[$0]))
            }.max { $0.1 < $1.1 }?.0
        }
        var deskRoom: Double?
        if model.desk != nil, let f = try model.footings(down: setup.down.vector).min(by: { $0.room / $0.width < $1.room / $1.width }),
           f.room < max(1, 0.1 * f.width) { deskRoom = max(f.room, 0) }
        var outcome = StressOutcome(result: result, mesh: model.mesh, parts: parts,
                             bendsTooFar: result.maxDisplacement > 0.05 * prepared.diagonal
                                || parts.contains { bendsTooFar($0, result, model.mesh) },
                             missingFaces: prepared.missing, diagonal: prepared.diagonal, glued: model.ties.filter { $0.contact == nil }.count,
                             threadsStraight: straightThreads, pulledApart: pulledApart(result, prepared), fill: fill,
                             held: Set(setup.held), pushed: Set(setup.pushes.flatMap(\.faces)), deskRoom: deskRoom)
        outcome.weakestNode = weakestNode
        if let k = weakestNode, let part = parts.firstIndex(where: { $0.nodes.contains(k) }) {
            let near = prepared.cornerNodes.isEmpty ? prepared.diagonal / 60 : 0
            outcome.weakestInCorner = prepared.corners[part].contains { StressCorners.distance(model.mesh.nodes[k], $0) < max($0.reach + StressCorners.reach, near) }
            let p = parts[part]
            outcome.weakestInInfill = !bought.contains(p.id)
                && fill?.infillNodes(model.mesh, nodes: k..<k + 1, faces: p.faces, up: p.layersUp, body: p.id).isEmpty == false
        }
        outcome.heldNodes = layerZone
        outcome.jointed = prepared.jointed
        outcome.balanced = model.balanced
        outcome.neededForce = needed
        outcome.steel = parts.filter { bought.contains($0.id) }.map(\.name)
        return outcome
    }

    /// The test on the part as `document` draws it, `bodies` being what it built (with their filaments): any twisted thread
    /// is untwisted first, on a rebuilt copy of the document (the part itself is not touched), and threads are glued into
    /// their bores.
    static func run(_ setup: StressSetup, document: CADDocument, bodies: [(body: BodyResult, filament: String?)],
                    layersUp: [FeatureID: SIMD3<Double>] = [:], fill: PrintFill? = nil, onDesk: Bool = false, ticket: MeshTicket? = nil,
                    progress: ((Double) -> Void)? = nil) throws -> StressOutcome {
        var tested = bodies, straight = false
        if let copy = straightThreads(document) {
            let rebuilt = Regenerator.regenerate(copy).bodies
            // A body the copy could not build is tested as it is.
            tested = bodies.map { b in rebuilt.first { $0.id == b.body.id }.map { (body: $0, filament: b.filament) } ?? b }
            straight = true
        }
        if ticket?.isCancelled == true { throw CancellationError() }
        var outcome = try run(setup, bodies: tested, bought: Set(tested.filter { document.isHardware($0.body.id, named: $0.body.name) }.map(\.body.id)), threads: threadFeatures(document), straightThreads: straight, layersUp: layersUp,
                              fill: fill, onDesk: onDesk, ticket: ticket, progress: progress)
        outcome.pickedUps = layersUp
        return outcome
    }

    /// `result` with the stress in the infill as the infill feels it (see `PrintFill.infillStress`).
    static func infillJudged(_ result: StressResult, _ prepared: Prepared, _ fill: PrintFill?, up: (FeatureID) -> SIMD3<Double>) -> StressResult {
        guard let fill, !fill.isSolid else { return result }
        var out = result
        for part in prepared.parts where part.material != .steel {
            let up = up(part.id)
            for k in fill.infillNodes(prepared.model.mesh, nodes: part.nodes, faces: part.faces, up: up, body: part.id) {
                out.nodeStress[k] = fill.infillStress(result.nodeStress[k], part.material, up: up)
            }
        }
        out.maxVonMises = out.nodeStress.map(\.vonMises).max() ?? 0
        return out
    }

    /// MPa, how hard the print layers (normal `up`) are worked: the pull across them and the slide along them together,
    /// √(σn⁺² + τ²), set against the strength across the layers. That is the check (σn⁺/Zt)² + (τ/S)² ≤ 1 with the
    /// strength against sliding S taken equal to the strength across the layers Zt: an assumption (printed layers are
    /// held by the same weld either way; measured S runs from about 0.8 to 1.2 Zt). Pressing the layers together doesn't
    /// split them, and is taken to give no help against sliding either.
    static func layerDemand(_ s: StressTensor, up: SIMD3<Double>) -> Double {
        let n = simd_normalize(up)
        let t = SIMD3(s.xx * n.x + s.xy * n.y + s.zx * n.z,
                      s.xy * n.x + s.yy * n.y + s.yz * n.z,
                      s.zx * n.x + s.yz * n.y + s.zz * n.z)
        let across = simd_dot(t, n)
        let slide = simd_length(t - across * n)
        return (max(across, 0) * max(across, 0) + slide * slide).squareRoot()
    }

    /// Where the second pass meshes finer, by body: the most worked nodes of the first (the top 2 %, and only those at
    /// least half as worked as the worst, so an evenly worked part isn't made finer everywhere), away from where it is
    /// held fast, a stiff weight's faces or a glued face, and two elements round them: the stress at the edge of a face that
    /// can't give grows with any refinement, so making the mesh finer there only chases it. At most 200 a body, the worst
    /// first. None when the first mesh is already big (`finerUpTo`): a second pass would take as long again.
    static func hotSpots(_ result: StressResult, _ prepared: Prepared, ups: [SIMD3<Double>]) -> [FeatureID: [SIMD3<Double>]] {
        let model = prepared.model, mesh = model.mesh
        guard mesh.elements.count <= finerUpTo else { return [:] }
        var avoid = model.heldZone()
        var rigid = Set<UInt32>()
        for push in model.pushes { if case .stiff(let faces, _, _, _) = push { rigid.formUnion(faces) } }
        for tie in model.ties where !tie.isRound { rigid.formUnion(tie.faces); rigid.formUnion(tie.onto) }
        for t in mesh.boundary where rigid.contains(t.face) { avoid.formUnion(t.n.map(Int.init)) }
        let fast = avoid
        for _ in 0..<2 {
            var grown = avoid
            for e in mesh.elements where e.n.contains(where: { avoid.contains(Int($0)) }) { grown.formUnion(e.n.map(Int.init)) }
            avoid = grown
        }
        var out: [FeatureID: [SIMD3<Double>]] = [:]
        for (k, part) in prepared.parts.enumerated() where part.material != .steel {
            // A sharp corner is judged a little way off it, which takes a fine mesh, near a held face or not.
            let corners = prepared.corners[k].isEmpty ? [] : Set(part.nodes.filter { n in
                avoid.contains(n) && !fast.contains(n) && prepared.corners[k].contains { StressCorners.distance(mesh.nodes[n], $0) < 0.01 }
            })
            let worked = part.nodes.filter { !avoid.contains($0) || corners.contains($0) }
                .map { (node: $0, work: StressView.work(result.nodeStress[$0], part.material, up: ups[k])) }
                .sorted { $0.work > $1.work }
            guard let top = worked.first?.work, top > 0 else { continue }
            let count = min(200, max(8, worked.count / 50))
            let points = worked.prefix(count).filter { $0.work >= 0.5 * top }.map { prepared.model.mesh.nodes[$0.node] }
            if !points.isEmpty { out[part.id] = points }
        }
        return out
    }

    /// Whether `part` bends more than 5 % of its own size: its nodes' moves against its least moving node's, so a part
    /// carried along whole by another that bends isn't counted (only its own bend is). A thin arm on a big base is judged
    /// by the arm's size, not the two together.
    static func bendsTooFar(_ part: StressOutcome.Part, _ result: StressResult, _ mesh: TetMesh) -> Bool {
        guard let still = part.nodes.min(by: { simd_length(result.displacement[$0]) < simd_length(result.displacement[$1]) })
        else { return false }
        var lo = SIMD3<Double>(repeating: .infinity), hi = SIMD3<Double>(repeating: -.infinity), bend = 0.0
        for k in part.nodes {
            lo = simd_min(lo, mesh.nodes[k]); hi = simd_max(hi, mesh.nodes[k])
            bend = max(bend, simd_distance(result.displacement[k], result.displacement[still]))
        }
        return bend > 0.05 * simd_length(hi - lo)
    }

    /// The most elements a first mesh may have for the second pass to run.
    static let finerUpTo = 40_000

    /// Up from the bed for `body` as the export lays it out for printing (it turns each body onto its best side).
    static func layersUp(of body: KBody, bed: SIMD3<Double>) -> SIMD3<Double> {
        -PrintLayout.bestDown(of: body, bed: bed)
    }

    /// The features that make threads: every Thread and every Twist Sweep.
    static func threadFeatures(_ doc: CADDocument) -> Set<FeatureID> {
        Set(doc.features.compactMap { f in
            switch f.kind {
            case .twistSweep, .thread: f.id
            default: nil
            }
        })
    }

    /// The widest clearance between a thread and its bore that still counts as screwed together, mm. Printed threads are
    /// given 0.1 to 0.4 mm.
    static let threadGap = 0.5

    /// Whether a face is a side of a thread one of `threads` made, which is what holds a screw. Its flat ends face to face hold nothing.
    static func isFlank(_ name: String, of threads: Set<FeatureID>) -> Bool {
        guard threads.contains(String(name.prefix { $0 != "." })) else { return false }
        return !name.contains(".outside") && ![".start", ".end", ".top", ".bottom"].contains { name.hasSuffix($0) }
    }

    /// Faces of a thread on one body and of the thread it screws into on the other: both made by one of `threads`, facing
    /// each other `threadGap` apart at most. Touching faces (see `touching`) are not repeated.
    static func threaded(_ a: Surface, _ b: Surface, threads: Set<FeatureID>, touching near: [(UInt32, UInt32)] = [],
                         ticket: MeshTicket? = nil) throws -> [(UInt32, UInt32)] {
        guard !threads.isEmpty else { return [] }
        func isThread(_ name: String) -> Bool { isFlank(name, of: threads) }
        guard a.names.contains(where: isThread), b.names.contains(where: isThread) else { return [] }
        return try touching(a, b, gap: threadGap, ticket: ticket).filter { pair in
            isThread(a.names[Int(pair.0)]) && isThread(b.names[Int(pair.1)]) && !near.contains { $0 == pair }
        }
    }

    /// A copy of `doc` with every Thread as a plain round face (see `ThreadFeature.plain`) and every Twist Sweep untwisted: the same profile, run straight (its end turned as its start). A twisted
    /// thread is thousands of thin curved faces Netgen takes minutes over or cannot close; straight, it meshes in a second
    /// and loses only the notch at the thread's root. Nil when nothing twists, so the bodies as built are used.
    static func straightThreads(_ doc: CADDocument) -> CADDocument? {
        var copy = doc, changed = false
        let p = ParameterEvaluator.evaluate(doc.parameters)
        func turns(_ t: TwistSweepFeature) -> Bool {
            guard let start = try? p.value(of: t.startAngle, kind: .angle), let end = try? p.value(of: t.endAngle, kind: .angle)
            else { return t.endAngle != t.startAngle }
            return abs(end - start) > 1e-9
        }
        for (i, feature) in copy.features.enumerated() {
            if case .thread(var t) = feature.kind {
                t.plain = true
                copy.features[i].kind = .thread(t)
                changed = true
            }
            guard case .twistSweep(var t) = feature.kind, turns(t) else { continue }
            t.endAngle = t.startAngle
            copy.features[i].kind = .twistSweep(t)
            changed = true
        }
        return changed ? copy : nil
    }

    /// A body as Netgen and the touch test take it: its surface, face names and size.
    struct Surface {
        var surface: SurfaceMesh
        var names: [String]
        var lo: SIMD3<Double>, hi: SIMD3<Double>
        var diagonal: Double { simd_length(hi - lo) }
    }

    static func surface(of body: KBody, deflection: Double? = nil) throws -> Surface {
        surface(from: try deflection.map { try body.tessellate(linearDeflection: $0, angularDeflection: 0.2) } ?? body.tessellate())
    }

    static func surface(from tess: Mesh) -> Surface {
        let positions = stride(from: 0, to: tess.positions.count, by: 3).map {
            SIMD3(Double(tess.positions[$0]), Double(tess.positions[$0 + 1]), Double(tess.positions[$0 + 2]))
        }
        let triangles = stride(from: 0, to: tess.indices.count, by: 3).map {
            SIMD3(tess.indices[$0], tess.indices[$0 + 1], tess.indices[$0 + 2])
        }
        var lo = SIMD3<Double>(repeating: .infinity), hi = SIMD3<Double>(repeating: -.infinity)
        for p in positions { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        return Surface(surface: SurfaceMesh(positions: positions, triangles: triangles, triangleFace: tess.triangleFace),
                       names: tess.faceNames, lo: lo, hi: hi)
    }

    /// Faces of two bodies that touch: lie on each other, facing opposite ways. Each pair as (face of a, face of b).
    /// A face counts when a good share of its triangles' middles lie on the other body's face; `gap` mm apart at most.
    /// Long thin triangles (a twisted surface's) make it slow; `ticket` stops it.
    static func touching(_ a: Surface, _ b: Surface, gap: Double = 0.02, ticket: MeshTicket? = nil) throws -> [(UInt32, UInt32)] {
        guard simd_reduce_min(simd_min(a.hi, b.hi) - simd_max(a.lo, b.lo)) > -gap else { return [] }
        let p = a.surface.positions
        let tris = a.surface.triangles
        var cell = 0.0
        for t in tris { cell = max(cell, simd_distance(p[Int(t.x)], p[Int(t.y)]), simd_distance(p[Int(t.y)], p[Int(t.z)]),
                                  simd_distance(p[Int(t.z)], p[Int(t.x)])) }
        cell = max(cell, 1e-3)
        func key(_ q: SIMD3<Double>) -> SIMD3<Int> { SIMD3(Int((q.x / cell).rounded(.down)), Int((q.y / cell).rounded(.down)), Int((q.z / cell).rounded(.down))) }
        var grid: [SIMD3<Int>: [Int]] = [:]
        for (i, t) in tris.enumerated() {
            let c = [p[Int(t.x)], p[Int(t.y)], p[Int(t.z)]]
            let lo = key(c.reduce(c[0], simd_min) - gap), hi = key(c.reduce(c[0], simd_max) + gap)
            for x in lo.x...hi.x { for y in lo.y...hi.y { for z in lo.z...hi.z { grid[SIMD3(x, y, z), default: []].append(i) } } }
        }
        func normal(_ s: SurfaceMesh, _ t: SIMD3<UInt32>) -> SIMD3<Double> {
            let n = simd_cross(s.positions[Int(t.y)] - s.positions[Int(t.x)], s.positions[Int(t.z)] - s.positions[Int(t.x)])
            return simd_length(n) > 0 ? simd_normalize(n) : .zero
        }
        // For each face of b, how many of its triangles land on each face of a, out of how many.
        var hits: [UInt32: [UInt32: Int]] = [:], counts: [UInt32: Int] = [:]
        for (i, t) in b.surface.triangles.enumerated() {
            if i % 256 == 0, ticket?.isCancelled == true { throw CancellationError() }
            let face = b.surface.triangleFace[i]
            counts[face, default: 0] += 1
            let q = b.surface.positions
            let middle = (q[Int(t.x)] + q[Int(t.y)] + q[Int(t.z)]) / 3
            let nb = normal(b.surface, t)
            for j in grid[key(middle)] ?? [] {
                let ta = tris[j]
                guard simd_dot(normal(a.surface, ta), nb) < -0.95 else { continue }
                let (pa, pb, pc) = (p[Int(ta.x)], p[Int(ta.y)], p[Int(ta.z)])
                let l = StressSolver.closest(middle, pa, pb, pc)
                let on: SIMD3<Double> = l.x * pa + l.y * pb + l.z * pc
                if simd_distance(on, middle) <= gap {
                    hits[face, default: [:]][a.surface.triangleFace[j], default: 0] += 1
                    break
                }
            }
        }
        var pairs: [(UInt32, UInt32)] = []
        for (fb, onto) in hits.sorted(by: { $0.key < $1.key }) {
            for (fa, n) in onto.sorted(by: { $0.key < $1.key }) where Double(n) >= 0.1 * Double(counts[fb] ?? 1) { pairs.append((fa, fb)) }
        }
        return pairs
    }

    struct Prepared {
        var model: StressModel
        var parts: [StressOutcome.Part]
        /// Each part's hold, as an index into the model's holds (nil: not held).
        var holdOf: [Int?]
        var missing: Int
        var diagonal: Double
        /// The ties of faces that only touch (not a thread in its bore), as indices into the model's ties, and the bodies.
        var resting: [(tie: Int, a: FeatureID, b: FeatureID)] = []
        /// Some joints only press: a pin in its hole, a stop.
        var jointed: Bool { model.ties.contains { $0.contact != nil } }
        /// The first weight's faces, and the way it pushes them.
        var pushed: (faces: Set<UInt32>, way: SIMD3<Double>) = ([], .zero)
        /// Each body's sharp inner corners, and the nodes too near one to be judged by (see `StressCorners`).
        var corners: [[StressCorners.Edge]] = []
        var cornerNodes: Set<Int> = []
        /// The same for the bond between the layers, which is judged closer in: the broken bars say nothing about it.
        var layerCornerNodes: Set<Int> = []

        /// How far the first weight's faces go its way, on average, and that way.
        func moved(by result: StressResult) -> (Double, SIMD3<Double>) {
            var sum = 0.0, area = 0.0
            for t in model.mesh.boundary where pushed.faces.contains(t.face) {
                let n = t.n.map { Int($0) }, p = n.prefix(3).map { model.mesh.nodes[$0] }
                let size = simd_length(simd_cross(p[1] - p[0], p[2] - p[0]))
                // Over a six-node triangle the mean is that of the middles of its sides.
                sum += size * n.suffix(3).reduce(0) { $0 + simd_dot(result.displacement[$1], pushed.way) } / 3
                area += size
            }
            return (area > 0 ? sum / area : 0, pushed.way)
        }
    }

    /// The share of the load a resting joint may be pulled apart by before it is said: below it, the pull is the glue
    /// evening out the faces, not the joint letting go.
    static let pulledApartShare = 0.05

    /// Resting joints pulled apart, by body pair, with the pull across them: the force the glue itself passes on, where it
    /// pulls. It comes as one force a node, which jumps from node to node; it is handed to the triangles round each node and
    /// evened out over their neighbours before the pulling part is added up.
    static func pulledApart(_ result: StressResult, _ prepared: Prepared) -> [(a: String, b: String, newtons: Double)] {
        let mesh = prepared.model.mesh
        func name(_ id: FeatureID) -> String { prepared.parts.first { $0.id == id }?.name ?? id }
        guard !prepared.resting.isEmpty, result.tieForces.count == prepared.model.ties.count else { return [] }
        // Each tied face's triangles, so the surface is gone through once.
        var trianglesOf: [UInt32: [BoundaryTriangle]] = [:]
        let tied = Set(prepared.resting.flatMap { prepared.model.ties[$0.tie].faces })
        for t in mesh.boundary where tied.contains(t.face) { trianglesOf[t.face, default: []].append(t) }

        var pull: [[FeatureID]: Double] = [:], order: [[FeatureID]] = []
        for r in prepared.resting {
            let key = [r.a, r.b], forces = result.tieForces[r.tie]
            if pull[key] == nil { order.append(key); pull[key] = 0 }
            let shapes = prepared.model.ties[r.tie].faces.flatMap { trianglesOf[$0] ?? [] }.compactMap { t -> (n: [UInt32], cross: SIMD3<Double>)? in
                let (a, b, c) = (mesh.nodes[Int(t.n[0])], mesh.nodes[Int(t.n[1])], mesh.nodes[Int(t.n[2])])
                let cross = simd_cross(b - a, c - a)
                return simd_length(cross) > 0 ? ((0..<6).map { t.n[$0] }, cross) : nil
            }
            var round: [UInt32: Double] = [:]  // the area round each node
            for s in shapes { for k in s.n { round[k, default: 0] += simd_length(s.cross) } }
            // Each triangle's force, then the force and area round each corner.
            var force: [UInt32: SIMD3<Double>] = [:]
            for s in shapes {
                let size = simd_length(s.cross)
                let mine = s.n.reduce(SIMD3<Double>.zero) { $0 + (forces[$1] ?? .zero) * (size / (round[$1] ?? size)) }
                for k in s.n.prefix(3) { force[k, default: .zero] += mine }
            }
            for s in shapes {
                let size = simd_length(s.cross), out = s.cross / size
                let traction = s.n.prefix(3).reduce(SIMD3<Double>.zero) { $0 + (force[$1] ?? .zero) / (round[$1] ?? size) } / 3
                pull[key, default: 0] += max(simd_dot(traction, out), 0) * size
            }
        }
        let load = simd_length(result.applied)
        return order.compactMap { key in
            guard let n = pull[key], n > pulledApartShare * max(load, 1e-9) else { return nil }
            return (name(key[0]), name(key[1]), n)
        }
    }

    /// The test as a stress model: its bodies (and, with `glueTouching`, those glued to them), each meshed at the test's
    /// size and finer near the faces that are held, pushed or glued (where parts break); the held faces fixed, each weight
    /// on its faces, and touching faces tied.
    /// `finerAt`: points, by body, round which its mesh is made a sixth of its size (see `hotSpots`).
    /// `fill`: the print's walls and infill (nil: solid), each body built up the way `up` says.
    static func prepare(_ setup: StressSetup, bodies all: [(body: BodyResult, filament: String?)], bought: Set<FeatureID> = [], threads: Set<FeatureID> = [],
                        finerAt: [FeatureID: [SIMD3<Double>]] = [:],
                        fill: PrintFill? = nil, onDesk: Bool = false,
                        up: (FeatureID) -> SIMD3<Double> = { _ in SIMD3(0, 0, 1) }, ticket: MeshTicket? = nil, progress: ((Double) -> Void)? = nil) throws -> Prepared {
        let named = setup.bodies.isEmpty && (onDesk || setup.ownWeight) ? [setup.body] : setup.bodies
        guard !named.isEmpty else { throw setup.held.isEmpty ? StressError.notHeld : StressError.noLoad }
        if setup.pushes.contains(where: \.byDistance), setup.pushes.count > 1 || setup.ownWeight { throw StressError.distanceNotAlone }
        let known = all.filter { b in named.contains(b.body.id) || setup.glueTouching }
        var shapes: [FeatureID: Surface] = [:]
        for b in known { shapes[b.body.id] = try surface(of: b.body.body) }

        // The bodies taken in: those named, then any joined to one already in, until no more join.
        var included = named.filter { id in all.contains { $0.body.id == id } }
        var joints: [StressJoint] = []
        let finder = StressJointFinder(known.map { ($0.body.id, .init(body: $0.body.body, surface: shapes[$0.body.id]!, bought: bought.contains($0.body.id))) },
                                       threads: threads, ticket: ticket)
        // What holds a group of bodies: a face fixed on one of them, or on an edge on the desk, the lowest body.
        let level = lowest(known.compactMap { shapes[$0.body.id] }, down: setup.down.vector)
        func anchored(_ group: Set<FeatureID>) -> Bool {
            if !setup.held.isEmpty { return setup.held.contains { group.contains($0.body) } }
            return onDesk && group.contains { shapes[$0].map { lowest([$0], down: setup.down.vector) < level + 0.1 } ?? false }
        }
        if setup.glueTouching {
            (included, joints) = try finder.gather(included, anchored: anchored)
        }
        // On the desk in mid-air: something lies under these bodies that they are not joined to.
        if onDesk {
            let down = setup.down.vector, mine = included.compactMap { shapes[$0] }
            let floor = lowest(mine, down: down)
            if let under = all.first(where: { b in
                guard !included.contains(b.body.id), let s = shapes[b.body.id] ?? (try? surface(of: b.body.body)) else { return false }
                return lowest([s], down: down) < floor - 0.5 && mine.contains { over($0, s, down: down) }
            }) {
                throw StressError.midAir(all.first { $0.body.id == included[0] }?.body.name ?? included[0], under.body.name)
            }
        }

        // Each body meshed on its own, at the test's size for its own size.
        var meshes: [TetMesh] = [], materials: [PrintMaterial] = [], sizes: [Double] = []
        var lo = SIMD3<Double>(repeating: .infinity), hi = SIMD3<Double>(repeating: -.infinity)
        var missing = 0
        var heldFaces: [[UInt32]] = [], pushedFaces: [[[UInt32]]] = []
        var corners: [[StressCorners.Edge]] = []
        for (k, id) in included.enumerated() {
            guard let entry = all.first(where: { $0.body.id == id }), let coarse = shapes[id] else { continue }
            guard let material = bought.contains(id) ? .steel : PrintMaterial.forFilament(line: entry.filament) else {
                throw StressError.unsupportedMaterial(entry.filament ?? entry.body.name)
            }
            lo = simd_min(lo, coarse.lo); hi = simd_max(hi, coarse.hi)
            let size = MeshSize(rawValue: setup.size.rawValue)!.maxSize(diagonal: coarse.diagonal)
            let fine = try surface(of: entry.body.body, deflection: size / 10)
            func faces(_ refs: [FaceRef]) -> [UInt32] {
                refs.filter { $0.body == id }.compactMap { ref in
                    guard let i = fine.names.firstIndex(of: ref.face) else { missing += 1; return nil }
                    return UInt32(i)
                }
            }
            let held = faces(setup.held), pushed = setup.pushes.map { faces($0.faces) }
            if !Set(held).isDisjoint(with: pushed.flatMap { $0 }) { throw StressError.pushOnHeld }
            heldFaces.append(held); pushedFaces.append(pushed)
            // Glued faces by name, from the coarse surface the touch test used.
            let gluedNames = joints.compactMap { j in
                j.body == id ? coarse.names[Int(j.face)] : j.onto == id ? coarse.names[Int(j.ontoFace)] : nil
            }
            let gluedHere = gluedNames.compactMap { fine.names.firstIndex(of: $0).map(UInt32.init) }
            let sharp = bought.contains(id) ? [] : StressCorners.edges(fine.surface, material)
            // Finer near the faces that matter: a point on every few of their triangles.
            let touched = Set(held + pushed.flatMap { $0 } + gluedHere)
            let tris = fine.surface.triangles, pos = fine.surface.positions
            let near = tris.indices.filter { touched.contains(fine.surface.triangleFace[$0]) }
            let step = max(1, near.count / 300)
            let refine = stride(from: 0, to: near.count, by: step).map { j -> (point: SIMD3<Double>, size: Double) in
                let t = tris[near[j]]
                return ((pos[Int(t.x)] + pos[Int(t.y)] + pos[Int(t.z)]) / 3, size / 3)
            } + (finerAt[id] ?? []).map { (point: $0, size: size / 6) }
                + (bought.contains(id) ? [] : StressCorners.rounds(entry.body.body, fine, size: size, coarse: setup.size == .coarse))
                + StressCorners.points(along: sharp, near: finerAt[id] ?? [], within: size).map { (point: $0, size: StressCorners.reach) }
            corners.append(sharp)
            do {
                meshes.append(try VolumeMesher.mesh(fine.surface, faceNames: fine.names, size: size, refine: refine, ticket: ticket))
            } catch StressError.meshFailed(let why) {
                throw fine.surface.pinch == nil ? StressError.meshFailed(why) : StressError.touchesItself(entry.body.name)
            }
            materials.append(material); sizes.append(size)
            progress?(0.2 * Double(k + 1) / Double(included.count))
        }
        let joined = TetMesh.merged(meshes)
        let mesh = joined.mesh
        func whole(_ k: Int, _ face: UInt32) -> UInt32 { face + joined.faceStart[k] }
        func index(of id: FeatureID) -> Int? { included.firstIndex(of: id) }
        func faceIndex(_ k: Int, _ name: String) -> UInt32? { meshes[k].faceNames.firstIndex(of: name).map { whole(k, UInt32($0)) } }

        // One hold per body, so the answer says what each carries.
        var holds: [Hold] = [], holdOf: [Int?] = []
        for k in included.indices {
            if heldFaces[k].isEmpty { holdOf.append(nil); continue }
            holdOf.append(holds.count)
            holds.append(Hold(nodes: .faces(heldFaces[k].map { whole(k, $0) }), axes: .all))
        }
        // No flat bottom, but edges it stands on (the two legs of a stand): what is lowest is on the desk.
        if onDesk, holds.isEmpty {
            let up = -setup.down.vector, heights = mesh.nodes.map { simd_dot($0, up) }
            let floor = heights.min() ?? 0
            for k in included.indices {
                let end = k + 1 < included.count ? joined.nodeStart[k + 1] : mesh.nodes.count
                let feet = (joined.nodeStart[k]..<end).filter { heights[$0] < floor + DeskHold.tolerance }.map(UInt32.init)
                guard !feet.isEmpty else { continue }
                holdOf[k] = holds.count
                holds.append(Hold(nodes: .nodes(feet), axes: .all))
            }
        }

        // Each weight on its faces, whichever bodies they are on.
        var pushes: [Push] = [], firstWay = SIMD3<Double>.zero, firstFaces = Set<UInt32>()
        for (p, push) in setup.pushes.enumerated() {
            if push.turns {
                // About each round face's own axis; several faces round one axis share the turn as one.
                let faces = included.indices.flatMap { k in pushedFaces[k][p].map { whole(k, $0) } }
                guard !faces.isEmpty else { continue }
                let round = push.faces.compactMap { ref in try? all.first { $0.body.id == ref.body }?.body.body.faceCylinder(ref.face) }
                guard let first = round.first else { throw StressError.nothingToTurn }
                // Its own end: the way that points most toward +X, +Y or +Z.
                let d = first.direction, main = [d.x, d.y, d.z].max { abs($0) < abs($1) } ?? 1
                let axis = main < 0 ? -d : d
                pushes.append(.torque(faces: faces, moment: push.amount * 1000 * (push.direction == .turn ? 1 : -1), axis: axis))
                continue
            }
            if push.direction == .squeeze {
                for k in included.indices {
                    for face in pushedFaces[k][p].map({ whole(k, $0) }) {
                        var inward = SIMD3<Double>.zero, size = 0.0
                        for t in mesh.boundary where t.face == face {
                            let n = simd_cross(mesh.nodes[Int(t.n[1])] - mesh.nodes[Int(t.n[0])], mesh.nodes[Int(t.n[2])] - mesh.nodes[Int(t.n[0])])
                            inward -= n; size += simd_length(n)
                        }
                        if StressPush.goesAllRound(inward: inward, normals: size) { throw StressError.goesAllRound }
                        let force = push.force(inward: inward, down: setup.down.vector)
                        if firstFaces.isEmpty { firstFaces = [face]; firstWay = simd_normalize(inward) }
                        pushes.append(.force(faces: [face], total: force))
                    }
                }
                continue
            }
            let faces = included.indices.flatMap { k in pushedFaces[k][p].map { whole(k, $0) } }
            guard !faces.isEmpty else { continue }
            let wanted = Set(faces)
            var inward = SIMD3<Double>.zero, middle = SIMD3<Double>.zero, area = 0.0
            for t in mesh.boundary where wanted.contains(t.face) {
                let (a, b, c) = (mesh.nodes[Int(t.n[0])], mesh.nodes[Int(t.n[1])], mesh.nodes[Int(t.n[2])])
                let n = simd_cross(b - a, c - a)
                inward -= n
                area += simd_length(n) / 2
                middle += (a + b + c) / 3 * simd_length(n) / 2
            }
            if push.direction == .intoFace, StressPush.goesAllRound(inward: inward, normals: 2 * area) {
                throw StressError.goesAllRound
            }
            let force = push.force(inward: inward, down: setup.down.vector)
            if firstFaces.isEmpty, simd_length(force) > 0 { firstFaces = wanted; firstWay = simd_normalize(force) }
            // A weight on round faces (a hole, a peg) comes through a pin or screw, which presses on one side only.
            let bearing = push.faces.allSatisfy { ref in
                (try? all.first { $0.body.id == ref.body }?.body.body.faceCylinder(ref.face)) != nil
            }
            switch push.spread {
            case .even: pushes.append(.force(faces: faces, total: force, bearing: bearing))
            // The object's weight acts at the middle of where it rests.
            // set `height` above it (up is +Z, the way a weight doesn't hang), so a sideways push there tips it.
            case .stiff: pushes.append(.stiff(faces: faces, total: force,
                                              at: (area > 0 ? middle / area : .zero) + SIMD3(0, 0, max(0, push.height)),
                                              bearing: bearing))
            }
        }

        // Touching faces tied: the second body's face onto the first's, as far apart as a fifth of the finer mesh at most
        // (both are meshed from the same touching surfaces, so they differ only by how each mesh cuts curves), plus the
        // clearance for a thread in its bore.
        var ties: [Tie] = []
        var resting: [(tie: Int, a: FeatureID, b: FeatureID)] = []
        for j in joints {
            guard let ka = index(of: j.onto), let kb = index(of: j.body), let sa = shapes[j.onto], let sb = shapes[j.body],
                  let onto = faceIndex(ka, sa.names[Int(j.ontoFace)]), let face = faceIndex(kb, sb.names[Int(j.face)]) else { continue }
            if j.resting { resting.append((ties.count, j.onto, j.body)) }
            ties.append(Tie(faces: [face], onto: [onto], gap: max(0.05, min(sizes[ka], sizes[kb]) / 5) + j.gap, contact: j.contact))
        }

        // Nothing fixed and loads that cancel out (a clamp squeezing): nothing has to hold it, and the desk has no part in it.
        var balanced = false
        if onDesk || setup.held.isEmpty, !setup.ownWeight, !pushes.isEmpty {
            let free = StressModel(mesh: mesh, materials: materials, elementMaterial: [], holds: [], pushes: pushes, ties: [])
            balanced = (try? StressSolver.balancingHolds(free)) != nil
        }
        if balanced { holds = []; holdOf = holdOf.map { _ in nil } }

        // Every body must be held or joined, through others, to one that is; with nothing held, all to each other.
        if holds.isEmpty, !balanced { throw StressError.notHeld }
        let groups = finder.groups(included, joints)
        let held = Set(included.indices.filter { holdOf[$0] != nil }.map { included[$0] })
        if let loose = balanced ? groups.dropFirst().first : groups.first(where: { $0.isDisjoint(with: held) }),
           let id = included.first(where: loose.contains) {
            throw StressError.looseBody(all.first { $0.body.id == id }?.body.name ?? id)
        }

        var parts: [StressOutcome.Part] = []
        for (k, id) in included.enumerated() {
            let end = k + 1 < included.count ? joined.nodeStart[k + 1] : mesh.nodes.count
            let faceEnd = k + 1 < included.count ? joined.faceStart[k + 1] : UInt32(mesh.faceNames.count)
            parts.append(StressOutcome.Part(id: id, name: all.first { $0.body.id == id }?.body.name ?? id, material: materials[k],
                                            nodes: joined.nodeStart[k]..<end, faces: joined.faceStart[k]..<faceEnd,
                                            margin: .infinity, layerMargin: .infinity, carried: nil))
        }
        let elementMaterial = mesh.elements.indices.map { e in (joined.elementStart.lastIndex { $0 <= e }) ?? 0 }
        /// Each body's own weight, from its own filament, pulling the test's way down.
        func ownWeight() -> Push {
            let pull = included.map { id -> SIMD3<Double> in
                guard let entry = all.first(where: { $0.body.id == id }) else { return .zero }
                if bought.contains(id) { return setup.down.vector * PrintMaterial.steelDensity * 1e-6 * StressPush.gravity }
                let area = (try? entry.body.body.measure(.body))?.size ?? 0
                return setup.down.vector * OwnWeight.perVolume(volume: entry.body.body.volume, area: area, filament: entry.filament,
                                                               infill: fill?.infill ?? OwnWeight.infill, walls: fill?.wallLoops ?? OwnWeight.walls)
            }
            return .weight(perVolume: elementMaterial.map { pull[$0] })
        }
        if setup.ownWeight { pushes.append(ownWeight()) }
        if pushes.isEmpty { throw StressError.noLoad }
        var model = StressModel(mesh: mesh, materials: materials, elementMaterial: elementMaterial,
                                holds: holds, pushes: pushes, ties: ties)
        model.balanced = balanced
        if onDesk, !balanced {
            model.desk = setup.down.vector
            // Its own weight may be what keeps it standing, or what tips it over: then that counts, ticked or not.
            if !setup.ownWeight {
                var heavy = model
                heavy.pushes.append(ownWeight())
                if try model.deskTrouble(down: setup.down.vector) != nil || heavy.deskTrouble(down: setup.down.vector) != nil { model = heavy }
            }
        }
        if let fill, !fill.isSolid {
            // Body by body: two that touch are printed apart, each with its own walls.
            for (k, id) in included.enumerated() where !bought.contains(id) {
                if ticket?.isCancelled == true { throw CancellationError() }
                for (e, m) in fill.moments(meshes[k], up: up(id), body: id) { model.fill[joined.elementStart[k] + e] = m }
                model.ribs[k] = fill.ribs(up: up(id))
            }
        }
        var zone = Set<Int>(), layerZone = Set<Int>()
        for k in included.indices {
            let elements = joined.elementStart[k]..<(k + 1 < included.count ? joined.elementStart[k + 1] : mesh.elements.count)
            zone.formUnion(StressCorners.zone(mesh, nodes: parts[k].nodes, elements: elements, edges: corners[k]))
            layerZone.formUnion(StressCorners.zone(mesh, nodes: parts[k].nodes, elements: elements, edges: corners[k].map { .init(a: $0.a, b: $0.b) }))
        }
        return Prepared(model: model, parts: parts, holdOf: holdOf, missing: missing, diagonal: simd_length(hi - lo),
                        resting: resting, pushed: (firstFaces, firstWay), corners: corners, cornerNodes: zone, layerCornerNodes: layerZone)
    }

    /// The height of the lowest point of these surfaces, up being against `down`.
    static func lowest(_ surfaces: [Surface], down: SIMD3<Double>) -> Double {
        surfaces.map { s in s.surface.positions.reduce(Double.infinity) { min($0, -simd_dot($1, down)) } }.min() ?? .infinity
    }

    /// Whether, seen along `down`, one box lies over the other.
    private static func over(_ a: Surface, _ b: Surface, down: SIMD3<Double>) -> Bool {
        let shared = simd_min(a.hi, b.hi) - simd_max(a.lo, b.lo)
        return (0..<3).allSatisfy { abs(down[$0]) > 0.5 || shared[$0] > 0.5 }
    }
}
