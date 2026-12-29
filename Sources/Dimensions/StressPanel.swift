// What Test ▸ Strength says: the verdict and its margin, what the run assumed, what went wrong, and what to do next. The columns that
// show it are in TestViews.swift. The engine is CADStress (Netgen's mesh, an Accelerate solve). Mac only, like Print.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import CADStress
import simd
import SwiftUI

enum StressPanel {
    /// One test's standing, in a word or two.
    @MainActor static func verdict(of id: String, _ model: DocumentModel) -> String {
        if let test = model.document.stressTests.first(where: { $0.id == id }), model.stressTurn(test) != nil { return "The part was turned" }
        if model.stressFailure(id) != nil { return "Couldn't be tested" }
        guard let o = model.stressOutcomes[id] else { return "Not run yet" }
        if model.stressStale(id) { return "Changed, run again" }
        let test = model.document.stressTests.first { $0.id == id }
        return answer(o, longTerm: test?.longTerm ?? true, tape: test?.tape ?? false).verdict
    }

    /// The result at the top of the panel: how it stands, the number that counts, what it means and what to do.
    struct Answer: Equatable {
        var verdict: String, value: String?, tone: PanelTone, line: String, advice: String
    }

    static func answer(_ o: StressOutcome, longTerm: Bool, tape: Bool = false) -> Answer {
        let worst = o.margin(longTerm: longTerm), holds = tape ? tapeMargin(o, longTerm: longTerm) : nil
        // The tape gives way before the part does: that is the answer, however strong the part.
        if let holds, holds < 1, holds < worst || o.material.soft {
            return Answer(verdict: "The tape lets go", value: "\(times(holds))×", tone: .bad,
                          line: "It is made to hold about \(Int((holds * 100).rounded())) % of this weight" + (longTerm ? ", if the weight stays on." : "."),
                          advice: worst >= (o.material.soft ? 1 : enough) ? "The part itself carries this weight, but not on this tape. Fix it another way, or give the tape more room."
                              : "Fix it another way, or give the tape more room. The part itself has little to spare too.")
        }
        var answer = o.material.soft ? softAnswer(worst, maxBend: o.result.maxDisplacement, bendsTooFar: o.bendsTooFar, longTerm: longTerm)
            : Answer(verdict: verdict(worst), value: "\(times(worst))×", tone: tone(worst), line: plainLine(worst, longTerm: longTerm),
                     advice: advice(worst, layersFirst: o.layerMargin < o.margin, inCorner: o.weakestInCorner, inInfill: o.weakestInInfill))
        if tape, tapeUnchecked(o), answer.tone == .good {
            answer.tone = .caution
            answer.verdict = "Tape not checked"
            answer.advice = "The part carries this weight. Whether the tape does, this test can't say."
        }
        return answer
    }

    /// How many times over the weakest tape holds; nil when none could be checked.
    static func tapeMargin(_ o: StressOutcome, longTerm: Bool) -> Double? {
        o.parts.filter { $0.carried != nil }.compactMap { $0.tape?.margin(longTerm: longTerm) }.min()
    }

    private static func tapeUnchecked(_ o: StressOutcome) -> Bool { o.parts.contains { $0.carried != nil && $0.tape == nil } }

    /// The same for TPU: what counts is how far it bends, since it does that long before it breaks. `worst` is against the
    /// stretch the test can be trusted to.
    static func softAnswer(_ worst: Double, maxBend: Double, bendsTooFar: Bool, longTerm: Bool) -> Answer {
        let change = "If it should hold its shape, make it thicker or print it in PETG. If it is meant to bend, that is fine."
        if bendsTooFar || worst < 1 {
            return Answer(verdict: "Bends a lot", value: nil, tone: .caution,
                          line: "TPU is rubbery: it bends far under this weight, further than this test can work out. It is unlikely to snap, but how far it goes only a printed piece can tell.",
                          advice: change)
        }
        let mm = StrengthWeight.number(maxBend, digits: maxBend < 0.1 ? 3...3 : 1...1)
        let line = "It gives about \(mm) mm at most under this weight" + (longTerm ? ", and slowly a bit more if the weight stays on." : " and springs back.")
        return worst >= comfortable
            ? Answer(verdict: "Keeps its shape", value: "\(mm) mm", tone: .good, line: line, advice: "Stiff enough for this weight. Now see how it prints.")
            : Answer(verdict: "Gives a little", value: "\(mm) mm", tone: .caution, line: line, advice: change)
    }

    // MARK: the margin

    /// From here up a margin is comfortable, and from here up it is at least enough.
    static let comfortable = 3.0, enough = 1.5

    /// The verdict on a margin, the smaller of the two and cut for a weight left on.
    static func verdict(_ worst: Double) -> String { worst >= comfortable ? "Comfortable" : worst >= enough ? "Tight" : "May break" }

    /// The same as a tone: green when comfortable, orange when tight, red when it may break.
    static func tone(_ worst: Double) -> PanelTone { worst >= comfortable ? .good : worst >= enough ? .caution : .bad }

    /// What the margin means, in one sentence.
    static func plainLine(_ worst: Double, longTerm: Bool) -> String {
        let left = longTerm ? ", if the weight stays on" : ""
        if worst < 1 { return "It may give way at about \(Int((worst * 100).rounded())) % of this weight\(left)." }
        return "It should take about \(times(worst)) times this weight before it gives way\(left)."
    }

    /// What to do about it. The view shows where: red is at its limit. `inCorner`: the spot is at a sharp inner corner; anywhere else there
    /// is none to round. `inInfill`: it is in the sparse inside, which the print settings change and the design hardly does.
    static func advice(_ worst: Double, layersFirst: Bool, inCorner: Bool, inInfill: Bool = false) -> String {
        if worst >= comfortable { return "Strong enough for this weight. Now see how it prints." }
        if inInfill, !inCorner {
            return "The light infill inside gives way first, not the walls. Print it with more infill or more walls. "
                + "The number follows infill that was printed and broken in published tests; your own print may differ a little."
        }
        let layers = layersFirst ? "It would split between its printed layers first. " : ""
        return layers + (inCorner ? "Round the sharp inner corner at its weakest spot with a fillet, or make it thicker there."
                         : "Make it thicker at its weakest spot. The view marks it.")
    }

    /// Said when a sharp inner corner reads well above what the margin goes by (MPa both).
    static func cornerLine(cornerStress: Double, awayStress: Double) -> String? {
        guard cornerStress > 1.15 * awayStress else { return nil }
        return "Right in the sharp inner corner the stress reads higher, about \(StrengthWeight.number(cornerStress, digits: 0...0)) MPa. "
            + "No printed corner is that sharp, so the margin goes by the stress a little way off it. A fillet there still helps."
    }

    /// Under every result: what kind of answer it is, and what it took for granted.
    static func estimateLine(_ o: StressOutcome) -> String {
        let fill = o.fill.map { $0.isSolid ? ", printed solid" : ", \(walls($0)) and \(Int(($0.infill * 100).rounded())) % infill" } ?? ""
        if o.parts.contains(where: \.material.soft) {
            return "An estimate, not a guarantee. It assumes \(o.material.name)\(fill). TPU differs a lot between makes: yours may bend several times more or less."
        }
        return "An estimate, not a guarantee. It assumes \(o.material.name)\(fill). A bad print, heat or a knock can break it sooner."
    }

    private static func walls(_ fill: PrintFill) -> String { "\(fill.wallLoops) wall\(fill.wallLoops == 1 ? "" : "s")" }

    /// Said under any PLA result: it softens not far above room temperature.
    static let plaHeatLine = "PLA softens from about 55 °C: keep it out of a hot car or a sunny window."

    static let bendsTooFarLine = "It bends a lot; the real part may behave differently."

    /// The share of the short-test strength a test is judged against: all of it for a short push, less for a weight left
    /// on (the plastic creeps).
    static func heldFraction(longTerm: Bool, material: PrintMaterial?) -> Double {
        longTerm ? material?.heldFraction ?? 0.3 : 1
    }

    /// The margin in full: a verdict, the sentence, and the notes that go with it.
    /// The verdict goes by the smaller of the two margins, and the sentence leads with it: a printed part that is strong in
    /// the solid can still split along its layers first. The margins come in against the short-test strength; with the
    /// weight left on (`longTerm`) both are cut to the share the material keeps under a lasting load, and the verdict goes
    /// by those.
    static func marginLines(margin: Double, layerMargin: Double, bendsTooFar: Bool, longTerm: Bool = false,
                            material: PrintMaterial? = nil)
        -> (verdict: String, sentence: String, notes: [String]) {
        let f = heldFraction(longTerm: longTerm, material: material)
        if let material, material.soft {
            let worst = min(margin, layerMargin) * f
            return (softAnswer(worst, maxBend: 0, bendsTooFar: bendsTooFar, longTerm: longTerm).verdict,
                    "About \(times(worst)) times this weight stretches it by a tenth, as far as this test can be trusted"
                        + (longTerm ? " (\(times(min(margin, layerMargin))) times in a short test)" : ""),
                    bendsTooFar ? [bendsTooFarLine] : [])
        }
        let solid = margin * f, worst = min(margin, layerMargin) * f
        var notes: [String] = []
        let sentence: String
        let layersFirst = layerMargin < margin
        if longTerm {
            let lead = layersFirst ? "Across the layers" : "Safety margin"
            sentence = "\(lead) \(times(worst))× with the weight left on (\(times(min(margin, layerMargin)))× in a short test)"
        } else if layersFirst {
            let l = times(layerMargin)
            sentence = "Across the layers \(l)× (about \(l) times the weight before the layers split apart in a short test)"
        } else {
            let m = times(margin)
            sentence = "Safety margin \(m)× (about \(m) times the weight before it reaches its strength in a short test)"
        }
        if layersFirst { notes.append("In the solid \(times(solid))×: printed parts split along layer lines first.") }
        if longTerm {
            let name = (material?.name ?? "PLA").replacingOccurrences(of: " (assumed)", with: "")
            notes.append("A weight left on for months makes \(name) slowly sag and give way at a fraction of its "
                + "short-test strength, so the margin counts \(Int((f * 100).rounded())) % of it.")
        }
        if bendsTooFar { notes.append(bendsTooFarLine) }
        if material?.name.hasPrefix("PLA") ?? false { notes.append(plaHeatLine) }
        return (verdict(worst), sentence, notes)
    }

    /// A margin with one decimal ("3.4"), or none past 100.
    static func times(_ x: Double) -> String {
        x >= 100 ? String(Int(min(x, 1e6).rounded())) : String(format: "%.1f", x)
    }

    // MARK: what else the run found

    /// The tape's lines under the result, one for each held part (named when there are several); whether each holds.
    static func tapeLines(_ o: StressOutcome, longTerm: Bool) -> [(text: String, ok: Bool)] {
        let held = o.parts.filter { $0.carried != nil }
        return held.map { part in
            let name = held.count > 1 ? "\(part.name): " : ""
            guard let t = part.tape else { return ("\(name)The tape wasn't checked: the fixed faces must be flat and face one way.", false) }
            return (name + TapeCheck.verdict(t, longTerm: longTerm), t.margin(longTerm: longTerm) >= 1)
        }
    }

    /// Said for a touching joint the load pulls apart: the test joined it, which a part only resting there isn't.
    static func pulledApartLine(_ a: String, _ b: String) -> String {
        "The joint between \(a) and \(b) is pulled apart: it only holds if glued or screwed."
    }

    /// Said when a part on the desk stands so near to tipping that a nudge does it.
    static func onlyJustStandsLine(_ o: StressOutcome) -> String? {
        o.deskRoom.map {
            "It only just stands: the weight is \($0 < 0.1 ? "right at" : "\(MotionCheck.number($0)) mm from") the edge of what it stands on, "
                + "so a nudge could tip it over. Give it a wider foot, or move the weight inward."
        }
    }

    /// Which way the layers were taken to lie, said plainly: on the part's best side, as Print shows it and exports it.
    static func printWayLine(up: SIMD3<Double>) -> String {
        let way = up.z > 0.5 ? "standing as modelled" : up.z < -0.5 ? "upside down" : "on its side"
        return "The layers are checked with the part printed \(way), as Print shows it. Printed another way up, this margin doesn't hold."
    }

    /// Below this a bend can't be seen or felt on a printed part (a layer is 0.2 mm).
    static let unseenBend = 0.05

    /// The largest bend, with enough decimals that a small one doesn't read as "0.00 mm", and a plain word when it is far
    /// too small to see (the view blows it up anyway, so it can't be taken for a real bend that big).
    static func bendLine(maxBend: Double) -> String {
        if maxBend < 0.001 { return "Largest bend under 0.001 mm: far too small to see or feel." }
        let mm = StrengthWeight.number(maxBend, digits: maxBend < 0.1 ? 3...3 : 2...2)
        return maxBend < unseenBend ? "Largest bend \(mm) mm: far too small to see or feel." : "Largest bend \(mm) mm."
    }

    /// How much the bend in the view is blown up.
    static func bendTitle(scale: Double) -> String {
        scale > 1 ? "Bend shown \(StrengthWeight.number(scale, digits: 0...0))× bigger" : "Bend shown at true size"
    }

    /// Said when the stress right at the hold reads well above the rest of the part (MPa both): that reading grows as the
    /// mesh gets finer, so the margin leaves it out, but the user should know it is there.
    static func heldLine(heldStress: Double, awayStress: Double) -> String? {
        guard heldStress > 1.15 * awayStress else { return nil }
        return "Right where it is fixed the stress reads higher, about \(StrengthWeight.number(heldStress, digits: 0...0)) MPa. "
            + "That reading is rough (a real clamp gives a little), so the margin goes by the rest of the part."
    }

    /// Said under the result when Twist Sweep threads were meshed untwisted.
    static let straightThreadsLine = "Threads tested as straight."

    /// What the part was taken to be inside, and where that came from: Bambu Studio's print settings (`known`), or the usual
    /// ones when those can't be read.
    static func infillLine(_ fill: PrintFill, known: Bool = true) -> String {
        let source = known ? "Tested with Bambu Studio's print settings: " : "Bambu Studio's print settings couldn't be read, so tested with usual ones: "
        if fill.isSolid { return source + "solid (100 % infill)." }
        return source + "\(walls(fill)), \(Int((fill.infill * 100).rounded())) % infill. "
            + "More walls make it stronger than more infill. Not checked: a sharp point pushing through the thin top."
    }

    // MARK: setting a test up

    /// Where the part is fixed, in words a first-timer knows.
    static let fixedPlaces = "the wall, the tape, a screw"

    /// Said when nothing is fixed and there is nothing to stand the part on.
    static let noFlatBottom = "Nothing is fixed yet, and the part has no flat bottom to stand on. "
        + "Click where it is fixed (\(fixedPlaces)), then Fixed here."

    /// Asked when the part was turned in the design after the test was set up.
    static let turnedLine = "The part was turned after this test was set up. Which way is down for it now?"

    /// Said while nothing is fixed.
    static let onDeskLine = "The test assumes it doesn't slide. Screwed, glued or taped on instead? Click there, then Fixed here."

    /// Said while there is no weight either: where the part would stand is looked for once there is one.
    static let notFixedYet = "If the part is screwed, glued or taped on, click there, then Fixed here. Otherwise it stands on the desk."

    /// Under Fixed, while nothing is.
    static func fixedLine(_ test: StressSetup, onDesk: Bool) -> String {
        if onDesk { return onDeskLine }
        return test.pushes.isEmpty && !test.ownWeight ? notFixedYet : noFlatBottom
    }

    /// What to do next, until the test has a weight and something that keeps the part in place: a fixed face, or (`onDesk`)
    /// its own flat bottom on the desk. Nil when there is nothing left to say.
    static func nextStep(_ test: StressSetup?, onDesk: Bool = false) -> String? {
        // The part's own weight is a weight too: a test can run on it alone.
        let held = !(test?.held.isEmpty ?? true), pushed = !(test?.pushes.isEmpty ?? true) || test?.ownWeight == true
        switch (held, pushed) {
        case (true, true): return nil
        case (false, false):
            return "Click where the weight goes, then Push. If the part is screwed, glued or taped on, click there, then Fixed here; "
                + "otherwise it stands on the desk."
        case (false, true): return onDesk ? onDeskLine : noFlatBottom
        case (true, false): return "Click where the weight goes, then Push."
        }
    }

    /// Said while there are bolts in the part.
    static let boltLine = "Bolts are taken as steel and done up tight. Not tested: whether one works loose or pulls out of the plastic."

    /// How the bodies passed the load on, when they aren't all glued into one.
    static func jointLines(_ o: StressOutcome) -> [String] {
        var lines: [String] = []
        if !o.steel.isEmpty { lines.append("Taken as steel: \(names(o.steel)).") }
        if o.jointed { lines.append("Pins turn in their holes and stops only press. Play between them is taken as used up.") }
        if o.balanced { lines.append("Nothing is fixed: the forces on it cancel out, as in a clamp.") }
        if !o.leftOut.isEmpty { lines.append("Hidden, so left out: \(names(o.leftOut)).") }
        return lines
    }

    /// "A, B and 3 more".
    private static func names(_ all: [String]) -> String {
        all.count > 4 ? all.prefix(3).joined(separator: ", ") + " and \(all.count - 3) more" : ListFormatter.localizedString(byJoining: all)
    }

    /// For a push by a distance: the force it took.
    static func neededLine(_ o: StressOutcome, _ test: StressSetup?) -> String? {
        guard let n = o.neededForce, let push = test?.pushes.first, push.byDistance else { return nil }
        return "Moving it \(StrengthWeight.number(push.amount, digits: 0...2)) mm takes about \(newtons(n))."
    }

    /// All the weights together, when there are several: two 2 kg weights read "2 kg" twice, but push with 4 kg.
    static func totalLine(_ pushes: [StressPush]) -> String? {
        guard pushes.count > 1, pushes.allSatisfy({ !$0.turns && !$0.byDistance && $0.direction != .squeeze }) else { return nil }
        let total: String
        if pushes.allSatisfy({ $0.unit == .kilograms }) {
            total = StrengthWeight.words(pushes.reduce(0) { $0 + $1.amount }, .kilograms)
        } else if pushes.allSatisfy({ $0.unit == .newtons }) {
            total = StrengthWeight.words(pushes.reduce(0) { $0 + $1.amount }, .newtons)
        } else {
            total = newtons(pushes.reduce(0) { $0 + $1.newtons })
        }
        return "\(total) in all: the weights add up."
    }

    /// A force as one reads it: "4.2 N (0.43 kg)".
    static func newtons(_ n: Double) -> String {
        "\(StrengthWeight.number(n, digits: 1...1)) N (\(StrengthWeight.number(n / StressPush.gravity, digits: 2...2)) kg)"
    }

    /// A push's way, by name.
    static func title(of d: StressPush.Direction) -> String {
        switch d {
        case .down: "Down"
        case .up: "Up"
        case .intoFace: "Into the face"
        case .plusX: "To the right"
        case .minusX: "To the left"
        case .plusY: "Toward the back"
        case .minusY: "Toward the front"
        case .squeeze: "Squeeze"
        case .turn: "Turn left"
        case .turnBack: "Turn right"
        }
    }

    // MARK: running

    /// What the run is doing and for how long: "Meshing… 12 s", "Solving… 1 min 05 s".
    static func progressLine(progress: Double, elapsed: TimeInterval) -> String {
        let seconds = max(0, Int(elapsed))
        let time = seconds < 60 ? "\(seconds) s" : String(format: "%d min %02d s", seconds / 60, seconds % 60)
        return (progress < 0.2 ? "Preparing the part… " : "Working out the forces… ") + time
    }

    /// What went wrong, as the panel says it.
    static func message(for error: Error) -> String {
        switch error as? StressError {
        case .notHeld: noFlatBottom
        case .unstable: "The part can still move. Fix another face."
        case .noLoad: "Nothing pushes on it yet. Click where the weight goes, then Push."
        case .pushOnHeld: "A face is both fixed and pushed. Push on a face that is free to move."
        case .tooDetailed: "Too detailed for this size. Under More options, set Detail to Coarse."
        case .unsupportedMaterial(let name): "\(name) is too soft to simulate this way."
        case .looseBody(let name): "\(name) is not fixed, and not joined to anything fixed. Fix one of its faces."
        case .meshFailed: "This shape couldn't be worked out. Under More options, set Detail to Coarse, or take out very small details."
        case .touchesItself(let name): "\(name) has a spot where two parts of it only touch along a line, with nothing holding them together. "
            + "Look for a cut that just reaches a wall, or two pieces that meet edge to edge, and make it cut through or overlap."
        case .goesAllRound: "This face goes all the way round — pick a direction."
        case .swings(let name): "\(name) can still swing or slide: nothing stops it. Fix one of its faces, or add the part or the bolt that holds it."
        case .midAir(let name, let under): "\(name) would be standing in mid-air: \(under) is under it, but nothing joins them. "
            + "Join them with a pin, a bolt or touching faces, or click where \(name) is held, then Fixed here."
        case .nothingToTurn: "Only a round face can be turned: a shaft or a hole. Pick one, or push another way."
        case .distanceNotAlone: "A push measured in mm has to be the only weight. Take the others out, and turn Own weight off."
        case .distanceMeetsNothing: "Those faces don't move that way under a push. Pick another direction, or another face."
        case .tipsOver: "It would tip over: the load is past the edge of what it stands on. Give it a wider foot, move the weight "
            + "over the foot, or if it is stuck or screwed down, click there, then Fixed here."
        case .barelyStands: "It hardly stands: so little of it would press on the desk that the test can't be trusted. Give it a wider foot, "
            + "move the weight inward, or if it is stuck or screwed down, click there, then Fixed here."
        case .liftsOff: "It would lift off the desk: this pulls up harder than the part weighs. Click where it is held down, then Fixed here."
        case nil: error.localizedDescription
        }
    }
}
