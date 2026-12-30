// The app's ready-made parts of a design, for an assistant: a snap lid, a hinge, a screw post, a bolt, a print shape or mount, and a coil.
// Each makes the same step its button makes. A size that is not sent gets the one the button would give it, as a named parameter with a
// note, so the user can change it afterwards.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import simd

/// Where on a flat face something goes: a point of the part, a place in the face's own frame, or neither for the middle of the face.
struct AIPlace: Sendable {
    /// Three coordinates, each a number (mm) or an expression.
    var at: [String]?
    var u: String?
    var v: String?

    /// A place as the document stores it.
    struct Spot {
        var u: String, v: String
        /// Measured from the part's zero point: a point written with parameters goes on following them when the face grows or moves.
        var fromPart: Bool?
        /// Where it is now, in the face's own frame.
        var now: SIMD2<Double>

        func put(on feature: inout some PlacedOnFace) { feature.u = u; feature.v = v; feature.fromPart = fromPart }
    }

    func resolve(on frame: Frame, middle: SIMD3<Double>?, values: ParameterValues) throws -> Spot {
        func spot(_ p: SIMD3<Double>) -> Spot {
            let now = SIMD2(simd_dot(p - frame.origin, frame.xAxis), simd_dot(p - frame.origin, frame.yAxis))
            return Spot(u: AIValues.number(now.x) + " mm", v: AIValues.number(now.y) + " mm", now: now)
        }
        if let at {
            guard at.count == 3 else {
                throw AIError(.invalidArguments, "at must be a point [x, y, z] in mm.", reason: "For example [10, 5, 20], or [\"width / 2\", 5, 20]. It is projected onto the face.")
            }
            guard u == nil, v == nil else { throw AIError(.invalidArguments, "Send at, or u and v, not both.") }
            let p = SIMD3(try number(at[0], "at[0]", values), try number(at[1], "at[1]", values), try number(at[2], "at[2]", values))
            guard at.contains(where: { (try? Expressions.parse($0))?.references.isEmpty == false }) else { return spot(p) }
            func along(_ axis: SIMD3<Double>) -> String {
                var text = ""
                for (i, part) in at.enumerated() where abs(axis[i]) > 1e-9 {
                    let size = abs(axis[i]), term = abs(size - 1) < 1e-9 ? "(\(part))" : "(\(part)) * \(String(format: "%.12g", size))"
                    text += text.isEmpty ? (axis[i] < 0 ? "-1 * \(term)" : term) : (axis[i] < 0 ? " - " : " + ") + term
                }
                return text
            }
            return Spot(u: along(frame.xAxis), v: along(frame.yAxis), fromPart: true, now: spot(p).now)
        }
        if u == nil, v == nil, let middle { return spot(middle) }
        let now = SIMD2(try number(u ?? "0 mm", "u", values), try number(v ?? "0 mm", "v", values))
        return Spot(u: u ?? "0 mm", v: v ?? "0 mm", now: now)
    }

    private func number(_ text: String, _ field: String, _ values: ParameterValues) throws -> Double {
        try AIValues.evaluate(text, kind: .length, field: field, positive: false, values: values)
    }
}

/// The sizes of a ready-made step: those that were sent, and the usual ones as parameters.
private struct ReadySizes {
    private(set) var made: [Parameter] = []

    /// Each size: what was sent for it, else the name of a parameter made for it with the usual value.
    mutating func fill(_ wanted: [(sent: String?, name: String, usual: Double, note: String)], in doc: CADDocument, _ context: OperationContext) throws -> [String] {
        for w in wanted { if let sent = w.sent { _ = try AIValues.evaluate(sent, kind: .length, field: w.name, positive: false, values: context.values) } }
        let names = doc.freeParameterNames(wanted.map(\.name))
        return zip(wanted, names).map { w, name in
            if let sent = w.sent { return sent }
            made.append(Parameter(name, BoltSize.expression(w.usual), comment: w.note))
            return name
        }
    }

    /// Said with the answer: "Its sizes are the parameters …".
    var words: String { made.isEmpty ? "" : " Sizes you did not send are the parameters " + made.map { "\($0.name) (\($0.expression))" }.joined(separator: ", ") + "." }
}

@MainActor
private func finish(_ kind: Feature.Kind, name: String?, id: String?, usual: String, parameters: [Parameter] = [], in doc: inout CADDocument,
                    saying: (String) -> String) throws -> OperationOutcome {
    let featureID = try AIValues.newFeatureID(id, in: doc)
    let featureName = name?.trimmingCharacters(in: .whitespaces).nonEmpty ?? doc.nextName(usual)
    doc.parameters += parameters
    doc.addFeature(Feature(id: featureID, name: featureName, kind))
    return OperationOutcome(featureID: featureID, message: saying(featureName))
}

private func flatFace(_ text: String, _ context: OperationContext) throws -> (ref: FaceRef, body: KBody, frame: Frame) {
    let (ref, body) = try AIChecks.face(text, field: "face", context)
    guard let frame = try? body.faceFrame(ref.face) else {
        throw AIError(.invalidArguments, "\"\(text)\" is not a flat face.", reason: "get_body shows each face's shape: pick a \"plane\" face.")
    }
    return (ref, body, frame)
}

// MARK: snap lid

struct CreateSnapLidOperation: AIOperation {
    /// The box, or its rim.
    let body: String?
    let rim: String?
    let clearance: String?, thickness: String?, depth: String?, wall: String?, snap: String?
    let name: String?
    let id: String?
    var toolName: String { "create_snap_lid" }
    var label: String { "Create \(name?.nonEmpty ?? "Snap Lid")" }
    var activity: String { "Making a snap lid" }

    func apply(to doc: inout CADDocument, context: OperationContext) throws -> OperationOutcome {
        try CADService.refuseRolledBack(doc)
        let ref: FaceRef
        if let rim {
            let (face, box) = try AIChecks.face(rim, field: "rim", context)
            guard box.faceOpening(face.face) > 0 else {
                throw AIError(.invalidArguments, "\"\(rim)\" has no opening in it.", reason: "The rim is the flat face round the box's opening. Send body instead to have it found.")
            }
            ref = face
        } else {
            guard let body else { throw AIError(.invalidArguments, "body is required.", reason: "The id of the open box, from get_document.") }
            guard let found = Regenerator.rim(of: try AIChecks.body(body, field: "body", context)) else {
                throw AIError(.invalidArguments, "\(body) has no opening for a lid.", reason: "A lid goes on a hollow box that is open on one side, with a flat rim. Hollow it with create_shell first.")
            }
            ref = FaceRef(body: body, face: found)
        }
        var ready = ReadySizes()
        let sizes = try ready.fill([
            (clearance, "LidClearance", doc.fitClearance(of: ref.body), "The gap on each side between the lid and the inside of the box. More makes the lid looser"),
            (thickness, "LidThickness", 3, "How thick the top of the lid is"),
            (depth, "LidRimDepth", 6, "How far the lid reaches down into the box"),
            (wall, "LidRimWall", 1.6, "How thick the part of the lid is that goes into the box. Thinner bends more easily"),
            (snap, "LidSnap", 0.3, "How far the lid's ridge clicks into the wall of the box. More holds tighter; 0 is a lid that only slides in"),
        ], in: doc, context)
        let lid = SnapLidFeature(rim: ref, clearance: sizes[0], thickness: sizes[1], depth: sizes[2], wall: sizes[3], snap: sizes[4])
        return try finish(.snapLid(lid), name: name, id: id, usual: "Snap Lid", parameters: ready.made, in: &doc) {
            "Created \($0): a lid on \(ref.body), closed, as a body of its own; the box got the groove it clicks into.\(ready.words)"
        }
    }
}

// MARK: hinge

struct CreateHingeOperation: AIOperation {
    /// A side of the part that gets the pin, and the side across from it (nil: the nearest).
    let face: String
    let other: String?
    let position: String?
    let clearance: String?, diameter: String?, pin: String?, knuckle: String?
    let name: String?
    let id: String?
    var toolName: String { "create_hinge" }
    var label: String { "Create \(name?.nonEmpty ?? "Hinge")" }
    var activity: String { "Making a hinge" }

    func apply(to doc: inout CADDocument, context: OperationContext) throws -> OperationOutcome {
        try CADService.refuseRolledBack(doc)
        let (clicked, _) = try AIChecks.face(face, field: "face", context)
        let leaving = Set(context.built.bodies.map(\.id).filter { doc.referenceBodies.contains($0) || doc.isBoltPart($0) })
        guard var spot = Regenerator.hingeSpot(on: clicked, in: context.built, leaving: leaving) else {
            throw AIError(.invalidArguments, "There is no other part next to \(clicked.body).",
                          reason: "A hinge goes between two bodies that stand side by side, with straight upright sides facing each other about 9 mm apart. Place them like that first.")
        }
        if let other {
            let (across, _) = try AIChecks.face(other, field: "other_face", context)
            spot.face = clicked; spot.other = across
        }
        let gap = HingeFeature.gap(fit: max(doc.fitClearance(of: spot.face.body), doc.fitClearance(of: spot.other.body)))
        // The usual size, or as much smaller as the room there is asks for and still works.
        func down(_ v: Double) -> Double { ((v + 1e-6) * 10).rounded(.down) / 10 }
        let across = spot.apart - 2 * gap, long = (spot.length - 2 * gap) / 3
        var ready = ReadySizes()
        let sizes = try ready.fill([
            (clearance, "HingeClearance", gap, "The gap inside the hinge, so it comes off the printer already moving. More if it prints stuck, less if it wobbles"),
            (diameter, "HingeThickness", across >= 6 ? min(8, down(across)) : 8, "How thick the round part of the hinge is"),
            (pin, "HingePinThickness", 3, "How thick the pin inside the hinge is"),
            (knuckle, "HingeKnuckleLength", long >= 5 ? min(10, down(long)) : 10, "How long each of the hinge's three round pieces is"),
        ], in: doc, context)
        if let position { _ = try AIValues.evaluate(position, kind: .length, field: "position", positive: false, values: context.values) }
        let hinge = HingeFeature(face: spot.face, other: spot.other, position: position ?? "0 mm", diameter: sizes[1], pin: sizes[2], knuckle: sizes[3], gap: sizes[0])
        return try finish(.hinge(hinge), name: name, id: id, usual: "Hinge", parameters: ready.made, in: &doc) {
            "Created \($0) between \(spot.face.body) (with the pin) and \(spot.other.body). They print together, already joined.\(ready.words)"
        }
    }
}

// MARK: screw post

struct CreateScrewPostOperation: AIOperation {
    let face: String
    let place: AIPlace
    let screw: String
    let diameter: String?, height: String?, below: String?, hole: String?, depth: String?
    let name: String?
    let id: String?
    var toolName: String { "create_screw_post" }
    var label: String { "Create \(name?.nonEmpty ?? "Screw Post")" }
    var activity: String { "Making a screw post" }

    func apply(to doc: inout CADDocument, context: OperationContext) throws -> OperationOutcome {
        try CADService.refuseRolledBack(doc)
        let (ref, body, frame) = try flatFace(face, context)
        guard let size = BoltSize.named(screw) else { throw JointWords.noSuchBolt(screw) }
        guard height == nil || below == nil else { throw AIError(.invalidArguments, "Send height or below_rim, not both.", reason: "below_rim makes the post reach up to that far under the rim of the box it stands in.") }
        let spot = try place.resolve(on: frame, middle: try? body.faceOutlineCenter(ref.face), values: context.values)
        let inBox = below != nil || (height == nil && (Regenerator.rimHeight(over: ref, u: spot.now.x, v: spot.now.y, in: context.built) ?? 0) >= 5)
        let usual = ScrewPostFeature.sizes(for: size)
        var ready = ReadySizes()
        let sizes = try ready.fill([
            (diameter, "PostThickness", usual.diameter, "How thick the screw posts are"),
            inBox ? (below, "PostBelowRim", 0.5, "How far below the rim of the box the screw posts stop, so a lid lies on the rim and not on them")
                : (height, "PostHeight", 10, "How high the screw posts are"),
            (hole, "PostScrewHole", DocumentModel.postHole(size), DocumentModel.postHoleNote(size)),
            (depth, "PostHoleDepth", usual.depth, "How deep the hole in the screw posts goes. It always stops above the floor"),
        ], in: doc, context)
        var post = ScrewPostFeature(face: ref, screw: size.name, diameter: sizes[0], hole: sizes[2], depth: sizes[3])
        spot.put(on: &post)
        if inBox { post.height = nil; post.below = sizes[1] } else { post.height = sizes[1] }
        return try finish(.screwPost(post), name: name, id: id, usual: "Screw Post", parameters: ready.made, in: &doc) {
            "Created \($0): a post for an \(size.name) screw\(inBox ? " that reaches to just under the rim" : "") on \(face).\(ready.words)"
        }
    }
}

// MARK: bolt

enum JointWords {
    static func noSuchBolt(_ text: String) -> AIError {
        AIError(.invalidArguments, "\"\(text)\" is not a bolt size here.", reason: "The sizes are: \(BoltSize.all.map(\.name).joined(separator: ", ")).")
    }
}

struct CreateBoltOperation: AIOperation {
    /// A flat face, or the round wall of a hole that is there already.
    let face: String
    let place: AIPlace
    let size: String?
    let head: BoltHead?
    let sunk: Bool
    let length: String?
    let washer: Bool
    let nut: NutPlace?
    let slipFit: Bool
    let hold: BoltHold?
    let flipped: Bool
    /// The parts turn on it, instead of being clamped together.
    let turns: Bool
    let name: String?
    let id: String?
    var toolName: String { "create_bolt" }
    var label: String { "Create \(name?.nonEmpty ?? "Bolt")" }
    var activity: String { "Adding a bolt" }

    func apply(to doc: inout CADDocument, context: OperationContext) throws -> OperationOutcome {
        try CADService.refuseRolledBack(doc)
        let (ref, body) = try AIChecks.face(face, field: "face", context)
        let fit = doc.fitClearance(of: ref.body)
        var bolt: BoltFeature
        if let cylinder = try? body.faceCylinder(ref.face) {
            guard cylinder.isHole else { throw AIError(.invalidArguments, "\"\(face)\" is the outside of a round part, not a hole.", reason: "Pass a flat face, or the round wall of a hole.") }
            guard place.at == nil, place.u == nil, place.v == nil else {
                throw AIError(.invalidArguments, "A bolt in a hole goes in the middle of the hole: leave out at, u and v.", reason: "To put it anywhere else pass a flat face.")
            }
            guard let found = try size.map({ text in guard let s = BoltSize.named(text) else { throw JointWords.noSuchBolt(text) }; return s })
                    ?? BoltSize.best(forHole: 2 * cylinder.radius) else {
                throw AIError(.invalidArguments, "No bolt fits this hole: it is \(AIValues.number(2 * cylinder.radius)) mm across.", reason: "The bolts here go from M2 to M8.")
            }
            bolt = BoltFeature(face: ref, inHole: true, flipped: flipped, size: found.name)
            bolt.useTestedSizes(fit: fit)
            if !Regenerator.boltCovers(bolt, context.built, skipping: doc.referenceBodies).isEmpty { bolt.throughCover = true }
        } else {
            let (_, _, frame) = try flatFace(face, context)
            if let size, BoltSize.named(size) == nil { throw JointWords.noSuchBolt(size) }
            bolt = BoltFeature(face: ref, size: size.flatMap(BoltSize.named)?.name ?? "M3")
            try place.resolve(on: frame, middle: try? body.faceOutlineCenter(ref.face), values: context.values).put(on: &bolt)
            bolt.useTestedSizes(fit: fit)
        }
        guard let chosen = BoltSize.named(bolt.size) else { throw JointWords.noSuchBolt(bolt.size) }
        if let head {
            guard chosen.heads[head] != nil else {
                throw AIError(.invalidArguments, "\(chosen.name) has no \(head.rawValue) head.", reason: "It comes with: \(BoltHead.allCases.filter { chosen.heads[$0] != nil }.map(\.rawValue).joined(separator: ", ")).")
            }
            bolt.head = head
        }
        if let length {
            let mm = try AIValues.evaluate(length, kind: .length, field: "length", positive: true, values: context.values)
            guard chosen.lengths.contains(where: { abs($0 - mm) < 1e-6 }) else {
                throw AIError(.invalidArguments, "\(chosen.name) bolts are not sold \(AIValues.number(mm)) mm long.", reason: "The lengths are: \(chosen.lengths.map(AIValues.number).joined(separator: ", ")). Leave length out to have it chosen.")
            }
            bolt.length = BoltSize.expression(mm)
        }
        bolt.sunk = sunk; bolt.washer = washer; bolt.nut = nut; bolt.fit = slipFit ? .slip : .press
        if turns { bolt.turns = true }
        if let hold {
            guard hold != .insert || chosen.insert != nil else { throw AIError(.invalidArguments, "There is no usual heat-set insert for \(chosen.name).") }
            bolt.hold = hold
        } else if !bolt.inHole, nut == nil, !Regenerator.boltGoesThrough(bolt, context.built, skipping: doc.referenceBodies) {
            bolt.hold = .plastic
        }
        let where_ = bolt.inHole ? "in the hole \(face)" : "through \(face), with the hole it needs"
        return try finish(.bolt(bolt), name: name, id: id, usual: "Bolt", in: &doc) {
            "Created \($0): \(chosen.name), \(bolt.head.rawValue) head, \(where_)\(nut == nil ? "" : ", with a nut")\(turns ? "; the parts turn on it" : ""). Bolts, nuts and washers are bought: never printed or exported."
        }
    }
}

// MARK: print shapes and mounts

struct CreatePrintShapeOperation: AIOperation {
    let style: PrintShapeFeature.Style
    let face: String
    let place: AIPlace
    let up: SIMD3<Double>
    let sizes: [PrintShapeFeature.Field: String]
    let turned: Bool
    /// One of a mount's ready sizes ("60 mm").
    let variant: String?
    let name: String?
    let id: String?
    var toolName: String { "create_print_shape" }
    var label: String { "Create \(name?.nonEmpty ?? style.title)" }
    var activity: String { "Making a \(style.title.lowercased())" }

    func apply(to doc: inout CADDocument, context: OperationContext) throws -> OperationOutcome {
        try CADService.refuseRolledBack(doc)
        var (ref, body) = try AIChecks.face(face, field: "face", context)
        let cylinder = try? body.faceCylinder(ref.face)
        switch style {
        case .teardrop, .nutPocket:
            guard cylinder?.isHole == true else { throw AIError(.invalidArguments, "\(style.title) goes on the round wall of a hole.", reason: "get_body lists it with shape \"cylinder\".") }
            if style == .nutPocket, let wide = cylinder.map({ 2 * $0.radius }), let widest = BoltSize.all.map(\.nutWidth).max(), wide > widest - 2 {
                throw AIError(.invalidArguments, "The hole is \(AIValues.number(wide)) mm across, so a nut would fall through it.", reason: "The nuts here go from M2 to M8.")
            }
        case .bridge:
            guard let ledge = DocumentModel.counterboreLedge(near: ref.face, on: body) else {
                throw AIError(.invalidArguments, "\"\(face)\" is not in a hole with a wide and a narrow part.", reason: "A Bridge Layer goes over the ledge of a counterbore: pass the ledge or either round wall.")
            }
            ref.face = ledge
        case .grip:
            guard cylinder != nil || (try? body.faceFrame(ref.face)) != nil else { throw AIError(.invalidArguments, "Grip Grooves go on a round or a flat face.") }
        default:
            _ = try flatFace(face, context)
        }
        var shape = PrintShapeFeature(style: style, face: ref, up: [up.x, up.y, up.z], turned: turned)
        var at = (try? body.faceOutlineCenter(ref.face)) ?? .zero
        if shape.hasPlace, let frame = try? body.faceFrame(ref.face) {
            let spot = try place.resolve(on: frame, middle: at, values: context.values)
            spot.put(on: &shape)
            at = frame.point(spot.now.x, spot.now.y)
        } else if place.at != nil || place.u != nil || place.v != nil {
            throw AIError(.invalidArguments, "\(style.title) covers its whole face: leave out at, u and v.")
        }
        let own = PrintShapeFeature.sizes(of: style)
        if let extra = sizes.keys.first(where: { key in !own.contains { $0.field == key } }) {
            throw AIError(.invalidArguments, "\(style.title) has no \(extra.rawValue).", reason: own.isEmpty ? "It takes its size from the hole." : "Its sizes are: \(Self.sizeWords(style)).")
        }
        var start = DocumentModel.startingSizes(of: style, face: ref, on: body, at: at, fit: doc.fitClearance(of: ref.body), layer: 0.2, line: 0.42)
        shape.screw = start.screw
        let ready = PrintShapeFeature.variants(of: style)
        if let variant {
            guard let found = ready.first(where: { $0.name.lowercased() == variant.lowercased() }), ready.count > 1 else {
                throw AIError(.invalidArguments, "\(style.title) has no ready size \"\(variant)\".", reason: ready.count > 1 ? "The ready sizes are: \(ready.map(\.name).joined(separator: ", "))." : "It comes in one size: leave kind out.")
            }
            shape.variant = found.name
            start.values.merge(found.values) { _, new in new }
        } else if ready.count > 1 { shape.variant = ready[0].name }
        // Two halves, like a ball and its socket, are sized by the same numbers.
        let shared = DocumentModel.sizesInUse(for: style, in: doc, plain: true)
        var made = ReadySizes()
        let filled = try made.fill(own.map { (sizes[$0.field] ?? shared[$0.field], $0.parameter, start.values[$0.field] ?? 0, $0.note) }, in: doc, context)
        for (size, text) in zip(own, filled) { shape[size.field] = text }
        return try finish(.printShape(shape), name: name, id: id, usual: style.title, parameters: made.made, in: &doc) {
            "Created \($0): \(style.title.lowercased()) on \(face).\(made.words)"
        }
    }

    /// "gap: from groove to groove; depth: depth".
    nonisolated static func sizeWords(_ style: PrintShapeFeature.Style) -> String {
        PrintShapeFeature.sizes(of: style).map { "\($0.field.rawValue) = \($0.title.lowercased())" }.joined(separator: ", ")
    }

    /// Every shape with its sizes and ready sizes, for the tool's description.
    nonisolated static let list: String = PrintShapeFeature.Style.allCases.map { style in
        let words = sizeWords(style), ready = PrintShapeFeature.variants(of: style)
        return "\"\(FeatureDescriber.snake(style.rawValue))\"" + (words.isEmpty ? "" : " (\(words))") + (ready.count > 1 ? " [kind: \(ready.map { "\"\($0.name)\"" }.joined(separator: ", "))]" : "")
    }.joined(separator: "; ")
}

// MARK: coil

struct CreateCoilOperation: AIOperation {
    let plane: String?
    let u: String?, v: String?
    let diameter: String, wire: String, pitch: String, turns: String
    let operation: BodyOperation
    let target: String?
    let name: String?
    let id: String?
    var toolName: String { "create_coil" }
    var label: String { "Create \(name?.nonEmpty ?? "Coil")" }
    var activity: String { "Winding a coil" }

    func apply(to doc: inout CADDocument, context: OperationContext) throws -> OperationOutcome {
        try CADService.refuseRolledBack(doc)
        try AIChecks.requireBody(for: operation, target: target, in: doc, context)
        func size(_ text: String, _ field: String) throws -> Double { try AIValues.evaluate(text, kind: .length, field: field, positive: true, values: context.values) }
        let across = try size(diameter, "diameter"), thick = try size(wire, "tube"), rise = try size(pitch, "pitch")
        let count = try AIValues.evaluate(turns, kind: .none, field: "turns", positive: true, values: context.values)
        guard thick < across else { throw AIError(.invalidValue, "tube (\(AIValues.number(thick))) must be thinner than the coil is across (\(AIValues.number(across))).") }
        guard rise > thick || count <= 1 else {
            throw AIError(.invalidValue, "pitch (\(AIValues.number(rise))) must be more than tube (\(AIValues.number(thick))): the turns would run into each other.")
        }
        for (field, text) in [("u", u), ("v", v)] { if let text { _ = try AIValues.evaluate(text, kind: .length, field: field, positive: false, values: context.values) } }
        let coil = PrimitiveFeature(kind: .coil, plane: try plane.map { try AIValues.plane($0, in: doc) } ?? .xy, u: u ?? "0 mm", v: v ?? "0 mm",
                                    diameter: diameter, tube: wire, pitch: pitch, turns: turns, operation: operation, target: target)
        return try finish(.primitive(coil), name: name, id: id, usual: "Coil", in: &doc) {
            "Created \($0): \(turns) turns of \(wire) wire, \(diameter) across, rising \(pitch) a turn."
        }
    }
}
