// Print ▸ Compare Sides: every side a body can lie on, next to each other, with what each one costs: what hangs in the air, how strong it
// is under the loads of the strength tests, and how the face that has to look good comes out. Nothing is changed until a side is chosen.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import CADCore
import CADKernel
import CADStress
import Foundation
import SwiftUI
import simd

/// How a face comes out of the printer, by where it is on the way up.
enum FaceFinish: Equatable {
    case onBed, top, upright, slope, hanging

    /// `out`: the way the face looks (as printed, z up). `low`: whether it lies on the bed.
    init(out: SIMD3<Double>, low: Bool) {
        self = out.z < -0.999 && low ? .onBed : out.z < -0.72 ? .hanging : out.z > 0.999 ? .top : out.z > 0.35 ? .slope : .upright
    }

    var words: String {
        switch self {
        case .onBed: "on the bed: smooth, with the bed's own texture"
        case .top: "on top: flat, with fine lines of the last layer"
        case .upright: "upright: fine layer lines"
        case .slope: "sloping: the layers show as steps"
        case .hanging: "hanging: rough where the supports touch it"
        }
    }

    /// Best first.
    var rank: Int {
        switch self {
        case .onBed, .top: 0
        case .upright: 1
        case .slope: 2
        case .hanging: 3
        }
    }
}

/// One side to lie on.
struct SideChoice: Equatable, Identifiable {
    /// Which way down, in the body as drawn.
    var down: SIMD3<Double>
    /// The flat face that lies on the bed, or the lean (`PrintLean.text`); nil: it lies on something round.
    var face: String?
    /// "Bottom", as it lies on the bed now (`SideCompare.asItLies`).
    var title: String
    /// mm² that hang in the air steeper than 45°, and that touch the bed.
    var hanging: Double
    var contact: Double
    var height: Double
    var fits: Bool
    /// How many times the tests' load it holds, the worst of them; nil: no test to go by.
    var margin: Double?
    /// How the face that has to look good comes out; nil: none is chosen.
    var finish: FaceFinish?
    var isNow = false
    /// It stays standing while it prints (`PrintLayout.Side.steady`).
    var steady = true

    var id: String { "\(title) \(face ?? "")" }

    /// It stands on an edge at 45°, held by supports and a brim.
    var leans: Bool { face.flatMap(PrintLean.direction) != nil }
    /// "bottom side down", "leaning on its front bottom edge".
    var way: String { leans ? "leaning on its \(title.lowercased())" : "\(title.lowercased()) side down" }

    /// Whether leaning like this is worth its supports and its slanted layer lines, against the best flat side: only that way does it fit,
    /// hold a load the flat one hardly does, or print without most of what hangs.
    func isWorthLeaning(over flat: SideChoice) -> Bool {
        guard fits, finish != .hanging else { return false }
        if !flat.fits { return true }
        if let m = margin, let have = flat.margin, have < 2, m >= 1.25 * have { return true }
        return flat.hanging >= 200 && hanging <= 0.25 * flat.hanging
    }
}

struct SideComparison: Equatable {
    var body: FeatureID
    /// As it lies now first, then the best first.
    var sides: [SideChoice]
    /// The one to choose, everything weighed. Nil when it lies that way already.
    var better: SideChoice?

    var now: SideChoice? { sides.first(where: \.isNow) }

    /// How many times stronger the strongest side is than the one it lies on, from a quarter more. By the filament makers' own tests layers
    /// hold 60 to 90 % of what the plastic does along them, so it is seldom more than 1.6 times.
    var stronger: (side: SideChoice, times: Double)? {
        guard let now, let have = now.margin, have > 0,
              let best = sides.filter({ $0.fits && !$0.isNow }).max(by: { ($0.margin ?? 0) < ($1.margin ?? 0) }), let most = best.margin,
              most.isFinite, most >= 1.25 * have else { return nil }
        return (best, most / have)
    }

    /// "This side down prints clean, but the part holds about 30 % less than with its left side down."
    var warning: String? {
        guard let stronger, let now else { return nil }
        let clean = SideCompare.hangs(now.hanging) ? "The way it lies now," : "This side down prints clean, but"
        let less = Int(((1 - 1 / stronger.times) * 20).rounded()) * 5
        return "\(clean) the part holds about \(less) % less than \(stronger.side.leans ? "" : "with its ")\(stronger.side.way)."
    }
}

enum SideCompare {
    /// Less than this hanging in the air (mm²) prints without support.
    static func hangs(_ area: Double) -> Bool { area >= 20 }

    /// Turns a direction of the body as drawn into the one it has as the body lies on the bed, so a side is called what it looks like in
    /// Print: a part drawn lying and printed standing on its end has that end at the bottom, not at the back.
    /// A turn on the bed counts to the nearest quarter. Leaning or on a slanted side, no side is square to the bed: the drawing's names stay.
    static func asItLies(_ turn: simd_quatd, turnedOnBed degrees: Double) -> (SIMD3<Double>) -> SIMD3<Double> {
        let down = turn.inverse.act(SIMD3<Double>(0, 0, -1))
        guard names.contains(where: { simd_dot($0.0, down) > 0.999 }) else { return { $0 } }
        let odd = degrees - (degrees / 90).rounded() * 90
        let straight = simd_quatd(angle: -odd * .pi / 180, axis: SIMD3(0, 0, 1)) * turn
        return { straight.act($0) }
    }

    /// Which side a direction is.
    static func title(_ d: SIMD3<Double>) -> String { names.first { simd_dot($0.0, d) > 0.999 }?.1 ?? "Slanted" }

    /// Which edge it leans on: "Front bottom edge".
    static func edgeTitle(_ d: SIMD3<Double>) -> String {
        let two = names.filter { simd_dot($0.0, d) > 0.7 }.map(\.1)
        return two.count == 2 ? "\(two[0]) \(two[1].lowercased()) edge" : "Slanted edge"
    }

    private static let names: [(SIMD3<Double>, String)] = [(SIMD3(0, -1, 0), "Front"), (SIMD3(0, 1, 0), "Back"), (SIMD3(-1, 0, 0), "Left"),
                                                           (SIMD3(1, 0, 0), "Right"), (SIMD3(0, 0, -1), "Bottom"), (SIMD3(0, 0, 1), "Top")]

    /// The body's triangles, read once for all sides.
    struct Skin {
        var corners: [SIMD3<Double>] = []
        var triangles: [(a: Int, b: Int, c: Int, normal: SIMD3<Double>, area: Double, face: Int)] = []

        /// How much of each face needs holding up when it hangs, as the automatic side counts it.
        var weights: [Double] = []

        init(_ mesh: Mesh) {
            weights = PrintLayout.hangingWeights(mesh)
            corners = stride(from: 0, to: mesh.positions.count - 2, by: 3).map {
                SIMD3(Double(mesh.positions[$0]), Double(mesh.positions[$0 + 1]), Double(mesh.positions[$0 + 2]))
            }
            for t in 0..<mesh.indices.count / 3 {
                let i = [0, 1, 2].map { Int(mesh.indices[3 * t + $0]) }
                let n = simd_cross(corners[i[1]] - corners[i[0]], corners[i[2]] - corners[i[0]]), twice = simd_length(n)
                guard twice > 1e-9 else { continue }
                triangles.append((i[0], i[1], i[2], n / twice, twice / 2, Int(mesh.triangleFace[t])))
            }
        }

        /// What hangs, what touches the bed and how high it stands with `down` on the bed.
        func stand(_ down: SIMD3<Double>) -> (hanging: Double, contact: Double, height: Double, level: Double) {
            let along = corners.map { simd_dot($0, down) }
            guard let level = along.max(), let top = along.min() else { return (0, 0, 0, 0) }
            var hanging = 0.0, contact = 0.0
            for t in triangles {
                let facing = simd_dot(t.normal, down)
                guard facing > 0.72 else { continue }
                if min(along[t.a], along[t.b], along[t.c]) > level - 0.02 {
                    if facing > 0.999 { contact += t.area }
                } else {
                    hanging += weights[t.face] * t.area * facing  // as seen from below: what the supports have to fill
                }
            }
            return (hanging, contact, level - top, level)
        }

        /// The way a face looks (the mean over it), and how far along `down` its nearest point is.
        func look(_ face: Int, down: SIMD3<Double>) -> (out: SIMD3<Double>, least: Double)? {
            var sum = SIMD3<Double>.zero, least = Double.infinity
            for t in triangles where t.face == face {
                sum += t.area * t.normal
                least = min(least, simd_dot(corners[t.a], down), simd_dot(corners[t.b], down), simd_dot(corners[t.c], down))
            }
            return simd_length(sum) > 1e-9 ? (simd_normalize(sum), least) : nil
        }
    }

    typealias Way = (name: String, down: SIMD3<Double>, area: Double)
    /// The most ways down that are weighed. A curved mesh has a flat face for each of its triangles, tens of thousands of them, and each
    /// way is weighed against the whole mesh.
    static let mostWays = 60

    /// The ways the flat faces look, each once, with its biggest face: those with the most flat area, in the order of the faces.
    static func ways(_ faces: [Way]) -> [Way] {
        // Faces that look (almost exactly) the same way are put together by a rounded direction first: comparing each with all the
        // others takes minutes on such a mesh.
        var place: [SIMD3<Int>: Int] = [:], found: [(way: Way, sum: Double)] = []
        for f in faces {
            let at = SIMD3(Int((f.down.x * 1000).rounded()), Int((f.down.y * 1000).rounded()), Int((f.down.z * 1000).rounded()))
            if let k = place[at] {
                found[k].sum += f.area
                if f.area > found[k].way.area { found[k].way = f }
            } else {
                place[at] = found.count
                found.append((f, f.area))
            }
        }
        if found.count > mostWays {
            let most = found.indices.sorted { found[$0].sum > found[$1].sum }.prefix(mostWays)
            found = most.sorted().map { found[$0] }
        }
        var ways: [Way] = []
        for (f, _) in found {
            if let k = ways.firstIndex(where: { simd_dot($0.down, f.down) > 0.9999 }) {
                if f.area > ways[k].area { ways[k] = f }
            } else {
                ways.append(f)
            }
        }
        return ways
    }

    /// The best side, everything weighed: it fits the printer, spares the face that has to look good, is not much weaker than the strongest,
    /// has the least in the air, then the most on the bed.
    static func best(_ sides: [SideChoice]) -> SideChoice? {
        let strongest = sides.filter(\.fits).compactMap(\.margin).max() ?? 0
        func key(_ s: SideChoice) -> [Double] {
            // From twice the load on, more strength is no reason to choose a side.
            let weak = s.margin.map { $0 < 2 && 1.25 * $0 < strongest } ?? false
            // The supports and the time height takes, as the automatic side weighs them; what leans needs supports whatever hangs.
            let cost = PrintLayout.cost(hanging: s.hanging, height: s.height, contact: s.contact) + (s.leans ? 200 : 0)
            return [s.fits ? 0 : 1, s.finish == .hanging ? 1 : 0, weak ? 1 : 0, s.steady || s.leans ? 0 : 1, cost.rounded(),
                    Double(s.finish?.rank ?? 0), -s.contact.rounded(), s.isNow ? 0 : 1]
        }
        return sides.min { key($0).lexicographicallyPrecedes(key($1)) }
    }
}

extension DocumentModel {
    /// The sides the body can lie on. Nil when it isn't printed.
    func sideComparison(of id: FeatureID) -> SideComparison? {
        guard let scene = printScene, let pose = scene.pose(of: id), let mesh = meshes.first(where: { $0.id == id })?.mesh,
              let body = result?.body(id) else { return nil }
        let runs = document.stressTests.filter { !stressStale($0.id, exceptSides: true) }
        let key = SideComparisonKey(scene: scene.key, body: id, good: document.printGoodFaces[id],
                                    runs: runs.map { "\($0.id) \(stressRunNumbers[$0.id] ?? 0) \($0.longTerm)" })
        if let kept = sideComparisonCache[id], kept.key == key { return kept.value }

        let skin = SideCompare.Skin(mesh), bed = Preferences.printerVolume, ways = PrintLayout.sides(of: body, bed: bed)
        let now = simd_normalize(pose.turn.inverse.act(SIMD3<Double>(0, 0, -1)))
        let seen = SideCompare.asItLies(pose.turn, turnedOnBed: scene.key.turn)
        let good = document.printGoodFaces[id].flatMap { mesh.faceNames.firstIndex(of: $0) }
        let parts = runs.compactMap { test in stressOutcomes[test.id].flatMap { o in o.parts.first { $0.id == id }.map { (o, $0, test.longTerm) } } }
        func choice(_ down: SIMD3<Double>, _ face: String?) -> SideChoice {
            let s = skin.stand(down), turn = simd_quatd(from: down, to: SIMD3(0, 0, -1))
            let flat = skin.corners.map { turn.act($0) }
            let size = flat.reduce(SIMD3(repeating: -Double.infinity)) { simd_max($0, $1) } - flat.reduce(SIMD3(repeating: Double.infinity)) { simd_min($0, $1) }
            // Any turn on the bed will do, so what counts is whether the smallest frame round it goes in.
            let fits = BedFit.fittingTurn(size: size, volume: bed) != nil
            let finish = good.flatMap { skin.look($0, down: down) }.map { FaceFinish(out: turn.act($0.out), low: $0.least > s.level - 0.02) }
            let margins = parts.map { o, part, longTerm in
                let demand = o.result.peak({ StressRun.layerDemand($0, up: -down) }, nodes: part.nodes, outside: o.heldNodes).away
                let across = demand > 1e-12 ? part.material.strength * part.material.layerFactor / demand : .infinity
                return min(part.margin, across) * StressPanel.heldFraction(longTerm: longTerm, material: part.material)
            }
            let leans = face.flatMap(PrintLean.direction) != nil
            return SideChoice(down: down, face: face, title: leans ? SideCompare.edgeTitle(seen(down)) : SideCompare.title(seen(down)), hanging: s.hanging, contact: s.contact, height: s.height,
                              fits: fits, margin: margins.min(), finish: finish, isNow: simd_dot(down, now) > 0.9999,
                              steady: ways.first { simd_dot($0.down, down) > 0.9999 }?.steady ?? true)
        }

        let flats = SideCompare.ways(body.faceNames.compactMap { name in
            guard let m = try? body.measure(.face(name)), m.geometry == .plane, let n = m.direction else { return nil }
            return (name, simd_normalize(n), m.size)
        })
        var sides = flats.map { choice($0.down, $0.name) }
        // Where only a corner or a small foot would touch, it doesn't stand.
        let most = sides.map(\.contact).max() ?? 0
        sides = sides.filter { $0.isNow || $0.contact >= max(20, 0.05 * most) }
        if !sides.contains(where: \.isNow) {
            var s = choice(now, document.printDown[id].flatMap { PrintLean.direction($0) == nil ? nil : $0 })
            s.isNow = true
            sides.append(s)
        }
        // On an edge, where no flat side does as well: the two best of those.
        if let flat = SideCompare.best(sides.filter { !$0.leans }) {
            let big = flats.sorted { $0.area > $1.area }.prefix(12).map(\.down)
            var leans = PrintLean.between(big).filter { simd_dot($0, now) < 0.999 }.map { choice($0, PrintLean.text($0)) }.filter { $0.isWorthLeaning(over: flat) }
            for _ in 0..<2 {
                guard let k = leans.firstIndex(where: { $0 == SideCompare.best(leans) }) else { break }
                sides.append(leans.remove(at: k))
            }
        }
        let best = SideCompare.best(sides)
        sides.sort { a, b in
            if a.isNow != b.isNow { return a.isNow }
            if (a == best) != (b == best) { return a == best }
            if a.fits != b.fits { return a.fits }
            if abs(a.hanging - b.hanging) > 1 { return a.hanging < b.hanging }
            return a.contact > b.contact
        }
        let value = SideComparison(body: id, sides: Array(sides.prefix(7)), better: best.flatMap { $0.isNow ? nil : $0 })
        sideComparisonCache[id] = (key, value)
        return value
    }

    struct SideComparisonKey: Equatable {
        var scene: PrintScene.Key
        var body: FeatureID
        var good: String?
        var runs: [String]
    }

    /// Whether the seam lands on the face that has to look good: it goes to the back of the bed, and that face looks there.
    func seamIsOnGoodFace(of id: FeatureID) -> Bool {
        guard (document.printChoices.seam ?? printProcess?.seam) == .back, let out = goodFaceOnBed(of: id) else { return false }
        return out.y > 0.5
    }

    /// Turns the bodies on the bed so that the face looks to the front, and puts the seam at the back.
    func putSeamBehindGoodFace(of id: FeatureID) {
        guard let out = goodFaceOnBed(of: id), simd_length(SIMD2(out.x, out.y)) > 0.1 else { return }
        let turn = printTurn + (-90 - atan2(out.y, out.x) * 180 / .pi)
        setPrintChoice("Seam") { $0.seam = .back }
        setPrintTurn(turn)
    }

    /// The way the face that has to look good looks, as it lies on the bed.
    func goodFaceOnBed(of id: FeatureID) -> SIMD3<Double>? {
        guard let name = document.printGoodFaces[id], let pose = printScene?.pose(of: id), let mesh = meshes.first(where: { $0.id == id })?.mesh,
              let face = mesh.faceNames.firstIndex(of: name) else { return nil }
        return SideCompare.Skin(mesh).look(face, down: SIMD3(0, 0, -1)).map { pose.turn.act($0.out) }
    }

    /// Said in Print when a body lies on a side that makes it much weaker than another would.
    var sideWarning: String? {
        guard !document.stressTests.isEmpty else { return nil }  // only a strength test tells how much a side holds
        for body in printBodies {
            if let words = sideComparison(of: body.id)?.warning { return printBodies.count > 1 ? "\(body.name): \(words)" : words }
        }
        return nil
    }
}

/// The panel of Compare Sides.
struct SideComparePanel: View {
    @Bindable var model: DocumentModel
    let close: () -> Void
    @State private var chosen: FeatureID?

    var body: some View {
        let bodies = model.printBodies
        let id = bodies.contains { $0.id == chosen } ? chosen : bodies.first?.id
        VStack(alignment: .leading, spacing: DS.Spacing.space5) {
            if bodies.count > 1 {
                Picker("Body", selection: Binding(get: { id }, set: { chosen = $0 })) {
                    ForEach(bodies) { Text($0.name).tag(Optional($0.id)) }
                }
            }
            if let id, let c = model.sideComparison(of: id) {
                goodFace(id, c)
                if let words = c.warning { PanelMessage(words) }
                ScrollView {
                    VStack(alignment: .leading, spacing: DS.Spacing.space5) {
                        ForEach(c.sides) { row($0, best: $0 == c.better, body: id) }
                    }
                }
                .frame(maxHeight: 380)
                .fixedSize(horizontal: false, vertical: true)
                if c.now?.margin == nil {
                    Text("Run a strength test in Test, and each side shows how much it holds too.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder private func goodFace(_ id: FeatureID, _ c: SideComparison) -> some View {
        if model.document.printGoodFaces[id] == nil {
            HStack {
                Text("Does a face have to look good?").foregroundStyle(.secondary)
                Spacer()
                Button("Pick It") { close(); model.pickGoodFace() }.controlSize(.small)
            }
        } else {
            HStack {
                Text("The face you picked has to look good.").foregroundStyle(.secondary)
                Spacer()
                Button("Forget It") { model.forgetGoodFace(of: id) }.controlSize(.small)
            }
            if model.seamIsOnGoodFace(of: id) {
                PanelMessage("The seam runs up that face, as the part lies now.") {
                    Button("Put the Seam Behind") { model.putSeamBehindGoodFace(of: id) }
                }
            }
        }
    }

    private func row(_ s: SideChoice, best: Bool, body: FeatureID) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.space4) {
            VStack(alignment: .leading, spacing: DS.Spacing.space1) {
                Text(s.isNow ? "As it lies now" : s.way.prefix(1).uppercased() + s.way.dropFirst() + (best ? ", the best" : "")).fontWeight(s.isNow || best ? .semibold : .regular)
                Text(Self.words(s)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if !s.isNow, let face = s.face {
                Button("Use") { model.putDown(face, of: body) }.controlSize(.small)
                    .help(s.leans ? "Lean the part on this edge, and turn on the supports and the brim that hold it there. The design doesn't change"
                          : "Put this side on the bed. The design doesn't change")
            }
        }
    }

    static func words(_ s: SideChoice) -> String {
        var out = [SideCompare.hangs(s.hanging) ? "\(area(s.hanging)) to support" : s.leans ? "Nothing hangs" : "No support needed",
                   s.leans ? "held up at 45° by supports and a brim" : "\(area(s.contact)) on the bed", "\(Int(s.height.rounded())) mm high"]
        if !s.fits { out.insert("Too big for the printer this way", at: 0) }
        var text = out.joined(separator: ", ") + "."
        if let m = s.margin { text += m.isFinite ? " Holds about \(m >= 10 ? "\(Int(m.rounded()))" : String(format: "%.1f", m)) times the load." : " The load hardly works it." }
        if let f = s.finish { text += " Your good face is \(f.words)." }
        return text
    }

    private static func area(_ mm2: Double) -> String { mm2 < 100 ? "\(Int(mm2.rounded())) mm²" : String(format: "%.1f cm²", mm2 / 100) }
}
#endif
