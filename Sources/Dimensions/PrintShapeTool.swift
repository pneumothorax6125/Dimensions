// Print Shape: one click puts a pointed roof on a sideways hole, a bridge layer in a counterbore, grip grooves, a honeycomb, a living hinge,
// a ball or its socket, or a pocket for a nut that is put in while it prints. Sizes go into the design as parameters with a name and a note,
// starting from the printer's own layer height and fit. Where one can't be made the app says why, and the design stays as it was.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import SwiftUI
import simd

extension PrintShapeFeature.Style {
    /// The name of its icon (ToolGlyphs.swift).
    var symbol: String {
        switch self {
        case .teardrop: "teardrop"
        case .bridge: "bridge-layer"
        case .grip: "grip"
        case .honeycomb: "honeycomb"
        case .lattice: "lattice"
        case .livingHinge: "living-hinge"
        case .ball: "ball-joint"
        case .socket: "ball-socket"
        case .nutPocket: "buried-nut"
        }
    }

    var help: String {
        switch self {
        case .teardrop: "Give a hole on its side a pointed roof, so that it prints without sagging"
        case .bridge: "One thin layer over the small hole of an upside-down counterbore, so that its ledge has something to print on. You push the screw through it"
        case .grip: "Grooves round a knob or across a flat face, to hold it better"
        case .honeycomb: "Six-sided holes over a flat face, to save plastic and time"
        case .lattice: "Triangular holes with straight struts between them: lighter than a honeycomb and stiffer when it is pulled or pushed"
        case .livingHinge: "A strip across a flat plate, thin enough to bend"
        case .ball: "A ball on a neck: half of a joint that turns every way"
        case .socket: "The cup a ball snaps into: the other half of the joint"
        case .nutPocket: "A pocket inside the part for a nut. The printer pauses so you can put it in, then prints over it"
        }
    }

    var prompt: String {
        switch self {
        case .teardrop: "Click the wall of the hole that lies on its side"
        case .bridge: "Click inside the counterbored hole, on its wall or its ledge"
        case .grip: "Click the side of a round part, or a flat face, to put grooves on"
        case .honeycomb: "Click the flat face the honeycomb goes through"
        case .lattice: "Click the flat face the lattice goes through"
        case .livingHinge: "Click the flat plate where it should bend"
        case .ball: "Click the flat face the ball stands on"
        case .socket: "Click the flat face the socket stands on"
        case .nutPocket: "Click the wall of the hole the screw goes in"
        }
    }

    /// What there is to know once it is made.
    var note: String {
        switch self {
        case .teardrop: "The point is at the top as the part prints now. Turn the part another way and it has to be made again."
        case .bridge: "After printing, push the screw or a drill through the thin layer."
        case .grip: "Upright grooves print cleanest: stand a knob on its end."
        case .honeycomb: "Only whole holes are made, so the edge stays solid. The part gets weaker: try it in Test."
        case .lattice: "Print it lying flat, so the struts are drawn in one go. Only whole triangles are made. Try it in Test."
        case .livingHinge: "TPU and PETG bend many times, PLA only a few before it breaks. Print it flat, with the strip on the bed."
        case .ball: "Make its socket with Ball Socket: both use the same ball size. They print apart and snap together."
        case .socket: "The four fingers give way when the ball is pushed in. Print it with the opening up."
        case .nutPocket: "Print the pocket the way it stands here. The printer has to pause for the nut: Print shows at what height, and how to set it."
        }
    }
}

extension DocumentModel {
    /// The arrow beside Print Shape: that shape from now on, and the tool waits for its face.
    func startPrintShape(_ style: PrintShapeFeature.Style) {
        printShapeStyle = style
        if pendingTool != .printShape { run(.printShape) } else { overlayRevision += 1 }
    }

    /// Up as a body prints now, in the design's own directions.
    func printUp(of body: FeatureID) -> SIMD3<Double> {
        #if os(macOS)
        if let scene = printScene, let i = scene.ids.firstIndex(of: body) { return scene.flat[i].pose.turn.inverse.act(SIMD3(0, 0, 1)) }
        #endif
        return SIMD3(0, 0, 1)
    }

    /// A click with the tool. False when it can't be made there, and why is said.
    func placePrintShape(_ pick: PickID) -> Bool {
        let ray = clickRay
        clickRay = nil; clickRayNext = nil
        guard let clicked = faceRef(pick) else { return false }
        guard !isReference(clicked.body) else {
            alert = AlertInfo(title: "\(printShapeStyle.title) can't go there", message: "\(bodyName(clicked.body)) is there for reference only. Click your own part.")
            return false
        }
        return addPrintShape(printShapeStyle, on: clicked, round: roundFace(pick, ray: ray), ray: ray)
    }

    /// `round`: the round face a click on or beside it means.
    @discardableResult
    func addPrintShape(_ style: PrintShapeFeature.Style, on clicked: FaceRef, round: FaceRef? = nil,
                       ray: (origin: SIMD3<Double>, direction: SIMD3<Double>)? = nil) -> Bool {
        guard let body = result?.body(clicked.body) else { return false }
        var face = clicked
        func refuse(_ message: String) -> Bool {
            alert = AlertInfo(title: "\(style.title) can't go there", message: message)
            return false
        }
        switch style {
        case .teardrop, .nutPocket:
            guard let hole = round ?? ((try? body.faceCylinder(clicked.face)) != nil ? clicked : nil), (try? body.faceCylinder(hole.face))?.isHole == true else {
                return refuse("Click the wall of a round hole.")
            }
            face = hole
        case .bridge:
            guard let ledge = Self.counterboreLedge(near: clicked.face, on: body) else {
                return refuse("Click inside a hole that has a wide part and a narrow part, like a counterbore for a screw head.")
            }
            face.face = ledge
        case .grip:
            if (try? body.faceFrame(clicked.face)) == nil, let round { face = round }
        case .honeycomb, .lattice, .livingHinge, .ball, .socket:
            guard (try? body.faceFrame(clicked.face)) != nil else { return refuse("Click a flat face.") }
        }

        let up = printUp(of: face.body)
        var shape = PrintShapeFeature(style: style, face: face, up: [up.x, up.y, up.z])
        // Where on the face: where it was clicked, else its middle.
        var at = (try? body.faceOutlineCenter(face.face)) ?? .zero
        if let ray, let hit = body.faceHit(face.face, origin: ray.origin, direction: ray.direction) { at = hit }
        if shape.hasPlace, let frame = try? body.faceFrame(face.face) {
            let uv = Self.uv(of: at, on: frame)
            shape.u = formatDimension(uv.x, kind: .length); shape.v = formatDimension(uv.y, kind: .length)
        }
        let start = startingSizes(of: style, face: face, on: body, at: at)
        shape.screw = start.screw
        var parameters: [Parameter] = []
        var sizes = PrintShapeFeature.sizes(of: style)
        // A ball and its socket are sized by one number.
        if let known = ballSizeInUse, let shared = sizes.firstIndex(where: { $0.parameter == "BallSize" }) {
            shape[sizes[shared].field] = known
            sizes.remove(at: shared)
        }
        for (size, name) in zip(sizes, document.freeParameterNames(sizes.map(\.parameter))) {
            shape[size.field] = name
            parameters.append(Parameter(name, BoltSize.expression(start.values[size.field] ?? 0), comment: size.note))
        }
        return addFitting(Feature(name: document.nextName(style.title), .printShape(shape)), parameters, refusal: "\(style.title) can't go there")
    }

    private var ballSizeInUse: String? {
        let known = Set(document.parameters.map(\.name))
        return document.features.reversed().lazy.compactMap { f -> String? in
            guard case .printShape(let s) = f.kind, s.style == .ball || s.style == .socket, known.contains(s.size) else { return nil }
            return s.size
        }.first
    }

    private func startingSizes(of style: PrintShapeFeature.Style, face: FaceRef, on body: KBody, at p: SIMD3<Double>)
        -> (values: [PrintShapeFeature.Field: Double], screw: String?) {
        func tidy(_ v: Double) -> Double { (v * 100).rounded() / 100 }
        #if os(macOS)
        let layer = printLayerHeight, line = printLineWidth
        #else
        let layer = 0.2, line = 0.42
        #endif
        let fit = fitClearance(of: face.body)
        switch style {
        case .teardrop: return ([:], nil)
        case .bridge: return ([.depth: tidy(layer)], nil)
        case .grip: return ([.gap: 2, .depth: 0.6, .margin: 1], nil)
        case .honeycomb:
            // Right through the plate, with walls of four lines.
            return ([.size: 8, .gap: max(1.6, (4 * line * 10).rounded() / 10), .margin: 3, .depth: tidy(Regenerator.thickness(of: body, under: face.face, at: p) ?? 3)], nil)
        case .lattice:
            return ([.size: 14, .gap: max(1.6, (4 * line * 10).rounded() / 10), .margin: 3, .depth: tidy(Regenerator.thickness(of: body, under: face.face, at: p) ?? 3)], nil)
        case .livingHinge: return ([.size: 4,.depth: tidy(max(3 * layer, 0.4))], nil)
        case .ball: return ([.size: 12, .depth: 4], nil)
        case .socket: return ([.size: 12, .gap: fit, .depth: 2], nil)
        case .nutPocket:
            guard let hole = try? body.faceCylinder(face.face) else { return ([:], nil) }
            let bolt = BoltSize.all.min { abs($0.clearance - 2 * hole.radius) < abs($1.clearance - 2 * hole.radius) }!
            let height = tidy(bolt.nutHeight + 0.3), side = Preferences.boltTestResults[bolt.name]?.slipGap ?? fit
            return ([.size: tidy(bolt.nutWidth + 2 * side), .gap: height, .depth: tidy(max(1, min((hole.length - height) / 2, 5)))], bolt.name)
        }
    }

    /// The flat ring between the wide and the narrow part of a hole, from a click on it or on either wall.
    static func counterboreLedge(near clicked: String, on body: KBody) -> String? {
        func around(_ face: String) -> [String] {
            Set(((try? body.faceEdges(face)) ?? []).flatMap { (try? body.edgeFaces($0)) ?? [] }).subtracting([face]).sorted()
        }
        func isLedge(_ face: String) -> Bool {
            guard body.faceOpening(face) > 0, (try? body.faceFrame(face)) != nil else { return false }
            let walls = around(face).compactMap { try? body.faceCylinder($0) }.filter(\.isHole)
            return walls.contains { a in walls.contains { abs($0.radius - a.radius) > 0.05 && abs(simd_dot(simd_normalize($0.direction), simd_normalize(a.direction))) > 0.999 } }
                && walls.count == around(face).count
        }
        return ([clicked] + around(clicked)).first(where: isLedge)
    }

    #if os(macOS)
    /// The print check's button: a pointed roof on the hole it found.
    func makeTeardrop(_ finding: DesignFinding) {
        guard sketchSession == nil, let pick = picks(for: finding).first(where: \.isFace), let face = faceRef(pick) else { return }
        if pendingTool != nil { cancelTool() }
        addPrintShape(.teardrop, on: face)
    }

    /// The bodies whose bottom edge is bevelled already.
    private var bedBevelled: Set<FeatureID> {
        Set(document.features.flatMap { f -> [FeatureID] in
            if case .chamfer(let c) = f.kind, !f.suppressed, c.size.contains("BedEdgeBevel") { c.faces.map(\.body) } else { [] }
        })
    }

    /// Whether a shown body has no bevel yet: for the Design toolbar, which asks after every change. It never lays the print out to find
    /// out (`canBevelBedEdge` does): that measures every body many times, which takes seconds on one with free-form faces.
    var mayBevelBedEdge: Bool {
        let done = bedBevelled
        return printBodies.contains { !done.contains($0.id) }
    }

    /// The bottom faces of the shown bodies as they print, the ones whose edge isn't bevelled yet.
    private var plainBedFaces: [FaceRef] {
        guard let scene = printScene else { return [] }
        let done = bedBevelled
        return zip(scene.ids, scene.flat).filter { !done.contains($0.0) }.flatMap { id, laid -> [FaceRef] in
            guard let body = result?.body(id) else { return [] }
            return body.faceNames.compactMap { name in
                guard let f = try? body.faceFrame(name), laid.pose.turn.act(simd_normalize(f.normal)).z < -0.9999, abs(laid.pose.point(f.origin).z) < 0.05 else { return nil }
                return FaceRef(body: id, face: name)
            }
        }
    }

    /// Whether there is a bottom edge left to bevel.
    var canBevelBedEdge: Bool { !plainBedFaces.isEmpty }

    /// Bevels the edge that stands on the bed, on every shown body: the first layers are pressed wide there (elephant's foot), and a part that
    /// has to fit into something then doesn't.
    @discardableResult
    func bevelBedEdge() -> Bool {
        let faces = plainBedFaces
        guard !faces.isEmpty else {
            alert = AlertInfo(title: "No bottom edge to bevel", message: "No shown body stands on a flat face that isn't bevelled already.")
            return false
        }
        let known = document.parameters.contains { $0.name == "BedEdgeBevel" }
        let parameters = known ? [] : [Parameter("BedEdgeBevel", "0.4 mm", comment: "The small bevel round the bottom edge, so the pressed-out first layers don't stick out")]
        guard addFitting(Feature(name: document.nextName("Bed Edge Bevel"), .chamfer(EdgeFeature(edges: [], faces: faces, size: "BedEdgeBevel"))), parameters,
                         refusal: "The bottom edge can't be bevelled") else { return false }
        // Print shows the bodies as they lie on the plate, not where the step's arrow and size field belong: done at once there.
        if workspace == .print {
            newFeature = nil
            selectedFeature = nil
        }
        return true
    }
    #endif
}

struct PrintShapeInspector: View {
    let model: DocumentModel
    let id: FeatureID
    let shape: PrintShapeFeature

    private var edit: FeatureEdit<PrintShapeFeature> {
        FeatureEdit(model: model, id: id, get: { if case .printShape(let f) = $0 { f } else { nil } }, wrap: { .printShape($0) })
    }

    var body: some View {
        let sizes = PrintShapeFeature.sizes(of: shape.style)
        Section(shape.style.title) {
            if let screw = shape.screw { LabeledContent("For", value: "\(screw) nut") }
            ForEach(sizes, id: \.field) { size in
                edit.row(size.title, shape[size.field], "Edit \(size.title)") { $0[size.field] = $1 }
            }
            if shape.style == .livingHinge {
                Button("Bend the Other Way") { edit.update("Turn Living Hinge") { $0.turned.toggle() } }
                    .help("The strip goes across the plate the other way")
            }
        }
        if shape.hasPlace {
            Section("Position on \(model.bodyName(shape.face.body))") {
                PositionRows(edit, on: model.placeFrame(id, on: shape.face), "Move \(shape.style.title)", u: shape.u, v: shape.v) { $0.u = $1 } setV: { $0.v = $1 }
            }
        }
        FittingNote(shape.style.note)
    }
}
