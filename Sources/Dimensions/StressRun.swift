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
        /// MPa, the same right at a sharp edge that presses on another part, or is pressed on by one.
        var edgeStress = 0.0
        /// MPa, the same on the surface of a rounded inner corner, which is judged a little way in as well.
        var roundStress = 0.0
        /// N, what its own holds push back with: the share of the load it carries to where it is fixed (nil: not held,
        /// it passes its load on through glue).
        var carried: SIMD3<Double>?
        /// The load tape on its held faces would carry, shown when the test says they are taped (StressSetup.tape). Nil when
        /// not held, or the held faces don't lie flat.
        var tape: TapeCheck.Load?
        /// The mesh node worked hardest in it, away from where it is held fast: where it gives way first.
        var weakestNode: Int?
        /// That spot is at a sharp inner corner, which a round would ease.
        var weakestInCorner = false
        /// That spot is in the sparse infill, not in the walls: thicker plastic elsewhere does less for it than more infill.
        var weakestInInfill = false
    }

    var result: StressResult
    var mesh: TetMesh
    var parts: [Part]
    /// How many times the load before the most worked spot (in any body) reaches its filament's strength.
    var margin: Double { parts.map(\.margin).min() ?? .infinity }
    /// The same for the print layers (pulled apart or slid along each other), where prints split first; infinite when
    /// nothing works them. Each body's layers lie as it will print (`Part.layersUp`).
    var layerMargin: Double { parts.map(\.layerMargin).min() ?? .infinity }
    /// Whether the weight stays on, for which body is the weakest: steel keeps its strength under it, and plastic doesn't.
    var longTerm = false
    /// The same outcome, asked about a weight that stays on or about a short push.
    func judged(longTerm: Bool) -> StressOutcome {
        var out = self
        out.longTerm = longTerm
        return out
    }
    /// The body with the least margin.
    var weakest: Part? { parts.min { $0.margin(longTerm: longTerm) < $1.margin(longTerm: longTerm) } }
    /// How many times the load before the first body gives way, folding left aside.
    func strengthMargin(longTerm: Bool) -> Double { parts.map { $0.margin(longTerm: longTerm) }.min() ?? .infinity }
    /// This run's margin, cut for a weight that stays on. A squeezed part that nears the load it folds at bends more and more under it: its stress grows
    /// as the secant formula says for a post loaded off its middle, by 1 / cos(π/2 √(load / folding load)). Where bending and folding have little to do
    /// with each other that is on the careful side.
    func margin(longTerm: Bool) -> Double { margin(longTerm: longTerm, folds: folds) }
    private func margin(longTerm: Bool, folds: Double?) -> Double {
        var strength = strengthMargin(longTerm: longTerm)
        guard let folds else { return strength }
        func eased(_ share: Double) -> Double { cos(.pi / 2 * min(share, 1).squareRoot()) }
        // A part that was followed as it bent has the growth up to this load in its stress already.
        if bendFollowed, folds > 1 { strength /= eased(1 / folds) }
        // The load at which the grown stress reaches the strength: load = strength × cos(…), whose right side only falls.
        let most = foldingMargin(folds, longTerm: longTerm)
        var low = 0.0, high = most
        for _ in 0..<50 {
            let load = (low + high) / 2
            if load < strength * eased(load / most) { low = load } else { high = load }
        }
        return low
    }
    func foldingMargin(longTerm: Bool) -> Double? { folds.map { foldingMargin($0, longTerm: longTerm) } }
    /// (Folding goes by stiffness, not strength; what creep takes off that isn't known, so it is cut as much, by the plastic that keeps the least.)
    /// Where nothing folds before 600 times the load it isn't told at all (StressSolver.foldsNever): by then it takes next to nothing off.
    private func foldingMargin(_ folds: Double, longTerm: Bool) -> Double {
        folds * (parts.map { StressPanel.heldFraction(longTerm: longTerm, material: $0.material) }.min() ?? 1)
    }
    /// It folds before it breaks.
    func foldsFirst(longTerm: Bool) -> Bool { foldingMargin(longTerm: longTerm).map { $0 < strengthMargin(longTerm: longTerm) } ?? false }
    /// Where parts press or turn on each other folding isn't worked out. This is how many times the load it would take if the joints went on holding as
    /// they do now: never told as a number, only used to see whether a part is slim enough to warn of.
    var foldsPerhaps: Double?
    /// Whether folding was worked out at all.
    var foldingTold = true
    /// It might matter, and wasn't worked out. (Both are asked of what a weight that stays on leaves.)
    func mayFoldUntold(longTerm: Bool) -> Bool {
        foldsPerhaps.map { margin(longTerm: longTerm, folds: $0) < StressPanel.comfortable && foldingMargin($0, longTerm: longTerm) < 10 } ?? false
    }

    /// What the same test says at another level of detail.
    struct Check: Sendable {
        /// Its margin against a short push, and against a weight that stays on.
        var short: Double, long: Double
        /// The face nearest the weakest spot of whichever of the two runs says less.
        var face: FaceRef?
        /// Both runs followed the part as it bent, or neither did. Otherwise they differ by that, and not by their detail.
        var alike = true
    }
    var check: Check?
    /// Why the other level of detail gave no answer, when it was tried: the part slides, tips over or comes loose there, which this one doesn't show.
    var checkFailed: StressError?
    /// At the other level of detail the part doesn't stay where it is.
    var looseInCheck: Bool {
        switch checkFailed {
        case .swings, .unstable, .tipsOver, .liftsOff, .barelyStands: true
        default: false
        }
    }
    /// The margin the app says and judges by: the lower end of what the two levels of detail say.
    func safeMargin(longTerm: Bool) -> Double { min(margin(longTerm: longTerm), check.map { longTerm ? $0.long : $0.short } ?? .infinity) }
    /// Its upper end.
    func bestMargin(longTerm: Bool) -> Double { max(margin(longTerm: longTerm), check.map { longTerm ? $0.long : $0.short } ?? 0) }
    /// The two are so far apart that neither can be trusted.
    var unsteady: Bool { check?.alike == true && [false, true].contains { bestMargin(longTerm: $0) > StressRun.steady * safeMargin(longTerm: $0) } }
    /// How many times the load it takes before a thin squeezed part folds sideways; nil when that is far off, or can't be said (parts that press
    /// or turn on each other).
    var folds: Double?
    /// The weakest body's filament.
    var material: PrintMaterial { weakest?.material ?? parts[0].material }
    /// It bends more than 5 % of its size, all bodies together or any one on its own: past where a straight-line answer
    /// can be trusted.
    var bendsTooFar: Bool
    /// The load was put on in steps and the part followed as it bent, so the answer is not a straight-line one.
    var bendFollowed = false
    /// That was tried, and the part could not be followed to the whole load: it folds or snaps over on the way.
    var bendLost = false
    /// Held or pushed faces that are gone, or whose body is: what was fixed or pushed there is not in this result.
    var missing: [FaceRef]
    var missingFaces: Int { missing.count }
    /// The tested bodies' size corner to corner, together, mm.
    var diagonal: Double
    /// Pairs of faces glued because they touch (or a thread sits in its bore).
    var glued: Int
    /// The threads were meshed untwisted (straight), which is all a mesher can take in a few seconds.
    var threadsStraight = false
    /// Touching joints that are pulled apart: the glue holds them, but a part resting on another lets go unless it is glued
    /// or screwed there. The two bodies' names and the pull across the joint (N). A thread in its bore isn't counted.
    var pulledApart: [(a: String, b: String, newtons: Double)] = []
    /// The faces it took as joined only because they touch, pair by pair.
    var touching: [(a: FaceRef, b: FaceRef)] = []
    /// What the parts pass on to each other, and to what holds them.
    var forces: [StressForce] = []
    /// Parts turn on a bolt that is set to turn.
    var turnsOnBolts = false
    /// The walls and infill it was tested with; nil: as solid plastic.
    var fill: PrintFill?
    /// They came from Bambu Studio, rather than being the usual ones.
    var fillKnown = true
    /// Bodies that were hidden and so left out, though they lie against the tested ones.
    var leftOut: [String] = []
    /// Bodies among the tested ones that nothing joins to them, so left out too.
    var unjoined: [String] = []
    /// Balls for reference only that nothing says are steel, and so are left out as well.
    var plainBalls: [String] = []
    /// Bought bodies taken in as steel, and whether pins turning in holes or faces only pressing on each other carry some of the load.
    var steel: [String] = []
    /// Bodies for reference only that the test names and nothing says are steel: tested as this filament.
    var takenAsPrinted: [(name: String, material: String)] = []
    var jointed = false
    /// Balls carry some of it.
    var onBalls = false
    /// A part of it is free to slide some way that hardly any load drives it, and a little friction was taken to hold it there.
    var byFriction = false
    /// The friction that takes (a coefficient), and whether half of what the test allows would be too little: then it slips on a slippery day.
    var needsFriction: Double?
    var maySlip = false
    /// A part turns freely and its loads balance: it was kept at the angle it is drawn at.
    var keptStill = false
    /// Nothing held it: its loads cancel out (a clamp).
    var balanced = false
    /// N, what it takes to move the pushed faces as far as the test asks (a push by a distance).
    var neededForce: Double?
    /// The spot the result is about: the weakest body's (see `Part`).
    var weakestNode: Int? { weakest?.weakestNode }
    var weakestInCorner: Bool { weakest?.weakestInCorner ?? false }
    var weakestInInfill: Bool { weakest?.weakestInInfill ?? false }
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

    /// The face nearest the weakest spot.
    var weakestFace: FaceRef? {
        guard let k = weakestNode, let part = part(ofNode: k) else { return nil }
        let p = mesh.nodes[k]
        func far(_ t: BoundaryTriangle) -> Double { t.n.map { simd_distance_squared(mesh.nodes[Int($0)], p) }.min() ?? .infinity }
        return mesh.boundary.lazy.filter { part.faces.contains($0.face) }.min { far($0) < far($1) }
            .map { FaceRef(body: part.id, face: mesh.faceNames[Int($0.face)]) }
    }

    /// The part (body) node `k` belongs to.
    func part(ofNode k: Int) -> Part? { parts.first { $0.nodes.contains(k) } }
}

enum StressRun {
    /// `bodies`: every body of the document, with its filament; the test takes in those it needs. `bought`: those of them that are bought
    /// (bolts, bearings, rods) and so are steel. `threads`: the features that cut or grow threads (Thread, Twist Sweep); a thread and the bore it screws into are glued across their clearance.
    /// `straightThreads`: the bodies were built with those threads untwisted (see `straightThreads(_:)`), and the result says so.
    /// `fill`: the print's walls and infill; nil tests solid plastic. `onDesk`: the held faces are feet standing on a desk,
    /// which pushes back but never pulls; it throws `.tipsOver` or `.liftsOff` when the part would not stand.
    /// `bearings`: those of the bought that are bearings: what sits in their bore turns. `pivots`: the parts of bolts set to turn, and which bolt.
    /// `check`: run it again at the next coarser detail (none on Coarse) and keep what that says beside the answer.
    static func run(_ setup: StressSetup, bodies: [(body: BodyResult, filament: String?)], bought: Set<FeatureID> = [], bearings: Set<FeatureID> = [],
                    pivots: [FeatureID: FeatureID] = [:], threads: Set<FeatureID> = [], straightThreads: Bool = false, layersUp: [FeatureID: SIMD3<Double>] = [:], bed: SIMD3<Double>? = nil,
                    fill: PrintFill? = nil, onDesk: Bool = false, check: Bool = false, ticket: MeshTicket? = nil,
                    progress: ((Double) -> Void)? = nil) throws -> StressOutcome {
        func once(_ setup: StressSetup, closer: Bool, progress: ((Double) -> Void)?) throws -> StressOutcome {
            try run(setup, closer: closer, bodies: bodies, bought: bought, bearings: bearings, pivots: pivots, threads: threads, straightThreads: straightThreads,
                    layersUp: layersUp, bed: bed, fill: fill, onDesk: onDesk, ticket: ticket, progress: progress)
        }
        guard check, setup.size != .coarse else { return try once(setup, closer: setup.size != .coarse, progress: progress) }
        // The coarser run has a quarter to an eighth of the elements, so it adds little to the wait; a finer one could take half an hour.
        var outcome = try once(setup, closer: true) { progress?(0.8 * $0) }
        var coarser = setup
        coarser.size = setup.size == .fine ? .normal : .coarse
        do {
            let other = try once(coarser, closer: true) { progress?(0.8 + 0.2 * $0) }
            let less = other.margin(longTerm: setup.longTerm) < outcome.margin(longTerm: setup.longTerm) ? other : outcome
            outcome.check = .init(short: other.margin(longTerm: false), long: other.margin(longTerm: true), face: less.weakestFace,
                                  alike: other.bendFollowed == outcome.bendFollowed)
            // Of what else the two say, the worse counts.
            outcome.byFriction = outcome.byFriction || other.byFriction
            outcome.needsFriction = [outcome.needsFriction, other.needsFriction].compactMap { $0 }.max()
            outcome.maySlip = outcome.maySlip || other.maySlip
            outcome.bendLost = outcome.bendLost || other.bendLost
        } catch let error as StressError {
            // The answer stands, and says that it was not checked, and why.
            if ticket?.isCancelled == true { throw error }
            outcome.checkFailed = error
        }
        return outcome
    }

    /// Two levels of detail further apart than this many times don't agree. An assumption: tried parts that are read well came within 1.1.
    static let steady = 1.25

    /// One run of it. `closer`: with a second pass, which meshes finer round where the first found the most stress (an inner corner, a hole, a hook's
    /// bend), which a mesh fine only at the holds and loads cuts short.
    private static func run(_ setup: StressSetup, closer: Bool, bodies: [(body: BodyResult, filament: String?)], bought: Set<FeatureID>, bearings: Set<FeatureID>,
                            pivots: [FeatureID: FeatureID], threads: Set<FeatureID>, straightThreads: Bool, layersUp: [FeatureID: SIMD3<Double>], bed: SIMD3<Double>?,
                            fill: PrintFill?, onDesk: Bool, ticket: MeshTicket?, progress: ((Double) -> Void)?) throws -> StressOutcome {
        let passes = closer ? 2.0 : 1.0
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
        var needed: Double?, needsFriction: Double?, keptStill = false
        /// Solved, checked for a part that is free to swing, and with a push by a distance brought to that distance.
        func solved(_ prepared: Prepared, pass: Double) throws -> StressResult {
            let stop = { ticket?.isCancelled == true }
            var result: StressResult
            /// Free to move, but hardly driven that way: a little friction holds it.
            func held() throws -> StressResult? {
                if prepared.onBalls { return nil }  // they roll
                let held = try StressSolver.solveWithFriction(prepared.model, friction: setup.friction, stop: stop)
                if let held { needsFriction = max(needsFriction ?? 0, held.needsFriction ?? 0) }
                return held
            }
            do {
                result = try StressSolver.solve(prepared.model, progress: { step(pass)(0.2 + 0.8 * $0) }, stop: stop)
                if prepared.jointed, StressSolver.hangingByATrace(prepared.model, result) > 0.5 {
                    func moves(_ p: StressOutcome.Part) -> Double { p.nodes.reduce(0) { max($0, simd_length(result.displacement[$1])) } }
                    let name = prepared.parts.max { moves($0) < moves($1) }?.name ?? ""
                    guard let still = try held() else { throw StressError.swings(name) }
                    result = still
                } else if setup.pushes.first?.byDistance != true, let still = keptAtItsAngle(result, prepared) {
                    result = still
                    keptStill = true
                }
            } catch StressError.unstable where prepared.jointed {
                let pushed = setup.pushes.first?.faces.first?.body
                guard let still = try held() else { throw StressError.swings((prepared.parts.first { $0.id == pushed } ?? prepared.parts[0]).name) }
                result = still
            }
            result = infillJudged(result, prepared, fill, up: up)
            guard let push = setup.pushes.first, push.byDistance else { return result }
            let (moved, way) = prepared.moved(by: result)
            guard moved > 1e-9, simd_length(way) > 0 else { throw StressError.distanceMeetsNothing }
            needed = push.newtons * push.amount / moved
            return result.scaled(by: push.amount / moved)
        }
        var prepared = try prepare(setup, bodies: bodies, bought: bought, bearings: bearings, pivots: pivots, threads: threads, fill: fill, onDesk: onDesk, up: up, ticket: ticket,
                                   progress: { step(0)(0.2 * $0) })
        var result = try solved(prepared, pass: 0)
        let ups = prepared.parts.map { up($0.id) }
        // Folding is a matter of the whole shape, not of one spot: the first mesh tells it, and on the finer one it took longer than the solve.
        var folds: Double?, foldingTold = StressSolver.canTellFolding(result)
        do { folds = try StressSolver.foldingLoad(result, throughJoints: true, stop: { ticket?.isCancelled == true }) } catch StressError.unstable { foldingTold = false }
        let first = (prepared: prepared, result: result)
        if passes > 1 {
            let hot = hotSpots(result, prepared, ups: ups)
            if !hot.isEmpty {
                do {
                    let finer = try prepare(setup, bodies: bodies, bought: bought, bearings: bearings, pivots: pivots, threads: threads, finerAt: hot, fill: fill, onDesk: onDesk, up: up,
                                            ticket: ticket,
                                            progress: { step(1)(0.2 * $0) })
                    result = try solved(finer, pass: 1)
                    prepared = finer
                } catch StressError.tooDetailed, StressError.tooManyJoined {
                    // Too many elements made finer: the first pass's answer stands.
                }
            }
        }
        let stop = { ticket?.isCancelled == true }
        let bendsFar = result.maxDisplacement > 0.05 * prepared.diagonal || prepared.parts.contains { bendsTooFar($0, result, prepared.model.mesh) }
        // Too fine to be followed as it bends, where the first mesh is not: then that one says more.
        if bendsFar, prepared.model.mesh.elements.count > followedUpTo, first.prepared.model.mesh.elements.count <= followedUpTo {
            (prepared, result) = first
        }
        let model = prepared.model
        var parts = prepared.parts
        // Bent that far the load no longer acts where it is drawn: put on in steps, the part is followed. Not when it is moved by a distance,
        // whose force was found on the straight line, nor on a mesh that would take many minutes.
        var bendFollowed = false, bendLost = false
        if bendsFar, needed == nil, model.mesh.elements.count <= followedUpTo, StressSolver.canFollowBend(model) {
            if let bent = try StressSolver.solveBending(model, stop: stop) {
                result = infillJudged(bent, prepared, fill, up: up)
                bendFollowed = true
            } else {
                bendLost = true
            }
        }
        // Where a face is held fast the stress at its edges grows without limit as the mesh gets finer: the margins go by
        // the rest of the part, and that spot's stress is kept apart.
        // So does the rim of a pin's end, where it presses with its bare edge.
        let held = model.heldZone(), set = held.union(model.pinEndZone())
        // And so does the sharp edge with which one part presses on another, on both of them.
        let edgeNodes = prepared.edgeNodes(result)
        let zone = set.union(prepared.cornerNodes).union(edgeNodes), layerZone = set.union(prepared.layerCornerNodes).union(edgeNodes)
        for (k, part) in parts.enumerated() {
            let up = ups[k]
            parts[k].layersUp = up
            parts[k].cornerStress = part.nodes.lazy.filter { prepared.cornerNodes.contains($0) && !prepared.roundNodes.contains($0) && !held.contains($0) }
                .map { part.material.equivalent(result.nodeStress[$0]) }.max() ?? 0
            parts[k].roundStress = part.nodes.lazy.filter { prepared.roundNodes.contains($0) && !held.contains($0) && !edgeNodes.contains($0) }
                .map { part.material.equivalent(result.nodeStress[$0]) }.max() ?? 0
            parts[k].edgeStress = part.nodes.lazy.filter { edgeNodes.contains($0) && !held.contains($0) && !prepared.cornerNodes.contains($0) }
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
            // Where the smaller of its two margins comes from.
            let byLayers = parts[k].layerMargin < parts[k].margin, out = byLayers ? layerZone : zone
            let away = part.nodes.filter { !out.contains($0) }
            parts[k].weakestNode = (away.isEmpty ? Array(part.nodes) : away).map {
                ($0, byLayers ? layerDemand(result.nodeStress[$0], up: up) : part.material.equivalent(result.nodeStress[$0]))
            }.max { $0.1 < $1.1 }?.0
            if let spot = parts[k].weakestNode {
                let near = prepared.cornerNodes.isEmpty ? prepared.diagonal / 60 : 0
                parts[k].weakestInCorner = prepared.corners[k].contains { StressCorners.distance(model.mesh.nodes[spot], $0) < max($0.reach + StressCorners.reach, near) }
                parts[k].weakestInInfill = !bought.contains(part.id)
                    && fill?.infillNodes(model.mesh, nodes: spot..<spot + 1, faces: part.faces, up: up, body: part.id).isEmpty == false
            }
        }
        var deskRoom: Double?
        if model.desk != nil, let f = try model.footings(down: setup.down.vector).min(by: { $0.room / $0.width < $1.room / $1.width }),
           f.room < max(1, 0.1 * f.width) { deskRoom = max(f.room, 0) }
        var outcome = StressOutcome(result: result, mesh: model.mesh, parts: parts,
                             bendsTooFar: bendsFar, bendFollowed: bendFollowed,
                             missing: prepared.missing, diagonal: prepared.diagonal, glued: model.ties.filter { $0.contact == nil }.count,
                             threadsStraight: straightThreads, pulledApart: pulledApart(result, prepared), fill: fill,
                             held: Set(setup.held), pushed: Set(setup.pushes.flatMap(\.faces)), deskRoom: deskRoom)
        outcome.longTerm = setup.longTerm
        outcome.bendLost = bendLost
        outcome.heldNodes = layerZone
        outcome.jointed = prepared.jointed
        outcome.onBalls = prepared.onBalls
        outcome.foldingTold = foldingTold
        if foldingTold { outcome.folds = folds } else { outcome.foldsPerhaps = folds }
        outcome.byFriction = needsFriction != nil
        outcome.needsFriction = needsFriction
        outcome.maySlip = needsFriction.map { $0 > setup.friction / 2 } ?? false
        outcome.keptStill = keptStill
        outcome.touching = prepared.touching
        outcome.forces = forces(result, prepared)
        outcome.turnsOnBolts = parts.contains { pivots[$0.id] != nil }
        if setup.glueTouching {
            let taken = Set(parts.map(\.id)), boxes = bodies.filter { taken.contains($0.body.id) }.compactMap(\.body.body.bounds)
            outcome.unjoined = bodies.filter { b in
                guard !taken.contains(b.body.id), let c = b.body.body.bounds else { return false }
                return boxes.contains { all(c.min - StressJointFinder.play .<= $0.max) && all($0.min .<= c.max + StressJointFinder.play) }
            }.map(\.body.name)
        }
        outcome.balanced = model.balanced
        outcome.neededForce = needed
        outcome.steel = parts.filter { bought.contains($0.id) }.map(\.name)
        return outcome
    }

    /// The test on the part as `document` draws it, `bodies` being what it built (with their filaments): any twisted thread
    /// is untwisted first, on a rebuilt copy of the document (the part itself is not touched), and threads are glued into
    /// their bores.
    static func run(_ setup: StressSetup, document: CADDocument, bodies: [(body: BodyResult, filament: String?)],
                    layersUp: [FeatureID: SIMD3<Double>] = [:], fill: PrintFill? = nil, onDesk: Bool = false, check: Bool = false, ticket: MeshTicket? = nil,
                    progress: ((Double) -> Void)? = nil) throws -> StressOutcome {
        var tested = bodies, straight = false
        if let copy = straightThreads(document) {
            let rebuilt = Regenerator.regenerate(copy).bodies
            // A body the copy could not build is tested as it is.
            tested = bodies.map { b in rebuilt.first { $0.id == b.body.id }.map { (body: $0, filament: b.filament) } ?? b }
            straight = true
        }
        if ticket?.isCancelled == true { throw CancellationError() }
        let setup = try setup.workedOut(ParameterEvaluator.evaluate(document.parameters))
        func those(_ are: (FeatureID, String) -> Bool) -> Set<FeatureID> { Set(tested.filter { are($0.body.id, $0.body.name) }.map(\.body.id)) }
        let bought = those { document.isHardware($0, named: $1) }
        var outcome = try run(setup, bodies: tested, bought: bought, bearings: those { document.isBearing($0, named: $1) },
                              pivots: Dictionary(uniqueKeysWithValues: bought.compactMap { id in document.turningBolt(id).map { (id, $0) } }), threads: threadFeatures(document),
                              straightThreads: straight, layersUp: layersUp, fill: fill, onDesk: onDesk, check: check, ticket: ticket, progress: progress)
        outcome.pickedUps = layersUp
        outcome.takenAsPrinted = outcome.parts.filter { document.isReference($0.id) && !bought.contains($0.id) }.map { ($0.name, $0.material.name) }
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
            let edges = prepared.corners[k] + prepared.roundings[k]
            let corners = edges.isEmpty ? [] : Set(part.nodes.filter { n in
                avoid.contains(n) && !fast.contains(n) && edges.contains { StressCorners.distance(mesh.nodes[n], $0) < 0.01 }
            })
            let worked = part.nodes.filter { !avoid.contains($0) || corners.contains($0) }
                .map { (node: $0, work: StressView.work(result.nodeStress[$0], part.material, up: ups[k])) }
                .sorted { $0.work > $1.work }
            guard let top = worked.first?.work, top > 0 else { continue }
            let count = min(200, max(8, worked.count / 50))
            let points = worked.prefix(count).filter { $0.work >= 0.5 * top }.map { prepared.model.mesh.nodes[$0.node] }
            if !points.isEmpty { out[part.id] = points }
        }
        // Bought steel is far from its limit as a rule, and keeps its first mesh. If not, that may be the mesh's doing: along the edges where it
        // touches another part, or a slim round pin that came out six-sided. Those get finer, and what is left is the steel's own.
        for (k, part) in prepared.parts.enumerated() where part.material == .steel && !(prepared.steelEdges[k].isEmpty) {
            let worst = result.peak({ part.material.equivalent($0) }, nodes: part.nodes, outside: prepared.steelNodes.union(prepared.cornerNodes).union(fast)).away
            guard worst * steelIsFar > part.material.strength else { continue }
            let edges = prepared.steelEdges[k], points = edges.map { ($0.a + $0.b) / 2 }
            out[part.id] = stride(from: 0, to: points.count, by: max(1, points.count / 200)).map { points[$0] }
        }
        return out
    }

    /// Steel with this margin or more needs no closer look.
    static let steelIsFar = 5.0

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
    /// The most elements for a part that bends far to be followed in steps, each of which is several solves.
    static let followedUpTo = 40_000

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
        var missing: [FaceRef]
        var diagonal: Double
        /// The ties of faces that only touch (not a thread in its bore), as indices into the model's ties, and the bodies.
        var resting: [(tie: Int, a: FeatureID, b: FeatureID)] = []
        /// The two bodies of each of the model's ties.
        var tieBodies: [(body: FeatureID, onto: FeatureID)] = []
        /// Some joints only press: a pin in its hole, a stop.
        /// The faces of those (see `StressOutcome.touching`).
        var touching: [(a: FaceRef, b: FaceRef)] = []
        var jointed: Bool { model.ties.contains { $0.contact != nil } }
        /// Balls carry some of it.
        var onBalls = false
        /// The first weight's faces, and the way it pushes them.
        var pushed: (faces: Set<UInt32>, way: SIMD3<Double>) = ([], .zero)
        /// The one place on those faces it pushes at, if it has one.
        var spot: Push.Spot?
        /// Each body's sharp inner corners, and the nodes too near one to be judged by (see `StressCorners`).
        var corners: [[StressCorners.Edge]] = []
        var cornerNodes: Set<Int> = []
        /// The rounded ones, and those of `cornerNodes` that are near one of these only.
        var roundings: [[StressCorners.Edge]] = []
        var roundNodes: Set<Int> = []
        /// The same for the bond between the layers, which is judged closer in: the broken bars say nothing about it.
        var layerCornerNodes: Set<Int> = []
        /// The nodes of bought steel too near an edge where it touches another part, glued or not (see `StressModel.jointEdges`).
        var steelNodes: Set<Int> = []
        var steelEdges: [[StressCorners.Edge]] = []

        /// The nodes too near a sharp edge that presses on another part to be judged by, on both parts.
        func edgeNodes(_ result: StressResult) -> Set<Int> {
            guard jointed else { return steelNodes }
            let pressing = model.pressingEdges(result)
            guard !pressing.isEmpty else { return steelNodes }
            var out = steelNodes
            for (k, part) in parts.enumerated() where part.material != .steel {
                let mine = pressing.flatMap { e in
                    (part.faces.contains(e.face) ? [StressCorners.Edge(a: e.own.0, b: e.own.1)] : [])
                        + (part.faces.contains(e.onto) ? [StressCorners.Edge(a: e.other.0, b: e.other.1)] : [])
                }
                guard !mine.isEmpty, let first = model.elementMaterial.firstIndex(of: k), let last = model.elementMaterial.lastIndex(of: k) else { continue }
                out.formUnion(StressCorners.zone(model.mesh, nodes: part.nodes, elements: first..<last + 1, edges: mine))
            }
            return out
        }

        /// How far the first weight's faces go its way, on average, and that way.
        func moved(by result: StressResult) -> (Double, SIMD3<Double>) {
            var sum = 0.0, area = 0.0
            for t in model.mesh.boundary where pushed.faces.contains(t.face) {
                let n = t.n.map { Int($0) }, p = n.prefix(3).map { model.mesh.nodes[$0] }
                if let spot {
                    let u = n.map { simd_dot(result.displacement[$0], pushed.way) }
                    for piece in StressSolver.pieces(model.mesh, t, in: spot) {
                        let l = piece.at
                        let corners = l.x * (2 * l.x - 1) * u[0] + l.y * (2 * l.y - 1) * u[1] + l.z * (2 * l.z - 1) * u[2]
                        sum += piece.area * (corners + 4 * (l.x * l.y * u[3] + l.y * l.z * u[4] + l.z * l.x * u[5]))
                        area += piece.area
                    }
                    continue
                }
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
    static func prepare(_ setup: StressSetup, bodies all: [(body: BodyResult, filament: String?)], bought: Set<FeatureID> = [],
                        bearings: Set<FeatureID> = [], pivots: [FeatureID: FeatureID] = [:], threads: Set<FeatureID> = [],
                        finerAt: [FeatureID: [SIMD3<Double>]] = [:],
                        fill: PrintFill? = nil, onDesk: Bool = false,
                        up: (FeatureID) -> SIMD3<Double> = { _ in SIMD3(0, 0, 1) }, atMost: Int = VolumeMesher.maxJoined,
                        ticket: MeshTicket? = nil, progress: ((Double) -> Void)? = nil) throws -> Prepared {
        let named = setup.bodies.isEmpty && (onDesk || setup.ownWeight) ? [setup.body] : setup.bodies
        guard !named.isEmpty else { throw setup.held.isEmpty ? StressError.notHeld : StressError.noLoad }
        if setup.pushes.contains(where: \.byDistance), setup.pushes.count > 1 || setup.ownWeight { throw StressError.distanceNotAlone }
        let known = all.filter { b in named.contains(b.body.id) || setup.glueTouching }
        var shapes: [FeatureID: Surface] = [:]
        for b in known { shapes[b.body.id] = try surface(of: b.body.body) }

        // The bodies taken in: those named, then any joined to one already in, until no more join.
        var included = named.filter { id in all.contains { $0.body.id == id } }
        var joints: [StressJoint] = []
        let finder = StressJointFinder(known.map { ($0.body.id, .init(body: $0.body.body, surface: shapes[$0.body.id]!, bought: bought.contains($0.body.id),
                                                                            bearing: bearings.contains($0.body.id), pivot: pivots[$0.body.id])) },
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
        // What is on a body that is gone; the bodies there are add the faces they lost.
        var missing = (setup.held + setup.pushes.flatMap(\.faces)).filter { !included.contains($0.body) }
        var heldFaces: [[UInt32]] = [], pushedFaces: [[[UInt32]]] = []
        var corners: [[StressCorners.Edge]] = [], roundings: [[StressCorners.Edge]] = []
        var steel: [FeatureID: SurfaceMesh] = [:]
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
                    guard let i = fine.names.firstIndex(of: ref.face) else { missing.append(ref); return nil }
                    return UInt32(i)
                }
            }
            let held = faces(setup.held), pushed = setup.pushes.map { faces($0.faces) }
            if !Set(held).isDisjoint(with: pushed.flatMap { $0 }) { throw StressError.pushOnHeld }
            heldFaces.append(held); pushedFaces.append(pushed)
            // Glued faces by name, from the coarse surface the touch test used.
            // (A ball touches at a point, which is made finer below: all of it that fine, two dozen of them would be too much to work out.)
            let gluedNames = joints.compactMap { j in
                j.point != nil ? nil : j.body == id ? coarse.names[Int(j.face)] : j.onto == id ? coarse.names[Int(j.ontoFace)] : nil
            }
            let gluedHere = gluedNames.compactMap { fine.names.firstIndex(of: $0).map(UInt32.init) }
            let sharp = bought.contains(id) ? [] : StressCorners.edges(fine.surface, material)
            let round = bought.contains(id) ? [] : StressCorners.roundings(fine.surface, material, size: coarse.diagonal)
            // Finer near the faces that matter: a point on every few of their triangles.
            let touched = Set(held + pushed.flatMap { $0 } + gluedHere)
            let tris = fine.surface.triangles, pos = fine.surface.positions
            let near = tris.indices.filter { touched.contains(fine.surface.triangleFace[$0]) }
            let step = max(1, near.count / 300)
            let refine = stride(from: 0, to: near.count, by: step).map { j -> (point: SIMD3<Double>, size: Double) in
                let t = tris[near[j]]
                return ((pos[Int(t.x)] + pos[Int(t.y)] + pos[Int(t.z)]) / 3, size / 3)
            } + (finerAt[id] ?? []).map { (point: $0, size: bought.contains(id) ? min(size / 3, 0.7 * StressCorners.reach) : size / 6) }
                // A ball touches at a point: both need nodes there.
                + joints.compactMap { j in j.point.flatMap { j.body == id || j.onto == id ? (point: $0, size: size / 6) : nil } }
                + (bought.contains(id) && finerAt[id] == nil ? [] : StressCorners.rounds(entry.body.body, fine, size: size, coarse: setup.size == .coarse))
                + StressCorners.points(along: sharp, near: finerAt[id] ?? [], within: size).map { (point: $0, size: StressCorners.reach) }
                + StressCorners.points(along: round, near: finerAt[id] ?? [], within: size).map { (point: $0, size: StressCorners.reach) }
            corners.append(sharp); roundings.append(round)
            if bought.contains(id) { steel[id] = fine.surface }
            do {
                meshes.append(try VolumeMesher.mesh(fine.surface, faceNames: fine.names, size: size, refine: refine, ticket: ticket))
            } catch StressError.meshFailed(let why) {
                throw meshError(why, entry.body.name, pinched: fine.surface.pinch != nil)
            }
            if included.count > 1, meshes.reduce(0, { $0 + $1.elements.count }) > atMost { throw StressError.tooManyJoined(bodies: included.count - 1) }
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
        var pushes: [Push] = [], firstWay = SIMD3<Double>.zero, firstFaces = Set<UInt32>(), firstSpot: Push.Spot?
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
            case .spot:
                let spot = Push.Spot(at: push.at ?? (area > 0 ? middle / area : .zero), radius: push.width / 2)
                if p == 0 { firstSpot = spot }
                pushes.append(.force(faces: faces, total: force, spot: spot))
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
        var resting: [(tie: Int, a: FeatureID, b: FeatureID)] = [], touching: [(a: FaceRef, b: FaceRef)] = []
        var tieBodies: [(body: FeatureID, onto: FeatureID)] = []
        for j in joints {
            guard let ka = index(of: j.onto), let kb = index(of: j.body), let sa = shapes[j.onto], let sb = shapes[j.body],
                  let onto = faceIndex(ka, sa.names[Int(j.ontoFace)]), let face = faceIndex(kb, sb.names[Int(j.face)]) else { continue }
            if j.resting {
                resting.append((ties.count, j.onto, j.body))
                touching.append((FaceRef(body: j.onto, face: sa.names[Int(j.ontoFace)]), FaceRef(body: j.body, face: sb.names[Int(j.face)])))
            }
            tieBodies.append((j.body, j.onto))
            // A ball on a flat only where it touches: a wide patch would hold the flat level.
            let onFlat = if j.point != nil, case .flat = j.contact { true } else { false }
            ties.append(Tie(faces: [face], onto: [onto], gap: (onFlat ? 0.05 : max(0.05, min(sizes[ka], sizes[kb]) / 5)) + j.gap, contact: j.contact))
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
        var zone = Set<Int>(), layerZone = Set<Int>(), roundZone = Set<Int>()
        for k in included.indices {
            let elements = joined.elementStart[k]..<(k + 1 < included.count ? joined.elementStart[k + 1] : mesh.elements.count)
            zone.formUnion(StressCorners.zone(mesh, nodes: parts[k].nodes, elements: elements, edges: corners[k]))
            layerZone.formUnion(StressCorners.zone(mesh, nodes: parts[k].nodes, elements: elements, edges: corners[k].map { .init(a: $0.a, b: $0.b) }))
            roundZone.formUnion(StressCorners.zone(mesh, nodes: parts[k].nodes, elements: elements, edges: roundings[k]))
            layerZone.formUnion(StressCorners.zone(mesh, nodes: parts[k].nodes, elements: elements,
                                                   edges: roundings[k].map { .init(a: $0.a, b: $0.b, reach: min($0.reach, StressCorners.reach)) }))
        }
        // Bought steel is judged a little way off the edges where it touches another part, but never further off than half its own thickness. It gives a
        // little at such a spot and goes on carrying; bent or sheared too far, it still reads so right beside it.
        var steelNodes = Set<Int>(), steelEdges: [[StressCorners.Edge]] = []
        for (k, id) in included.enumerated() {
            guard let surface = steel[id] else { steelEdges.append([]); continue }
            let elements = joined.elementStart[k]..<(k + 1 < included.count ? joined.elementStart[k + 1] : mesh.elements.count)
            let edges = model.jointEdges(on: parts[k].faces).map { e in
                StressCorners.Edge(a: e.a, b: e.b, reach: min(StressCorners.reach, surface.depth(from: e.inside, along: -e.out) / 2))
            }
            steelEdges.append(edges)
            steelNodes.formUnion(StressCorners.zone(mesh, nodes: parts[k].nodes, elements: elements, edges: edges))
        }
        roundZone.subtract(zone)
        zone.formUnion(roundZone)
        // Where a ball presses, on it and round it: a point's load on a node or two reads the higher the finer the mesh.
        for j in joints {
            guard let at = j.point, let ball = finder.ball(j.body) else { continue }
            for (id, middle, reach) in [(j.body, at, 0.5 * ball.radius), (j.onto, ball.center, 1.25 * ball.radius)] {
                guard let k = index(of: id) else { continue }
                let near = parts[k].nodes.filter { simd_distance(mesh.nodes[$0], middle) < reach }
                zone.formUnion(near); layerZone.formUnion(near)
            }
        }
        return Prepared(model: model, parts: parts, holdOf: holdOf, missing: missing, diagonal: simd_length(hi - lo),
                        resting: resting, tieBodies: tieBodies, touching: touching, onBalls: joints.contains { $0.point != nil }, pushed: (firstFaces, firstWay), spot: firstSpot, corners: corners, cornerNodes: zone, roundings: roundings,
                        roundNodes: roundZone, layerCornerNodes: layerZone, steelNodes: steelNodes, steelEdges: steelEdges)
    }

    /// What to say when the mesher gives up on the body called `name`.
    static func meshError(_ why: String, _ name: String, pinched: Bool) -> StressError {
        pinched ? .touchesItself(name) : .cantMesh(name, why: why)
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
