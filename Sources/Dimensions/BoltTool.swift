// Add Bolt: a click on a hole puts in the bolt that fits it; a click on a flat face puts one there with its hole. The bolt is then
// changed in the Inspector (BoltInspector). Bolts, nuts and washers are bought, so they are never part of the print.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import SwiftUI
import simd

extension DocumentModel {
    /// The colour of a bolt that has not been given one.
    static let steel = BodyColor(red: UInt8(168), green: UInt8(172), blue: UInt8(178))

    /// What "For reference only" says, and why it can't be changed on a bolt.
    static func referenceHelp(bolt: Bool) -> String {
        bolt ? "Bolts, nuts and washers are bought, so they are always for reference only: never exported for printing or printed"
            : "For a body that stands for a real thing (a pencil, a cable): it counts when looking for clashes, but is never exported or printed"
    }

    /// The bodies a tool can work on: all but the bought bolts, nuts and washers.
    var workableBodies: [BodyResult] { bodies.filter { !document.isBoltPart($0.id) } }

    /// The bodies a mold or a split is made of: what is there for reference only is not made.
    var makeableBodies: [BodyResult] { ownBodies }

    /// The body, when there is only one a mold or a split can be made of.
    var onlyMakeableBody: BodyResult? { makeableBodies.count == 1 ? makeableBodies[0] : nil }

    /// Why the Mold and Split lists are empty though the part has bodies.
    static let onlyReferencesToMake = "Every body here is for reference only. Right-click one and untick For Reference Only to use it."

    /// The body, when there is only one to choose from.
    var onlyBody: BodyResult? {
        let all = workableBodies
        return all.count == 1 ? all[0] : nil
    }

    /// A hole that a bolt can go in, and whether the end the user looks into is the far one of `KBody.faceCylinder`.
    struct BoltHole {
        var face: FaceRef
        var cylinder: KCylinder
        var flipped: Bool
    }

    /// The hole under the pointer: its wall, or the opening the pointer is over, even when what is seen through it is something else (or
    /// nothing, looking straight down a hole that goes through).
    func boltHole(_ pick: PickID?, ray: (origin: SIMD3<Double>, direction: SIMD3<Double>)?) -> BoltHole? {
        let picked = pick.flatMap(faceRef)
        var found: (hole: (face: FaceRef, cylinder: KCylinder), far: Bool)?
        if let picked, let wall = holeWalls(of: picked.body).first(where: { $0.face == picked }) {
            found = (wall, false)
        } else if let picked, let maker = featureMaking(face: picked.face), case .hole? = document.features.first(where: { $0.id == maker })?.kind,
                  let ray, let p = result?.body(picked.body)?.faceHit(picked.face, origin: ray.origin, direction: ray.direction),
                  let wall = holeWalls(of: picked.body).filter({ featureMaking(face: $0.face.face) == maker }).min(by: {
                      Self.distance(p, fromAxisOf: $0.cylinder) < Self.distance(p, fromAxisOf: $1.cylinder)
                  }) {
            // The part sunk for the head: the hole it belongs to (a pattern's holes share their maker, so the nearest).
            found = (wall, false)
        } else if let ray {
            // How far along the ray the surface that was hit is; the openings beyond it are hidden.
            var limit = Double.infinity
            if let picked, let p = result?.body(picked.body)?.faceHit(picked.face, origin: ray.origin, direction: ray.direction) {
                limit = simd_dot(p - ray.origin, ray.direction) / simd_length_squared(ray.direction)
            }
            var nearest = Double.infinity
            for mesh in visibleMeshes where !isReference(mesh.id) {
                for wall in holeWalls(of: mesh.id) {
                    let c = wall.cylinder
                    for far in [false, true] {
                        let mouth = far ? c.start + c.direction * c.length : c.start
                        let facing = simd_dot(ray.direction, c.direction) * (far ? -1 : 1)
                        guard facing > 1e-9 else { continue }
                        let t = simd_dot(mouth - ray.origin, c.direction) / simd_dot(ray.direction, c.direction)
                        guard t > 0, t < nearest, t <= limit * (1 + 1e-6) + 1e-6,
                              simd_distance(ray.origin + ray.direction * t, mouth) <= c.radius else { continue }
                        nearest = t
                        found = (wall, far)
                    }
                }
            }
        }
        guard var found else { return nil }
        // A sunk hole has a wide wall for the head and a narrow one for the bolt: the narrow one is the bolt's.
        let c = found.hole.cylinder
        if let narrow = holeWalls(of: found.hole.face.body).filter({ w in
            let d = w.cylinder.start - c.start
            return abs(simd_dot(w.cylinder.direction, c.direction)) > 0.9999 && simd_length(d - simd_dot(d, c.direction) * c.direction) < 0.01
        }).min(by: { $0.cylinder.radius < $1.cylinder.radius }), narrow.cylinder.radius < c.radius - 0.01 {
            found.hole = narrow
        } else if let narrow = holeBeyondRecess(c) {
            found.hole = narrow
        }
        let direction = found.hole.cylinder.direction
        return BoltHole(face: found.hole.face, cylinder: found.hole.cylinder, flipped: ray.map { simd_dot($0.direction, direction) < 0 } ?? false)
    }

    /// The screw's own hole, when the face is the wall of the recess for its head.
    func screwHole(behindRecess face: FaceRef) -> FaceRef? {
        (try? result?.body(face.body)?.faceCylinder(face.face)).flatMap { holeBeyondRecess($0)?.face }
    }

    /// The bolt's own hole where `c` is only the recess for its head, and the part was split between the two: the first narrower hole
    /// straight on from it in any body, when the head of the bolt that suits that one goes into `c`.
    private func holeBeyondRecess(_ c: KCylinder) -> (face: FaceRef, cylinder: KCylinder)? {
        let gap = 0.5, axis = simd_normalize(c.direction)
        let others = workableBodies.filter { !isReference($0.id) }.flatMap { holeWalls(of: $0.id) }.compactMap { w -> (wall: (face: FaceRef, cylinder: KCylinder), lo: Double, hi: Double)? in
            let d = w.cylinder.start - c.start, along = simd_dot(d, axis), turn = simd_dot(simd_normalize(w.cylinder.direction), axis)
            guard abs(turn) > 0.9999, simd_length(d - along * axis) < 0.01 else { return nil }
            let end = along + (turn > 0 ? 1 : -1) * w.cylinder.length
            return (w, min(along, end), max(along, end))
        }
        // The recess may go on through more bodies.
        var lo = 0.0, hi = c.length, grew = true
        while grew {
            grew = false
            for o in others where o.wall.cylinder.radius >= c.radius - 0.01 && o.lo <= hi + gap && o.hi >= lo - gap && (o.lo < lo - 1e-6 || o.hi > hi + 1e-6) {
                lo = min(lo, o.lo); hi = max(hi, o.hi); grew = true
            }
        }
        return others.filter { o in
            // The bottom of the recess may be a cone, as a drill leaves it, or a bevel: up to 45 degrees.
            let step = c.radius - o.wall.cylinder.radius, gap = gap + step
            guard step > 0.01, o.lo <= hi + gap, o.hi >= lo - gap,
                  let head = boltSize(for: BoltHole(face: o.wall.face, cylinder: o.wall.cylinder, flipped: false)).size?.heads[.socket] else { return false }
            return 2 * c.radius >= head.width + 0.2
        }.max { $0.wall.cylinder.radius < $1.wall.cylinder.radius }?.wall
    }

    private static func distance(_ p: SIMD3<Double>, fromAxisOf c: KCylinder) -> Double {
        let d = p - c.start
        return simd_length(d - simd_dot(d, c.direction) * c.direction)
    }

    /// The round walls of a body's holes. A rounded inside corner is part of a cylinder too, but goes only part of the way round.
    private func holeWalls(of body: FeatureID) -> [(face: FaceRef, cylinder: KCylinder)] {
        if let known = boltHoleWalls[body] { return known }
        guard let shape = result?.body(body) else { return [] }
        let walls = shape.faceNames.compactMap { name -> (face: FaceRef, cylinder: KCylinder)? in
            guard let c = try? shape.faceCylinder(name), c.isHole,
                  let area = try? shape.measure(.face(name)).size, area > 0.6 * 2 * .pi * c.radius * c.length else { return nil }
            return (FaceRef(body: body, face: name), c)
        }
        boltHoleWalls[body] = walls
        return walls
    }

    /// A click while Add Bolt waits. False: nothing to put a bolt in there, and the tool goes on waiting.
    func placeBolt(_ pick: PickID?) -> Bool {
        let ray = clickRay
        if let hole = boltHole(pick, ray: ray) {
            clickRay = nil; clickRayNext = nil
            if let there = boltAlready(in: hole) {
                alert = AlertInfo(title: "There is a bolt in this hole already", message: "It is \(bodyName(there)). Click it in the browser to change or delete it.")
                return false
            }
            let (made, best) = boltSize(for: hole)
            guard let size = best else {
                alert = AlertInfo(title: "No bolt fits this hole",
                                  message: "It is \(formatDimension(2 * hole.cylinder.radius, kind: .length)) across. The bolts here go from M2 to M8. Click a flat face to add a bolt with a hole of its own.")
                return false
            }
            var bolt = BoltFeature(face: hole.face, inHole: true, flipped: hole.flipped, size: size.name)
            bolt.useTestedSizes(fit: fitClearance(of: hole.face.body))
            // With a lid lying over the hole, the bolt goes through that too: its head could not be under it.
            if let result, !Regenerator.boltCovers(bolt, result, skipping: document.referenceBodies).isEmpty { bolt.throughCover = true }
            // A hole made for a flat head gets one.
            else if made?.kind == .countersink, size.heads[.flat] != nil { bolt.head = .flat }
            add(Feature(name: document.nextName("Bolt"), .bolt(bolt)))
            return true
        }
        guard let pick, let ref = faceRef(pick), pick.isFace else { return false }
        guard !isReference(ref.body) else {
            alert = AlertInfo(title: "A bolt can't go in there", message: "\(bodyName(ref.body)) is there for reference only. Click a hole or a flat face of your part.")
            return false
        }
        if let ray, let bolt = boltThroughLid(ref, ray) {
            clickRay = nil; clickRayNext = nil
            add(Feature(name: document.nextName("Bolt"), .bolt(bolt)))
            return true
        }
        return place(.bolt, on: pick)
    }

    /// The bolt that is in the hole with its head at the end that was clicked. One from the other end is no reason against: a long hole
    /// may take a bolt from each.
    private func boltAlready(in hole: BoltHole) -> FeatureID? {
        guard let result, hasBolts else { return nil }
        let c = hole.cylinder, axis = simd_normalize(c.direction)
        // `flipped`: looked into against the hole's direction, so the head is at the end that points that way.
        let headWay = hole.flipped ? axis : -axis
        return result.bodies.first { b in
            guard !b.id.contains("~nut~"), !b.id.contains("~washer~"), document.isBoltPart(b.id), let way = fastenerWays[b.id], simd_dot(way, headWay) > 0.999,
                  let box = b.body.bounds else { return false }
            let d = (box.min + box.max) / 2 - c.start, along = simd_dot(d, axis), half = simd_dot((box.max - box.min) / 2, simd_abs(axis))
            return simd_length(d - along * axis) < 0.05 && along + half > 0.5 && along - half < c.length - 0.5
        }?.id
    }

    /// The bolt that suits a hole, by what made it and how wide it is.
    private func boltSize(for hole: BoltHole) -> (made: HoleFeature?, size: BoltSize?) {
        let maker = featureMaking(face: hole.face.face).flatMap { id in document.features.first { $0.id == id } }
        let made: HoleFeature? = if case .hole(let h)? = maker?.kind { h } else { nil }
        let post: ScrewPostFeature? = if case .screwPost(let p)? = maker?.kind { p } else { nil }
        return (made, BoltSize.best(forHole: 2 * hole.cylinder.radius, screw: made?.screw ?? post?.screw))
    }

    /// A click on a lid over a screw post, which can't be seen through it: the bolt goes into the post's own hole, right in the middle, and
    /// follows it when it moves. Within a post's width counts, as a hole there would break into the post's.
    private func boltThroughLid(_ lid: FaceRef, _ ray: (origin: SIMD3<Double>, direction: SIMD3<Double>)) -> BoltFeature? {
        guard let result, let body = result.body(lid.body), let frame = try? body.faceFrame(lid.face),
              let point = body.faceHit(lid.face, origin: ray.origin, direction: ray.direction) else { return nil }
        let n = simd_normalize(frame.normal)
        var best: (bolt: BoltFeature, away: Double)?
        for other in workableBodies where other.id != lid.body && !isReference(other.id) {
            for wall in holeWalls(of: other.id) {
                let c = wall.cylinder, d = c.start - point, away = simd_length(d - simd_dot(d, n) * n)
                guard simd_dot(d, n) < 0.05, abs(simd_dot(simd_normalize(c.direction), n)) > 0.9999, away < best?.away ?? .infinity else { continue }
                let hole = BoltHole(face: wall.face, cylinder: c, flipped: simd_dot(c.direction, n) > 0)
                // Only one made to hold a bolt: with its thread cut in the plastic, or an insert.
                guard let size = boltSize(for: hole).size, away <= 1.5 * size.diameter else { continue }
                let wide = 2 * c.radius, insert = size.insert.map { abs($0.diameter - wide) < 0.25 } ?? false
                guard wide < size.diameter - 0.05 || insert else { continue }
                var bolt = BoltFeature(face: wall.face, inHole: true, flipped: hole.flipped, size: size.name)
                bolt.throughCover = true
                bolt.useTestedSizes(fit: fitClearance(of: other.id))
                guard Regenerator.boltCovers(bolt, result, skipping: document.referenceBodies).contains(lid.body) else { continue }
                best = (bolt, away)
            }
        }
        return best?.bolt
    }

    /// The bolt for a flat face: M3, going through, or cutting into the plastic where the part is thicker than the longest one.
    func faceBolt(_ face: FaceRef, u: String, v: String) -> BoltFeature {
        var bolt = BoltFeature(face: face, u: u, v: v)
        bolt.useTestedSizes(fit: fitClearance(of: face.body))
        if let result, !Regenerator.boltGoesThrough(bolt, result, skipping: document.referenceBodies) { bolt.hold = .plastic }
        return bolt
    }

    /// Whether anything in the part is a bolt.
    var hasBolts: Bool { !(result?.bolts.isEmpty ?? true) }
}

/// The sizes the fit tests found are written into a bolt when it is added or given another size. What is in it then stays, whatever a later
/// test finds.
extension BoltFeature {
    /// The gap round a nut that slips in: the Bolt Fit Test's for that size, else `fit`, the one that slides in the filament of its body.
    private static func nutGap(_ size: String, _ fit: Double) -> String {
        BoltSize.expression(Preferences.boltTestResults[size]?.slipGap ?? fit)
    }

    mutating func useTestedSizes(fit: Double = Preferences.fitClearanceValue) {
        tuned = Preferences.boltTestResults[size]?.tuning
        slipGap = Self.nutGap(size, fit)
    }

    mutating func useStandardSizes(fit: Double = Preferences.fitClearanceValue) {
        tuned = nil
        slipGap = BoltSize.expression(fit)
    }

    /// Another size, with what was found for that one. A gap the user typed in stays.
    mutating func changeSize(_ new: BoltSize, fit: Double = Preferences.fitClearanceValue) {
        let usual = slipGap == Self.nutGap(size, fit)
        setSize(new)
        tuned = Preferences.boltTestResults[size]?.tuning
        if usual { slipGap = Self.nutGap(size, fit) }
    }

    /// Whether it drills a hole: a bolt in a hole that is there already does so only in the lid over it.
    var drills: Bool { !inHole || throughCover == true }

    /// Whether it cuts anything whose size the test finds.
    var usesFitSizes: Bool { drills || nut == .hexPocket || nut == .squareSlot }

    /// The tested sizes it was made with, those that matter for it as it is: "hole 3.6 mm".
    var tunedWords: String? {
        guard let tuned, let size = boltSize else { return nil }
        var words: [String] = []
        func add(_ what: String, _ v: Double?) { if let v { words.append("\(what) \(BoltSize.expression(v))") } }
        if drills { add("hole", tuned.clearance) }
        if !inHole {
            if nut == nil, hold == .plastic { add("hole it cuts into", tuned.pilot) }
            if nut == nil, hold == .insert { add("hole for the insert", tuned.insert) }
        }
        if nut == .hexPocket || nut == .squareSlot, fit == .press { add("nut pocket", tuned.pressGap.map { size.nutWidth + 2 * $0 }) }
        return words.isEmpty ? nil : words.joined(separator: ", ")
    }
}

/// Which sizes a bolt's hole and nut pocket have, when there is more than the standard ones to choose from.
struct BoltSizesSection: View {
    let bolt: BoltFeature
    /// The gap that slides in the filament of its body.
    let fit: Double
    let edit: FeatureEdit<BoltFeature>
    // Read here so it draws again when the test's panel changes it.
    @AppStorage(Preferences.boltTests) private var tests = BoltTestResults()

    var body: some View {
        let found = tests[bolt.size]
        if bolt.usesFitSizes, bolt.tuned != nil || found?.tuning != nil {
            Section("Hole Sizes") {
                Text(bolt.tuned == nil ? "Standard sizes." : bolt.tunedWords.map { "From your Bolt Fit Test: \($0)." } ?? "From your Bolt Fit Test.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                if let found, found.tuning != bolt.tuned {
                    Button(bolt.tuned == nil ? "Use My Test's Sizes" : "Use My Latest Test") { edit.update("Use Tested Hole Sizes") { $0.useTestedSizes(fit: fit) } }
                }
                if bolt.tuned != nil {
                    Button("Use Standard Sizes") { edit.update("Use Standard Hole Sizes") { $0.useStandardSizes(fit: fit) } }
                }
            }
        }
    }
}

struct BoltInspector: View {
    let model: DocumentModel
    let id: FeatureID
    let bolt: BoltFeature

    private var edit: FeatureEdit<BoltFeature> {
        FeatureEdit(model: model, id: id, get: { if case .bolt(let b) = $0 { b } else { nil } }, wrap: { .bolt($0) })
    }

    private var size: BoltSize? { BoltSize.named(bolt.size) }

    private func binding<T>(_ path: WritableKeyPath<BoltFeature, T>, _ action: String) -> Binding<T> {
        Binding(get: { bolt[keyPath: path] }, set: { v in edit.update(action) { $0[keyPath: path] = v } })
    }

    var body: some View {
        Section("Bolt") {
            Picker("Size", selection: Binding(get: { bolt.size }, set: { name in
                guard let new = BoltSize.named(name) else { return }
                let fit = model.fitClearance(of: bolt.face.body)
                edit.update("Change Bolt Size") { $0.changeSize(new, fit: fit) }
            })) {
                ForEach(BoltSize.all) { Text($0.name).tag($0.name) }
            }
            Picker("Head", selection: binding(\.head, "Change Bolt Head")) {
                ForEach(BoltHead.allCases.filter { size?.heads[$0] != nil || $0 == bolt.head }, id: \.self) { Text($0.title).tag($0) }
            }
            .help(bolt.head.summary + (size?.heads[.flat] == nil ? ". Button and flat heads start at M3" : ""))
            if bolt.drills {
                Toggle("Sink the head in", isOn: bolt.head == .flat ? .constant(true) : binding(\.sunk, "Sink Bolt Head"))
                    .disabled(bolt.head == .flat)
                    .help(bolt.head == .flat ? "A flat head always sinks level with the surface" : "Cut a round recess, so the head is below the surface")
            }
            LengthPicker(model: model, id: id, bolt: bolt, edit: edit)
            if bolt.head != .flat || bolt.nut == .surface {
                Toggle("Washer", isOn: binding(\.washer, bolt.washer ? "Remove Washer" : "Add Washer"))
                    .help("Under the head, and under a nut that sits on the surface. A flat head has none")
            }
            Picker("Holds the parts", selection: Binding(get: { bolt.turns == true }, set: { on in
                edit.update(on ? "Let Parts Turn on Bolt" : "Tighten Bolt") { $0.turns = on ? true : nil }
            })) {
                Text("Tight").tag(false)
                Text("Turns").tag(true)
            }
            .help("Tight: the bolt clamps the parts together. Turns: the parts can turn on it, as on a hinge. Strength tests go by this")
            if !bolt.drills {
                Button("Turn Around") { edit.update("Turn Bolt Around") { $0.flipped.toggle() } }
                    .help("Put the head at the other end of the hole")
            }
        }
        Section("Nut") {
            Toggle("Nut", isOn: Binding(get: { bolt.nut != nil }, set: { on in
                edit.update(on ? "Add Nut" : "Remove Nut") { $0.nut = on ? .surface : nil }
            }))
            if let place = bolt.nut {
                Picker("Nut goes", selection: Binding(get: { place }, set: { p in edit.update("Move Nut") { $0.nut = p } })) {
                    ForEach(NutPlace.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if place != .surface {
                    Picker("Fit", selection: binding(\.fit, "Change Nut Fit")) {
                        ForEach(PocketFit.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .help("Press fit: tight, the nut stays in by itself. Slip fit: it drops in")
                    if bolt.fit == .slip {
                        edit.row("Gap each side", bolt.slipGap, "Edit Nut Gap") { $0.slipGap = $1 }
                    }
                }
                if place == .squareSlot {
                    Picker("Slot opens", selection: binding(\.slotSide, "Turn Nut Slot")) {
                        Text("Nearest side").tag(Int?.none)
                        ForEach(0..<4, id: \.self) { Text("Side \($0 + 1)").tag(Int?.some($0)) }
                    }
                }
            } else if !bolt.inHole {
                Picker("Hole", selection: binding(\.hold, "Change Bolt Hole")) {
                    ForEach(BoltHold.allCases.filter { $0 != .insert || size?.insert != nil || bolt.hold == .insert }, id: \.self) { Text($0.title).tag($0) }
                }
                .help("What holds the bolt when there is no nut")
            }
        }
        BoltSizesSection(bolt: bolt, fit: model.fitClearance(of: bolt.face.body), edit: edit)
        BoltFitSection(model: model, id: id)
        if bolt.inHole {
            Section {
                Text("The hole in \(model.bodyName(bolt.face.body)) stays as it is." + (bolt.drills ? " The bolt goes through what lies over it, and follows the hole when that moves." : ""))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Section("Position on \(model.bodyName(bolt.face.body))") {
                PositionRows(edit, on: model.placeFrame(id, on: bolt.face), "Move Bolt", u: bolt.u, v: bolt.v) { $0.u = $1 } setV: { $0.v = $1 }
            }
        }
        Section {
            Text("Bolts, nuts and washers are bought: they show here and in renders, and are never printed, exported for printing or counted in the filament.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The length: automatic, a standard one, or one of the user's own.
    private struct LengthPicker: View {
        let model: DocumentModel
        let id: FeatureID
        let bolt: BoltFeature
        let edit: FeatureEdit<BoltFeature>

        private enum Choice: Hashable { case automatic, standard(String), own }

        var body: some View {
            let standard = (BoltSize.named(bolt.size)?.lengths ?? []).map(BoltSize.expression)
            let made = model.result?.bolts[id]?.length
            let choice: Choice = bolt.length.map { standard.contains($0) ? .standard($0) : .own } ?? .automatic
            Picker("Length", selection: Binding(get: { choice }, set: { c in
                edit.update("Change Bolt Length") { b in
                    switch c {
                    case .automatic: b.length = nil
                    case .standard(let l): b.length = l
                    case .own: b.length = formatDimension((made ?? 10) + 1, kind: .length)
                    }
                }
            })) {
                Text(made.map { bolt.length == nil ? "Automatic (\(BoltSize.expression($0)))" : "Automatic" } ?? "Automatic").tag(Choice.automatic)
                ForEach(standard, id: \.self) { Text($0).tag(Choice.standard($0)) }
                Text("Other…").tag(Choice.own)
            }
            .help("As it is sold: measured under the head, or over all for a flat head")
            if choice == .own, let length = bolt.length {
                edit.row("Own length", length, "Edit Bolt Length") { $0.length = $1 }
            }
        }
    }
}
