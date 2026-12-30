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
        let o = o.judged(longTerm: longTerm)
        // Judged by the lower end of what its two levels of detail say.
        let worst = o.safeMargin(longTerm: longTerm), best = o.bestMargin(longTerm: longTerm), holds = tape ? tapeMargin(o, longTerm: longTerm) : nil
        // The tape gives way before the part does: that is the answer, however strong the part.
        if let holds, holds < 1, holds < worst || o.material.soft {
            return Answer(verdict: "The tape lets go", value: "\(times(holds))×", tone: .bad,
                          line: "It is made to hold about \(Int((holds * 100).rounded())) % of this weight" + (longTerm ? ", if the weight stays on." : "."),
                          advice: worst >= (o.material.soft ? 1 : enough) ? "The part itself carries this weight, but not on this tape. Fix it another way, or give the tape more room."
                              : "Fix it another way, or give the tape more room. The part itself has little to spare too.")
        }
        var answer: Answer
        if o.foldsFirst(longTerm: longTerm), worst < comfortable {
            answer = Answer(verdict: worst < enough ? "May fold" : "Tight", value: range(worst, best) + "×", tone: tone(worst),
                            line: "A thin part of it is squeezed, and would bend and fold out sideways at about \(range(worst, best, " to ")) times this weight.",
                            advice: "Make the squeezed part thicker or shorter, or hold it at the sides. A stronger filament hardly helps.")
        } else if o.material.soft {
            answer = softAnswer(worst, maxBend: o.result.maxDisplacement, bendsTooFar: o.bendsTooFar, followed: o.bendFollowed, longTerm: longTerm)
        } else {
            answer = Answer(verdict: verdict(worst), value: range(worst, best) + "×", tone: tone(worst), line: plainLine(worst, best: best, longTerm: longTerm),
                            advice: advice(worst, layersFirst: o.layerMargin < o.margin, inCorner: o.weakestInCorner, inInfill: o.weakestInInfill))
            // Both ends of the range may be comfortable; then it doesn't matter which is right.
            if o.unsteady, worst < comfortable { answer.verdict = "Can't tell yet" }
        }
        // Touching parts are taken as joined, and the load pulls these off each other: strong enough, but only if something joins them.
        if let joint = o.pulledApart.first, answer.tone == .good {
            answer.tone = .caution
            answer.verdict = "Only if glued"
            answer.advice = "Glue or screw \(joint.a) and \(joint.b) together, or print them as one. Then it is strong enough for this weight."
        }
        // Something it couldn't work out may be what gives way: then a good number is not a good answer. (The warnings say what.)
        if o.bendLost || o.looseInCheck || o.mayFoldUntold(longTerm: longTerm), answer.tone != .bad {
            answer.tone = .caution
            answer.verdict = "Can't tell yet"
            answer.advice = o.looseInCheck ? "Check that it is held where it really is, and try Fine under Detail."
                : "Make the thin part thicker or shorter, or hold it at the sides, and test it again."
        }
        // At low friction it isn't held at all, however strong it is.
        if o.maySlip, answer.tone != .bad {
            answer.tone = .caution
            answer.verdict = "May slip"
            answer.advice = "Slope the hook so that it pulls itself in, or add a stop."
        }
        if tape, tapeUnchecked(o), answer.tone == .good {
            answer.tone = .caution
            answer.verdict = "Tape not checked"
            answer.advice = "The part carries this weight. Whether the tape does, this test can't say."
        }
        // Without a weight or a hold that was set up it answers another question, and its number would be taken for the answer to this one.
        if !o.missing.isEmpty, answer.tone != .bad {
            answer = Answer(verdict: "Can't tell yet", value: nil, tone: .caution, line: "Something this test fixes or pushes on is gone from the part, so it was tested without it.",
                            advice: "Take what is gone out of the test, set it up again on a face that is there, and run it.")
        }
        return answer
    }

    /// What a test lost with the faces that are `gone`, each weight and the holds by name. `body`: what the body of a face is called, nil when it
    /// has no name any more.
    static func lostLines(_ test: StressSetup, gone: [FaceRef], body: (FeatureID) -> String?) -> [String] {
        let lost = Set(gone)
        func on(_ faces: [FaceRef]) -> String {
            var names: [String] = []
            for f in faces { if let n = body(f.body), !names.contains(n) { names.append(n) } }
            return names.isEmpty ? "" : " (\(names.joined(separator: " and ")))"
        }
        var out: [String] = []
        for push in test.pushes {
            let faces = push.faces.filter(lost.contains), what = StrengthWeight.words(push.amount, push.unit)
            if faces.isEmpty { continue }
            out.append(faces.count == push.faces.count
                ? "The \(what) is left out: what it was on\(on(faces)) is gone."
                : "Part of what the \(what) was on\(on(faces)) is gone: all of it rests on what is left.")
        }
        let held = test.held.filter(lost.contains)
        if !held.isEmpty {
            out.append(held.count == 1 ? "It is no longer fixed at one face\(on(held)): that face is gone."
                           : "It is no longer fixed at \(held.count) faces\(on(held)): they are gone.")
        }
        return out
    }

    /// How many times over the weakest tape holds; nil when none could be checked.
    static func tapeMargin(_ o: StressOutcome, longTerm: Bool) -> Double? {
        o.parts.filter { $0.carried != nil }.compactMap { $0.tape?.margin(longTerm: longTerm) }.min()
    }

    private static func tapeUnchecked(_ o: StressOutcome) -> Bool { o.parts.contains { $0.carried != nil && $0.tape == nil } }

    /// The same for TPU: what counts is how far it bends, since it does that long before it breaks. `worst` is against the
    /// stretch the test can be trusted to.
    static func softAnswer(_ worst: Double, maxBend: Double, bendsTooFar: Bool, followed: Bool = false, longTerm: Bool) -> Answer {
        let change = "If it should hold its shape, make it thicker or print it in PETG. If it is meant to bend, that is fine."
        if bendsTooFar, followed, worst >= 1 {
            let mm = StrengthWeight.number(maxBend, digits: 0...0)
            return Answer(verdict: "Bends a lot", value: "\(mm) mm", tone: .caution,
                          line: "TPU is rubbery: it bends about \(mm) mm under this weight" + (longTerm ? ", and slowly more if the weight stays on." : ".")
                              + " It is unlikely to snap. TPU differs a lot between makes, so yours may go further.",
                          advice: change)
        }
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
    static func plainLine(_ worst: Double, best: Double? = nil, longTerm: Bool) -> String {
        let left = longTerm ? ", if the weight stays on" : ""
        if worst < 1 { return "It may give way at about \(Int((worst * 100).rounded())) % of this weight\(left)." }
        return "It should take about \(range(worst, best ?? worst, " to ")) times this weight before it gives way\(left)."
    }

    /// Two margins as one ("2.0–2.3"), or one number where they read the same.
    static func range(_ low: Double, _ high: Double, _ between: String = "–") -> String {
        times(low) == times(high) ? times(low) : times(low) + between + times(high)
    }

    /// Said when the two levels of detail don't agree. `face`: the name of the one nearest where.
    static func unsteadyLine(_ o: StressOutcome, longTerm: Bool, face: String?) -> String? {
        guard o.unsteady else { return nil }
        return "This number can't be trusted yet: it changes with the detail of the test, from \(times(o.safeMargin(longTerm: longTerm)))× to "
            + "\(times(o.bestMargin(longTerm: longTerm)))×" + (face.map { ", at the \($0)" } ?? "") + ". Try Fine under Detail, or round and thicken the part there."
    }

    /// Whether the answer was checked at a second level of detail.
    static func checkLine(_ o: StressOutcome) -> String {
        guard let check = o.check else {
            return "Worked out at one level of detail only, so how far the number may be off isn't known." + (o.checkFailed == nil ? "" : " The second one gave no answer.")
        }
        guard check.alike else { return "Worked out at two levels of detail, but only one of them followed the part as it bent, so they can't be compared." }
        return o.unsteady ? "Worked out at two levels of detail, which don't agree." : "Worked out at two levels of detail, which agree."
    }

    /// What folding has to do with the number, or that it wasn't worked out.
    static func foldingLine(_ o: StressOutcome, longTerm: Bool) -> String? {
        guard o.foldingTold else {
            return "Whether a thin part could fold out sideways wasn't worked out" + (o.jointed ? ", because parts press or turn on each other here." : ".")
        }
        // Far off it is worth a word only where it made the number at the top smaller, which would be a riddle otherwise.
        guard let folds = o.foldingMargin(longTerm: longTerm), folds < 10 || o.margin(longTerm: longTerm) < 0.95 * o.strengthMargin(longTerm: longTerm)
        else { return nil }
        return "The squeezed part would fold out sideways at about \(times(folds)) times this weight. Bending and folding help each other along, "
            + "so the number at the top is lower than either alone."
    }

    /// Warnings of what the test couldn't work out, which its number says nothing of.
    static func untoldLines(_ o: StressOutcome, longTerm: Bool) -> [String] {
        var out: [String] = []
        if o.bendLost {
            out.append("It bends so far under this weight that the test lost track of it. It may fold or snap over before it carries all of it, and the number doesn't count that.")
        }
        if o.mayFoldUntold(longTerm: longTerm) {
            out.append("A thin part of it is squeezed and may fold out sideways. How soon can't be worked out where parts press or turn on each other, and the number doesn't count it.")
        }
        if o.looseInCheck {
            out.append("At another level of detail the test found that it doesn't stay where it is: it slides, turns or tips over. It may only just hold.")
        }
        return out
    }

    /// What a far bend means for the number.
    static func farBendLine(_ o: StressOutcome, longTerm: Bool) -> String? {
        let o = o.judged(longTerm: longTerm)
        guard o.bendsTooFar, !o.bendLost else { return nil }
        // Stretched further than rubbery plastic was measured to, following it is no help.
        if o.material.soft, o.safeMargin(longTerm: longTerm) < 1 { return nil }
        return o.bendFollowed ? bendFollowedLine : bendsTooFarLine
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

    /// Said when a rounded inner corner, or an edge that presses on another part, reads well above what the margin goes by (MPa).
    static func nearLines(_ p: StressOutcome.Part) -> [String] {
        let away = p.material.strength / p.margin
        func mpa(_ s: Double) -> String { "about \(StrengthWeight.number(s, digits: 0...0)) MPa" }
        var out: [String] = []
        if p.roundStress > 1.15 * away {
            out.append("Right on a rounded inner corner the stress reads higher, \(mpa(p.roundStress)). "
                + "The margin goes by the stress a little way in, as printed bars broken in published tests did.")
        }
        if p.edgeStress > 1.15 * away {
            out.append("Right at an edge that presses on another part the stress reads higher, \(mpa(p.edgeStress)). "
                + "It may get a small dent there. The margin goes by the stress a little way off.")
        }
        return out
    }

    /// The faces taken as joined because they touch: `name` says a face as the app does.
    static func touchingLine(_ o: StressOutcome, name: (FaceRef) -> String) -> String? {
        var said: [String] = []
        for t in o.touching {
            let pair = "\(name(t.b)) and \(name(t.a))"
            if !said.contains(pair) { said.append(pair) }
        }
        guard !said.isEmpty else { return nil }
        let more = said.count > 4 ? "; and \(said.count - 4) more" : ""
        return "Taken as joined, because they touch: \(said.prefix(4).joined(separator: "; "))\(more). "
            + "If they only press on each other, as a clip's hook does, leave a little play between them, such as 0.2 mm."
    }

    /// Said when nothing but friction keeps a part where it is.
    static let byFrictionLine = "Only friction keeps these parts from sliding on each other, and the test assumes it holds. In use they may slip: "
        + "slope the hook so that it pulls itself in, or add a stop."

    /// The same when half the friction the test allows would not be enough.
    static func frictionLine(_ o: StressOutcome, allowed: Double) -> String? {
        guard o.byFriction else { return nil }
        guard o.maySlip, let needs = o.needsFriction else { return byFrictionLine }
        func number(_ x: Double) -> String { StrengthWeight.number(x, digits: 2...2) }
        return "Only friction keeps these parts from sliding on each other, and it takes a friction of \(number(needs)). The test allows \(number(allowed)), "
            + "but smooth or greasy plastic may give half of that: then they slip."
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
    /// The same when the part was followed as it bent (`StressOutcome.bendFollowed`).
    static let bendFollowedLine = "It bends a lot. The test followed its changing shape step by step, so the margin and the bend count that."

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

    /// How far the plastic itself is stretched where it is worked hardest, %, and what it takes: what a clip or a tongue is judged by. Nil for
    /// rubber, whose answer is given in stretch already.
    static func stretchLine(_ material: PrintMaterial, margin: Double) -> String? {
        guard !material.soft, margin.isFinite, margin > 0 else { return nil }
        let takes = 100 * material.strength / material.youngsModulus, stretch = takes / margin
        guard stretch >= 0.005 else { return nil }
        return "The plastic stretches by \(StrengthWeight.number(stretch, digits: 2...2)) % at the weakest spot; \(material.name) takes about "
            + "\(StrengthWeight.number(takes, digits: 1...1)) % before it gives way."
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

    /// Said under the result when a Thread was tested as a plain rod or a Twist Sweep untwisted.
    static let straightThreadsLine = "Threads are tested as plain rods held in their holes: whether the ridges themselves hold is not checked."

    /// What the part was taken to be inside, and where that came from: Bambu Studio's print settings (`known`), or the usual
    /// ones when those can't be read.
    static func infillLine(_ fill: PrintFill, known: Bool = true) -> String {
        let source = known ? "Tested with Bambu Studio's print settings: " : "Bambu Studio's print settings couldn't be read, so tested with usual ones: "
        if fill.isSolid { return source + "solid (100 % infill)." }
        return source + "\(walls(fill)), \(Int((fill.infill * 100).rounded())) % infill. "
            + "More walls make it stronger than more infill. Not checked: a sharp point pushing through the thin top."
    }

    // MARK: setting a test up

    /// The frictions to choose from, with the test's own when it is another.
    static func grips(with own: Double) -> [(name: String, friction: Double)] {
        var out = [(name: "Slippery (0.1)", friction: 0.1), (name: "Usual (0.2)", friction: StressSetup.usualFriction), (name: "Rough (0.4)", friction: 0.4)]
        if !out.contains(where: { $0.friction == own }) { out.append((StrengthWeight.number(own, digits: 0...2), own)) }
        return out
    }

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
    static let boltLine = "Bolts are taken as steel and done up tight, unless a bolt is set to Turns in Design. Not tested: whether one works loose or pulls out of the plastic."

    /// How the bodies passed the load on, when they aren't all glued into one.
    static func jointLines(_ o: StressOutcome) -> [String] {
        var lines: [String] = []
        if !o.steel.isEmpty { lines.append("Taken as steel: \(names(o.steel)).") }
        for b in o.takenAsPrinted {
            lines.append("\(b.name) is for reference only, and was tested as printed \(b.material). If it is steel, say so in its name, such as Steel \(b.name).")
        }
        if o.turnsOnBolts { lines.append("The parts turn on the bolt that is set to Turns.") }
        if o.jointed { lines.append("Pins turn in their holes and stops only press. Play between them is taken as used up.") }
        if o.keptStill { lines.append("A part can turn freely, but the forces on it balance, so it was tested at the angle it has now.") }
        if o.balanced { lines.append("Nothing is fixed: the forces on it cancel out, as in a clamp.") }
        if o.onBalls { lines.append("Balls press and roll. Not tested: how deep they dent the plastic where they press.") }
        if !o.unjoined.isEmpty { lines.append("Left out, as nothing joins \(o.unjoined.count == 1 ? "it" : "them") to the rest: \(names(o.unjoined)).") }
        if let first = o.plainBalls.first {
            lines.append("For reference only, so left out: \(names(o.plainBalls)). If steel, say so in the name, such as Steel \(first).")
        }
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
        // Only what pushes the same way adds up. (Into a face is the way that face looks, which isn't known here.)
        guard let way = pushes.first?.direction, way != .intoFace || pushes.allSatisfy({ $0.faces == pushes[0].faces }),
              pushes.allSatisfy({ $0.direction == way }) else { return nil }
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
        case .tooManyJoined(let bodies): "\(bodies) bodies are joined to this one, too much to work out at once. Under More options, turn off "
            + "Join bodies where they touch to test it alone, or set Detail to Coarse."
        case .unsupportedMaterial(let name): "\(name) is too soft to simulate this way."
        case .looseBody(let name): "\(name) is not fixed, and not joined to anything fixed. Fix one of its faces."
        case .meshFailed: "This shape couldn't be worked out. Under More options, set Detail to Coarse, or take out very small details."
        case .cantMesh(let name, _):"\(name) couldn't be worked out. Under More options, set Detail to Coarse, or take out very small details in it. "
            + "If it still fails, fix or push another face of it."
        case .touchesItself(let name): "\(name) has a spot where two parts of it only touch along a line, with nothing holding them together. "
            + "Look for a cut that just reaches a wall, or two pieces that meet edge to edge, and make it cut through or overlap."
        case .goesAllRound: "This face goes all the way round — pick a direction."
        case .besideItsFace: "The place you gave for a weight is not on its face. Click the weight and set X, Y and Z to a spot on the face."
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
