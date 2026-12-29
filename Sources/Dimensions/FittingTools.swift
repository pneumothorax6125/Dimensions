// Snap Lid, Hinge and Screw Post: one click puts a lid on the box there is, a hinge between two parts, or a post to screw into. Their sizes
// go into the design as parameters with a name and a note, starting from the user's own fit clearance and tested screw holes.
// Each is tried on the part first: where it can't be made the app says why, and the design stays as it was.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import SwiftUI
import simd

extension DocumentModel {
    /// Adds a lid, hinge or post with its parameters in one step, if it can be made. Otherwise says why, and changes nothing.
    func addFitting(_ feature: Feature, _ parameters: [Parameter], refusal title: String) -> Bool {
        guard let result else { return false }
        var candidate = document
        candidate.parameters += parameters
        if let reason = Regenerator.refusal(of: feature, in: candidate, on: result) {
            alert = AlertInfo(title: title, message: Self.sentence(reason))
            return false
        }
        add(feature) { $0.parameters += parameters }
        return true
    }

    /// The kernel's reason as a sentence.
    private static func sentence(_ reason: String) -> String {
        let text = FeatureErrorWords.plain(reason, canPickAgain: false)
        return text.hasSuffix(".") ? text : text + "."
    }

    /// The body of a pick, when it is one to work on; says so when it is there for reference only.
    private func ownBody(of pick: PickID, for what: String) -> BodyResult? {
        guard pick.isWholeBody || pick.isFace, let id = meshes[safe: pick.body]?.id, let body = bodies.first(where: { $0.id == id }) else { return nil }
        guard !isReference(id) else {
            alert = AlertInfo(title: "\(what) can't go there", message: "\(body.name) is there for reference only. Click your own part.")
            return nil
        }
        return body
    }

    /// The user's own parts that are shown.
    private var shownParts: [BodyResult] { ownBodies.filter { !isHidden($0.id) } }

    // MARK: Snap Lid

    /// Pressing Snap Lid: on what is selected, or on the part when there is only one. False: the tool waits for a click.
    func snapLidAtOnce() -> Bool {
        if selection.count == 1, let pick = selection.first { return placeSnapLid(pick) }
        guard selection.isEmpty, shownParts.count == 1, ownBodies.count == 1 else { return false }
        _ = addSnapLid(on: shownParts[0], rim: nil)
        return true  // when it can't be made there is nothing else to click, so the tool doesn't wait
    }

    /// A click on a box: on its rim, or anywhere on it. False when no lid can go there, and why is said.
    func placeSnapLid(_ pick: PickID) -> Bool {
        guard let body = ownBody(of: pick, for: "A lid") else { return false }
        return addSnapLid(on: body, rim: pick.isWholeBody ? nil : faceRef(pick)?.face)
    }

    private func addSnapLid(on body: BodyResult, rim clicked: String?) -> Bool {
        guard let rim = clicked.flatMap({ body.body.faceOpening($0) > 0 ? $0 : nil }) ?? Regenerator.rim(of: body.body) else {
            alert = AlertInfo(title: "\(body.name) has no opening for a lid",
                              message: "A lid goes on a box that is hollow and open on one side, with a flat rim. Use Shell first to hollow it out, and leave the top open.")
            return false
        }
        let names = document.freeParameterNames(["LidClearance", "LidThickness", "LidRimDepth", "LidRimWall", "LidSnap"])
        let parameters = [
            Parameter(names[0], BoltSize.expression(fitClearance(of: body.id)),
                      comment: "The gap on each side between the lid and the inside of the box. More makes the lid looser"),
            Parameter(names[1], "3 mm", comment: "How thick the top of the lid is"),
            Parameter(names[2], "6 mm", comment: "How far the lid reaches down into the box"),
            Parameter(names[3], "1.6 mm", comment: "How thick the part of the lid is that goes into the box. Thinner bends more easily"),
            Parameter(names[4], "0.3 mm", comment: "How far the lid's ridge clicks into the wall of the box. More holds tighter; 0 is a lid that only slides in"),
        ]
        let lid = SnapLidFeature(rim: FaceRef(body: body.id, face: rim), clearance: names[0], thickness: names[1], depth: names[2], wall: names[3], snap: names[4])
        return addFitting(Feature(name: document.nextName("Snap Lid"), .snapLid(lid)), parameters, refusal: "\(body.name) can't take a snap lid")
    }

    // MARK: Hinge

    /// Pressing Hinge: at the selected side, or between the parts when there are just two. False: the tool waits for a click.
    func hingeAtOnce() -> Bool {
        if selection.count == 1, let pick = selection.first { return placeHinge(pick) }
        guard selection.isEmpty, shownParts.count == 2, ownBodies.count == 2, let face = shownParts[0].body.faceNames.first else { return false }
        _ = addHinge(on: FaceRef(body: shownParts[0].id, face: face), at: nil)
        return true
    }

    /// A click on a part that stands next to another: the hinge goes between them, where along them the click was. False when none can go
    /// there, and why is said.
    func placeHinge(_ pick: PickID) -> Bool {
        let ray = clickRay, next = clickRayNext
        guard let body = ownBody(of: pick, for: "A hinge"), let clicked = pick.isWholeBody ? body.body.faceNames.first.map({ FaceRef(body: body.id, face: $0) }) : faceRef(pick) else { return false }
        let point = ray.flatMap { body.body.faceHit(clicked.face, origin: $0.origin, direction: $0.direction) }
        // How much 10 points on the screen are, there.
        let beside = next.flatMap { body.body.faceHit(clicked.face, origin: $0.origin, direction: $0.direction) }
        let near = point.flatMap { p in beside.map { 10 * simd_distance(p, $0) } } ?? 0
        return addHinge(on: clicked, at: point.map { ($0, near) })
    }

    private func addHinge(on clicked: FaceRef, at click: (point: SIMD3<Double>, near: Double)?) -> Bool {
        clickRay = nil; clickRayNext = nil
        guard let result else { return false }
        let bought = Set(bodies.map(\.id).filter { isReference($0) || isHidden($0) })
        guard let spot = Regenerator.hingeSpot(on: clicked, in: result, leaving: bought) else {
            alert = AlertInfo(title: "There is no other part next to \(bodyName(clicked.body))",
                              message: "A hinge goes between two parts that stand side by side, with their straight sides facing each other about 9 mm apart. Put them like that with Move, then click one of them.")
            return false
        }
        let fit = max(fitClearance(of: spot.face.body), fitClearance(of: spot.other.body)), gap = HingeFeature.gap(fit: fit)
        // The usual size, or as much smaller as the room there is asks for and still works.
        func down(_ v: Double) -> Double { ((v + 1e-6) * 10).rounded(.down) / 10 }
        let across = spot.apart - 2 * gap, long = (spot.length - 2 * gap) / 3
        let diameter = across >= 6 ? min(8, down(across)) : 8, knuckle = long >= 5 ? min(10, down(long)) : 10
        // Where it was clicked, as far as the parts go; near the middle, in the middle.
        let room = max(0, (spot.length - 3 * knuckle - 2 * gap) / 2)
        var position = 0.0
        if let click, let p = Regenerator.hingePosition(of: click.point, at: spot, in: result), abs(p) > click.near { position = min(max(p, -room), room) }
        let names = document.freeParameterNames(["HingeClearance", "HingeThickness", "HingePinThickness", "HingeKnuckleLength"])
        let parameters = [
            Parameter(names[0], BoltSize.expression(gap), comment: "The gap inside the hinge, so it comes off the printer already moving. More if it prints stuck, less if it wobbles"),
            Parameter(names[1], BoltSize.expression(diameter), comment: "How thick the round part of the hinge is"),
            Parameter(names[2], "3 mm", comment: "How thick the pin inside the hinge is"),
            Parameter(names[3], BoltSize.expression(knuckle), comment: "How long each of the hinge's three round pieces is"),
        ]
        let hinge = HingeFeature(face: spot.face, other: spot.other, position: formatDimension(position, kind: .length), diameter: names[1], pin: names[2],
                                 knuckle: names[3], gap: names[0])
        return addFitting(Feature(name: document.nextName("Hinge"), .hinge(hinge)), parameters, refusal: "A hinge doesn't fit here")
    }

    // MARK: Screw Post

    /// A post at a point of a flat face, for an M3 screw. In a box it goes up to just under the rim. The next post on the part has the same
    /// parameters as the last, so they stay alike.
    func placeScrewPost(on face: FaceRef, at uv: SIMD2<Double>) -> Bool {
        guard let result else { return false }
        guard !isReference(face.body) else {
            alert = AlertInfo(title: "A post can't go there", message: "\(bodyName(face.body)) is there for reference only. Click your own part.")
            return false
        }
        let u = formatDimension(uv.x, kind: .length), v = formatDimension(uv.y, kind: .length)
        let rim = Regenerator.rimHeight(over: face, u: uv.x, v: uv.y, in: result), inBox = rim.map { $0 >= 5 } ?? false
        let known = Set(document.parameters.map(\.name))
        let last = document.features.reversed().lazy.compactMap { f -> ScrewPostFeature? in if case .screwPost(let p) = f.kind { p } else { nil } }.first { p in
            p.face.body == face.body && (p.height == nil) == inBox && [p.diameter, p.hole, p.depth, p.height ?? p.below].allSatisfy(known.contains)
        }
        var post: ScrewPostFeature, parameters: [Parameter] = []
        if let last {
            post = last
            post.face = face; post.u = u; post.v = v; post.fromPart = nil
        } else {
            let size = BoltSize.named("M3")!, sizes = ScrewPostFeature.sizes(for: size)
            let names = document.freeParameterNames(["PostThickness", inBox ? "PostBelowRim" : "PostHeight", "PostScrewHole", "PostHoleDepth"])
            parameters = [
                Parameter(names[0], BoltSize.expression(sizes.diameter), comment: "How thick the screw posts are"),
                inBox ? Parameter(names[1], "0.5 mm", comment: "How far below the rim of the box the screw posts stop, so a lid lies on the rim and not on them")
                    : Parameter(names[1], "10 mm", comment: "How high the screw posts are"),
                Parameter(names[2], BoltSize.expression(Self.postHole(size)), comment: Self.postHoleNote(size)),
                Parameter(names[3], BoltSize.expression(sizes.depth), comment: "How deep the hole in the screw posts goes. It always stops above the floor"),
            ]
            post = ScrewPostFeature(face: face, u: u, v: v, screw: size.name, diameter: names[0], hole: names[2], depth: names[3])
            if inBox { post.height = nil; post.below = names[1] } else { post.height = names[1] }
        }
        return addFitting(Feature(name: document.nextName("Screw Post"), .screwPost(post)), parameters, refusal: "A post can't go there")
    }

    /// The hole this screw cuts its thread in: the Bolt Fit Test's, else the usual one.
    static func postHole(_ size: BoltSize) -> Double { size.tuned(Preferences.boltTestResults[size.name]?.tuning).pilot }
    static func postHoleNote(_ size: BoltSize) -> String { "The hole in the screw posts that an \(size.name) screw cuts its thread into" }

    /// Another screw for a post: its width and hole change to suit. Posts that share their parameters change together.
    func setPostScrew(_ id: FeatureID, _ size: BoltSize) {
        guard case .screwPost(let post)? = document.features.first(where: { $0.id == id })?.kind, post.screw != size.name else { return }
        let sizes = ScrewPostFeature.sizes(for: size), hole = Self.postHole(size), note = Self.postHoleNote(size)
        mutate("Change Screw") { doc in
            for i in doc.features.indices {
                guard case .screwPost(var p) = doc.features[i].kind, doc.features[i].id == id || p.hole == post.hole && doc.parameters.contains(where: { $0.name == p.hole }) else { continue }
                p.screw = size.name
                func set(_ path: WritableKeyPath<ScrewPostFeature, String>, _ v: Double, note: String? = nil) {
                    if let k = doc.parameters.firstIndex(where: { $0.name == p[keyPath: path] }) {
                        doc.parameters[k].expression = BoltSize.expression(v)
                        if let note { doc.parameters[k].comment = note }
                    } else {
                        p[keyPath: path] = BoltSize.expression(v)
                    }
                }
                set(\.diameter, sizes.diameter); set(\.hole, hole, note: note); set(\.depth, sizes.depth)
                doc.features[i].kind = .screwPost(p)
            }
        }
    }

    /// Makes a post reach up to the rim of its box, or gives it a height of its own: the one it has.
    func setPostUpToRim(_ upToRim: Bool, of id: FeatureID) {
        updateFeature(id, "Change Post Height") { f in
            guard case .screwPost(var p) = f.kind, (p.height == nil) != upToRim else { return }
            p.height = upToRim ? nil : formatDimension(self.postRimHeight(id).map { $0 - ((try? self.parameterValues.value(of: p.below, kind: .length)) ?? 0) } ?? 10, kind: .length)
            f.kind = .screwPost(p)
        }
    }

    /// How far above a post's foot the rim of its box is; nil when it doesn't stand in one.
    func postRimHeight(_ id: FeatureID) -> Double? {
        guard var r = result, case .screwPost(let p)? = document.features.first(where: { $0.id == id })?.kind,
              let i = r.bodies.firstIndex(where: { $0.id == p.face.body }) else { return nil }
        if let before = r.featureInputs[id]?[p.face.body] { r.bodies[i].body = before }
        guard let at = try? Regenerator.place(of: p, on: r.bodies[i].body, parameterValues) else { return nil }
        return Regenerator.rimHeight(over: p.face, u: at.x, v: at.y, in: r)
    }
}

// MARK: - Inspectors

/// Small print at the end of an inspector.
struct FittingNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Section { Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    }
}

struct SnapLidInspector: View {
    let model: DocumentModel
    let id: FeatureID
    let lid: SnapLidFeature

    private var edit: FeatureEdit<SnapLidFeature> {
        FeatureEdit(model: model, id: id, get: { if case .snapLid(let f) = $0 { f } else { nil } }, wrap: { .snapLid($0) })
    }

    var body: some View {
        Section("Snap Lid on \(model.bodyName(lid.rim.body))") {
            edit.row("Gap each side", lid.clearance, "Edit Lid Gap") { $0.clearance = $1 }
            edit.row("Thickness", lid.thickness, "Edit Lid Thickness") { $0.thickness = $1 }
            edit.row("Reaches in", lid.depth, "Edit Lid Depth") { $0.depth = $1 }
            edit.row("Inner wall", lid.wall, "Edit Lid Wall") { $0.wall = $1 }
            edit.row("Click", lid.snap, "Edit Lid Click") { $0.snap = $1 }
                .help("How far the ridge on the lid goes into the wall of the box. 0: the lid only slides in")
        }
        FittingNote("The lid follows its box: change the box, and the lid changes with it. It is drawn closed, and prints separately, upside down.")
    }
}

struct HingeInspector: View {
    let model: DocumentModel
    let id: FeatureID
    let hinge: HingeFeature

    private var edit: FeatureEdit<HingeFeature> {
        FeatureEdit(model: model, id: id, get: { if case .hinge(let f) = $0 { f } else { nil } }, wrap: { .hinge($0) })
    }

    var body: some View {
        Section("Hinge") {
            edit.row("Gap inside", hinge.gap, "Edit Hinge Gap") { $0.gap = $1 }
            edit.row("Thickness", hinge.diameter, "Edit Hinge Thickness") { $0.diameter = $1 }
            edit.row("Pin thickness", hinge.pin, "Edit Hinge Pin") { $0.pin = $1 }
            edit.row("Length of a piece", hinge.knuckle, "Edit Hinge Length") { $0.knuckle = $1 }
            edit.row("From the middle", hinge.position, "Move Hinge") { $0.position = $1 }
                .help("Where along the two parts the hinge is")
            Button("Put the Pin on the Other Part") { edit.update("Turn Hinge Around") { h in swap(&h.face, &h.other) } }
        }
        FittingNote("\(model.bodyName(hinge.face.body)) and \(model.bodyName(hinge.other.body)) print together, as they stand here, already joined. They fold shut top against top.")
    }
}

struct ScrewPostInspector: View {
    let model: DocumentModel
    let id: FeatureID
    let post: ScrewPostFeature

    private var edit: FeatureEdit<ScrewPostFeature> {
        FeatureEdit(model: model, id: id, get: { if case .screwPost(let f) = $0 { f } else { nil } }, wrap: { .screwPost($0) })
    }

    var body: some View {
        Section("Screw Post") {
            Picker("Screw", selection: Binding(get: { post.screw }, set: { name in
                if let size = BoltSize.named(name) { model.setPostScrew(id, size) }
            })) {
                ForEach(BoltSize.all) { Text($0.name).tag($0.name) }
            }
            .help("The post and its hole change to suit. Posts with the same parameters change together")
            edit.row("Thickness", post.diameter, "Edit Post Thickness") { $0.diameter = $1 }
            if post.height == nil || model.postRimHeight(id) != nil {
                Picker("Height", selection: Binding(get: { post.height == nil }, set: { model.setPostUpToRim($0, of: id) })) {
                    Text("Up to the rim").tag(true)
                    Text("Its own").tag(false)
                }
            }
            if let height = post.height {
                edit.row("Post height", height, "Edit Post Height") { $0.height = $1 }
            } else {
                edit.row("Stops below the rim", post.below, "Edit Post Height") { $0.below = $1 }
            }
            edit.row("Screw hole", post.hole, "Edit Screw Hole") { $0.hole = $1 }
            edit.row("Hole depth", post.depth, "Edit Hole Depth") { $0.depth = $1 }
        }
        Section("Position on \(model.bodyName(post.face.body))") {
            PositionRows(edit, on: model.placeFrame(id, on: post.face), "Move Post", u: post.u, v: post.v) { $0.u = $1 } setV: { $0.v = $1 }
        }
        FittingNote("The screw cuts its own thread in the hole. Add Bolt puts the screw in: click the hole.")
    }
}
