// A second pair of eyes on a part meant to be printed: what is likely to go wrong that the numbers of a single feature do not
// show. It reads the built bodies (faces, sizes) and the feature list, and says what it finds; it never changes anything. The checks
// are heuristics on flat faces, plus walls, gaps and fits between round (cylinder) faces on one axis, and the round undersides
// (UndersideCheck.swift). They are worded as such.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import simd

struct DesignFinding: Encodable, Equatable {
    /// "error", "warning" or "note".
    var severity: String
    var code: String
    var message: String
    /// The bodies, faces or features it is about.
    var about: [String] = []
    var fix: String?
}

struct DesignCheckResult: Encodable, Equatable {
    var success = true
    var documentId: String
    var revision: Int
    var summary: String
    var findings: [DesignFinding]
    /// What was checked against.
    var bed: [Double]
    var minWall: Double
    /// What printing the shown bodies takes (g): as Bambu Studio sliced them, when it has and nothing changed since, else a rough weight of
    /// the bodies alone, without supports and what filament changes throw away.
    var filamentGrams: Double? = nil
}

enum DesignChecker {
    struct BodyData {
        var id: String
        var valid: Bool
        var min: [Double]
        var max: [Double]
        var faces: [FaceInfo]
        /// Its round (cylinder) faces, as the kernel reads them: for fits and walls between faces that share an axis.
        var rounds: [Round] = []
        /// Every face that is not one big flat, for what of it hangs in the air.
        var undersides: [Underside] = []
        /// The filament line it prints in; nil: none was given, which counts as PLA.
        var filament: String?
        /// Its bridges, fine detail and sealed hollows.
        var detail = PrintDetail()
        /// Where it would start printing with nothing under it.
        var starts: [MidAirStart] = []
        /// The body itself, for how near it comes to another where no two faces are square to each other.
        var solid: KBody?

        func flat(_ faceID: String) -> PrintDetail.Flat? { detail.flats[String(faceID.dropFirst("face:\(id)/".count))] }
    }

    /// The longest a roof held at both ends can be and come out straight, and the longest that prints without supports, only drooping.
    static let straightBridge = 10.0, longestBridge = 25.0
    /// Taller than this, something thin is a wall, not detail on a face.
    static let tallestDetail = 3.0

    /// A cylinder face: its axis (a point on it and its direction), radius, where it runs along the axis, and whether it is
    /// the wall of a hole (material outside it) or the side of a shaft (material inside).
    struct Round: Equatable {
        var id: String
        var body: String
        var start: SIMD3<Double>
        var axis: SIMD3<Double>
        var radius: Double
        var length: Double
        var isHole: Bool
        /// How far round its axis it goes (Underside.twelfths).
        var twelfths: UInt16 = 0
    }

    /// Whether two round faces share one axis, wherever they lie along it.
    private static func onOneAxis(_ a: Round, _ b: Round) -> Bool {
        guard abs(simd_dot(a.axis, b.axis)) > 0.999 else { return false }
        let off = b.start - a.start
        return simd_length(off - simd_dot(off, a.axis) * a.axis) < 0.01
    }

    /// The gap in radius between two round faces on one axis that run alongside each other for at least 0.1 mm, or nil.
    private static func coaxial(_ a: Round, _ b: Round) -> Bool {
        guard abs(simd_dot(a.axis, b.axis)) > 0.999 else { return false }
        let off = b.start - a.start
        guard simd_length(off - simd_dot(off, a.axis) * a.axis) < 0.01 else { return false }  // b's axis on a's
        let t0 = simd_dot(off, a.axis), t1 = t0 + simd_dot(b.axis, a.axis) * b.length
        return min(max(t0, t1), a.length) - max(min(t0, t1), 0) > 0.1
    }

    /// Flat faces only: their normal, centre and box are what the checks use.
    private struct Flat: Equatable {
        var id: String
        var body: String
        var n: SIMD3<Double>
        var c: SIMD3<Double>
        var lo: SIMD3<Double>
        var hi: SIMD3<Double>
        var area: Double
    }

    private static func v(_ a: [Double]) -> SIMD3<Double> { a.count == 3 ? SIMD3(a[0], a[1], a[2]) : .zero }

    private static func flats(_ body: BodyData) -> [Flat] {
        body.faces.compactMap { f in
            guard f.shape == "plane", let d = f.direction, d.count == 3 else { return nil }
            return Flat(id: f.id, body: body.id, n: v(d), c: v(f.center), lo: v(f.boundsMin), hi: v(f.boundsMax), area: f.area)
        }
    }

    /// Whether a roof is over a floor of its own part and between two walls that face each other: supports under it stand inside the part.
    private static func inPocket(_ roof: Flat, among flats: [Flat], upsideDown: Bool) -> Bool {
        func shared(_ a: Flat, _ k: Int) -> Double { min(roof.hi[k], a.hi[k]) - max(roof.lo[k], a.lo[k]) }
        let up = upsideDown ? -1.0 : 1.0
        guard abs(roof.n.z) > 0.99, let floor = flats.first(where: { f in
            up * f.n.z > 0.9 && up * (roof.c.z - f.c.z) > 0.5 && shared(f, 0) > 0 && shared(f, 1) > 0
                && shared(f, 0) * shared(f, 1) > 0.5 * (roof.hi.x - roof.lo.x) * (roof.hi.y - roof.lo.y)
        }) else { return false }
        let low = min(roof.c.z, floor.c.z), high = max(roof.c.z, floor.c.z)
        func wall(_ k: Int, _ way: Double) -> Bool {
            flats.contains { w in
                way * w.n[k] > 0.9 && abs(w.c[k] - (way > 0 ? roof.lo[k] : roof.hi[k])) < 0.5 && min(w.hi.z, high) - max(w.lo.z, low) > 0.5 * (high - low)
                    && shared(w, 1 - k) > 0.5 * (roof.hi[1 - k] - roof.lo[1 - k])
            }
        }
        return [0, 1].contains { wall($0, 1) && wall($0, -1) }
    }

    private static func boxesOverlap(_ a: Flat, _ b: Flat, slack: Double) -> Bool {
        (0..<3).allSatisfy { a.lo[$0] - slack <= b.hi[$0] && b.lo[$0] - slack <= a.hi[$0] }
    }

    /// Whether two flat faces that look away from or at each other, `d` apart along b's normal, have a place where one is straight across
    /// from the other. Faces that only meet corner to corner have nothing between them.
    private static func across(_ a: Flat, _ b: Flat, _ d: Double) -> Bool {
        let back = d * b.n  // b moved into a's plane
        return (0..<3).allSatisfy { k in
            let shared = min(a.hi[k], b.hi[k] - back[k]) - max(a.lo[k], b.lo[k] - back[k])
            return shared > (min(a.hi[k] - a.lo[k], b.hi[k] - b.lo[k]) > 0.02 ? 0.01 : -0.01)
        }
    }

    /// What is told about several bodies in the same words (copies of one part) as one finding, which names them all.
    static func merged(_ findings: [DesignFinding], names: [String: String]) -> [DesignFinding] {
        var out: [DesignFinding] = [], places: [String: Int] = [:], bodies: [Int: [String]] = [:], told: [String: Int] = [:]
        for f in findings {
            // Whose it is: the body it begins with. A face is of one too ("face:body/name").
            let owners = f.about.map { $0.hasPrefix("face:") ? String($0.dropFirst(5).prefix { $0 != "/" }) : $0 }
            guard let id = owners.first(where: { f.message.hasPrefix((names[$0] ?? $0) + " ") }) else { out.append(f); continue }
            let name = names[id] ?? id, words = [f.severity, f.code, String(f.message.dropFirst(name.count)), f.fix ?? ""].joined(separator: "\n")
            // The second such place of one body goes with the second of another.
            let nth = told["\(id)\n\(words)", default: 0]
            told["\(id)\n\(words)"] = nth + 1
            let key = "\(nth)\n\(words)"
            if let at = places[key] {
                out[at].about += f.about.filter { !out[at].about.contains($0) }
                bodies[at]!.append(name)
            } else {
                places[key] = out.count
                bodies[out.count] = [name]
                out.append(f)
            }
        }
        for (at, all) in bodies where all.count > 1 {
            let others = all.dropFirst(), shown = others.prefix(12)
            out[at].message += " The same goes for \(shown.joined(separator: ", "))\(others.count > shown.count ? " and \(others.count - shown.count) more" : "") (\(all.count) in all)."
        }
        return out
    }

    /// The first ones, worst first, and how many more there are.
    static func listed(_ findings: [DesignFinding], most: Int = 24) -> [DesignFinding] {
        let rank = ["error": 0, "warning": 1, "note": 2]
        let sorted = findings.enumerated().sorted { (rank[$0.element.severity] ?? 3, $0.offset) < (rank[$1.element.severity] ?? 3, $1.offset) }.map(\.element)
        guard sorted.count > most else { return sorted }
        let rest = sorted.dropFirst(most), kinds = Dictionary(grouping: rest, by: \.severity)
        let counts = ["error", "warning", "note"].compactMap { kind in kinds[kind].map { "\($0.count) \(kind)\($0.count == 1 ? "" : "s")" } }
        return sorted.prefix(most) + [DesignFinding(severity: rest.first!.severity, code: "MORE", message: "There is more that is not listed here: \(counts.joined(separator: " and ")).",
                                                    about: [], fix: "Correct what is listed first, or look at fewer bodies at a time.")]
    }

    static func num(_ x: Double) -> String { AIValues.number((x * 100).rounded() / 100) }

    /// The width of one line a 0.4 mm nozzle lays (Bambu Studio's default): a wall thinner than one line is not printed at all.
    static let lineWidth = 0.42

    /// The thinnest wall that is as strong as it looks: about three lines of the nozzle (1.2 mm for a 0.4 mm one).
    static func minWall(line: Double) -> Double { (1.2 * line / lineWidth * 100).rounded() / 100 }

    /// The nozzle that lays lines this wide, mm.
    static func nozzle(line: Double) -> Double { [0.2, 0.4, 0.6, 0.8].min { abs($0 * 1.05 - line) < abs($1 * 1.05 - line) }! }

    /// The widest hole that prints round on its side without help: its roof is a bridge short enough to hold.
    static let widestSidewaysHole = 6.0

    /// An area (mm²) as something everyone has held: a coin, a stamp, a bank card.
    static func sizeWords(_ area: Double) -> String {
        switch area {
        case ..<150: "a fingernail"
        case ..<600: "a coin"
        case ..<1500: "a stamp"
        case ..<6000: "a bank card"
        default: "a postcard or more"
        }
    }

    /// When `bodies` already lie on their best side for printing: the same bodies where they are in the design, for how they fit
    /// together, and the room each takes once turned on the bed. No other way up is talked about then.
    struct LaidOut {
        var drawn: [BodyData]
        var sizes: [String: SIMD3<Double>]
    }

    static func check(bodies: [BodyData], laidOut: LaidOut? = nil, errors: [(feature: String, message: String)], parameterCount: Int, fixedSizes: [String], featureCount: Int,
                      bed: [Double], minWall: Double, line: Double = lineWidth, fit: Double = 0.2, layer: Double = 0.2, turn: Double = 0,
                      names: [String: String] = [:], bolts: [BoltFit] = []) -> [DesignFinding] {
        var out: [DesignFinding] = []
        /// A body as the messages name it: its name where one is given (the app's panel), else its id (for an assistant to act on).
        func label(_ id: String) -> String { names[id] ?? id }

        for e in errors {
            out.append(DesignFinding(severity: "error", code: "FEATURE_ERROR", message: "\(e.feature) does not build: \(e.message)", about: [e.feature],
                                     fix: "Fix or remove it before anything else."))
        }
        for b in bodies where !b.valid {
            out.append(DesignFinding(severity: "error", code: "INVALID_BODY", message: "\(label(b.id)) has a flaw in its shape (often two pieces only touching). It may not print or export. Make the pieces overlap a little.", about: [b.id],
                                     fix: "Look for features that only touch (make them overlap by 0.4 mm or more) or sliver faces from a fillet that is almost as big as its faces."))
        }

        for issue in bolts.flatMap(\.issues) {
            out.append(DesignFinding(severity: issue.code == .unchecked ? "note" : "warning", code: "BOLT_FIT", message: issue.message, about: issue.bodies,
                                     fix: issue.advice))
        }

        // Parameters: the user will want to change sizes later.
        if parameterCount == 0 && featureCount >= 3 {
            out.append(DesignFinding(severity: "warning", code: "NO_PARAMETERS",
                                     message: "The part has no named parameters: every size is a fixed number, so resizing means editing many features.",
                                     fix: "Name the dimensions that matter with set_parameter and make the features use them (modify_feature with expressions such as \"width - 2 * wall\"), or rebuild with parameters from the start."))
        } else if fixedSizes.count >= 4 && Double(fixedSizes.count) > 0.5 * Double(fixedSizes.count + parameterCount) {
            out.append(DesignFinding(severity: "note", code: "MANY_FIXED_SIZES",
                                     message: "\(fixedSizes.count) sizes are fixed numbers although the part has parameters, for example \(fixedSizes.prefix(3).joined(separator: ", ")).",
                                     about: Array(fixedSizes.prefix(6)), fix: "Tie the ones the user may want to change to a parameter."))
        }

        // The bed, less the margin kept free all round (as the bed label and Split count it).
        let room = bed.map { max(0, $0 - 2 * BedFit.margin) }
        let roomSorted = room.sorted()
        let keep = "keeping \(num(BedFit.margin)) mm free all round"
        for b in bodies where b.min.count == 3 && b.max.count == 3 {
            // Turned on the bed (Print ▸ Turn on bed), the body takes the box round its turned corners.
            let turned = laidOut?.sizes[b.id] ?? BedFit.footprint(of: SIMD3(b.max[0] - b.min[0], b.max[1] - b.min[1], b.max[2] - b.min[2]), turnedBy: turn)
            let size = [turned.x, turned.y, turned.z]
            if zip(size, room).allSatisfy({ $0 <= $1 + 1e-6 }) { continue }
            if zip(size.sorted(), roomSorted).allSatisfy({ $0 <= $1 + 1e-6 }) {
                out.append(DesignFinding(severity: "note", code: "NEEDS_ROTATING", message: "\(label(b.id)) is \(size.map(num).joined(separator: " × ")) mm: it fits a \(bed.map(num).joined(separator: " × ")) mm bed (\(keep)) only if turned.", about: [b.id]))
            } else {
                out.append(DesignFinding(severity: "warning", code: "TOO_BIG", message: "\(label(b.id)) is \(size.map(num).joined(separator: " × ")) mm: it does not fit a \(bed.map(num).joined(separator: " × ")) mm bed (\(keep)) lying straight on it.",
                                         about: [b.id], fix: "Split it into parts that fit (a joint or a dovetail between them), make it smaller with a scale, or tell the user the bed size you assumed."))
            }
        }

        // Where it stands: a body that floats or sinks is not in a print position.
        if bodies.count == 1, let b = bodies.first, b.min.count == 3, abs(b.min[2]) > 0.5 {
            out.append(DesignFinding(severity: "note", code: "OFF_THE_BED", message: "\(label(b.id)) starts at z = \(num(b.min[2])) mm, not on the build plane z = 0.", about: [b.id],
                                     fix: "Fine for a model; for printing, lay it on its flattest face (create_move with dz)."))
        }

        // What it stands on: under about 1 cm² of first layer, or taller than six times its narrowest base, a part comes loose or wobbles.
        for b in bodies where b.min.count == 3 && b.max.count == 3 && !b.faces.isEmpty {
            let height = b.max[2] - b.min[2]
            let base = flats(b).filter { $0.n.z < -0.999 && abs($0.c.z - b.min[2]) < 0.2 }
            guard height > 10, !base.isEmpty else { continue }
            let area = base.reduce(0) { $0 + $1.area }
            let lo = base.map(\.lo).reduce(SIMD3(repeating: .infinity)) { simd_min($0, $1) }
            let hi = base.map(\.hi).reduce(SIMD3(repeating: -.infinity)) { simd_max($0, $1) }
            let narrow = min(hi.x - lo.x, hi.y - lo.y)
            let tall = narrow > 0 && height > PrintLayout.mostTallness * narrow
            guard area < PrintLayout.smallestFoot || tall else { continue }
            let why = tall ? "it is \(num(height)) mm tall on a base \(num(narrow)) mm across (more than 6 to 1)"
                           : "it stands on only \(num(area)) mm² (\(sizeWords(area))) and is \(num(height)) mm tall"
            out.append(DesignFinding(severity: "warning", code: "SMALL_FOOTPRINT",
                                     message: "\(label(b.id)) may come off the bed or wobble while printing: \(why).", about: [b.id],
                                     fix: "Lay it on a bigger face, widen its foot, or print it with a brim (Bambu Studio: Others › Brim)."))
        }

        // Corners that lift: plastic shrinks as it cools, and a long foot pulls its ends up, sharp corners first.
        for b in bodies where b.min.count == 3 {
            let grip = BedGrip(filament: b.filament)
            let base = flats(b).filter { $0.n.z < -0.999 && abs($0.c.z - b.min[2]) < 0.2 }
            guard !base.isEmpty else { continue }
            let lo = base.map(\.lo).reduce(SIMD3(repeating: .infinity)) { simd_min($0, $1) }
            let hi = base.map(\.hi).reduce(SIMD3(repeating: -.infinity)) { simd_max($0, $1) }
            let long = max(hi.x - lo.x, hi.y - lo.y)
            // A foot that fills its box has square corners; rounding them by 3 mm takes 8 mm² off it.
            let sharp = (hi.x - lo.x) * (hi.y - lo.y) - base.reduce(0) { $0 + $1.area } < 7.5
            guard let limit = grip.limit(sharp: sharp), long >= limit else { continue }
            let plastic = b.filament ?? "PLA"
            out.append(DesignFinding(severity: grip == .lifts ? "warning" : "note", code: "WARPING",
                                     message: "\(label(b.id)) may lift off the bed at its \(sharp ? "sharp corners" : "ends"): its foot is \(num(long)) mm long"
                                        + (grip == .lifts ? ", and \(plastic) shrinks a lot as it cools." : " in \(plastic)."),
                                     about: [b.id],
                                     fix: (sharp ? "Round its upright corners by 3 mm or more, and print it with a brim" : "Print it with a brim")
                                        + (grip == .lifts ? ", in a closed printer." : ".")))
        }

        // Big holes lying on their side: the roof of each one sags.
        var sideways: Set<String> = []
        for b in bodies {
            var done: Set<String> = []
            for h in b.rounds where h.isHole && abs(h.axis.z) < 0.7 && !done.contains(h.id) {
                // A hole can be several faces, where something cuts it across or along.
                let same = b.rounds.filter { $0.isHole && abs($0.radius - h.radius) < 0.01 && onOneAxis(h, $0) }
                done.formUnion(same.map(\.id))
                guard same.reduce(UInt16(0), { $0 | $1.twelfths }).nonzeroBitCount >= 11 else { continue }
                sideways.formUnion(same.map(\.id))
                guard 2 * h.radius > widestSidewaysHole else { continue }
                out.append(DesignFinding(severity: "warning", code: "SIDEWAYS_HOLE",
                                         message: "\(label(b.id)) has a hole \(num(2 * h.radius)) mm wide lying on its side: the top of it will sag and come out too small.",
                                         about: same.map(\.id), fix: "Give it a pointed roof (a teardrop), stand the part so the hole points up, or drill it out afterwards."))
            }
        }

        // Round undersides: domes, rounded bottom edges, arches.
        for b in bodies where b.min.count == 3 && !b.undersides.isEmpty {
            func hanging(flipped: Bool) -> (area: Double, faces: [String]) {
                var found: [(id: String, area: Double)] = []
                for u in b.undersides where !sideways.contains(u.id) && !u.isUprightThread(flipped: flipped) {
                    let h = u.hanging(bed: flipped ? b.max[2] : b.min[2], clear: 2 * layer, flipped: flipped)
                    // A strip a line or two wide holds on to the layer beside it.
                    if h.height < 2 * layer, h.area < 1.5 * u.length { continue }
                    if h.area > 0 { found.append((u.id, h.area)) }
                }
                return (found.reduce(0) { $0 + $1.area }, found.sorted { $0.area > $1.area }.prefix(4).map(\.id))
            }
            var worst = hanging(flipped: false)
            if laidOut == nil, worst.area > 5 {
                let over = hanging(flipped: true)
                if over.area < worst.area { worst = over }
            }
            guard worst.area > 5 else { continue }
            out.append(DesignFinding(severity: "warning", code: "ROUND_OVERHANG",
                                     message: "\(label(b.id)) has a round underside that hangs in the air (about the size of \(sizeWords(worst.area)), \(num(worst.area)) mm²): it will come out rough or sag without supports.",
                                     about: [b.id] + worst.faces,
                                     fix: "Use a 45° chamfer there instead of a round, cut the part so it stands on a flat, or print it with supports."))
        }

        // Spots that begin with nothing under them at all.
        for b in bodies {
            guard let first = b.starts.first else { continue }
            let count = b.starts.count
            out.append(DesignFinding(severity: "warning", code: "MID_AIR",
                                     message: "\(label(b.id)) has \(count == 1 ? "a spot that starts" : "\(count) spots that start") printing in mid-air, "
                                        + "\(count == 1 ? "" : "the lowest ")\(num(first.height)) mm above the bed: nothing is under it, so without supports it drops off.",
                                     about: [b.id] + b.starts.prefix(4).flatMap { $0.faces.sorted().prefix(4) }.map { "face:\(b.id)/\($0)" },
                                     fix: "Print it with supports, turn the part, or run it down to the bed or into the wall beside it at 45°."))
        }

        // Overhangs, in the orientation as modelled and turned upside down: the better one is named.
        var trapped: Set<String> = []  // bodies whose sealed hollow needs supports in it
        for b in bodies where b.min.count == 3 {
            let list = flats(b)
            func area(upsideDown: Bool) -> (total: Double, faces: [Flat]) {
                let bed = upsideDown ? b.max[2] : b.min[2]
                let hanging = list.filter { f in
                    let down = upsideDown ? f.n.z : -f.n.z
                    let onBed = upsideDown ? f.lo.z >= bed - 0.01 : f.hi.z <= bed + 0.01
                    return down > 0.72 && !onBed && f.area > 2  // steeper than 45° (a 45° chamfer prints without support)
                }
                return (hanging.reduce(0) { $0 + $1.area }, hanging)
            }
            let up = area(upsideDown: false), down = laidOut == nil ? area(upsideDown: true) : up
            let best = down.total < up.total * 0.5 ? down : up
            if best.total > 2 {
                let flipped = best.faces == down.faces && down.total < up.total * 0.5
                // How far each level roof spans between its walls. A lip that reaches no more than 5 mm out from one holds as well; a
                // longer arm held at one end only doesn't, however narrow it is.
                let spans = best.faces.map { f -> (face: Flat, span: Double?) in
                    guard abs(f.n.z) > 0.99 else { return (f, nil) }
                    let narrow = min(f.hi.x - f.lo.x, f.hi.y - f.lo.y), flat = b.flat(f.id)
                    return (f, flat?.span ?? (narrow <= 5 && (flat?.reach ?? 0) <= 5.01 ? narrow : nil))
                }
                let loose = spans.filter { $0.span == nil }.map(\.face), looseArea = loose.reduce(0) { $0 + $1.area }
                let longest = spans.compactMap(\.span).max() ?? 0
                let sagging = looseArea > 2 ? loose : spans.filter { ($0.span ?? 0) > longestBridge }.map(\.face)
                let pocket = sagging.contains { inPocket($0, among: list, upsideDown: flipped) }
                    ? " Supports there stand inside a pocket, where they are hard to take out." : ""
                if looseArea > 2 {
                    out.append(DesignFinding(
                        severity: "warning", code: "OVERHANG",
                        message: "\(label(b.id)) has flat areas hanging in the air (about the size of \(sizeWords(looseArea)), \(num(looseArea)) mm²)\(flipped ? ", even printed upside down, its better way up" : ""). They will sag without supports.\(pocket) Turn the part, or add a 45° slope under them.",
                        about: [b.id] + loose.sorted { $0.area > $1.area }.prefix(4).map(\.id),
                        fix: "Make the underside a 45° chamfer (create_chamfer), turn the part so a large flat face is down, or tell the user to print with supports."))
                } else if longest > straightBridge {
                    let long = spans.filter { ($0.span ?? 0) > straightBridge }.sorted { $0.span! > $1.span! }.prefix(4).map(\.face.id)
                    let sags = longest > longestBridge
                    out.append(DesignFinding(
                        severity: sags ? "warning" : "note", code: "LONG_BRIDGE",
                        message: "\(label(b.id)) has a flat roof that spans \(num(longest)) mm between its walls\(flipped ? " printed upside down" : ""): "
                            + (sags ? "too far to print in the air, it will sag without supports.\(pocket)" :"it prints without supports, but its underside droops a little."),
                        about: [b.id] + long,
                        fix: "Keep a roof under \(num(straightBridge)) mm between walls: put a rib or a post under it, or slope it at 45°" + (sags ? ", or print it with supports." : ".")))
                } else {
                    out.append(DesignFinding(
                        severity: "note", code: "SHORT_BRIDGES",
                        message: "\(label(b.id)) has short flat spans in the air (about the size of \(sizeWords(best.total)), \(num(best.total)) mm²)\(flipped ? " printed upside down" : ""). They are short enough to bridge.",
                        about: [b.id] + best.faces.sorted { $0.area > $1.area }.prefix(4).map(\.id)))
                }
                // A roof inside a sealed hollow: whatever holds it up while printing stays in there.
                let inside = best.faces.filter { f in b.detail.hollows.contains { $0.faces.contains(String(f.id.dropFirst("face:\(b.id)/".count))) } }
                if !inside.isEmpty, looseArea > 2 || longest > longestBridge { trapped.insert(b.id) }
            } else if down.total < up.total * 0.5, up.total > 2 {
                out.append(DesignFinding(severity: "note", code: "PRINT_ORIENTATION", message: "\(label(b.id)) prints better upside down: then nothing hangs in the air.", about: [b.id]))
            }
        }

        // Sealed hollows: nothing in them can be taken out.
        for b in bodies {
            guard let biggest = b.detail.hollows.first else { continue }
            let count = b.detail.hollows.count, needs = trapped.contains(b.id)
            // A round roof counts as well: a sealed ball.
            let round = out.contains { f in
                f.code == "ROUND_OVERHANG" && f.about.contains { id in biggest.faces.contains { id == "face:\(b.id)/\($0)" } }
            }
            let size = biggest.volume < 1000 ? "\(num(biggest.volume)) mm³" : "\(num(biggest.volume / 1000)) cm³"
            out.append(DesignFinding(severity: needs || round ? "warning" : "note", code: "SEALED_HOLLOW",
                                     message: "\(label(b.id)) has \(count == 1 ? "a hollow" : "\(count) hollows") sealed inside (\(size)): "
                                        + (needs || round ? "its roof needs supports, and they can never be taken out." : "nobody will be able to get into it once it is printed."),
                                     about: [b.id] + biggest.faces.sorted().prefix(6).map { "face:\(b.id)/\($0)" },
                                     fix: "Open it with a hole or cut the part in two, or fill it: the infill inside saves the plastic anyway."))
        }

        // Raised and cut-in detail too fine for the nozzle, or too shallow for the layers.
        for b in bodies {
            var fine: [(id: String, width: Double, sunk: Bool)] = [], shallow: [(id: String, step: Double)] = []
            for f in flats(b) {
                guard let d = b.flat(f.id), d.raised || d.sunk, d.area > 0.1, d.step <= tallestDetail else { continue }
                if d.width < line { fine.append((f.id, d.width, d.sunk)) }
                else if abs(f.n.z) > 0.99, d.step < 0.75 * layer { shallow.append((f.id, d.step)) }
            }
            if let least = fine.min(by: { $0.width < $1.width }) {
                let cut = fine.allSatisfy(\.sunk)
                out.append(DesignFinding(severity: "warning", code: "SMALL_DETAIL",
                                         message: "\(label(b.id)) has \(cut ? "cut-in" : "raised") detail only \(num(least.width)) mm wide: finer than one line of the nozzle (\(num(line)) mm), so it "
                                            + (cut ? "fills up or comes out ragged." : "is left out of the print."),
                                         about: fine.sorted { $0.width < $1.width }.prefix(8).map(\.id),
                                         fix: "Make its strokes \(num(2 * line)) mm wide or more: bigger or bolder text."))
            }
            if let least = shallow.min(by: { $0.step < $1.step }) {
                out.append(DesignFinding(severity: "warning", code: "SHALLOW_DETAIL",
                                         message: "\(label(b.id)) has detail only \(num(least.step)) mm deep or high, less than one \(num(layer)) mm layer: it disappears.",
                                         about: shallow.sorted { $0.step < $1.step }.prefix(8).map(\.id),
                                         fix: "Make it two or three layers, \(num(2 * layer)) to \(num(3 * layer)) mm."))
            }
        }

        // Small holes pointing up: the line round one is pulled inwards.
        for b in bodies {
            let small = b.rounds.filter { $0.isHole && abs($0.axis.z) > 0.9 && $0.twelfths.nonzeroBitCount >= 11 && 2 * $0.radius < 5 * line }
            guard let least = small.min(by: { $0.radius < $1.radius }) else { continue }
            let d = 2 * least.radius, closes = d < 2 * line
            out.append(DesignFinding(severity: closes ? "warning" : "note", code: "SMALL_HOLE",
                                     message: "\(label(b.id)) has \(small.count == 1 ? "a hole" : "\(small.count) small holes, the smallest") \(num(d)) mm wide: "
                                        + (closes ? "it closes up when printed." : "it comes out about 0.1 to 0.2 mm too small."),
                                     about: small.sorted { $0.radius < $1.radius }.prefix(8).map(\.id),
                                     fix: closes ? "Make it \(num(5 * line)) mm or wider, or mark its place with a dent and drill it."
                                                 : "Draw it 0.2 mm wider, or drill it to size afterwards."))
        }

        // Thin walls, and gaps: flat faces facing away from each other (material between) or toward each other (air between).
        for b in bodies {
            let list = flats(b)
            var walls: [(Double, Flat, Flat)] = []
            var gaps: [(Double, Flat, Flat)] = []
            for i in 0..<list.count {
                for j in (i + 1)..<list.count {
                    let a = list[i], c = list[j]
                    guard simd_dot(a.n, c.n) < -0.999 else { continue }
                    let d = simd_dot(c.c - a.c, c.n)  // > 0: c is beyond a on c's outward side: material lies between
                    if d > 0.01, d < minWall - 0.001, across(a, c, d) { walls.append((d, a, c)) }
                    // A gap between level faces is a stack of layers: under a layer and a bit it fuses. Standing up, 0.15 mm.
                    let fuses = abs(a.n.z) > 0.99 ? layer + 0.1 : 0.15
                    if d < -0.01, -d < fuses, across(a, c, d) { gaps.append((-d, a, c)) }
                }
            }
            var wallPairs = walls.map { ($0.0, $0.1.id, $0.2.id) }, gapPairs = gaps.map { ($0.0, $0.1.id, $0.2.id) }
            // Round faces on one axis: a hole inside a shaft's side is a tube's wall, a shaft inside a hole a ring of air.
            for i in 0..<b.rounds.count {
                for j in (i + 1)..<b.rounds.count {
                    let a = b.rounds[i], c = b.rounds[j]
                    guard a.isHole != c.isHole, coaxial(a, c) else { continue }
                    let (hole, shaft) = a.isHole ? (a, c) : (c, a)
                    let d = abs(shaft.radius - hole.radius)
                    if hole.radius < shaft.radius, d > 0.01, d < minWall - 0.001 { wallPairs.append((d, a.id, c.id)) }
                    if hole.radius > shaft.radius, d > 0.01, d < 0.15 { gapPairs.append((d, a.id, c.id)) }
                }
            }
            for (d, a, c) in wallPairs.sorted(by: { $0.0 < $1.0 }).prefix(4) {
                // Thinner than one line of the nozzle, the slicer leaves it out; two or three lines print, only weaker.
                let dropsOut = d < line
                out.append(DesignFinding(severity: dropsOut ? "warning" : "note", code: "THIN_WALL",
                                         message: dropsOut
                                            ? "\(label(b.id)) is \(num(d)) mm thick between two faces: thinner than one line of a \(num(nozzle(line: line))) mm nozzle (\(num(line)) mm), so it is left out of the print."
                                            : "\(label(b.id)) is \(num(d)) mm thick between two faces (less than \(num(minWall)) mm): it prints, but is weaker than a thicker wall.",
                                         about: [a, c], fix: "Thicken it to \(num(minWall)) mm or more (wall parameter), or accept it if it is decoration."))
            }
            for (d, a, c) in gapPairs.sorted(by: { $0.0 < $1.0 }).prefix(3) {
                out.append(DesignFinding(severity: "warning", code: "NARROW_GAP", message: "\(label(b.id)) has a gap of \(num(d)) mm between two faces: it will fuse shut when printed.", about: [a, c],
                                         fix: "Open it to 0.2 mm or more, or close it if it is not meant to be a gap."))
            }
        }

        // The fit between separate bodies: the smallest clearances.
        if bodies.count > 1 {
            let bodies = laidOut?.drawn ?? bodies
            // (gap, face, face, body, body, round: a shaft in a hole, the gap all round)
            var fits: [(Double, String, String, String, String, Bool)] = []
            let all = bodies.map(flats)
            for i in 0..<all.count {
                for j in (i + 1)..<all.count {
                    for a in all[i] {
                        for c in all[j] where simd_dot(a.n, c.n) < -0.999 {
                            let g = simd_dot(c.c - a.c, a.n)  // > 0: c lies in front of a: they face each other with air between
                            if g > 0.01, g < 1.0, boxesOverlap(a, c, slack: g) { fits.append((g, a.id, c.id, a.body, c.body, false)) }
                        }
                    }
                    // A shaft of one body in a hole of the other, on one axis.
                    for a in bodies[i].rounds {
                        for c in bodies[j].rounds where a.isHole != c.isHole && coaxial(a, c) {
                            let (hole, shaft) = a.isHole ? (a, c) : (c, a)
                            let g = hole.radius - shaft.radius
                            if g > 0.01, g < 1.0 { fits.append((g, a.id, c.id, a.body, c.body, true)) }
                        }
                    }
                    // Nearer than any of those: a gap that narrows, an edge beside a face, teeth.
                    let square = fits.filter { $0.3 == bodies[i].id && $0.4 == bodies[j].id }.map(\.0).min() ?? 1
                    if let a = bodies[i].solid, let c = bodies[j].solid, let near = a.nearest(to: c, within: square - 0.005), near.distance > 0.01 {
                        fits.append((near.distance, bodies[i].id, bodies[j].id, bodies[i].id, bodies[j].id, false))
                    }
                }
            }
            if let tightest = fits.min(by: { $0.0 < $1.0 }) {
                let g = tightest.0
                // Against the gap that slides on this printer (`fit`, from the fit test; 0.2 mm gives 0.1 / 0.15 / 0.3).
                let tooTight = g < 0.5 * fit
                let verdict = tooTight ? "too tight: it will fuse or need sanding" : g < 0.75 * fit ? "a tight press fit"
                    : g <= 1.5 * fit ? "a snug fit" : "loose"
                let apart = tightest.5 ? "\(num(g)) mm apart all round, a round fit" : "\(num(g)) mm apart"
                out.append(DesignFinding(severity: tooTight ? "warning" : "note", code: "CLEARANCE",
                                         message: "The closest faces of two different bodies are \(apart) (\(verdict)): \(label(tightest.3)) and \(label(tightest.4)).",
                                         about: [tightest.1, tightest.2], fix: tooTight ? "Make the clearance \(num(fit)) mm per side, the fit that slides on this printer." : nil))
            }
        }

        let rank = ["error": 0, "warning": 1, "note": 2]
        return merged(out, names: names).sorted { (rank[$0.severity] ?? 3) < (rank[$1.severity] ?? 3) }
    }
}

extension DesignChecker {
    /// What the checks read of the part's bodies (all of them, or only the shown ones; never a reference, which isn't printed):
    /// sizes and faces.
    @MainActor static func bodyData(of model: DocumentModel, shownOnly: Bool = false) -> [BodyData] {
        model.ownBodies.filter { !shownOnly || !model.isHidden($0.id) }.map { b in
            bodyData(id: b.id, b.body, mesh: model.meshes.first { $0.id == b.id }?.mesh, filament: model.filamentLine(of: b.id))
        }
    }

    /// The same of one body, wherever it lies. `mesh`: what the view draws of it, as it is in the design, and `pose` how it was moved from
    /// there; without a mesh its round undersides are not looked at.
    @MainActor static func bodyData(id: FeatureID, _ body: KBody, mesh: Mesh? = nil, pose: PrintLayout.Pose = .init(), filament: String? = nil) -> BodyData {
        // The tight box (what the Measure tool shows), not the quick padded one.
        let bounds = (try? body.measure(.body))?.bounds ?? body.bounds
        let rounds = body.faceNames.prefix(300).compactMap { name -> Round? in
            guard (try? body.measure(.face(name)))?.geometry == .cylinder, let c = try? body.faceCylinder(name, anyEnd: true),
                  simd_length(c.direction) > 0 else { return nil }
            return Round(id: AIEntityRef.face(FaceRef(body: id, face: name)).string, body: id, start: c.start,
                         axis: simd_normalize(c.direction), radius: c.radius, length: c.length, isHole: c.isHole,
                         twelfths: c.isHole ? mesh.map { Underside.twelfths($0, face: name, axis: c.direction, pose: pose) } ?? 0 : 0)
        }
        let faces = CADService.faceInfos(of: body, bodyID: id)
        let flat = Set(faces.filter { $0.shape == "plane" && $0.area > 2 }.map(\.id))
        // The kernel is content with sides that only meet along a line; a printer isn't.
        return BodyData(id: id, valid: body.isSound,
                        min: bounds.map { [$0.min.x, $0.min.y, $0.min.z] } ?? [], max: bounds.map { [$0.max.x, $0.max.y, $0.max.z] } ?? [],
                        faces: faces, rounds: rounds,
                        undersides: mesh.map { Underside.read($0, body: id, pose: pose, flats: flat) } ?? [], filament: filament,
                        detail: mesh.map(PrintDetail.init) ?? PrintDetail(), starts: mesh.map { MidAirStart.find(in: $0, pose: pose) } ?? [], solid: body)
    }
}

extension CADService {
    func checkDesign(documentID: String?, bed: [Double]?, minWall: Double?) async throws -> DesignCheckResult {
        let volume = Preferences.printerVolume  // the printer chosen in the Settings, when the assistant names none
        let bedSize = bed ?? [volume.x, volume.y, volume.z]
        guard bedSize.count == 3, bedSize.allSatisfy({ $0 > 10 && $0 < 5000 }) else {
            throw AIError(.invalidArguments, "bed must be three sizes [x, y, z] in mm, for example [220, 220, 250].")
        }
        let (id, model) = try resolve(documentID)
        let wall = minWall ?? DesignChecker.minWall(line: model.printLineWidth)
        guard wall > 0.1, wall < 20 else { throw AIError(.invalidArguments, "min_wall must be between 0.1 and 20 mm.") }
        await model.rebuilt()
        let bolts = await model.boltFits()
        return checked(model, id: id, bolts: bolts, bedSize: bedSize, wall: wall)
    }

    /// The work of `checkDesign`, in a function that never waits: with the two in one, the optimised build (Swift 6.4) handed the task's
    /// memory back in the wrong order, wrote over the memory every empty array shares, and the app crashed.
    @inline(never) private func checked(_ model: DocumentModel, id: String, bolts: [BoltFit], bedSize: [Double], wall: Double) -> DesignCheckResult {
        // Each body is judged the way Print lays it, so the two never say different things; how bodies fit together where they are drawn.
        let drawn = DesignChecker.bodyData(of: model), own = model.ownBodies, volumeOfBed = SIMD3(bedSize[0], bedSize[1], bedSize[2])
        let laid = try? PrintLayout.laid(own.map(\.body), bed: volumeOfBed, downs: own.map(model.pickedDown), groups: model.printGroups(own))
        let data = laid.map { laid in
            zip(own, laid).map { b, l in
                DesignChecker.bodyData(id: b.id, l.body, mesh: model.meshes.first { $0.id == b.id }?.mesh, pose: l.pose, filament: model.filamentLine(of: b.id))
            }
        } ?? drawn
        let laidOut = laid.map { laid in
            DesignChecker.LaidOut(drawn: drawn, sizes: Dictionary(zip(own.map(\.id), laid.map { BedFit.footprint(of: $0.size, turnedBy: model.printTurn) }), uniquingKeysWith: { a, _ in a }))
        }
        let doc = model.document
        let errors = doc.features.compactMap { f in model.result?.errors[f.id].map { (f.name, $0) } }
        var fixed: [String] = []
        for f in doc.features {
            for spec in FeatureFields.specs(for: f.kind) where spec.unit == .length && spec.positive {
                if let text = spec.read(f.kind), !DocumentModel.isParametric(text) { fixed.append("\(f.name).\(spec.name)") }
            }
        }
        var findings = DesignChecker.check(bodies: data, laidOut: laidOut, errors: errors.map { (feature: $0.0, message: $0.1) }, parameterCount: doc.parameters.count, fixedSizes: fixed,
                                           featureCount: doc.features.count, bed: bedSize, minWall: wall, line: model.printLineWidth, fit: model.fitClearance,
                                           layer: model.printLayerHeight, names: Dictionary(model.bodies.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a }),
                                           bolts: bolts)
        // Said for every body that isn't printed as it is drawn, or the findings would seem to be about another side.
        for (b, l) in zip(own, laid ?? []) {
            let way = PrintWay(l.pose)
            guard way != .asDrawn, let size = b.body.bounds.map({ $0.max - $0.min }) else { continue }
            let needed = !BedFit(size: size, volume: volumeOfBed).fits && BedFit(size: l.size, volume: volumeOfBed).fits
            findings.append(DesignFinding(severity: "note", code: needed ? "NEEDS_ROTATING" : "PRINT_ORIENTATION",
                                          message: "\(b.name) is checked \(way.words)" + (needed ? ": as drawn it does not fit the bed." : ", the side Print puts down."), about: [b.id]))
        }
        findings = DesignChecker.merged(findings, names: Dictionary(own.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a }))
        let errorsN = findings.filter { $0.severity == "error" }.count, warnings = findings.filter { $0.severity == "warning" }.count
        let notes = findings.filter { $0.severity == "note" }.count
        let summary = findings.isEmpty ? "No problems found." : [errorsN > 0 ? "\(errorsN) error\(errorsN == 1 ? "" : "s")" : nil, warnings > 0 ? "\(warnings) warning\(warnings == 1 ? "" : "s")" : nil,
                                                              notes > 0 ? "\(notes) note\(notes == 1 ? "" : "s")" : nil].compactMap { $0 }.joined(separator: ", ")
        return DesignCheckResult(documentId: id, revision: model.documentRevision, summary: summary, findings: DesignChecker.listed(findings), bed: bedSize, minWall: wall,
                                 filamentGrams: model.printGrams.map { ($0 * 10).rounded() / 10 })
    }

    func designGuide(topic: String?) throws -> JSONValue {
        guard let topic, !topic.isEmpty else {
            return ["topics": .array(AIDesignGuide.topics.map { ["id": .string($0.id), "title": .string($0.title), "when": .string($0.summary)] }),
                    "how_to_use": "Call get_design_guide again with one topic id. Read \"workflow\" and \"parameters\" first for any build."]
        }
        guard let found = AIDesignGuide.topic(topic) else {
            throw AIError(.invalidArguments, "There is no guide topic \"\(topic)\".", reason: "The topics are: \(AIDesignGuide.topics.map(\.id).joined(separator: ", ")).")
        }
        return ["topic": .string(found.id), "title": .string(found.title), "guide": .string(found.body)]
    }
}
