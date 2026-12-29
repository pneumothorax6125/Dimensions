// After a strength test: going to the spot that gives way first, and trying what might help without changing the part (another
// filament, more walls, another side down), so the margins can be compared. Every number is an estimate, like the test's own.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import CADStress
import Foundation
import simd

/// One thing that was tried, and what the margin becomes.
struct StressFix: Equatable, Identifiable {
    enum Kind: Equatable {
        case filament(String)
        case walls(Int)
        /// The body and the flat face to put on the bed.
        case side(FeatureID, String)
        /// Only the weakest spot printed solid, the rest as it is.
        case solidSpot(SolidSpot)
    }

    var kind: Kind
    /// "PETG instead of PLA".
    var title: String
    /// Cut for a weight that stays on, like the result's own; nil when it couldn't be worked out.
    var margin: Double?
    var id: String { title }

    /// Whether it is worth doing: a twentieth more is within the estimate's own error.
    static func helps(_ margin: Double, over now: Double) -> Bool { margin > 1.05 * now }
}

struct StressFixes: Equatable {
    /// The run they were worked out from, and whether the weight stayed on: another run makes them out of date.
    var run: Int
    var longTerm: Bool
    var now: Double
    /// Best first.
    var tried: [StressFix]
}

extension DocumentModel {
    // MARK: the weakest spot

    /// Turns the view to where the part gives way first, close enough to see it with what is round it.
    func showWeakestSpot() {
        guard let o = stressOutcome, !stressStale, let k = o.weakestNode, o.mesh.nodes.indices.contains(k) else { return }
        let out = Self.outward(of: k, in: o)
        let bend = showStressBend ? StressView.bendScale(o) : 0  // where the drawing shows it
        let at = o.mesh.nodes[k] + bend * o.result.displacement[k]
        let reach = SIMD3<Double>(repeating: max(5, 0.12 * o.diagonal))
        // A little from above and beside, so that it isn't looked at flat on.
        let normal = simd_normalize(out + (abs(out.z) > 0.9 ? SIMD3(0.4, -0.6, 0) : SIMD3(-out.y, out.x, 0) * 0.4 + SIMD3(0, 0, 0.4)))
        send(.lookFit(min: SIMD3<Float>(at - reach), max: SIMD3<Float>(at + reach), normal: SIMD3<Float>(normal)))
    }

    /// The way out of the part at a mesh node: the mean of the outer faces it is on, else away from the body's middle.
    static func outward(of node: Int, in o: StressOutcome) -> SIMD3<Double> {
        let nodes = o.mesh.nodes
        var sum = SIMD3<Double>.zero
        for t in o.mesh.boundary where t.n.contains(where: { Int($0) == node }) {
            let a = nodes[Int(t.n[0])], b = nodes[Int(t.n[1])], c = nodes[Int(t.n[2])]
            sum += simd_normalize(simd_cross(b - a, c - a))
        }
        if simd_length(sum) < 0.1, let part = o.part(ofNode: node) {
            let middle = part.nodes.reduce(SIMD3<Double>.zero) { $0 + nodes[$1] } / Double(max(part.nodes.count, 1))
            sum = nodes[node] - middle
        }
        return simd_length(sum) > 1e-6 ? simd_normalize(sum) : SIMD3(0, 0, 1)
    }

    // MARK: what would fix it

    /// The answers for the active test, while they are about the result on screen.
    var activeStressFixes: StressFixes? {
        guard let test = activeStressTest, !stressStale, let fixes = stressFixes[test.id],
              fixes.run == stressRunNumbers[test.id], fixes.longTerm == test.longTerm else { return nil }
        return fixes
    }

    /// The flat faces the weakest body could lie on instead, the one whose layers the load works least first. Small ones are left out:
    /// a part doesn't stand on them.
    static func otherSides(of body: KBody, _ outcome: StressOutcome, _ part: StressOutcome.Part) -> [(face: String, down: SIMD3<Double>)] {
        let flats = body.faceNames.compactMap { name -> (String, SIMD3<Double>, Double)? in
            guard let m = try? body.measure(.face(name)), m.geometry == .plane, let n = m.direction else { return nil }
            return (name, simd_normalize(n), m.size)
        }
        let biggest = flats.map(\.2).max() ?? 0
        // Upside down the layers lie the same way: only faces that lay them another way are worth trying.
        struct Way { var face: String, down: SIMD3<Double>, demand: Double, area: Double }
        let least = max(50, 0.1 * biggest)
        var ways: [Way] = []
        for (face, down, area) in flats where area >= least && abs(simd_dot(down, part.layersUp)) < 0.9 {
            var demand = 0.0
            for k in part.nodes { demand = max(demand, StressRun.layerDemand(outcome.result.nodeStress[k], up: -down)) }
            ways.append(Way(face: face, down: down, demand: demand, area: area))
        }
        ways.sort { a, b in
            let same = abs(a.demand - b.demand) <= 0.01 * max(a.demand, b.demand)
            return same ? a.area > b.area : a.demand < b.demand
        }
        return ways.map { ($0.face, $0.down) }
    }

    /// Runs the active test again with each change that might help, one at a time, on copies: the part and the test stay as they are.
    func tryStressFixes() {
        guard let test = activeStressTest, let outcome = stressOutcome, !stressStale, !stressRunning, let weakest = outcome.weakest,
              let number = stressRunNumbers[test.id], let body = result?.body(weakest.id) else { return }
        struct Try: @unchecked Sendable {
            var kind: StressFix.Kind, title: String
            var filament: String?
            var fill: PrintFill
            var layersUp: [FeatureID: SIMD3<Double>]
        }
        let named = Set(asRun(test).bodies)
        let all = testable(naming: named).map { (body: $0, filament: filamentLine(of: $0.id)) }
        let fill = printFill, ups = pickedLayersUp
        let several = outcome.parts.count > 1 ? " for \(weakest.name)" : ""
        let line = filamentLine(of: weakest.id)
        var tries: [Try] = []
        // PETG is as easy to print at home as PLA; from PETG the next step up is PC.
        let other = weakest.material.strength < 50 ? "PETG" : weakest.material.name == "PETG" ? "PC" : nil
        if let other { tries.append(Try(kind: .filament(other), title: "\(other) instead of \(line ?? "PLA")\(several)", filament: other, fill: fill, layersUp: ups)) }
        if !fill.isSolid, fill.wallLoops > 0 {
            var more = fill
            more.wallLoops += 2
            more.walls *= Double(more.wallLoops) / Double(fill.wallLoops)
            tries.append(Try(kind: .walls(more.wallLoops), title: "\(more.wallLoops) walls instead of \(fill.wallLoops)", filament: line, fill: more, layersUp: ups))
        }
        if !fill.isSolid, let k = outcome.weakestNode {
            // Big enough to spread the load past the spot, and still a small part of the whole.
            let spot = SolidSpot(body: weakest.id, at: outcome.mesh.nodes[k], radius: min(max(8, 0.12 * outcome.diagonal), 30), walls: fill.wallLoops + 2)
            var stronger = fill
            stronger.solidSpots.append(spot)
            tries.append(Try(kind: .solidSpot(spot), title: "Only the weakest spot printed solid", filament: line, fill: stronger, layersUp: ups))
        }
        if let side = Self.otherSides(of: body, outcome, weakest).first {
            var turned = ups
            turned[weakest.id] = -side.down
            tries.append(Try(kind: .side(weakest.id, side.face), title: "Printed on another side\(several)", filament: line, fill: fill, layersUp: turned))
        }
        guard !tries.isEmpty else { return }
        let now = outcome.margin(longTerm: test.longTerm), run = asRun(test), onDesk = test.held.isEmpty
        struct Job: @unchecked Sendable {
            let document: CADDocument, bodies: [(body: BodyResult, filament: String?)], run: StressSetup, tries: [Try], weakest: FeatureID
        }
        let job = Job(document: document, bodies: all, run: run, tries: tries, weakest: weakest.id)
        stressGeneration += 1
        let generation = stressGeneration
        stressRunning = true
        stressProgress = 0
        stressStartedAt = Date()
        stressMessage = nil
        stressTask = Task.detached(priority: .userInitiated) { [weak self] in
            var found: [StressFix] = []
            for (k, t) in job.tries.enumerated() {
                if Task.isCancelled { break }
                let ticket = MeshTicket()
                let bodies = job.bodies.map { $0.body.id == job.weakest ? (body: $0.body, filament: t.filament) : $0 }
                struct Input: @unchecked Sendable { let bodies: [(body: BodyResult, filament: String?)] }
                let input = Input(bodies: bodies)
                // On a thread of its own with a deep stack, as the test itself runs (StrengthTests.swift).
                let outcome = try? await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { (done: CheckedContinuation<StressOutcome, Error>) in
                        let work = Thread {
                            done.resume(with: Result {
                                try StressRun.run(job.run, document: job.document, bodies: input.bodies, layersUp: t.layersUp, fill: t.fill,
                                                  onDesk: onDesk, ticket: ticket) { p in
                                    Task { @MainActor in
                                        guard let self, self.stressGeneration == generation else { return }
                                        self.stressProgress = (Double(k) + p) / Double(job.tries.count)
                                    }
                                }
                            })
                        }
                        work.stackSize = 8 << 20
                        work.start()
                    }
                } onCancel: { ticket.cancel() }
                if Task.isCancelled { break }
                found.append(StressFix(kind: t.kind, title: t.title, margin: outcome?.margin(longTerm: test.longTerm)))
            }
            let tried = found.sorted { ($0.margin ?? -1) > ($1.margin ?? -1) }
            let stopped = Task.isCancelled
            await MainActor.run {
                guard let self, self.stressGeneration == generation else { return }
                self.stressRunning = false
                if !stopped { self.stressFixes[test.id] = StressFixes(run: number, longTerm: test.longTerm, now: now, tried: tried) }
            }
        }
    }

    /// Does what a tried change says, where the app can: the side is put down in Print, the filament is chosen for the body.
    func useStressFix(_ fix: StressFix) {
        switch fix.kind {
        case .side(let body, let face):
            mutate("This Side Down") { $0.printDown[body] = face }
            overlayRevision += 1
            if stressTestMissing == nil { runStressTest() }
        case .solidSpot(let spot):
            mutate("Print Weakest Spot Solid") { $0.printChoices.solidSpots = ($0.printChoices.solidSpots ?? []) + [spot] }
            overlayRevision += 1
            if stressTestMissing == nil { runStressTest() }
        case .filament, .walls: break
        }
    }

    // MARK: spots printed solid

    /// The spots of the bodies there are.
    var solidSpots: [SolidSpot] { (document.printChoices.solidSpots ?? []).filter { spot in bodies.contains { $0.id == spot.body } } }

    /// For each body its solid spots where they are in the file: `poses` moves each body there; none leaves it as drawn.
    func solidSpots(of bodies: [FeatureID], poses: [PrintLayout.Pose] = []) -> [[SolidSpot]] {
        let all = document.printChoices.solidSpots ?? []
        return bodies.enumerated().map { n, id in
            all.filter { $0.body == id }.map { spot in
                SolidSpot(body: id, at: n < poses.count ? poses[n].point(spot.at) : spot.at, radius: spot.radius, walls: spot.walls)
            }
        }
    }

    func removeSolidSpot(_ spot: SolidSpot) {
        mutate("Remove Solid Spot") { doc in
            let left = (doc.printChoices.solidSpots ?? []).filter { $0 != spot }
            doc.printChoices.solidSpots = left.isEmpty ? nil : left
        }
        overlayRevision += 1
    }
}

extension StressPanel {
    /// "2.1× instead of 1.4×", or that it is no use.
    static func fixWords(_ fix: StressFix, now: Double) -> String {
        guard let margin = fix.margin else { return "Couldn't be worked out." }
        let numbers = "\(times(margin))×, now \(times(now))×"
        if StressFix.helps(margin, over: now) { return numbers }
        return margin < 0.95 * now ? "Weaker: \(numbers)" : "No real difference: \(numbers)"
    }

    /// How to do it, for the ones the app has no button for.
    static func fixHow(_ fix: StressFix) -> String? {
        switch fix.kind {
        case .filament: "Choose it under Colour & Filament."
        case .walls: "Set it in Bambu Studio, or ask the print service for it."
        case .side: nil
        case .solidSpot: "It goes along in the 3MF file, and Bambu Studio prints it that way. Costs little filament."
        }
    }

    static let fixEstimateLine = "Estimates, worked out the same way as the test: good for comparing, not a promise."
    static func nothingHelpsLine(inCorner: Bool) -> String {
        "None of these changes much. Make the part thicker at its weakest spot" + (inCorner ? ", or round the sharp corner there." : ".")
    }
}
