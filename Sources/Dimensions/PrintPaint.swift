// Print ▸ Paint and Print's Colours: what is different in one place of a body when it prints. A face in another colour, rough, ironed or
// without support; another colour from a height on; a body printed as an inlay in another; which filament prints which colour, and what
// the changes cost. It all goes to Bambu Studio in the 3MF file; the design is not changed.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import CADCore
import CADKernel
import SwiftUI
import simd

/// What a click on a face does while Paint is on.
enum PaintBrush: Hashable {
    case color(BodyColor), fuzzy, ironed, open, noSupport, support, plain

    var words: String {
        switch self {
        case .color: "print it in this colour"
        case .fuzzy: "make it rough"
        case .ironed: "iron it smooth"
        case .open: "leave its infill open"
        case .noSupport: "keep supports off it"
        case .support: "always support it"
        case .plain: "clear it"
        }
    }
}

/// One drawn piece of a body in Print: which one on the plates it belongs to, and its colour when that is not the body's.
struct PrintPart: Equatable {
    var placed: Int
    var color: BodyColor?
}

extension DocumentModel {
    // MARK: painting faces

    func startPainting(_ brush: PaintBrush) {
        if pickingSideDown { endSideDownPick() }
        endFitSpotPick()
        if arrangingPlate { toggleArrangingPlate() }
        if pendingTool != nil { cancelTool() }
        selection = []
        paintBrush = brush
        paintNote = nil
        overlayRevision += 1
    }

    /// The toolbar's button: opens the brushes, or puts the brush down that is in the hand.
    func togglePaint(_ on: Bool) {
        if on, paintBrush != nil { return endPainting() }
        showPaint = on
    }

    func endPainting() {
        guard paintBrush != nil else { return }
        paintBrush = nil
        paintNote = nil
        overlayRevision += 1
    }

    var paintPrompt: String { paintNote ?? "Click a face to \(paintBrush?.words ?? "")" }

    /// A click on a face; the same brush on the same face again takes it off.
    func paintFace(_ pick: PickID?) {
        guard let brush = paintBrush, let pick, let ref = faceRef(pick) else { return }
        paintNote = nil
        if case .color(let c) = brush {
            setFaceColor(document.faceAppearance[ref.body]?[ref.face]?.color == c ? nil : c, of: [ref])
            return
        }
        var p = document.printChoices.paint(of: ref.body, face: ref.face)
        switch brush {
        case .fuzzy: p.fuzzy.toggle()
        case .ironed:
            guard let up = wayUp(of: ref), up > 0.999 else {
                paintNote = "Only a flat face that looks straight up can be ironed. Click another"
                return
            }
            p.ironed.toggle()
        case .open:
            guard let up = wayUp(of: ref), abs(up) > 0.999 else {
                paintNote = "Only a flat face that prints lying down can be left open, as walls close the others. Click another"
                return
            }
            guard p.open || result?.body(ref.body).flatMap({ try? $0.faceOutline(ref.face, offset: -FacePaint.openRim) }) != nil else {
                paintNote = "That face is too small: \(String(format: "%g", FacePaint.openRim)) mm stay solid all round. Click another"
                return
            }
            p.open.toggle()
        case .noSupport: p.support = p.support == .never ? nil : .never
        case .support: p.support = p.support == .always ? nil : .always
        case .plain:
            p = FacePaint(body: ref.body, face: ref.face)
            if document.faceAppearance[ref.body]?[ref.face]?.color != nil { setFaceColor(nil, of: [ref]) }
        case .color: break
        }
        setPrintChoice("Paint") { $0.setPaint(p) }
    }

    /// How much a flat face looks up as it prints: 1 straight up, -1 on the bed. Nil for a curved one.
    private func wayUp(of ref: FaceRef) -> Double? {
        guard let pose = printScene?.pose(of: ref.body), let frame = try? result?.body(ref.body)?.faceFrame(ref.face) else { return nil }
        return pose.turn.act(simd_normalize(frame.normal)).z
    }

    /// The painted faces of the bodies there are.
    var facePaint: [FacePaint] {
        (document.printChoices.facePaint ?? []).filter { p in meshes.contains { $0.id == p.body && $0.mesh.faceNames.contains(p.face) } }
    }

    /// While Paint is on with something other than a colour: what each painted face has, as a tint.
    func paintLooks(for visible: [BodyMesh]) -> [[Int: Renderer.FaceLook]]? {
        guard workspace == .print, let brush = paintBrush else { return nil }
        if case .color = brush { return nil }
        return visible.map { m in
            var out: [Int: Renderer.FaceLook] = [:]
            for p in document.printChoices.facePaint ?? [] where p.body == m.id {
                guard let n = m.mesh.faceNames.firstIndex(of: p.face) else { continue }
                let tint: SIMD4<Float> = p.support == .never ? SIMD4(0.95, 0.35, 0.3, 1) : p.support == .always ? SIMD4(0.3, 0.75, 0.4, 1)
                    : p.open ? SIMD4(0.95, 0.7, 0.25, 1) : p.fuzzy ? SIMD4(0.65, 0.45, 0.9, 1) : SIMD4(0.25, 0.65, 0.95, 1)
                out[n] = Renderer.FaceLook(color: tint, material: 0, roughness: -1)
            }
            return out
        }
    }

    // MARK: colours by height

    /// The colour a body prints in from the bed on. Nil: whatever is loaded.
    func printColor(of body: FeatureID) -> BodyColor? { document.bodyColors[body] ?? document.bodyColors[Regenerator.rootBody(body)] }

    /// How high a body stands as it prints.
    func printHeight(of body: FeatureID) -> Double? {
        guard let scene = printScene, let i = scene.ids.firstIndex(of: body) else { return nil }
        return scene.placedSizes[i].z
    }

    /// The nearest height at which a layer ends. The first layer is as high as the others here.
    func layerEnd(_ height: Double) -> Double {
        let layer = printProcess?.layerHeight ?? printLayerHeight
        return ((max(1, (height / layer).rounded()) * layer) * 1000).rounded() / 1000
    }

    /// Another colour from half its height on, for the user to move.
    func addColorChange(to body: FeatureID) {
        guard let height = printHeight(of: body) else { return }
        let had = document.printChoices.colorChanges(of: body)
        let from = had.last?.height ?? 0, last = had.last?.color ?? printColor(of: body)
        let next = BodyColor(hex: last?.hex == "#FFFFFF" ? "#1A1A1A" : "#FFFFFF")!
        let change = ColorChange(body: body, height: layerEnd((from + height) / 2), color: next)
        // What is under it needs a colour too, or both would be on the first filament.
        mutate("Change Colour at a Height") { doc in
            doc.printChoices.add(change)
            if self.printColor(of: body) == nil { doc.bodyColors[body] = BodyColor(hex: next.hex == "#1A1A1A" ? "#FFFFFF" : "#1A1A1A")! }
        }
        printLayoutChanged()
    }

    func replace(_ old: ColorChange, with new: ColorChange) {
        guard old != new else { return }
        mutate("Colour Change") { $0.printChoices.remove(old); $0.printChoices.add(new) }
        printLayoutChanged()
    }

    func removeColorChange(_ change: ColorChange) {
        mutate("Remove Colour Change") { $0.printChoices.remove(change) }
        printLayoutChanged()
    }

    // MARK: layers by height, and vases

    /// Thinner layers in the upper half of a body, for the user to move.
    func addLayerRange(to body: FeatureID) {
        guard let height = printHeight(of: body) else { return }
        let usual = printProcess?.layerHeight ?? printLayerHeight, fine = Self.printLayerHeights.filter { $0 < usual - 0.001 }.max() ?? usual
        setPrintChoice("Layer Height") { $0.add(LayerRange(body: body, from: layerEnd(height / 2), to: height, layer: fine)) }
    }

    func replace(_ old: LayerRange, with new: LayerRange) {
        guard old != new, new.to > new.from, new.from >= 0 else { return }
        setPrintChoice("Layer Height") { $0.remove(old); $0.add(new) }
    }

    /// Why what is on the plates can't be printed as a vase, one wall that winds up. Nil when it can.
    var vaseProblem: String? {
        guard let scene = printScene else { return nil }
        if let kept = vaseCache, kept.key == scene.key { return kept.problem }
        func look() -> String? {
            if Set(scene.plates.plate).count < scene.plates.bodies.count { return "Bambu Studio prints one vase on a plate. Hide the others, or make one copy." }
            for (i, id) in scene.placedIDs.enumerated() {
                guard let box = scene.box(i), let mesh = meshes.first(where: { $0.id == id })?.mesh.moved(scene.plates.bodies[i].pose) else { continue }
                for k in 0..<24 {
                    let z = box.min.z + (box.max.z - box.min.z) * (Double(k) + 0.5) / 24
                    let loops = BodySlicer.slice(mesh, axis: 2, offset: z), at = String(format: "%.0f", z - box.min.z)
                    if loops.contains(where: \.isHole) {
                        return "\(bodyName(id)) is hollow or has a hole \(at) mm up. Draw a vase solid: only its outside is printed, as one wall."
                    }
                    if loops.count > 1 { return "\(bodyName(id)) is in \(loops.count) separate parts \(at) mm up. A vase is one outline in every layer." }
                }
            }
            return nil
        }
        let problem = look()
        vaseCache = (scene.key, problem)
        return problem
    }

    // MARK: inlays

    /// The bodies printed as part of another one.
    func isInlay(_ id: FeatureID) -> Bool { document.printChoices.inlays?[id].map { host in bodies.contains { $0.id == host } } ?? false }

    /// The bodies that print together as they stand: a hinge's parts, and an inlay with the body it is in.
    func printGroups(of ids: [FeatureID]) -> [[Int]] {
        var groups = result?.printGroups(of: ids) ?? ids.indices.map { [$0] }
        for (inlay, host) in (document.printChoices.inlays ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard let a = ids.firstIndex(of: inlay), let b = ids.firstIndex(of: host), let ga = groups.firstIndex(where: { $0.contains(a) }),
                  let gb = groups.firstIndex(where: { $0.contains(b) }), ga != gb else { continue }
            groups[min(ga, gb)] = (groups[ga] + groups[gb]).sorted()
            groups.remove(at: max(ga, gb))
        }
        return groups
    }

    /// The sketch on a flat face that is selected, for an inlay of its shapes.
    var inlaySketch: (sketch: FeatureID, face: FaceRef)? {
        guard sketchSession == nil, let id = selectedFeature, let f = document.features.first(where: { $0.id == id }), case .sketch(let s) = f.kind,
              case .face(let face) = s.plane, result?.sketches[id]?.regions.isEmpty == false else { return nil }
        return (id, face)
    }

    /// Sinks the selected sketch's shapes into its face and fills them with a body in another colour: flat lettering in two colours.
    func makeInlay(depth: Double? = nil) {
        guard let (sketch, face) = inlaySketch, let built = result?.sketches[sketch],
              let refs = try? CreateExtrudeOperation.resolve([.solid], sketchID: sketch, in: built, sketchName: "The sketch", values: ParameterValues()), !refs.isEmpty else { return }
        let deep = "\(String(format: "%g", depth ?? layerEnd(0.6))) mm"
        var cut = ExtrudeFeature(sketch: sketch, profiles: refs, extent: .distance(deep), flipped: true, operation: .cut, target: face.body)
        cut.targets = [face.body]
        let fill = ExtrudeFeature(sketch: sketch, profiles: refs, extent: .distance(deep), flipped: true, operation: .newBody)
        let host = printColor(of: face.body), dark = host.map { $0.components.0 + $0.components.1 + $0.components.2 < 1.5 } ?? false
        mutate("Colour Inlay") { doc in
            let a = UUID().uuidString, b = UUID().uuidString
            doc.addFeature(Feature(id: a, name: "Inlay Pocket", .extrude(cut)))
            doc.addFeature(Feature(id: b, name: "Inlay", .extrude(fill)))
            doc.hidden.insert(sketch)
            doc.bodyNames[b] = "Inlay"
            doc.bodyColors[b] = BodyColor(hex: dark ? "#FFFFFF" : "#1A1A1A")!
            if host == nil { doc.bodyColors[face.body] = BodyColor(hex: "#E6E4DE")! }
            doc.printChoices.inlays = (doc.printChoices.inlays ?? [:]).merging([b: face.body]) { $1 }
        }
    }

    // MARK: filaments

    /// The colours on the plates by filament, the first one first, as the file will have them. A filament nothing is printed with is nil.
    var printSlots: [BodyColor?] {
        guard let scene = printScene else { return [] }
        return ThreeMF.slots(scene.ids.flatMap { usedColors(of: $0) }, document.printChoices.colorSlots ?? [:])
    }

    private func usedColors(of id: FeatureID) -> [BodyColor] {
        let faces = faceColors(of: id)
        return (printColor(of: id).map { [$0] } ?? []) + faces.keys.sorted().map { faces[$0]! } + document.printChoices.colorChanges(of: id).map(\.color)
    }

    /// Puts a colour on a filament; the colour that was there takes the old one's place.
    func setSlot(_ slot: Int, of color: BodyColor) {
        let now = printSlots
        guard let old = now.firstIndex(of: color), old != slot - 1 else { return }
        var chosen: [String: Int] = [:]
        for (n, c) in now.enumerated() { if let c { chosen[c.hex] = n + 1 } }
        if now.indices.contains(slot - 1), let other = now[slot - 1] { chosen[other.hex] = old + 1 }
        chosen[color.hex] = slot
        setPrintChoice("Filament Slot") { $0.colorSlots = chosen }
    }

    /// What changing between the colours costs, by the app's own count. Bambu Studio's is used when it has sliced the plates.
    var colorCost: ColorCost {
        guard let scene = printScene else { return ColorCost() }
        let slots = printSlots, layer = printProcess?.layerHeight ?? printLayerHeight
        guard slots.compactMap({ $0 }).count > 1 else { return ColorCost() }
        func slot(_ c: BodyColor?) -> Int { c.flatMap { slots.firstIndex(of: $0) } ?? 0 }
        var spans = [[(filament: Int, from: Double, to: Double)]](repeating: [], count: scene.plates.count)
        for (i, id) in scene.placedIDs.enumerated() {
            guard let box = scene.box(i), let mesh = meshes.first(where: { $0.id == id })?.mesh else { continue }
            var from = box.min.z, color = printColor(of: id)
            for c in document.printChoices.colorChanges(of: id) where box.min.z + c.height < box.max.z {
                spans[scene.plates.plate[i]].append((slot(color), from, box.min.z + c.height))
                from = box.min.z + c.height; color = c.color
            }
            spans[scene.plates.plate[i]].append((slot(color), from, box.max.z))
            for (face, c) in faceColors(of: id) {
                guard let n = mesh.faceNames.firstIndex(of: face), let room = ThreeMF.box(of: mesh.moved(scene.plates.bodies[i].pose), where: { $0 == n }) else { continue }
                // A flat top or bottom is coloured as deep as its solid layers.
                let flat = room.max.z - room.min.z < Float(layer), up = Double(room.min.z) > (box.min.z + box.max.z) / 2
                spans[scene.plates.plate[i]].append((slot(c), Double(room.min.z) - (flat && up ? 1 : 0), Double(room.max.z) + (flat && !up ? 1 : 0)))
            }
        }
        return spans.map { ColorCost(spans: $0, layer: layer) }.reduce(ColorCost(), +)
    }

    /// The changes in Bambu Studio's own slice. Nil until it is there.
    var slicedColorChanges: ColorCost? {
        guard let e = currentEstimate, let changes = e.filamentChanges else { return nil }
        return ColorCost(changes: changes, grams: e.purgedGrams)
    }

    // MARK: drawing it

    /// The colours these bodies change to on the way up, for the Render view's printed look: their heights are over the bed, whichever
    /// way the body lies in the design. Empty when none changes.
    func colorBands(for shown: [BodyMesh]) -> [ColorBands?] {
        guard document.printChoices.colorChanges?.isEmpty == false, let scene = printScene else { return [] }
        let bands = shown.map { m -> ColorBands? in
            let own = document.printChoices.colorChanges(of: m.id).filter { $0.height > 0 }
            guard !own.isEmpty, let i = scene.ids.firstIndex(of: m.id) else { return nil }
            let up = SIMD3<Float>(simd_act(scene.flat[i].pose.turn.inverse, SIMD3(0, 0, 1)))
            var low = Float.infinity, high = -Float.infinity
            for k in stride(from: 0, to: m.mesh.positions.count - 2, by: 3) {
                let z = simd_dot(SIMD3(m.mesh.positions[k], m.mesh.positions[k + 1], m.mesh.positions[k + 2]), up)
                low = min(low, z)
                high = max(high, z)
            }
            let steps = own.filter { low + Float($0.height) < high }.map { c -> ColorBands.Step in
                let (r, g, b) = c.color.components
                return ColorBands.Step(height: Float(c.height), color: SIMD4(Float(r), Float(g), Float(b), 1))
            }
            return steps.isEmpty ? nil : ColorBands(up: up, low: low, steps: steps)
        }
        return bands.contains { $0 != nil } ? bands : []
    }

    /// The colours of what is drawn, in its order.
    var shownColors: [BodyColor?] {
        let shown = visibleMeshes
        guard workspace == .print, let parts = printMeshCache?.parts, parts.count == shown.count else { return shown.map { displayColor(of: $0.id) } }
        return zip(shown, parts).map { colorPreview == nil ? $1.color ?? displayColor(of: $0.id) : displayColor(of: $0.id) }
    }
}

extension Mesh {
    /// What of the mesh is between two heights. It stays open where it is cut.
    func between(_ low: Float, _ high: Float) -> Mesh {
        var out = Mesh(positions: [], normals: [], indices: [], triangleFace: [], segments: [], segmentEdge: [], faceNames: faceNames, edgeNames: edgeNames)
        typealias Corner = (p: SIMD3<Float>, n: SIMD3<Float>)
        func corner(_ i: Int) -> Corner {
            (SIMD3(positions[3 * i], positions[3 * i + 1], positions[3 * i + 2]), SIMD3(normals[3 * i], normals[3 * i + 1], normals[3 * i + 2]))
        }
        /// The part of a polygon on one side of a height.
        func clip(_ poly: [Corner], at z: Float, above: Bool) -> [Corner] {
            var kept: [Corner] = []
            for (k, a) in poly.enumerated() {
                let b = poly[(k + 1) % poly.count]
                let da = above ? a.p.z - z : z - a.p.z, db = above ? b.p.z - z : z - b.p.z
                if da >= 0 { kept.append(a) }
                if (da > 0 && db < 0) || (da < 0 && db > 0) {
                    let t = da / (da - db)
                    kept.append((a.p + t * (b.p - a.p), a.n + t * (b.n - a.n)))
                }
            }
            return kept
        }
        for t in 0..<indices.count / 3 {
            let tri = (0..<3).map { corner(Int(indices[3 * t + $0])) }
            let zs = tri.map(\.p.z), lo = zs.min()!, hi = zs.max()!
            // A flat triangle right on a height belongs to what is under it.
            if hi < low || lo > high || (lo == hi && lo == low && low > -.greatestFiniteMagnitude) { continue }
            var poly = tri
            if lo < low { poly = clip(poly, at: low, above: true) }
            if hi > high { poly = clip(poly, at: high, above: false) }
            guard poly.count >= 3 else { continue }
            let first = UInt32(out.positions.count / 3)
            for c in poly { out.positions += [c.p.x, c.p.y, c.p.z]; out.normals += [c.n.x, c.n.y, c.n.z] }
            for k in 1..<poly.count - 1 {
                out.indices += [first, first + UInt32(k), first + UInt32(k + 1)]
                out.triangleFace.append(triangleFace[t])
            }
        }
        for s in 0..<segments.count / 6 {
            var a = SIMD3(segments[6 * s], segments[6 * s + 1], segments[6 * s + 2]), b = SIMD3(segments[6 * s + 3], segments[6 * s + 4], segments[6 * s + 5])
            if max(a.z, b.z) < low || min(a.z, b.z) > high { continue }
            func at(_ z: Float) -> SIMD3<Float> { a + (z - a.z) / (b.z - a.z) * (b - a) }
            let from = a.z < low ? at(low) : a.z > high ? at(high) : a, to = b.z < low ? at(low) : b.z > high ? at(high) : b
            a = from; b = to
            out.segments += [a.x, a.y, a.z, b.x, b.y, b.z]
            out.segmentEdge.append(segmentEdge[s])
        }
        return out
    }
}

/// Print ▸ Paint's panel: choose a brush, then click faces.
struct PaintPanel: View {
    @Bindable var model: DocumentModel
    let close: () -> Void
    @State private var color = Color(red: 0.04, green: 0.48, blue: 1)

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space5) {
            Text("Paint Faces").font(.headline)
            Text("Choose a brush, then click faces. Click a face again to take it off. Bambu Studio gets it with the part.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                ColorPicker("Colour", selection: $color, supportsOpacity: false)
                Spacer()
                Button("Paint") { start(.color(Self.bodyColor(color))) }.controlSize(.small)
            }
            Divider()
            row("Rough", "Fuzzy skin: hides layer lines and grips better", .fuzzy)
            row("Ironed", "Smooths a flat top, and takes longer", .ironed)
            row("Open Gyroid", "No solid skin: light, and air goes through. Weaker", .open)
            row("No Support","Keeps supports off this face", .noSupport)
            row("Support", "Supports it even when supports are only where painted", .support)
            Divider()
            row("Clear", "Back to how the rest is printed", .plain)
            let count = model.facePaint.count
            if count > 0 { Text("\(count) face\(count == 1 ? " is" : "s are") printed differently.").font(.caption).foregroundStyle(.secondary) }
        }
    }

    static func bodyColor(_ c: Color) -> BodyColor {
        let n = NSColor(c).usingColorSpace(.sRGB) ?? .white
        return BodyColor(red: Double(n.redComponent), green: Double(n.greenComponent), blue: Double(n.blueComponent))
    }

    private func start(_ brush: PaintBrush) { close(); model.startPainting(brush) }

    private func row(_ title: String, _ about: String, _ brush: PaintBrush) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                Text(about).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: DS.Spacing.space4)
            Button(brush == .plain ? "Clear" : "Paint") { start(brush) }.controlSize(.small).accessibilityLabel(title)
        }
    }
}

/// Print's section about colours.
struct PrintColorRows: View {
    @Bindable var model: DocumentModel

    var body: some View {
        let slots = model.printSlots, used = slots.compactMap { $0 }
        ForEach(used, id: \.hex) { c in
            HStack(spacing: DS.Spacing.space4) {
                Circle().fill(c.color).overlay { Circle().strokeBorder(Color.primary.opacity(0.18)) }.frame(width: 14, height: 14)
                Text(c.hex).monospaced().font(.callout)
                Spacer()
                Picker("Filament for \(c.hex)", selection: Binding(get: { (slots.firstIndex(of: c) ?? 0) + 1 }, set: { model.setSlot($0, of: c) })) {
                    ForEach(1...max(4, slots.count), id: \.self) { Text("Filament \($0)").tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .help("Which filament in Bambu Studio's list prints this colour. The list's order is usually the order of the AMS slots")
            }
        }
        ForEach(model.printBodies) { body in
            ForEach(model.document.printChoices.colorChanges(of: body.id), id: \.self) { change in
                ColorChangeRow(model: model, change: change, title: model.printBodies.count > 1 ? body.name : "From")
            }
        }
        let bodies = model.printBodies.filter { !model.isInlay($0.id) }
        if bodies.count == 1, let only = bodies.first {
            Button("Change Colour at a Height") { model.addColorChange(to: only.id) }
                .help("Prints the body in another colour from that height on. It costs one filament change")
        } else if bodies.count > 1 {
            Menu("Change Colour at a Height") { ForEach(bodies) { b in Button(b.name) { model.addColorChange(to: b.id) } } }
                .help("Prints a body in another colour from that height on. It costs one filament change")
        }
        if used.count > 1 {
            let real = model.slicedColorChanges, cost = real ?? model.colorCost
            LabeledContent("Filament changes", value: "\(real == nil ? "About " : "")\(cost.changes)")
            if cost.changes > 0 {
                LabeledContent("Thrown away for them", value: "About \(PrintCheckPanel.gramsText(cost.grams))")
                if real == nil { LabeledContent("Extra time", value: "About \(PrintEstimate.timeText(cost.seconds))") }
            }
            if cost.changes > 40 {
                Text("Colours side by side change in every layer. Colours above each other change once, so lay the coloured face flat on the bed or on top, or change at a height.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Ironing, vases and layers of another height, under Print's other settings.
struct PrintSpecialRows: View {
    let model: DocumentModel

    var body: some View {
        let chosen = model.document.printChoices, bodies = model.printBodies.filter { !model.isInlay($0.id) }
        Picker("Ironing", selection: Binding(get: { chosen.ironing }, set: { v in model.setPrintChoice("Ironing") { $0.ironing = v } })) {
            Text("As in Bambu Studio").tag(Bool?.none)
            Divider()
            Text("Flat tops").tag(Bool?.some(true))
            Text("Off").tag(Bool?.some(false))
        }
        .help("The hot nozzle goes over every flat top once more, which makes it smooth and takes longer. For one face only, use Paint")
        Toggle("Vase", isOn: Binding(get: { chosen.vase == true }, set: { v in model.setPrintChoice("Vase") { $0.vase = v ? true : nil } }))
            .help("One wall that winds up without a seam, with a solid bottom and no top. Draw the vase solid")
        if chosen.vase == true {
            if let problem = model.vaseProblem {
                PanelMessage(problem + " Until then it is printed the normal way, and the numbers here are for that.") {
                    Button("Turn Vase Off") { model.setPrintChoice("Vase") { $0.vase = nil } }
                }
            } else {
                Text("The numbers here are for a vase: one wall, no infill and no supports. Turn on Spiral vase in Bambu Studio too (Others ▸ Special mode). It is a setting for the whole plate, so the file can't bring it along.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        ForEach(bodies) { body in
            ForEach(chosen.layerRanges(of: body.id), id: \.self) { range in
                LayerRangeRow(model: model, range: range, title: bodies.count > 1 ? body.name : "Layers")
            }
        }
        if bodies.count == 1, let only = bodies.first {
            Button("Other Layers Between Two Heights") { model.addLayerRange(to: only.id) }
                .help("Thin layers only where they show, as on a rounded top, and thick ones for the rest")
        } else if bodies.count > 1 {
            Menu("Other Layers Between Two Heights") { ForEach(bodies) { b in Button(b.name) { model.addLayerRange(to: b.id) } } }
                .help("Thin layers only where they show, as on a rounded top, and thick ones for the rest")
        }
    }
}

private struct LayerRangeRow: View {
    let model: DocumentModel
    let range: LayerRange
    let title: String

    var body: some View {
        // Two lines: on one, the column is too narrow and the words are squeezed to a letter's width.
        VStack(alignment: .leading, spacing: DS.Spacing.space3) {
            HStack(spacing: DS.Spacing.space3) {
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
                Picker("Layer height", selection: Binding(get: { range.layer }, set: { v in change { $0.layer = v } })) {
                    ForEach(DocumentModel.printLayerHeights, id: \.self) { Text(String(format: "%g mm", $0)).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                Button { model.setPrintChoice("Layer Height") { $0.remove(range) } } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .help("Print these layers like the others")
                    .accessibilityLabel("Remove layer range")
            }
            HStack(spacing: DS.Spacing.space3) {
                Text("from")
                field("From", range.from) { $0.from = $1 }
                Text("to")
                field("To", range.to) { $0.to = $1 }
                Text("mm up")
            }
            .foregroundStyle(.secondary)
            .fixedSize()
        }
    }

    private func change(_ edit: (inout LayerRange) -> Void) {
        var r = range
        edit(&r)
        model.replace(range, with: r)
    }

    private func field(_ name: String, _ value: Double, _ set: @escaping (inout LayerRange, Double) -> Void) -> some View {
        NumberField(title: name, value: Binding(get: { value }, set: { v in change { set(&$0, v) } }), live: false)
            .labelsHidden()
            .frame(width: 46)
            .multilineTextAlignment(.trailing)
    }
}

private struct ColorChangeRow: View {
    let model: DocumentModel
    let change: ColorChange
    let title: String

    var body: some View {
        let top = model.printHeight(of: change.body) ?? change.height
        HStack(spacing: DS.Spacing.space4) {
            Text(title).lineLimit(1)
            NumberField(title: "Height", value: Binding(get: { change.height }, set: { h in
                var c = change
                c.height = h
                model.replace(change, with: c)
            }), limit: { model.layerEnd($0) }, live: false)
                .labelsHidden()
                .frame(width: 52)
                .multilineTextAlignment(.trailing)
            Text("mm up")
            Spacer(minLength: 0)
            ColorPicker("Colour from there", selection: Binding(get: { change.color.color }, set: { v in
                var c = change
                c.color = PaintPanel.bodyColor(v)
                model.replace(change, with: c)
            }), supportsOpacity: false)
                .labelsHidden()
            Button { model.removeColorChange(change) } label: { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .help("Take this colour change away")
                .accessibilityLabel("Remove colour change")
        }
        .help("Snaps to the end of a layer")
        if change.height >= top { PanelMessage("\(model.bodyName(change.body)) is only \(String(format: "%.1f", top)) mm high as it lies, so this changes nothing.") }
    }
}
#endif
