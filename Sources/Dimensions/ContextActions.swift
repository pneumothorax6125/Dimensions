// What the viewport offers for the thing under the cursor: the right-click menu, double-click to
// edit, and the small options panel shown next to a feature's drag handle.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import simd

/// One entry of the viewport's right-click menu.
enum ContextItem {
    case action(String, symbol: String? = nil, enabled: Bool = true, @MainActor () -> Void)
    case submenu(String, [ContextItem])
    case separator

    var title: String? {
        switch self {
        case .action(let t, _, _, _), .submenu(let t, _): return t
        case .separator: return nil
        }
    }
}

extension DocumentModel {
    // MARK: right-click menu

    /// The right-click menu for what's under the cursor. `ray` is the click's pointer ray, for
    /// placing things where the user clicked.
    func contextItems(for pick: PickID?, ray: (origin: SIMD3<Double>, direction: SIMD3<Double>)? = nil) -> [ContextItem] {
        if let tool = pendingTool {
            return [.action("Cancel \(tool.rawValue)", symbol: "xmark.circle") { self.cancelTool() }]
        }
        if let session = sketchSession { return sketchItems(session) }
        guard let pick else { return backgroundItems() }
        switch pick.kind {
        case .face: return faceItems(pick, ray: ray)
        case .edge: return edgeItems(pick)
        case .region: return profileItems(pick)
        case .sketchCurve: return curveItems(pick)
        case .plane: return planeItems(pick)
        default: return backgroundItems()
        }
    }

    private func faceItems(_ pick: PickID, ray: (origin: SIMD3<Double>, direction: SIMD3<Double>)?) -> [ContextItem] {
        guard let ref = faceRef(pick) else { return backgroundItems() }
        let flat = (try? result?.body(ref.body)?.faceFrame(ref.face)) != nil
        let takesHole = flat || (try? result?.body(ref.body)?.faceTangentFrame(ref.face)) != nil  // a curved one too, as in `place`
        clickRay = ray
        let round = roundFace(pick) != nil
        clickRay = nil
        var items: [ContextItem] = [
            .action("Sketch on Face", symbol: "pencil.and.outline", enabled: flat) { self.beginSketch(on: .face(ref)) },
            .action("Extrude Face", symbol: DesignTool.extrude.symbol, enabled: flat) {
                self.selection = [pick]
                self.run(.extrude)
            },
            .action(DesignTool.canvasMenuTitle, symbol: "photo", enabled: flat) {
                self.selection = [pick]
                self.run(.canvas)
            },
            .action("Hole Here", symbol: DesignTool.hole.symbol, enabled: takesHole) {
                self.clickRay = ray
                self.place(.hole, on: pick)
            },
            .action("Thread…", symbol: DesignTool.thread.symbol, enabled: round) {
                self.clickRay = ray
                self.addThread(on: pick)
            },
            .separator,
            .action("Fillet Face Edges", symbol: DesignTool.fillet.symbol) { self.selection = [pick]; self.run(.fillet) },
            .action("Chamfer Face Edges", symbol: DesignTool.chamfer.symbol) { self.selection = [pick]; self.run(.chamfer) },
            .action("Draft Face", symbol: DesignTool.draft.symbol) { self.selection = [pick]; self.run(.draft) },
            .action("Measure", symbol: DesignTool.measure.symbol) { self.selection = [pick]; self.run(.measure) },
            .action("Section Analysis at Face", symbol: DesignTool.sectionAnalysis.symbol, enabled: flat) {
                self.selection = [pick]
                self.run(.sectionAnalysis)
            },
            .separator,
            .action("Move or Rotate Body", symbol: "arrow.up.and.down.and.arrow.left.and.right") { self.selection = [pick]; self.run(.move) },
            .action("Scale Body", symbol: DesignTool.scale.symbol) { self.selection = [pick]; self.run(.scale) },
            .action("Lay Face on Floor", symbol: DesignTool.layOnFloor.symbol, enabled: flat) { self.selection = [pick]; self.run(.layOnFloor) },
            .action("\(DesignTool.split.rawValue)…", symbol: DesignTool.split.symbol) { self.selection = [pick]; self.run(.split) },
            .action(DesignTool.separateTitle, symbol: DesignTool.split.symbol, enabled: hasLooseParts(ref.body)) { self.splitIntoParts(bodies: [ref.body]) },
            .action("Combine with Other Bodies…", symbol: "square.on.square.intersection.dashed") {
                self.selection = [pick]
                self.run(.combine)
            },
        ]
        let made = !isReference(ref.body)
        items.append(.action("Split to Print…", symbol: "puzzlepiece", enabled: made) { self.makeSplit(of: ref.body) })
        items.append(.action("Make a Mold…", symbol: "square.split.2x1", enabled: made) { self.makeMold(of: ref.body) })
        items += ownerItems(featureMaking(face: ref.face), body: ref.body)
        return items
    }

    private func edgeItems(_ pick: PickID) -> [ContextItem] {
        // Keep a multi-edge selection that includes this edge; otherwise act on this edge alone.
        let pickEdge = { if !self.selection.contains(pick) { self.selection = [pick] } }
        var items: [ContextItem] = [
            .action("Fillet", symbol: DesignTool.fillet.symbol) { pickEdge(); self.run(.fillet) },
            .action("Chamfer", symbol: DesignTool.chamfer.symbol) { pickEdge(); self.run(.chamfer) },
            .action("Measure", symbol: DesignTool.measure.symbol) { self.selection = [pick]; self.run(.measure) },
        ]
        if let body = meshes[safe: pick.body]?.id { items += ownerItems(nil, body: body) }
        return items
    }

    private func profileItems(_ pick: PickID) -> [ContextItem] {
        guard let p = profile(of: pick) else { return backgroundItems() }
        let pickProfile = { if !self.selection.contains(pick) { self.selection = self.profileGroup(of: pick) } }
        var items: [ContextItem] = ([.extrude, .revolve, .sweep, .loft] as [DesignTool]).map { tool in
            .action(tool.rawValue, symbol: tool.symbol) { pickProfile(); self.run(tool) }
        }
        items += sketchOwnerItems(p.sketch)
        return items
    }

    private func curveItems(_ pick: PickID) -> [ContextItem] {
        guard let c = curve(of: pick) else { return backgroundItems() }
        let pickCurve = { if !self.selection.contains(pick) { self.selection = [pick] } }
        var items: [ContextItem] = ([.pipe, .rib] as [DesignTool]).map { tool in
            .action(tool == .pipe ? "Pipe Along" : "Rib", symbol: tool.symbol) { pickCurve(); self.run(tool) }
        }
        items += sketchOwnerItems(c.sketch)
        return items
    }

    private func sketchOwnerItems(_ sketch: FeatureID) -> [ContextItem] {
        [.separator,
         .action("Edit \(featureName(sketch))", symbol: "pencil") { self.editSketch(sketch) },
         .action("Put \(featureName(sketch)) on Another Face…", symbol: "square.on.square", enabled: canPutOnAnotherFace(sketch)) { self.putOnAnotherFace(sketch) },
         .action("Move or Rotate \(featureName(sketch))", symbol:"arrow.up.and.down.and.arrow.left.and.right") { self.move(sketches: [sketch]) },
         .action("Scale \(featureName(sketch))", symbol: "arrow.up.left.and.arrow.down.right") { self.scale(sketches: [sketch]) },
         .action("Hide \(featureName(sketch))", symbol: "eye.slash") { self.setHidden([sketch], true) },
         .action("Export \(featureName(sketch)) as DXF…", symbol: "square.and.arrow.up") { self.exportDXF(sketch: sketch) },
         .action("Delete \(featureName(sketch))", symbol: "trash", enabled: !isLocked(sketch)) { self.askThenDeleteFeature(sketch) }]
    }

    /// The sketch that is picked while no sketch is being edited and no tool is running: chosen in the browser or the timeline, or by
    /// tapping its curves or its filled areas in the view. The iPad offers to edit or delete it.
    var pickedSketch: FeatureID? {
        guard sketchSession == nil, pendingTool == nil, newFeature == nil else { return nil }
        func isSketch(_ id: FeatureID) -> Bool {
            if case .sketch? = document.features.first(where: { $0.id == id })?.kind { return true }
            return false
        }
        // Taps in the view decide first: a profile or curve of one sketch. Then the feature chosen in the browser or the timeline.
        if !selection.isEmpty {
            let owners = selection.map { profile(of: $0)?.sketch ?? curve(of: $0)?.sketch }
            guard let first = owners.first, let id = first, owners.allSatisfy({ $0 == id }) else { return nil }
            return isSketch(id) ? id : nil
        }
        guard let id = selectedFeature, id != dismissedSketchBar else { return nil }
        return isSketch(id) ? id : nil
    }

    /// "Edit Extrude1" for the feature that made a face, and "Hide Body1".
    private func ownerItems(_ feature: FeatureID?, body: FeatureID) -> [ContextItem] {
        var items: [ContextItem] = [.separator]
        if let feature { items.append(.action("Edit \(featureName(feature))", symbol: "pencil") { self.editFeature(feature) }) }
        let bodyName = bodies.first { $0.id == body }?.name ?? "Body"
        items.append(.action("Colour & Filament…", symbol: "paintpalette") { self.openAppearance(for: body) })
        items.append(.action("Hide \(bodyName)", symbol: "eye.slash") { self.setHidden([body], true) })
        if !document.isBoltPart(body) {  // bought, so always a reference
            let on = isReference(body)
            items.append(.action(on ? "Make Part of the Print" : "Make Reference Only", symbol: on ? "printer" : "bookmark") { self.setReference([body], !on) })
        }
        items.append(.submenu("Export \(bodyName)", [
            .action("STL…") { self.export(bodies: [body], format: .stl) },
            .action("3MF…") { self.export(bodies: [body], format: .threeMF) },
            .action("STEP…") { self.export(bodies: [body], format: .step) },
        ]))
        return items
    }

    private func planeItems(_ pick: PickID) -> [ContextItem] {
        guard let id = constructionPlane(of: pick) else { return backgroundItems() }
        let name = featureName(id)
        return [
            .action("Sketch on \(name)", symbol: "pencil.and.outline") { self.beginSketch(on: .plane(id)) },
            .action("New Plane from \(name)", symbol: DesignTool.plane.symbol) {
                self.add(Feature(name: self.document.nextName("Plane"), .plane(PlaneFeature(base: .plane(id)))))
            },
            .action(DesignTool.canvasMenuTitle, symbol: "photo") { self.selection = [pick]; self.run(.canvas) },
            .separator,
            .action("Edit \(name)", symbol: "pencil") { self.editFeature(id) },
            .action("Hide \(name)", symbol: "eye.slash") { self.setHidden([id], true) },
        ]
    }

    private func backgroundItems() -> [ContextItem] {
        var items: [ContextItem] = [
            .action("New Sketch…", symbol: "pencil.and.outline") { self.startSketch() },
            .submenu("Add Shape", DesignTool.primitives.map { tool in .action(tool.rawValue, symbol: tool.symbol) { self.run(tool) } }),
            .separator,
            .action("Fit All", symbol: "arrow.up.left.and.arrow.down.right") { self.fitView() },
            .submenu("Standard Views", StandardView.allCases.map { v in .action(v.title) { self.show(v) } }),
        ]
        if !document.hidden.isEmpty {
            items.append(.action("Show All", symbol: "eye") { self.setHidden(Array(self.document.hidden), false) })
        }
        return items
    }

    private func sketchItems(_ session: SketchSession) -> [ContextItem] {
        var items: [ContextItem] = [.action("Finish Sketch", symbol: "checkmark.circle") { self.finishSketch() }, .separator]
        if !session.selection.isEmpty {
            let constraints = ConstraintTool.allCases.filter { session.canApply($0) }
            if !constraints.isEmpty {
                items.append(.submenu("Constrain", constraints.map { c in .action(c.rawValue) { self.sketchCommand { $0.apply(c) } } }))
            }
            if session.canToggleConstruction {
                items.append(.action("Construction", symbol: "pencil.slash") { self.sketchCommand { $0.toggleConstruction() } })
            }
            items.append(.action("Delete", symbol: "trash") { self.sketchCommand { $0.deleteSelection() } })
            items.append(.separator)
        }
        items += ([.select] + SketchTool.draw + [.dimension, .distance]).map { tool in
            .action(tool.menuTitle, symbol: tool.symbol, enabled: session.tool != tool) { self.setSketchTool(tool) }
        }
        return items
    }

    // MARK: editing a feature from the viewport

    /// The feature a face's persistent name says made it ("plate.end" → "plate", "h.hole.wall" → "h").
    func featureMaking(face name: String) -> FeatureID? {
        guard let prefix = name.split(separator: ".").first.map(String.init),
              document.features.contains(where: { $0.id == prefix }) else { return nil }
        return prefix
    }

    /// Opens a feature for editing: a sketch goes into sketch mode; anything else is selected with
    /// its drag handle and size field ready for typing.
    func editFeature(_ id: FeatureID) {
        guard !isLocked(id), let f = document.features.first(where: { $0.id == id }) else { return }
        if case .sketch = f.kind { editSketch(id); return }
        // A failed extrude, revolve or sweep usually lost a profile: pick its profiles again.
        if result?.errors[id] != nil, profileSource(id) != nil { reselectProfiles(id); return }
        if sketchSession != nil { finishSketch() }
        pendingTool = nil
        bringIntoModel(id)
        selection = []
        selectedFeature = id
        showInspector = true
        handleFocusRequest += 1
    }

    /// Double-click in the viewport: edit the feature that made the face, or the sketch of a curve
    /// or profile; on an edge, select the loop of edges it's part of. `viewDirection` (where the
    /// camera looks) decides which of an edge's two faces' loops: the face turned toward you.
    func doubleClick(_ pick: PickID?, viewDirection: SIMD3<Double> = SIMD3(0, 0, -1), additive: Bool = false) {
        guard sketchSession == nil, let pick, !isLockedPick(pick) else { return }
        if pick.kind == .edge {
            selectEdgeLoop(pick, viewDirection: viewDirection, additive: additive)
            return
        }
        guard pendingTool == nil else { return }
        // Only Design changes the design. Anywhere else a second click looks closer: in Test one opened the step that made the face, and the
        // next number typed, meant for the weight, went into its size.
        if workspace != .design {
            if pick.kind == .face { zoomToFace(pick) }
            return
        }
        switch pick.kind {
        case .face:
            if let ref = faceRef(pick), let owner = featureMaking(face: ref.face) { editFeature(owner) } else { zoomToFace(pick) }
        case .region:
            if let p = profile(of: pick) { editSketch(p.sketch) }
        case .sketchCurve:
            if let c = curve(of: pick) { editSketch(c.sketch) }
        default:
            break
        }
    }

    /// Looks straight at a face and frames it: the camera comes to stand on the face's outward side, so the face fills the view.
    /// A face that curves (a cylinder) has no one direction, so it is looked at from outside the body, through the face's middle.
    /// `aslant`: from beside and above (or below) it instead, so that what is next to the face shows too.
    func zoomToFace(_ pick: PickID, aslant: Bool = false) {
        guard pick.isFace, let m = meshes[safe: pick.body], pick.element < m.mesh.faceNames.count else { return }
        let mesh = m.mesh
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        var normal = SIMD3<Float>.zero
        var bodyLo = lo, bodyHi = hi
        for i in stride(from: 0, to: mesh.positions.count - 2, by: 3) {
            let v = SIMD3(mesh.positions[i], mesh.positions[i + 1], mesh.positions[i + 2])
            bodyLo = simd_min(bodyLo, v); bodyHi = simd_max(bodyHi, v)
        }
        for (t, face) in mesh.triangleFace.enumerated() where Int(face) == pick.element {
            for k in 0..<3 {
                let v = Int(mesh.indices[t * 3 + k]) * 3
                lo = simd_min(lo, SIMD3(mesh.positions[v], mesh.positions[v + 1], mesh.positions[v + 2]))
                hi = simd_max(hi, SIMD3(mesh.positions[v], mesh.positions[v + 1], mesh.positions[v + 2]))
                normal += SIMD3(mesh.normals[v], mesh.normals[v + 1], mesh.normals[v + 2])
            }
        }
        guard lo.x.isFinite else { return }
        let length = simd_length(normal)
        if length < 0.5 * Float(mesh.triangleFace.filter { Int($0) == pick.element }.count) * 3 || length == 0 {
            // Curved: from the body's middle out through the face's.
            let out = (lo + hi) / 2 - (bodyLo + bodyHi) / 2
            normal = simd_length(out) > 1e-4 ? out : SIMD3(0, 0, 1)
        }
        if aslant {
            let n = simd_normalize(normal)
            normal = n + (abs(n.z) > 0.9 ? SIMD3(0.5, -0.7, 0) : SIMD3(-n.y, n.x, 0) * 0.7 + SIMD3(0, 0, 0.5))
        }
        // A small face is framed as if it were a few millimetres across, so it isn't zoomed to a speck.
        let mid = (lo + hi) / 2
        if simd_length(hi - lo) < 10 { lo = mid - SIMD3(repeating: 5); hi = mid + SIMD3(repeating: 5) }
        self.send(.lookFit(min: lo, max: hi, normal: simd_normalize(normal)))
    }

    /// Selects every edge in the loop through a picked edge, around the face that faces the viewer most.
    func selectEdgeLoop(_ pick: PickID, viewDirection: SIMD3<Double>, additive: Bool) {
        guard pick.isEdge, let m = meshes[safe: pick.body], pick.element < m.mesh.edgeNames.count,
              let body = result?.body(m.id) else { return }
        let edge = m.mesh.edgeNames[pick.element]
        let faces = (try? body.edgeFaces(edge)) ?? []
        // How much a face turns toward the camera: its triangles' normals against the view.
        func facing(_ name: String) -> Double {
            guard let f = m.mesh.faceNames.firstIndex(of: name) else { return -.infinity }
            var sum = SIMD3<Double>.zero
            for (t, face) in m.mesh.triangleFace.enumerated() where Int(face) == f {
                for k in 0..<3 {
                    let v = Int(m.mesh.indices[t * 3 + k]) * 3
                    sum += SIMD3(Double(m.mesh.normals[v]), Double(m.mesh.normals[v + 1]), Double(m.mesh.normals[v + 2]))
                }
            }
            let len = simd_length(sum)
            return len > 0 ? -simd_dot(sum / len, viewDirection) : -.infinity
        }
        guard let face = faces.max(by: { facing($0) < facing($1) }),
              let loop = try? body.loopEdges(face: face, edge: edge) else { return }
        let picks = loop.compactMap { name in m.mesh.edgeNames.firstIndex(of: name).map { PickID(body: pick.body, edge: $0) } }
        guard !picks.isEmpty, pendingTool?.accepts(.edge) ?? true else { return }
        // A waiting tool (Fillet, Chamfer) collects edges, so the loop adds to what it has.
        let add = additive || pendingTool != nil
        selection = add ? selection + picks.filter { !selection.contains($0) } : picks
        overlayRevision += 1
    }

    // MARK: the options panel next to the handle

    /// Join / Cut / New Body / Intersect of a feature, if it has one.
    func operation(of id: FeatureID) -> BodyOperation? {
        switch document.features.first(where: { $0.id == id })?.kind {
        case .extrude(let e)?: return e.operation
        case .revolve(let r)?: return r.operation
        case .sweep(let s)?: return s.operation
        case .loft(let l)?: return l.operation
        case .twistSweep(let t)?: return t.operation
        case .primitive(let p)?: return p.operation
        case .pipe(let p)?: return p.operation
        default: return nil
        }
    }

    func setOperation(_ op: BodyOperation, of id: FeatureID) {
        guard let old = operation(of: id), old != op else { return }
        storeTypedSize()
        let turn = turnsRound(id, from: old, to: op)
        updateFeature(id, "Change Operation") { f in
            switch f.kind {
            case .extrude(var e): e.operation = op; if turn { e.flipped.toggle() }; f.kind = .extrude(e)
            case .revolve(var r): r.operation = op; f.kind = .revolve(r)
            case .sweep(var s): s.operation = op; f.kind = .sweep(s)
            case .loft(var l): l.operation = op; f.kind = .loft(l)
            case .twistSweep(var t): t.operation = op; f.kind = .twistSweep(t)
            case .primitive(var p): p.operation = op; f.kind = .primitive(p)
            case .pipe(var p): p.operation = op; f.kind = .pipe(p)
            default: break
            }
        }
    }

    /// Whether an extrude has to go the other way for its new operation to do anything: one that stands out of a body's face cuts
    /// only air, and one that goes into the body joins nothing. Only for an extrude to one side of a body's face, which tells
    /// where the material is, and not when it reaches another body on its way out.
    private func turnsRound(_ id: FeatureID, from old: BodyOperation, to new: BodyOperation) -> Bool {
        guard new == .cut || new == .join, let feature = document.features.first(where: { $0.id == id }),
              case .extrude(let e) = feature.kind, e.start == nil else { return false }
        var back = e.flipped
        switch e.extent {
        case .distance(let d): if let v = try? parameterValues.value(of: d, kind: .length), v < 0 { back.toggle() }
        case .throughAll: break
        case .symmetric, .twoSides, .toFace: return false
        }
        var on = e.face?.body
        if on == nil, case .sketch(let s)? = document.features.first(where: { $0.id == e.sketch })?.kind, case .face(let f) = s.plane { on = f.body }
        guard let on else { return false }
        let shape = old == .newBody ? result?.body(id) : result?.toolRecords[id]?.tool
        guard new == .cut else {
            // Joined inwards after a cut; or after another choice in between, unless it comes out of the body somewhere.
            guard back, old != .cut else { return back }
            guard let mine = shape?.bounds, let its = result?.body(on)?.bounds else { return false }
            return (0..<3).allSatisfy { mine.min[$0] >= its.min[$0] - 0.01 && mine.max[$0] <= its.max[$0] + 0.01 }
        }
        guard !back else { return false }
        guard let mine = shape?.bounds else { return true }
        return !bodies.contains { b in
            guard b.id != on, b.id != id, let its = b.body.bounds else { return false }
            return (0..<3).allSatisfy { mine.min[$0] < its.max[$0] - 0.01 && its.min[$0] < mine.max[$0] - 0.01 }
        }
    }

    /// What the user should know about a step that builds but does nothing; nil when it is fine.
    func warningText(of id: FeatureID) -> String? {
        if let note = result?.bolts[id]?.note, result?.errors[id] == nil { return note }
        if let body = flaws.first(where: { $0.value == id })?.key {
            if touchesItself(body) {
                return "Two parts of \(bodyName(body)) only touch along a line after this step, with nothing holding them together there. Make them overlap a little, or cut right through."
            }
            return "\(bodyName(body)) has a flaw in its shape after this step, and may not print or export. A slightly different size usually mends it."
        }
        guard result?.idleCuts.contains(id) == true, result?.errors[id] == nil,
              let feature = document.features.first(where: { $0.id == id }) else { return nil }
        if case .extrude = feature.kind { return "This cut doesn't reach any body. Flip its direction, or make it longer." }
        if case .hole = feature.kind { return "This hole takes nothing away: there is no material where it is. Move it onto the part." }
        return "This cut doesn't reach any body, so it takes nothing away."
    }

    /// The axis of a move's arrow or a rotation; nil for other features.
    func transformAxis(_ id: FeatureID) -> Axis3? {
        switch document.features.first(where: { $0.id == id })?.kind {
        case .move(let m)?: return m.arrow
        case .rotate(let r)?: return r.axis
        default: return nil
        }
    }

    func setTransformAxis(_ a: Axis3, of id: FeatureID) {
        guard transformAxis(id) != a else { return }
        storeTypedSize()  // what was typed for X stays with X
        handleFocusRequest += 1  // and the next number typed is for the new axis
        if isMoveFeature(id) {
            setPresentation(id) { f in if case .move(var m) = f.kind { m.arrow = a; f.kind = .move(m) } }  // no undo step: nothing changes
            return
        }
        updateFeature(id, "Change Axis") { f in
            switch f.kind {
            case .rotate(var r): r.axis = a; f.kind = .rotate(r)
            default: break
            }
        }
    }

    func isMoveFeature(_ id: FeatureID) -> Bool {
        if case .move? = document.features.first(where: { $0.id == id })?.kind { return true }
        return false
    }

    /// Makes the typed field of a Move feature set a turn (or a distance).
    func setRotating(_ rotating: Bool, of id: FeatureID) {
        guard isRotating(id) != rotating else { return }
        storeTypedSize()
        handleFocusRequest += 1
        setPresentation(id) { f in if case .move(var m) = f.kind { m.rotating = rotating; f.kind = .move(m) } }
    }

    /// Whether an extrude goes against its sketch's (or face's) normal; nil for other features.
    func isFlipped(_ id: FeatureID) -> Bool? {
        switch document.features.first(where: { $0.id == id })?.kind {
        case .extrude(let e)?: return e.flipped
        case .chamfer(let e)? where e.mode != .equalDistance: return e.flipped  // which face the first distance is on
        default: return nil
        }
    }

    func toggleFlip(_ id: FeatureID) {
        storeTypedSize()
        updateFeature(id, "Flip") { f in
            if case .extrude(var e) = f.kind { e.flipped.toggle(); f.kind = .extrude(e) }
            if case .chamfer(var e) = f.kind { e.flipped.toggle(); f.kind = .chamfer(e) }
        }
    }

    /// Whether the feature is an extrude of sketch profiles, which can start on another face than the sketch's plane.
    func canStartOnFace(_ id: FeatureID) -> Bool {
        if case .extrude(let e)? = document.features.first(where: { $0.id == id })?.kind { return e.face == nil }
        return false
    }

    /// The face an extrude has been told to start from, if any.
    func startFace(of id: FeatureID) -> FaceRef? {
        if case .extrude(let e)? = document.features.first(where: { $0.id == id })?.kind { return e.start }
        return nil
    }

    /// The one flat face picked in the viewport, which an extrude could start from.
    var selectedFlatFace: FaceRef? {
        guard selection.count == 1, let pick = selection.first, let ref = faceRef(pick),
              let body = result?.body(ref.body), (try? body.faceFrame(ref.face)) != nil else { return nil }
        return ref
    }

    /// Makes an extrude start on `face` (carrying its profile there), or back on the sketch plane when nil.
    func setStartFace(_ face: FaceRef?, of id: FeatureID) {
        guard startFace(of: id) != face else { return }
        storeTypedSize()
        updateFeature(id, face == nil ? "Start on the Profile Plane" : "Start from Face") { f in
            if case .extrude(var e) = f.kind { e.start = face; f.kind = .extrude(e) }
        }
        selection = []
    }

    // MARK: Draft: the face that stays put

    /// The faces a draft could pivot about, best first, each named for a menu ("Left side"). Empty for other features.
    func draftPivotOptions(_ id: FeatureID) -> [(face: FaceRef, label: String)] {
        guard case .draft(let d)? = document.features.first(where: { $0.id == id })?.kind else { return [] }
        var options = draftFixedCandidates(for: d.faces, of: id)
        // A face already picked to lean can stay put instead, when the others are square to it: with the top and an end
        // of a bar picked, the end can be the face the top leans from, with the pull along the bar.
        if d.faces.count > 1 {
            for face in d.faces where !options.contains(where: { $0.face == face }) {
                let others = d.faces.filter { $0 != face }
                if let match = draftFixedCandidates(for: others, of: id).first(where: { $0.face == face }) {
                    options.append((face, match.label + ", no longer drafted"))
                }
            }
        }
        return options
    }

    /// The face a draft pivots about now.
    func draftPivot(_ id: FeatureID) -> FaceRef? {
        if case .draft(let d)? = document.features.first(where: { $0.id == id })?.kind { return d.fixed }
        return nil
    }

    func setDraftPivot(_ face: FaceRef, of id: FeatureID) {
        guard draftPivot(id) != face else { return }
        storeTypedSize()
        updateFeature(id, "Change Fixed Face") { f in
            // A face that stays put isn't drafted: picking one of the drafted faces moves it from one to the other.
            if case .draft(var d) = f.kind { d.fixed = face; d.faces.removeAll { $0 == face }; f.kind = .draft(d) }
        }
        selection = []
    }

    /// The face on the far side of the body from the one that stays put now (a draft about the left end, say, becomes one
    /// about the right end), which flips the pull direction. Nil when there is none to flip to.
    func oppositeDraftPivot(_ id: FeatureID) -> FaceRef? {
        guard let fixed = draftPivot(id), let body = result?.featureInputs[id]?[fixed.body] ?? result?.body(fixed.body), let now = try? body.faceFrame(fixed.face) else { return nil }
        return draftPivotOptions(id).map(\.face).first { option in
            guard option != fixed, let frame = try? body.faceFrame(option.face) else { return false }
            return simd_dot(frame.normal, now.normal) < -0.999
        }
    }

    /// Why a feature failed to build, without the repeated "name:" the kernel puts in front.
    func errorText(of id: FeatureID) -> String? {
        guard let error = result?.errors[id] else { return nil }
        let parts = error.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        let text = parts.count == 2 && parts[0].lowercased() == featureKindWord(id) ? parts[1] : error
        var inSketch = false
        if case .sketch? = document.features.first(where: { $0.id == id })?.kind { inSketch = true }
        return FeatureErrorWords.plain(text, canPickAgain: canPickAgain(id), inSketch: inSketch)
    }

    private func featureKindWord(_ id: FeatureID) -> String {
        document.features.first { $0.id == id }?.typeName.lowercased() ?? ""
    }

    /// Esc while a step is sized: a new one goes again, as its Cancel button has it; one that was there is just done with.
    func leaveFeatureEdit() {
        newFeature != nil ? cancelNewFeature() : finishFeatureEdit()
    }

    /// Cancel on a feature that was just created: take it out again (and show its sketches again).
    func cancelNewFeature() {
        guard let id = newFeature, let before = documentBeforeNewFeature else { return finishFeatureEdit() }
        let name = featureName(id), brought = newFeatureBrought, parameters = newFeatureParameters
        mutate("Cancel \(name)") { doc in
            doc.features.removeAll { $0.id == id || brought.contains($0.id) }
            for body in brought {
                doc.bodyNames[body] = nil; doc.bodyColors[body] = nil; doc.bodyMaterials[body] = nil
                doc.bodyRoughness[body] = nil; doc.bodyOpacity[body] = nil; doc.bodyFilaments[body] = nil
                doc.referenceBodies.remove(body)
            }
            // The parameters it came with, unless something else uses one by now.
            let unused = parameters.filter { doc.users(ofParameter: $0).allSatisfy(parameters.contains) }
            doc.parameters.removeAll { unused.contains($0.name) }
            doc.hidden = before.hidden
            doc.rollback = before.rollback
        }
        newFeature = nil
        selectedFeature = nil
        selection = []
    }
}
