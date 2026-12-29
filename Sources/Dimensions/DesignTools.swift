// The Design toolbar's tools: what each one needs, how it asks for it, and the feature it creates.
//
// A tool runs straight away when the selection already has what it needs. Otherwise it waits
// (`pendingTool`): the cursor says what to pick, clicks go to the tool, Return accepts defaults
// (a revolve's axis, a loft's sections, fillet edges) and Esc cancels.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import simd

enum DesignTool: String, CaseIterable, Identifiable, Sendable {
    case extrude = "Extrude", revolve = "Revolve", sweep = "Sweep", twistSweep = "Twist Sweep", loft = "Loft", rib = "Rib", hole = "Hole", bolt = "Add Bolt"
    case box = "Box", cylinder = "Cylinder", sphere = "Sphere", torus = "Torus", coil = "Coil", pipe = "Pipe"
    case fillet = "Fillet", chamfer = "Chamfer", thread = "Thread", move = "Move", scale = "Scale", combine = "Combine", split = "Cut Body Apart", layOnFloor = "Lay on Floor"
    case plane = "Plane", planeAlongPath = "Plane Along Path", planeAtAngle = "Plane at Angle", mirror = "Mirror", pattern = "Pattern", shell = "Shell", draft = "Draft", canvas = "Canvas"
    case project = "Project"
    case snapLid = "Snap Lid", hinge = "Hinge", screwPost = "Screw Post", printShape = "Print Shape"
    case measure = "Measure", sectionAnalysis = "Section Analysis"

    /// What pinned toolbar buttons and custom keys are saved by: the name a tool had first, so renaming one keeps them.
    var id: String { self == .split ? "Split Body" : rawValue }

    /// Makes a body of each loose piece of a body. Not "Split", which is the workspace that cuts a part to fit the printer.
    static let separateTitle = "Separate Loose Pieces"
    /// The Canvas tool where there is room to say what a canvas is.
    static let canvasMenuTitle = "Canvas (Reference Image)…"

    /// Toolbar and menu groups: shapes built from sketches, ready-made primitives, and tools that
    /// change an existing body.
    static let shapes: [DesignTool] = [.extrude, .revolve, .sweep, .twistSweep, .loft, .rib, .pipe]
    static let primitives: [DesignTool] = [.box, .cylinder, .sphere, .torus, .coil]
    static let modifiers: [DesignTool] = [.fillet, .chamfer, .hole, .bolt, .thread, .shell, .draft, .project, .move, .scale, .layOnFloor, .combine, .split, .snapLid, .hinge, .screwPost, .printShape]
    /// What holds printed parts together, put on the parts there are: in the Modify menu, and a group of their own in the toolbar.
    static let fittings: [DesignTool] = [.bolt, .snapLid, .hinge, .screwPost, .printShape]
    /// Construction planes, copies of bodies, and reference images.
    static let construct: [DesignTool] = [.plane, .planeAtAngle, .planeAlongPath, .mirror, .pattern, .canvas]
    /// Tools that read the model without changing it.
    static let inspect: [DesignTool] = [.measure, .sectionAnalysis]

    /// The name of one of the app's own tool icons (see ToolGlyphs.swift), not an SF Symbol.
    var symbol: String {
        switch self {
        case .extrude: return "extrude"
        case .revolve: return "revolve"
        case .sweep: return "sweep"
        case .twistSweep: return "rotate-3d"
        case .loft: return "layers-2"
        case .rib: return "square-split-horizontal"
        case .hole: return "hole"
        case .bolt: return "bolt-and-nut"
        case .snapLid: return "snap-lid"
        case .hinge: return "hinge"
        case .screwPost: return "screw-post"
        case .printShape: return "print-shape"
        case .box: return "cuboid"
        case .cylinder: return "cylinder"
        case .sphere: return "globe"
        case .torus: return "torus"
        case .coil: return "orbit"
        case .pipe: return "waypoints"
        case .fillet: return "fillet"
        case .chamfer: return "chamfer"
        case .thread: return "thread"
        case .move: return "move"
        case .scale: return "scaling"
        case .combine: return "combine"
        case .split: return "split-body"
        case .layOnFloor: return "lay-on-floor"
        case .plane: return "plane"
        case .planeAlongPath: return "plane-along-path"
        case .planeAtAngle: return "plane-at-angle"
        case .mirror: return "flip-horizontal-2"
        case .pattern: return "pattern"
        case .shell: return "shell"
        case .draft: return "draft"
        case .canvas: return "image"
        case .project: return "project"
        case .measure: return "ruler"
        case .sectionAnalysis: return "section-analysis"
        }
    }

    /// The single-letter shortcut in the Create and Modify menus (as in Fusion: E extrude, F fillet,
    /// H hole, M move). While sketching, the letters pick sketch tools instead. The user can change it
    /// (see Shortcuts.swift); this is what it starts as.
    var defaultKey: Character {
        switch self {
        case .extrude: return "e"
        case .revolve: return "r"
        case .sweep: return "w"
        case .twistSweep: return "w"  // with ⇧ (see defaultModifiers): every plain letter is taken
        case .loft: return "l"
        case .rib: return "b"
        case .pipe: return "p"
        case .box: return "x"
        case .cylinder: return "y"
        case .sphere: return "g"
        case .torus: return "u"
        case .coil: return "k"
        case .fillet: return "f"
        case .chamfer: return "c"
        case .thread: return "d"
        case .hole: return "h"
        case .bolt: return "b"  // with ⇧ (see defaultModifiers): every plain letter is taken
        case .snapLid: return "c"  // with ⇧ too (C for click, or cover)
        case .hinge: return "h"  // with ⇧ too
        case .screwPost: return "p"  // with ⇧ too
        case .printShape: return "g"  // with ⇧ too (G for grip)
        case .shell: return "s"
        case .draft: return "d"  // with ⇧ (see defaultModifiers): every plain letter is taken
        case .move: return "m"
        case .scale: return "z"
        case .combine: return "j"
        case .split: return "s"  // with ⇧ (see defaultModifiers): every plain letter is taken
        case .layOnFloor: return "l"  // with ⇧ too (L for lay)
        case .plane: return "n"
        case .planeAtAngle: return "r"  // with ⇧ (see defaultModifiers): every plain letter is taken
        case .planeAlongPath: return "n"  // with ⇧ (see defaultModifiers): every plain letter is taken
        case .mirror: return "q"
        case .pattern: return "t"
        case .canvas: return "v"
        case .project: return "o"
        case .measure: return "i"
        case .sectionAnalysis: return "a"  // with ⇧ (see defaultModifiers): every plain letter is taken
        }
    }

    /// Held with the letter by default. Every plain letter has a tool (or Appearance), so a tool added since has ⇧ with one.
    var defaultModifiers: KeyChord.Modifiers { self == .bolt || self == .draft || self == .split || self == .layOnFloor || self == .sectionAnalysis || self == .twistSweep || self == .planeAlongPath || self == .planeAtAngle || Self.fittings.contains(self) ? .shift : [] }

    /// The tooltip: the name, its current shortcut, and what the tool does.
    var help: String {
        let name = Shortcuts.label(.tool(self)).map { "\(rawValue) (\($0))" } ?? rawValue
        return "\(name): \(summary)"
    }

    private var summary: String {
        switch self {
        case .extrude: return "push a profile into a solid"
        case .revolve: return "turn a profile around an axis"
        case .sweep: return "move a profile along a path"
        case .twistSweep: return "push a profile along a straight line while it turns, for a twisted bar, a propeller or fan blade or a spiral vase"
        case .loft: return "blend between two or more profiles"
        case .rib: return "a thin wall from an open sketch line to the body"
        case .hole: return "drill a hole in a flat face"
        case .bolt: return "click a hole or a flat face to put a bolt there, with the hole, nut and washers it needs"
        case .snapLid: return "make a lid for your open box, in its shape, that clicks shut"
        case .hinge: return "join two parts that stand side by side with a hinge that prints already moving"
        case .screwPost: return "click a flat face to put a post there with a hole for a screw, up to the rim in a box"
        case .printShape: return "shapes made for 3D printing: teardrop holes, grip grooves, honeycomb, a living hinge, a ball joint, a buried nut"
        case .box: return "place a box on a plane or face"
        case .cylinder: return "place a cylinder on a plane or face"
        case .sphere: return "place a sphere on a plane or face"
        case .torus: return "place a torus on a plane or face"
        case .coil: return "place a coil spring on a plane or face"
        case .pipe: return "a round tube along sketch curves"
        case .fillet: return "round the selected edges, or every edge around a selected face"
        case .move: return "slide or turn bodies and sketches with the arrows, squares and rings, or type a distance or an angle"
        case .scale: return "make bodies and sketches bigger or smaller by a factor (bodies about the middle of them, sketches about their origins)"
        case .chamfer: return "bevel the selected edges, or every edge around a selected face"
        case .thread: return "cut a metric or inch screw thread on a shaft or in a hole"
        case .combine: return "join, cut or intersect bodies (e.g. cut text out of a plate)"
        case .split: return "divide bodies into new bodies along a plane, a face or a sketch profile"
        case .layOnFloor: return "click a flat face and the body turns and drops to the floor, that face down and flush"
        case .plane: return "a construction plane, offset or tilted from a plane or flat face, to sketch on or mirror across"
        case .planeAtAngle: return "a construction plane turned by an angle from a plane or flat face, about an axis or an edge, for sloped sketches like an angled bracket"
        case .planeAlongPath: return "a construction plane square to a sketch curve, which you slide along it to a spot on the path (for a profile to sweep, or sections to loft)"
        case .mirror: return "copy bodies across a plane, or along an axis or a straight edge"
        case .pattern: return "copy bodies in a row, around an axis or along a path"
        case .shell: return "hollow a body, leaving the picked faces open"
        case .draft: return "lean the picked faces over by a draft angle, so a mould can let go of the part"
        case .canvas: return "place a reference image on a plane or flat face, to trace over; its opacity is adjustable"
        case .project: return "throw sketch profiles, like text, onto a body so they follow its surface, raised out of it or cut into it"
        case .measure: return "click a face, an edge or a body for its size, or two for the distance and angle between them"
        case .sectionAnalysis: return "cut the bodies by a plane, a face, a sketch or a canvas to look inside them, and drag the cut in or out"
        }
    }

    var primitive: PrimitiveKind? {
        switch self {
        case .box: return .box
        case .cylinder: return .cylinder
        case .sphere: return .sphere
        case .torus: return .torus
        case .coil: return .coil
        default: return nil
        }
    }

    /// Placed by clicking a plane or a flat face (the origin planes show while it waits).
    var needsPlane: Bool { primitive != nil || self == .plane || self == .canvas }

    /// A body picked in the browser counts too (a click in the viewport picks a face or an edge).
    var acceptsWholeBody: Bool { picksBodies || self == .measure || self == .snapLid || self == .hinge }

    /// Shows the origin planes while it waits, to pick one (mirror across a plane).
    var showsPlanes: Bool { needsPlane || self == .planeAtAngle || self == .mirror || self == .split || self == .sectionAnalysis }

    /// Works on whole bodies: a click on any face picks the body (and so does a body in the browser).
    var picksBodies: Bool {
        switch self {
        case .move, .scale, .combine, .split, .mirror, .pattern: return true
        default: return false
        }
    }

    /// Whether a click on a letter picks the whole text. The tools that take a single profile pick just that one.
    var takesWholeTexts: Bool { self != .loft && self != .split && self != .sectionAnalysis }

    /// What a click can pick while this tool waits.
    func accepts(_ kind: PickID.Kind) -> Bool {
        switch self {
        case .extrude: return kind == .region || kind == .face
        case .loft: return kind == .region || kind == .sketchCurve  // the profiles, and optionally a path to follow
        case .revolve, .sweep: return kind == .region || kind == .sketchCurve
        case .twistSweep: return kind == .region
        case .rib, .pipe: return kind == .sketchCurve
        case .hole, .bolt, .thread, .snapLid, .hinge, .screwPost, .printShape: return kind == .face
        case .box, .cylinder, .sphere, .torus, .coil: return kind == .plane || kind == .face
        case .fillet, .chamfer: return kind == .edge || kind == .face  // a face: every edge around it
        case .move: return kind == .face || kind == .edge || kind == .region || kind == .sketchCurve
        case .combine: return kind == .face || kind == .edge
        case .split: return kind == .face || kind == .plane || kind == .region  // the bodies, then the plane, profile or face
        case .layOnFloor: return kind == .face  // the face that goes down
        case .scale: return kind == .face || kind == .edge || kind == .region || kind == .sketchCurve  // bodies, or sketches
        case .plane, .canvas: return kind == .plane || kind == .face
        case .planeAlongPath: return kind == .sketchCurve
        case .planeAtAngle: return kind == .plane || kind == .face || kind == .edge
        case .mirror: return kind == .face || kind == .edge || kind == .plane  // bodies, then the plane
        case .pattern: return kind == .face || kind == .edge || kind == .region || kind == .sketchCurve  // bodies (faces); the rest: the direction, axis or path
        case .shell: return kind == .face  // the faces to leave open
        case .draft: return kind == .face  // the faces to lean
        case .project: return kind == .region || kind == .face  // the profiles, and the faces they land on
        case .measure: return kind == .face || kind == .edge  // and bodies, from the browser
        case .sectionAnalysis: return kind == .plane || kind == .face || kind == .region || kind == .sketchCurve  // and sketches and canvases, from the browser
        }
    }
}

/// What the Pattern tool repeats.
enum PatternSource: String, CaseIterable {
    case bodies = "Bodies", features = "Steps"
}

extension DocumentModel {
    /// A toolbar button or menu item: run the tool now if the selection allows, or wait for picks.
    func run(_ tool: DesignTool) {
        if tool == .sectionAnalysis, motionOpen {  // Motion has it too: to see inside where two pieces clash
            makingMove = nil
        } else {
            ensureDesignWorkspace()
        }
        if tool == .canvas, sketchSession != nil {  // a picture to trace over, on the sketch's own plane
            insertImageInSketch()
            return
        }
        // Curves picked in the sketch (by dragging over them, say) are the profiles the tool starts with.
        let sketched = sketchSession != nil && tool.accepts(.region) ? profilePicksForSketchSelection() : []
        if sketchSession != nil { finishSketch(keepingView: true) }
        if !sketched.isEmpty { selection = sketched + selection.filter(\.isFace) }
        cancelSketchPlanePick()
        if pendingTool == tool {  // pressing the waiting tool again finishes it, or cancels it
            let stage = splitBodies  // Split moves on to its tool instead of finishing
            if !perform(tool, confirmed: true), splitBodies == stage { cancelTool() }
            return
        }
        pendingTool = nil
        if tool == .planeAlongPath { beginPathPlane(); return }
        if tool == .planeAtAngle { beginAnglePlane(); return }
        if !tool.acceptsWholeBody { selection.removeAll(where: \.isWholeBody) }  // a body from the browser isn't a face
        // The one shape just drawn is what Extrude is for: it asks only when there is a choice.
        if tool == .extrude, !selection.contains(where: { tool.accepts($0.kind) }) {
            let drawn = onlyShapeWaitingForSolid
            if !drawn.isEmpty {
                selection = drawn
                // It was not pointed at, so it may be out of view: what grows then has to be seen.
                if let id = sketchWaitingForSolid, let b = result?.sketches[id]?.bounds, let whole = fitBounds {
                    send(.reveal(min: SIMD3<Float>(b.min), max: SIMD3<Float>(b.max), whole: whole))
                }
            }
        }
        if perform(tool) { return }
        pendingTool = tool
        if tool.showsPlanes { sketchPlaneSize = OriginPlane.displaySize(for: sceneBounds) }
        selection = selection.filter { tool.accepts($0.kind) && accepts($0) && (!$0.isWholeBody || tool.acceptsWholeBody) }
        if tool == .measure { selection = Array(selection.prefix(2)) }
        overlayRevision += 1
    }

    /// The profiles (closed shapes) made of the curves, and the texts, selected in the sketch being edited. A text counts
    /// by its letters, not the insides of its O's and B's, as when a letter is clicked.
    func profilePicksForSketchSelection() -> [PickID] {
        guard let session = sketchSession, !session.selection.isEmpty, let built = result?.sketches[session.featureID],
              let slot = sketchSlots.firstIndex(of: session.featureID) else { return [] }
        let chosen = Set(session.selection)
        let texts = session.sketch.texts.filter { chosen.contains($0.position) || chosen.contains($0.id) }
        var picks: [PickID] = []
        var letters: [String: Set<Int>] = [:]  // per text, worked out once: it asks the kernel about every region
        for (i, region) in built.regions.enumerated() {
            if let text = built.text(ofRegion: i) {
                guard texts.contains(where: { $0.id == text.id }) else { continue }
                if letters[text.id] == nil { letters[text.id] = Set(built.letterRegions(of: text, parameters: parameterValues)) }
                if letters[text.id]?.contains(i) == true { picks.append(PickID(region: i, slot: slot + 1)) }
            } else if region.tags.split(separator: ",").allSatisfy({ chosen.contains(String($0)) }) {
                picks.append(PickID(region: i, slot: slot + 1))
            }
        }
        return picks
    }

    /// Every profile of a sketch: its closed shapes, and the letters (not the insides of the O's and B's) of its texts.
    func allProfilePicks(of sketch: FeatureID) -> [PickID] {
        guard let built = result?.sketches[sketch], let slot = sketchSlots.firstIndex(of: sketch) else { return [] }
        var letters: [String: Set<Int>] = [:]
        return built.regions.indices.filter { i in
            guard let text = built.text(ofRegion: i) else { return true }
            if letters[text.id] == nil { letters[text.id] = Set(built.letterRegions(of: text, parameters: parameterValues)) }
            return letters[text.id]?.contains(i) == true
        }.map { PickID(region: $0, slot: slot + 1) }
    }

    /// The browser's "Project Sketch": the whole sketch is picked, and the Project tool waits for the face it lands on.
    func projectSketch(_ id: FeatureID) {
        if sketchSession != nil { finishSketch(keepingView: true) }
        let picks = allProfilePicks(of: id)
        guard !picks.isEmpty else {
            alert = AlertInfo(title: "Nothing to project in \(featureName(id))",
                              message: "Project works with closed shapes and texts, and this sketch has none that can be used. Edit the sketch and close a shape, then try again.")
            return
        }
        selection = picks + selection.filter(\.isFace)  // a face picked beforehand is where they land
        run(.project)
    }

    /// The arrow beside Hole: the Hole tool with a ready-made hole's sizes. On a face already picked it is made at once.
    func startHole(_ preset: HolePreset) {
        if pendingTool == .hole { holePreset = preset; return }  // it waits already: only the kind changes
        holePreset = preset
        run(.hole)
        if pendingTool != .hole { holePreset = nil }
    }

    func cancelTool() {
        guard pendingTool != nil else { return }
        pendingTool = nil
        overlayRevision += 1
    }

    /// Return while a tool waits: create it with defaults for whatever wasn't picked.
    func confirmTool() {
        guard let tool = pendingTool else { return }
        if perform(tool, confirmed: true) { pendingTool = nil }
        overlayRevision += 1
    }

    /// Whether Return (or the Inspector's button) has enough to go on: what `perform` asks for once it is confirmed. The tools
    /// that work on a click alone (a hole, a box, a plane) never have.
    var canConfirmTool: Bool {
        guard let tool = pendingTool else { return false }
        let profiles = selectedProfiles, curves = selectedCurves
        let faces = selection.filter(\.isFace)
        if reselecting != nil { return !profiles.isEmpty }
        if repicking != nil { return selectedEdgeCount + faces.count > 0 }
        let hasBodies = !(result?.bodies.isEmpty ?? true)
        switch tool {
        case .extrude: return !profiles.isEmpty || !faces.isEmpty
        case .revolve, .twistSweep: return !profiles.isEmpty
        case .sweep: return !profiles.isEmpty && !curves.isEmpty
        case .loft: return Set(profiles.map(\.sketch)).count >= 2
        case .rib: return hasBodies && !curves.isEmpty
        case .pipe: return !curves.isEmpty
        case .thread, .shell, .draft: return !faces.isEmpty
        case .fillet, .chamfer: return selectedEdgeCount + faces.count > 0
        case .move, .scale: return !pickedBodies.isEmpty || !profiles.isEmpty || !curves.isEmpty
        case .combine: return pickedBodies.count >= 2
        case .split: return splitBodies == nil && (!pickedBodies.isEmpty || onlyBody != nil)
        case .pattern: return patternSource == .bodies ? !faceBodies.isEmpty : patternFeatures.contains(where: canRepeat)
        case .project: return !profiles.isEmpty && (!faces.isEmpty || onlyBody != nil)
        case .mirror, .layOnFloor, .hole, .bolt, .snapLid, .hinge, .screwPost, .printShape, .box, .cylinder, .sphere, .torus, .coil, .plane, .canvas,
             .planeAtAngle, .planeAlongPath, .measure, .sectionAnalysis: return false
        }
    }

    /// What that button does next.
    var confirmTitle: String {
        if reselecting != nil || repicking != nil { return "Done" }
        return pendingTool == .split ? "Next" : "OK"  // cutting a body apart goes on to what cuts it
    }

    /// A viewport click while a tool waits for input.
    func toolClick(_ tool: DesignTool, _ pick: PickID?, additive: Bool = false, single: Bool = false) {
        if tool == .measure {  // stays active: every click is a new measurement
            if pick?.isWholeBody != true || tool.acceptsWholeBody { measureClick(pick) }
            return
        }
        if tool == .bolt {  // a hole that goes through may have nothing behind it to click
            if pick?.isWholeBody != true, placeBolt(pick) { pendingTool = nil }
            overlayRevision += 1
            return
        }
        guard let pick, tool.accepts(pick.kind), !pick.isWholeBody || tool.acceptsWholeBody else { return }
        if tool == .snapLid || tool == .hinge {  // refused, it says why and waits for another click
            if tool == .snapLid ? placeSnapLid(pick) : placeHinge(pick) { pendingTool = nil }
            overlayRevision += 1
            return
        }
        if tool == .printShape {
            if placePrintShape(pick) { pendingTool = nil }
            overlayRevision += 1
            return
        }
        if tool == .pattern {
            patternClick(pick)
            // Something to repeat and an axis: nothing is missing, so the pattern is made without waiting for Return.
            if patternAxisPick != nil, perform(.pattern, confirmed: true) { pendingTool = nil }
            overlayRevision += 1
            return
        }
        if tool == .sectionAnalysis {  // one click is enough: the cut starts at once
            beginSection(from: pick)
            return
        }
        // Re-picking: only the feature's own sketch counts.
        if let id = reselecting, let source = profileSource(id) {
            let sketch = profile(of: pick)?.sketch ?? curve(of: pick)?.sketch
            guard sketch == source.sketch else { return }
        }
        if tool == .planeAtAngle { anglePlaneClick(pick); return }
        if tool == .planeAlongPath {
            if let curve = curve(of: pick) { choosePlanePath(curve) }
            return
        }
        if tool.needsPlane || tool == .hole || tool == .screwPost {
            if place(tool, on: pick) { pendingTool = nil }
            return
        }
        if tool == .thread {
            threadClick(pick, additive: additive)
            overlayRevision += 1
            return
        }
        if tool == .split, let bodies = splitBodies {  // the bodies are chosen: this click is what divides them
            if !pick.isWholeBody, let cut = splitTool(for: pick) {
                add(Feature(name: document.nextName("Cut"), .split(SplitFeature(bodies: bodies, tool: cut))))
            }
            overlayRevision += 1
            return
        }
        guard accepts(pick) else { return }
        toggle(single ? [pick] : profileGroup(of: pick))
        if tool == .extrude, additive, pick.isFace {  // more faces are coming: Return extrudes them together
            overlayRevision += 1
            return
        }
        if perform(tool) { pendingTool = nil }
        overlayRevision += 1
    }

    /// What has to be in the part before this tool has anything to pick; nil when there is something.
    private func missingFirst(for tool: DesignTool) -> String? {
        let usesSketches = tool.accepts(.region) || tool.accepts(.sketchCurve)
        // These work on a body whatever else they take.
        let worksOnABody = [DesignTool.mirror, .split, .pattern, .project, .rib].contains(tool)
        if worksOnABody || !usesSketches && !tool.showsPlanes {
            return meshes.isEmpty ? "Make a body first" : nil
        }
        if usesSketches, !tool.showsPlanes, result?.sketches.isEmpty != false, meshes.isEmpty || !tool.accepts(.face) {
            return "Draw a shape with Sketch first"
        }
        return nil
    }

    /// The instruction next to the cursor while a tool waits.
    var toolPrompt: String? {
        guard let tool = pendingTool else { return nil }
        if let first = missingFirst(for: tool) { return first }
        let profiles = selectedProfiles.count
        if let id = reselecting {
            let name = document.features.first { $0.id == id }?.name ?? tool.rawValue
            let axis = tool == .revolve ? " (and a line for the axis)" : ""
            return "Click the profiles for \(name)\(axis) · \(profiles) selected · Return to use them"
        }
        if let id = repicking {
            let name = document.features.first { $0.id == id }?.name ?? tool.rawValue
            return "Click the \(pickAgainWords(id)) for \(name) · \(selectedEdgeCount + selection.filter(\.isFace).count) selected · Return to use them"
        }
        switch tool {
        case .extrude:
            let n = selection.filter(\.isFace).count
            return n > 1 ? "⌘-click more faces, or press Return to extrude \(n) faces"
                : "Select a profile or a flat face to extrude · ⌘-click for several faces"
        case .revolve:
            return profiles == 0 ? "Select a profile to revolve" : "Select a line as the axis · Return uses the sketch's vertical axis"
        case .sweep: return profiles == 0 ? "Select the profile to sweep" : "Select the path to sweep along"
        case .twistSweep: return "Select the profile to twist along its length · Return uses \(profilesOfOneSketch) selected"
        case .loft:
            if profiles < 2 { return "Select profiles in order (\(profiles) so far)" }
            return loftPath(for: selectedProfiles.map(\.sketch)) != nil ? "Press Return to loft \(profiles) profiles along the path"
                : "Select more profiles or a curve to follow, or press Return to loft \(profiles)"
        case .rib: return "Select an open sketch curve for the rib"
        case .pipe: return "Select sketch curves for the pipe's path"
        case .hole: return "Click a face where the \(holePreset?.title ?? "hole") goes"
        case .bolt: return "Click a hole, or a flat face where the bolt goes"
        case .snapLid: return "Click the box the lid goes on"
        case .hinge: return "Click one of the two parts, on the side that faces the other"
        case .screwPost: return "Click where the post goes, like the floor of a box"
        case .printShape: return "\(printShapeStyle.title): \(printShapeStyle.prompt.prefix(1).lowercased() + printShapeStyle.prompt.dropFirst())"
        case .thread:
            let n = selection.filter(\.isFace).count
            if toolMissed { return "That face isn't round · click the side of a shaft, the wall of a hole, or a face next to one" }
            return n == 0 ? "Click the side of a shaft or the wall of a hole to thread · ⌘-click to pick several"
                : "Click another round face to add it and thread, or press Return to thread \(n) picked"
        case .box, .cylinder, .sphere, .torus, .coil:
            return "Click a plane or flat face to place the \(tool.rawValue.lowercased())"
        case .move: return "Click the bodies or sketches to move or rotate"
        case .scale: return "Click the bodies or sketches to scale"
        case .plane: return "Click the floor, front or side plane, a construction plane or a flat face to start the new plane from"
        case .planeAtAngle: return anglePlanePrompt
        case .planeAlongPath: return pathPlane?.path == nil ? "Click a sketch curve for the plane to follow" : "Drag the dot along the path, or type the position · Return to make the plane"
        case .canvas: return "Click a plane or flat face to place the image on, then choose the image"
        case .mirror:
            return pickedBodies.isEmpty ? "Click the bodies to mirror"
                : "Click more bodies, then the plane to mirror across, or a straight edge to mirror along (\(pickedBodies.count) picked)"
        case .pattern:
            if toolMissed {
                return patternMissReason ?? "That wasn't made by a projection, cut, join or hole · pick one of those, or switch to Bodies"
            }
            let axis = patternAxisPick == nil ? "" : " · picked"
            if patternChoosingAxis {
                return "Click a round or flat face or a circular edge to go round, a straight edge to go along, or a curve or profile to follow · the pattern is made as soon as you pick it"
            }
            if patternSource == .features {
                let n = patternFeatures.count
                return n == 0 ? "Click the projection, cut or hole to repeat, on the model or in the timeline"
                    : "Click more steps, then pick the axis or path, which makes the pattern · Return makes a row along X (\(n) picked)"
            }
            let n = faceBodies.count
            return n == 0 ? "Click the bodies to copy" : "Click more bodies, then pick the axis or path (a round face, edge, curve or profile), which makes the pattern · Return makes a row along X (\(n) picked)\(axis)"
        case .measure: return measurePrompt()
        case .sectionAnalysis: return sectionPrompt
        case .project:
            if profiles == 0 { return "Select the profiles to project, like the letters of a text" }
            return onlyBody != nil ? "Click the face to project onto · Return projects onto the whole body"
                                             : "Click the face to project onto"
        case .shell:
            let (n, left) = facesOfOneBody
            return n == 0 ? "Click the faces to leave open"
                : "Click more faces, or press Return to shell (\(n) open\(left > 0 ? ", \(left) on another body left out" : ""))"
        case .layOnFloor: return "Click the flat face that should lie on the floor"
        case .draft:
            let (n, left) = facesOfOneBody
            let other = left > 0 ? " · \(left) on another body left out" : ""
            switch n {
            case 0: return "Click the faces to draft · to choose the face that stays put, click it first"
            case 1: return "Click the faces to lean, or press Return to draft this one (1 picked) · the first face you click stays put\(other)"
            default: return "Click more faces, or press Return to draft (\(n) picked) · the first stays put, the other \(n - 1) lean\(other)"
            }
        case .split:
            if let bodies = splitBodies {
                return "Click the face, plane or profile to cut \(bodies.count == 1 ? "the body" : "the \(bodies.count) bodies") with"
            }
            let n = pickedBodies.count
            return n == 0 ? "Click the bodies to cut, then the plane or profile to cut them with"
                : "Click more bodies, or the plane or profile to cut with · Return to choose a face instead (\(n) picked)"
        case .combine:
            let n = pickedBodies.count
            return n == 0 ? "Click the body to cut from, join to or intersect with"
                : "Click the bodies to combine with it, then press Return (\(n - 1) picked)"
        case .fillet, .chamfer:
            let n = selectedEdgeCount, f = selection.filter(\.isFace).count
            if n + f == 0 { return "Select edges or faces to \(tool.rawValue.lowercased())" }
            let picked = [n > 0 ? "\(n) edge\(n == 1 ? "" : "s")" : nil, f > 0 ? "\(f) face\(f == 1 ? "" : "s")" : nil].compactMap { $0 }
            return "Select more, or press Return (\(picked.joined(separator: ", ")))"
        }
    }

    // MARK: picks a step can't take

    /// What was picked and can't go into the step about to be made, in words for its note; nil when everything goes in. A step takes
    /// profiles of one sketch (the first one picked), and `faces` are left out of a step made from profiles.
    func leftOutNote(profilesOf sketch: FeatureID, faces: Int = 0) -> String? {
        let others = selectedProfiles.filter { $0.sketch != sketch }
        var left: [String] = []
        if !others.isEmpty {
            let sketches = Set(others.map(\.sketch))
            left.append("\(others.count) \(others.count == 1 ? "profile" : "profiles") of \(sketches.count == 1 ? featureName(others[0].sketch) : "other sketches")")
        }
        if faces > 0 { left.append("\(faces) \(faces == 1 ? "face" : "faces")") }
        guard !left.isEmpty else { return nil }
        return "Made from \(featureName(sketch)) only. Left out: \(left.joined(separator: " and ")). Make another step for the rest."
    }

    /// The same for a step that works on one body: the faces picked on others.
    func leftOutNote(facesOf body: FeatureID) -> String? {
        let n = selection.compactMap { faceRef($0) }.filter { $0.body != body }.count
        guard n > 0 else { return nil }
        let name = bodies.first { $0.id == body }?.name ?? "one body"
        return "Made on \(name) only. Left out: \(n) \(n == 1 ? "face" : "faces") of another body. Make another step for the rest."
    }

    /// The faces picked that Shell and Draft will use (one body's, the first one picked), and how many they will leave out.
    private var facesOfOneBody: (used: Int, left: Int) {
        let faces = selection.compactMap { faceRef($0) }
        let used = faces.filter { $0.body == faces.first?.body }.count
        return (used, faces.count - used)
    }

    /// The profiles picked that a step of one sketch will use.
    private var profilesOfOneSketch: Int {
        let all = selectedProfiles
        return all.filter { $0.sketch == all.first?.sketch }.count
    }

    // MARK: creating features from the selection

    /// A new step that joins, made to join what it reaches, or to be a body of its own when that is nothing.
    private func joining(_ feature: Feature) -> Feature { result?.settingJoin(of: feature, hidden: document.hidden) ?? feature }

    /// Creates the tool's feature from the selection. False if something is still missing;
    /// `confirmed` (Return) accepts defaults for optional inputs.
    @discardableResult
    func perform(_ tool: DesignTool, confirmed: Bool = false) -> Bool {
        if let id = reselecting { return finishReselect(id, confirmed: confirmed) }
        if let id = repicking { return finishPickAgain(id, confirmed: confirmed) }
        let profiles = selectedProfiles, curves = selectedCurves
        let waiting = pendingTool == tool && !confirmed
        let noBodies = result?.bodies.isEmpty ?? true
        switch tool {
        case .extrude:
            let facePicks = selection.filter(\.isFace)
            if profiles.isEmpty, !facePicks.isEmpty {
                // Flat faces of bodies: pull them out together (or, with a negative distance, push them in).
                let refs = facePicks.compactMap { faceRef($0) }
                guard refs.count == facePicks.count,
                      refs.allSatisfy({ ref in result?.body(ref.body).flatMap { try? $0.faceFrame(ref.face) } != nil }) else {
                    selection = []
                    alert = AlertInfo(title: "Only flat faces can be extruded", message: "Pick flat faces, or a profile in a sketch.")
                    return false
                }
                add(Feature(name: document.nextName("Extrude"),
                            .extrude(ExtrudeFeature(face: refs[0], more: Array(refs.dropFirst()), extent: newExtrudeExtent))))
                return true
            }
            guard let first = profiles.first else { return false }
            let refs = profiles.filter { $0.sketch == first.sketch }.map(\.ref)
            add(joining(Feature(name: document.nextName("Extrude"), .extrude(ExtrudeFeature(
                sketch: first.sketch, profiles: refs, extent: newExtrudeExtent, operation: noBodies ? .newBody : .join)))),
                note: leftOutNote(profilesOf: first.sketch, faces: facePicks.count))
        case .revolve:
            guard let first = profiles.first else { return false }
            let line = curves.first { $0.sketch == first.sketch && isLine($0.curve, in: $0.sketch) }
            if line == nil && waiting { return false }  // ask for the axis first
            let refs = profiles.filter { $0.sketch == first.sketch }.map(\.ref)
            add(joining(Feature(name: document.nextName("Revolve"), .revolve(RevolveFeature(
                sketch: first.sketch, profiles: refs, axis: line.map { .line($0.curve) } ?? defaultAxis(first.sketch),
                operation: noBodies ? .newBody : .join)))), note: leftOutNote(profilesOf: first.sketch))
        case .sweep:
            guard let first = profiles.first, let path = pathRef(curves.filter { $0.sketch != first.sketch } + curves) else {
                return false
            }
            let refs = profiles.filter { $0.sketch == first.sketch }.map(\.ref)
            add(joining(Feature(name: document.nextName("Sweep"), .sweep(SweepFeature(
                sketch: first.sketch, profiles: refs, path: path, operation: noBodies ? .newBody : .join)))),
                note: leftOutNote(profilesOf: first.sketch))
        case .twistSweep:
            guard let first = profiles.first else { return false }
            let refs = profiles.filter { $0.sketch == first.sketch }.map(\.ref)
            add(joining(Feature(name: document.nextName("Twist Sweep"), .twistSweep(TwistSweepFeature(
                sketch: first.sketch, profiles: refs, operation: noBodies ? .newBody : .join)))),
                note: leftOutNote(profilesOf: first.sketch))
        case .loft:
            var seen = Set<FeatureID>()
            let sections = profiles.filter { seen.insert($0.sketch).inserted }.map { LoftSection(sketch: $0.sketch, profile: $0.ref) }
            guard sections.count >= 2, !waiting else { return false }
            add(joining(Feature(name: document.nextName("Loft"), .loft(LoftFeature(
                sections: sections, path: loftPath(for: sections.map(\.sketch)), operation: noBodies ? .newBody : .join)))))
        case .rib:
            guard !noBodies, let path = pathRef(curves) ?? selectedSketchPath else { return false }
            add(Feature(name: document.nextName("Rib"), .rib(RibFeature(path: path, thickness: "2 mm"))))
        case .pipe:
            guard let path = pathRef(curves) ?? selectedSketchPath else { return false }
            add(Feature(name: document.nextName("Pipe"), .pipe(PipeFeature(path: path, diameter: "5 mm"))))
        case .snapLid: return snapLidAtOnce()
        case .hinge: return hingeAtOnce()
        case .printShape:
            guard selection.count == 1, let pick = selection.first, pick.isFace else { return false }
            return placePrintShape(pick)
        case .hole, .bolt, .screwPost, .box, .cylinder, .sphere, .torus, .coil:
            // With a flat face already selected, place it at the face's centre.
            guard selection.count == 1, let pick = selection.first, pick.isFace else { return false }
            return place(tool, on: pick)
        case .thread:
            // Every picked face with a round face of its own to thread (a flat one standing for the hole beside it).
            let faces = selection.filter(\.isFace)
            return !faces.isEmpty && addThreads(on: faces)
        case .fillet, .chamfer:
            guard selectedEdgeCount + selection.filter(\.isFace).count > 0, !waiting else { return false }
            // The picks must still name edges or faces that exist; if not, nothing is made and the tool keeps waiting,
            // with its prompt in the Inspector, instead of looking as if it had worked.
            guard addEdgeFeature(fillet: tool == .fillet) else {
                selection = []
                alert = AlertInfo(title: "Pick the edges again", message: "Dimensions could not use the edges or faces that were selected. Click the ones to \(tool.rawValue.lowercased()), then press Return.")
                return false
            }
        case .move:
            // One manipulator slides and turns.
            var sketches: [FeatureID] = []
            for s in profiles.map(\.sketch) + curves.map(\.sketch) where !sketches.contains(s) { sketches.append(s) }
            let bodies = pickedBodies
            guard !bodies.isEmpty || !sketches.isEmpty else { return false }
            add(Feature(name: document.nextName(tool.rawValue), .move(MoveFeature(
                bodies: bodies, sketches: sketches, arrow: .x, rotating: false))))
        case .scale:
            var sketches: [FeatureID] = []
            for s in profiles.map(\.sketch) + curves.map(\.sketch) where !sketches.contains(s) { sketches.append(s) }
            let bodies = pickedBodies
            // A sketch selected in the browser counts too.
            if sketches.isEmpty, bodies.isEmpty, let id = selectedFeature, case .sketch? = document.features.first(where: { $0.id == id })?.kind {
                sketches = [id]
            }
            guard !sketches.isEmpty || !bodies.isEmpty else { return false }
            add(Feature(name: document.nextName(tool.rawValue), .scale(ScaleFeature(sketches: sketches, bodies: bodies))))
        case .plane, .canvas:
            guard selection.count == 1, let pick = selection.first else { return false }
            return place(tool, on: pick)
        case .mirror:
            // With a body picked by a face, a straight edge is the line to mirror along.
            if !faceBodies.isEmpty, let edge = selection.lazy.compactMap({ self.straightEdgeRef($0) }).first {
                add(Feature(name: document.nextName("Mirror"), .mirror(MirrorFeature(bodies: faceBodies, line: .edge(edge)))))
                return true
            }
            // Bodies from face and edge picks; the plane from a plane pick.
            let bodies = pickedBodies
            guard !bodies.isEmpty, let plane = selection.lazy.filter({ $0.kind == .plane }).compactMap({ self.planeRef(of: $0) }).first
            else { return false }
            add(Feature(name: document.nextName("Mirror"), .mirror(MirrorFeature(bodies: bodies, plane: plane))))
        case .pattern:
            guard !waiting else { return false }
            let picked = (patternAxisPick ?? selection.first(where: { $0.isEdge || $0.kind == .sketchCurve || $0.kind == .region }))
                .flatMap { patternGuide(for: $0) }
            let kind = picked?.kind ?? .linear
            let axis = picked?.axis ?? .x
            let along = picked?.along
            // A closed path takes four copies, like going all the way round.
            let round = kind == .circular || along.flatMap { p in result.flatMap { try? PatternTrack(p.source, $0) } }?.closed == true
            let count = round ? "4" : "3"
            switch patternSource {
            case .bodies:
                let bodies = faceBodies
                guard !bodies.isEmpty else { return false }
                add(Feature(name: document.nextName("Pattern"), .pattern(PatternFeature(
                    kind: kind, bodies: bodies, axis: axis, count: count, along: along))))
            case .features:
                let features = patternFeatures.filter(canRepeat)
                guard !features.isEmpty else { return false }
                add(Feature(name: document.nextName("Pattern"), .pattern(PatternFeature(
                    kind: kind, bodies: [], axis: axis, count: count, features: features, along: along))))
            }
        case .shell:
            let faces = selection.compactMap { faceRef($0) }
            guard let body = faces.first?.body, !waiting else { return false }
            add(Feature(name: document.nextName("Shell"), .shell(ShellFeature(body: body, faces: faces.filter { $0.body == body }))),
                note: leftOutNote(facesOf: body))
        case .layOnFloor:
            guard selection.count == 1, let pick = selection.first, pick.isFace else { return false }
            guard let ref = faceRef(pick), let body = result?.body(ref.body), (try? body.faceFrame(ref.face)) != nil else {
                selection = []
                alert = AlertInfo(title: "Only flat faces can lie on the floor", message: "Pick a flat face of the body.")
                return false
            }
            // The other bodies in the same folder turn and drop with it.
            let alongside = layAlongside(ref.body)
            add(Feature(name: document.nextName("Lay on Floor"), .layOnFloor(LayOnFloorFeature(face: ref, alongside: alongside))))
        case .draft:
            let faces = selection.compactMap { faceRef($0) }
            guard let body = faces.first?.body, !waiting else { return false }
            var drafted = faces.filter { $0.body == body }
            // With several faces picked the first stays put and the rest lean, as the neutral plane is picked first in
            // other CAD programs. If the others aren't square to it (two opposite walls, say) nothing pivots about it,
            // so all of them lean and the face that stays put is worked out.
            var chosen: FaceRef?
            if drafted.count > 1, let first = drafted.first {
                let others = Array(drafted.dropFirst())
                if draftFixedCandidates(for: others).contains(where: { $0.face == first }) { chosen = first; drafted = others }
            }
            guard let fixed = chosen ?? draftFixedFace(for: drafted) else {
                alert = AlertInfo(title: "Draft needs a flat face that stays put",
                                  message: "The faces lean away from a flat face of the body, like the bottom of a mould. "
                                      + "Pick faces that stand square to one: the sides of a box, or the wall of a hole.")
                return false
            }
            add(Feature(name: document.nextName("Draft"), .draft(DraftFeature(body: body, faces: drafted, fixed: fixed))),
                note: leftOutNote(facesOf: body))
        case .project:
            guard let first = profiles.first else { return false }
            let faces = selection.compactMap { faceRef($0) }
            // The body of the face picked; with none, Return takes the only body there is.
            var target = faces.first?.body
            if target == nil, confirmed { target = onlyBody?.id }
            guard let target else {
                if confirmed { alert = AlertInfo(title: "Pick a face to project onto", message: "Click a face of the body the profiles should land on.") }
                return false
            }
            let refs = profiles.filter { $0.sketch == first.sketch }.map(\.ref)
            add(Feature(name: document.nextName("Project"), .project(ProjectFeature(
                sketch: first.sketch, profiles: refs, target: target, faces: faces.filter { $0.body == target },
                flipped: projectsAgainstNormal(sketch: first.sketch, onto: target, faces: faces.filter { $0.body == target }), wrap: true))),
                note: leftOutNote(profilesOf: first.sketch) ?? leftOutNote(facesOf: target))
        case .combine:
            // The first body picked is the target; the rest are the tools. Return combines them.
            let bodies = pickedBodies
            guard bodies.count >= 2, !waiting else { return false }
            add(Feature(name: document.nextName(tool.rawValue),
                        .combine(CombineFeature(target: bodies[0], tools: Array(bodies.dropFirst())))))
        case .split:
            guard splitBodies == nil else { return false }  // the next click is the tool (see toolClick)
            // With one body in the model there is no need to pick it first.
            var bodies = pickedBodies
            if bodies.isEmpty, let only = onlyBody?.id { bodies = [only] }
            if let pick = selection.last(where: { $0.kind == .plane || $0.kind == .region }) {
                guard !bodies.isEmpty, let cut = splitTool(for: pick) else {
                    selection.removeAll { $0.kind == .plane || $0.kind == .region }
                    return false
                }
                add(Feature(name: document.nextName("Cut"), .split(SplitFeature(bodies: bodies, tool: cut))))
                return true
            }
            // Return with bodies picked moves on to choosing a face to split with.
            guard confirmed, !bodies.isEmpty else { return false }
            splitBodies = bodies
            selection = bodies.compactMap { id in meshes.firstIndex { $0.id == id }.map { PickID(wholeBody: $0) } }
            return false
        case .measure:
            return false  // reads the picks without making a feature, and stays until Esc
        case .planeAtAngle:
            return commitAnglePlane()
        case .planeAlongPath:
            return commitPathPlane()  // Return: make the plane (nothing happens before a path is picked)
        case .sectionAnalysis:
            // Reads the model without making a feature: with a plane, face or sketch already picked it cuts there at once.
            guard startSectionFromSelection() else { return false }
            selection = []
            return true
        }
        return true
    }

    /// Whether a body is several loose pieces, so there is something to separate.
    func hasLooseParts(_ id: FeatureID) -> Bool { result?.body(id)?.hasLooseParts == true }

    /// Splits each of these bodies into the separate solids it is made of (a body that is really several loose
    /// pieces). Says so, and changes nothing, when none of them has more than one.
    func splitIntoParts(bodies ids: [FeatureID]) {
        let ids = ids.filter { id in !isLocked(id) }
        let many = ids.filter(hasLooseParts)
        guard !many.isEmpty else {
            alert = AlertInfo(title: "No loose pieces",
                              message: ids.count > 1 ? "None of these bodies is made of loose pieces." : "This body is all in one piece, so there is nothing to separate.")
            return
        }
        add(Feature(name: document.nextName("Separate"), .split(SplitFeature(bodies: many, tool: .parts))))
    }

    /// What a click on a plane, a profile or a face splits with.
    func splitTool(for pick: PickID) -> SplitFeature.Tool? {
        switch pick.kind {
        case .plane: return planeRef(of: pick).map { .plane($0) }
        case .region: return profile(of: pick).map { .profile($0.sketch) }
        case .face: return faceRef(pick).map { .face($0) }
        default: return nil
        }
    }

    /// The flat face a draft of these faces pivots about, when none was picked: a flat face of the body that the
    /// faces stand square to (a box's top or bottom for its sides; for a round wall, a face square to its axis),
    /// preferring one next to the first face, then the lowest. Nil if the body has none.
    func draftFixedFace(for faces: [FaceRef]) -> FaceRef? {
        draftFixedCandidates(for: faces).first?.face
    }

    /// Every flat face of the body that the drafted faces could pivot about, best first: a horizontal one (the pull
    /// runs along Z, as for a mould or a printed part) before a slanted or upright one, then one next to the first
    /// face, then the lowest. Each comes with a name for a menu ("Bottom", "Left side").
    func draftFixedCandidates(for faces: [FaceRef], of feature: FeatureID? = nil) -> [(face: FaceRef, label: String)] {
        // For a draft already made, the body it was made from: once drafted the faces are no longer square to what they were.
        guard let first = faces.first,
              let body = feature.flatMap({ result?.featureInputs[$0]?[first.body] }) ?? result?.body(first.body) else { return [] }
        let picked = Set(faces.map(\.face))
        // What each face stands square to: a flat face's normal (the fixed face's normal lies in it), or a round
        // face's axis (the fixed face's normal runs along it).
        enum Lean { case flat(SIMD3<Double>), round(SIMD3<Double>) }
        var leans: [Lean] = []
        for f in faces where f.body == first.body {
            if let frame = try? body.faceFrame(f.face) { leans.append(.flat(frame.normal)) }
            else if let cyl = try? body.faceCylinder(f.face) { leans.append(.round(cyl.direction)) }
            else { return [] }  // a face that is neither can't be drafted
        }
        var neighbours = Set<String>()
        for edge in (try? body.faceEdges(first.face)) ?? [] {
            for face in (try? body.edgeFaces(edge)) ?? [] where face != first.face { neighbours.insert(face) }
        }
        struct Candidate { var name: String; var normal: SIMD3<Double>; var height: Double; var next: Bool }
        var found: [Candidate] = []
        for name in body.faceNames where !picked.contains(name) {
            guard let frame = try? body.faceFrame(name) else { continue }
            var fits = true
            for lean in leans {
                switch lean {
                case .flat(let n): if abs(simd_dot(n, frame.normal)) > 1e-3 { fits = false }
                case .round(let axis): if abs(simd_dot(axis, frame.normal)) < 1 - 1e-6 { fits = false }
                }
            }
            guard fits else { continue }
            found.append(Candidate(name: name, normal: frame.normal, height: ((try? body.faceOutlineCenter(name)) ?? frame.origin).z,
                                   next: neighbours.contains(name)))
        }
        func horizontal(_ c: Candidate) -> Bool { abs(c.normal.z) > 0.999 }
        found.sort {
            (horizontal($0) ? 0 : 1, $0.next ? 0 : 1, $0.height, $0.name) < (horizontal($1) ? 0 : 1, $1.next ? 0 : 1, $1.height, $1.name)
        }
        var seen: [String: Int] = [:]  // two faces that look the same way are told apart by a number
        return found.map { c in
            let n = c.normal
            let label: String
            if n.z > 0.999 { label = "Top" } else if n.z < -0.999 { label = "Bottom" }
            else if n.x > 0.999 { label = "Right side" } else if n.x < -0.999 { label = "Left side" }
            else if n.y > 0.999 { label = "Back" } else if n.y < -0.999 { label = "Front" }
            else { label = "Slanted face" }
            seen[label, default: 0] += 1
            let count = seen[label] ?? 1
            return (FaceRef(body: first.body, face: c.name), count == 1 ? label : "\(label) \(count)")
        }
    }

    /// Whether a projection of this sketch should run against its normal to reach the body: when the body is on the
    /// side the normal points away from, or the sketch passes through its middle (within half a millimetre; the normal
    /// points at the viewer who looks at the sketch, so against it is into the screen).
    func projectsAgainstNormal(sketch: FeatureID, onto target: FeatureID, faces: [FaceRef] = []) -> Bool {
        guard let frame = result?.sketches[sketch]?.frame, let box = result?.body(target)?.bounds else { return true }
        // A flat face that is picked says it: the profiles must go into it, against the way it faces. (The middle of
        // the body is a poor guide for a slanted wall.)
        if let body = result?.body(target),
           let wall = faces.lazy.compactMap({ try? body.faceFrame($0.face) }).first {
            let facing = simd_dot(frame.normal, wall.normal)
            if abs(facing) > 0.05 { return facing > 0 }
        }
        return simd_dot((box.min + box.max) / 2 - frame.origin, frame.normal) <= 0.5
    }

    // MARK: picking a feature's profiles again

    /// The sketch and profiles of a feature built from sketch profiles, with the tool that makes it.
    func profileSource(_ id: FeatureID) -> (sketch: FeatureID, profiles: [ProfileRef], tool: DesignTool)? {
        switch document.features.first(where: { $0.id == id })?.kind {
        case .extrude(let e)? where e.face == nil: return (e.sketch, e.profiles, .extrude)
        case .revolve(let r)?: return (r.sketch, r.profiles, .revolve)
        case .sweep(let s)?: return (s.sketch, s.profiles, .sweep)
        case .twistSweep(let t)?: return (t.sketch, t.profiles, .twistSweep)
        case .project(let p)?: return (p.sketch, p.profiles, .project)
        default: return nil
        }
    }

    /// Shows the feature's sketch with the profiles that still exist selected; clicks add or remove
    /// profiles, Return stores them in the feature, Esc leaves it as it was.
    func reselectProfiles(_ id: FeatureID) {
        guard let source = profileSource(id) else { return }
        if sketchSession != nil { finishSketch(keepingView: true) }
        cancelSketchPlanePick()
        pendingTool = source.tool
        reselecting = id
        selectedFeature = id
        selection = []
        if let slot = sketchSlots.firstIndex(of: source.sketch), let sk = result?.sketches[source.sketch] {
            for ref in source.profiles {
                guard let region = Regenerator.region(ref, in: sk),
                      let i = sk.regions.firstIndex(where: { $0.index == region.index }) else { continue }
                selection.append(PickID(region: i, slot: slot + 1))
            }
        }
        overlayRevision += 1
    }

    /// Return while re-picking: store the picked profiles (and, for a revolve, a picked line as its axis).
    private func finishReselect(_ id: FeatureID, confirmed: Bool) -> Bool {
        guard confirmed, let source = profileSource(id) else { return false }
        let refs = selectedProfiles.filter { $0.sketch == source.sketch }.map(\.ref)
        guard !refs.isEmpty else {
            alert = AlertInfo(title: "Pick at least one profile", message: "Click the shapes in the sketch to use, then press Return.")
            return false
        }
        let axis = selectedCurves.first { $0.sketch == source.sketch && isLine($0.curve, in: $0.sketch) }?.curve
        updateFeature(id, "Reselect Profiles") { f in
            switch f.kind {
            case .extrude(var e): e.profiles = refs; f.kind = .extrude(e)
            case .revolve(var r): r.profiles = refs; if let axis { r.axis = .line(axis) }; f.kind = .revolve(r)
            case .sweep(var s): s.profiles = refs; f.kind = .sweep(s)
            case .twistSweep(var t): t.profiles = refs; f.kind = .twistSweep(t)
            case .project(var p): p.profiles = refs; f.kind = .project(p)
            default: break
            }
        }
        reselecting = nil
        selection = []
        selectedFeature = id
        return true
    }

    /// Moves whole sketches or bodies (from the browser or a right-click), with a drag handle to set how far.
    func move(sketches: [FeatureID] = [], bodies: [FeatureID] = []) {
        guard !sketches.isEmpty || !bodies.isEmpty else { return }
        if sketchSession != nil { finishSketch(keepingView: true) }
        pendingTool = nil
        add(Feature(name: document.nextName(DesignTool.move.rawValue), .move(MoveFeature(
            bodies: bodies, sketches: sketches, arrow: .x, rotating: false))))
    }

    /// Scales whole sketches or bodies (from the browser or a right-click), with a drag handle to set the factor.
    func scale(sketches: [FeatureID] = [], bodies: [FeatureID] = []) {
        guard !sketches.isEmpty || !bodies.isEmpty else { return }
        if sketchSession != nil { finishSketch(keepingView: true) }
        pendingTool = nil
        add(Feature(name: document.nextName(DesignTool.scale.rawValue), .scale(ScaleFeature(sketches: sketches, bodies: bodies))))
    }

    /// Places a hole or primitive on a picked origin plane or flat face, where the user clicked
    /// (or at the face's centre when there was no click).
    @discardableResult
    func place(_ tool: DesignTool, on pick: PickID) -> Bool {
        let plane: PlaneRef, frame: Frame, target: FeatureID?
        if let origin = OriginPlane(pick: pick) {
            plane = origin.planeRef; frame = origin.frame; target = nil
        } else if let id = constructionPlane(of: pick), let f = result?.planes[id] {
            plane = .plane(id); frame = f; target = nil
        } else if let ref = faceRef(pick), let body = result?.body(ref.body), let f = try? body.faceFrame(ref.face) {
            plane = .face(ref); frame = f; target = ref.body
        } else if tool == .hole, let ref = faceRef(pick), let body = result?.body(ref.body),
                  let f = try? body.faceTangentFrame(ref.face) {
            // A curved face: positions are in its tangent plane, and the hole lands on the surface under them.
            plane = .face(ref); frame = f; target = ref.body
        } else {
            if pick.isFace {
                alert = AlertInfo(title: "That face isn't flat", message: tool == .bolt ? "Pick a flat face, or a hole." : tool == .screwPost ? "A post needs a flat face to stand on." : "Pick a flat face, or the floor, front or side plane.")
            }
            return false
        }
        if tool == .plane {
            add(Feature(name: document.nextName("Plane"), .plane(PlaneFeature(base: plane))))
            return true
        }
        if tool == .canvas {
            clickRay = nil; clickRayNext = nil
            let centre = faceRef(pick).flatMap { ref in
                (try? result?.body(ref.body)?.faceOutlineCenter(ref.face)).map { Self.uv(of: $0, on: frame) }
            } ?? (pick.isFace ? faceCenter(pick, on: frame) : nil) ?? .zero
            return insertImage(on: plane, at: centre)
        }
        // The middle of a face's outline, or a plane's origin; a click within 10 points of it (or of a line through
        // it) lands on it, and with no click the thing goes there.
        let center = faceRef(pick).flatMap { ref in
            (try? result?.body(ref.body)?.faceOutlineCenter(ref.face)).map { Self.uv(of: $0, on: frame) }
        } ?? (pick.isFace ? faceCenter(pick, on: frame) : nil) ?? .zero
        var uv = center
        // On a curved face the click's point on the surface, measured in the tangent plane.
        func hitUV(_ ray: (origin: SIMD3<Double>, direction: SIMD3<Double>)) -> SIMD2<Double>? {
            if tool == .hole, let ref = faceRef(pick), let body = result?.body(ref.body),
               let p = body.faceHit(ref.face, origin: ray.origin, direction: ray.direction) { return Self.uv(of: p, on: frame) }
            return Self.intersect(ray: ray, with: frame)
        }
        if let ray = clickRay, let hit = hitUV(ray) {
            uv = hit
            if let next = clickRayNext, let beside = hitUV(next) {
                uv = Self.snap(hit, to: center, tolerance: 10 * simd_length(beside - hit))
            }
        }
        let u = formatDimension(uv.x, kind: .length), v = formatDimension(uv.y, kind: .length)
        clickRay = nil
        clickRayNext = nil
        if tool == .hole {
            guard case .face(let ref) = plane else { return false }
            var hole = HoleFeature(face: ref, u: u, v: v)
            // Chosen before the face was: a magnet's pocket takes the clearance of the filament this body is printed in.
            let made = holePreset.map { chosen in Preferences.holePresets(fit: fitClearance(of: ref.body)).first { $0.id == chosen.id } ?? chosen }
            made?.apply(to: &hole)
            holePreset = nil
            add(Feature(name: document.nextName("Hole"), .hole(hole)))
            return true
        }
        if tool == .screwPost {
            guard case .face(let ref) = plane else { return false }
            return placeScrewPost(on: ref, at: uv)
        }
        if tool == .bolt {
            guard case .face(let ref) = plane else { return false }
            add(Feature(name: document.nextName("Bolt"), .bolt(faceBolt(ref, u: u, v: v))))
            return true
        }
        guard let kind = tool.primitive else { return false }
        let size = defaultPrimitiveSize
        var p = PrimitiveFeature(kind: kind, plane: plane, u: u, v: v, operation: target == nil ? .newBody : .join, target: target)
        p.width = size; p.length = size; p.height = size; p.diameter = size
        if kind == .coil {
            p.diameter = size; p.tube = formatDimension(parse(size) / 5, kind: .length)
            p.pitch = formatDimension(parse(size) / 3, kind: .length)
        }
        if kind == .torus { p.tube = formatDimension(parse(size) / 4, kind: .length) }
        add(Feature(name: document.nextName(kind.rawValue), .primitive(p)))
        return true
    }

    /// A click while the Thread tool waits: threads that face, along with any already picked. ⇧-click
    /// (or ⌘) only picks it, or takes it out again, to thread several together with Return.
    private func threadClick(_ pick: PickID, additive: Bool) {
        defer { clickRay = nil; clickRayNext = nil }
        toolMissed = false
        guard let ref = roundFace(pick), let index = meshes.firstIndex(where: { $0.id == ref.body }),
              let element = meshes[index].mesh.faceNames.firstIndex(of: ref.face) else {
            toolMissed = true
            return
        }
        // Picked as the round face itself, so a flat face's neighbour stays the one that was meant.
        let round = PickID(body: index, face: element)
        if additive {
            if let i = selection.firstIndex(of: round) { selection.remove(at: i) } else { selection.append(round) }
        } else if !selection.contains(round) {
            selection.append(round)
        }
        guard !additive else { return }
        if addThreads(on: selection.filter(\.isFace)) { pendingTool = nil } else { toolMissed = true }
    }

    /// Threads a picked round face, in the size that suits it (see ThreadSize.best). False if the
    /// face isn't round and doesn't border a round face (see roundFace).
    @discardableResult
    func addThread(on pick: PickID) -> Bool { addThreads(on: [pick]) }

    /// Threads the round faces behind these picks, each in the size that suits it (a custom one if no standard does), as one Thread feature (a plate of
    /// holes in several sizes is one step, with one tolerance offset). False if none is round.
    @discardableResult
    func addThreads(on picks: [PickID]) -> Bool {
        defer { clickRay = nil; clickRayNext = nil }
        var faces: [FaceRef] = [], specs: [ThreadSpec] = []
        for pick in picks {
            guard let ref = roundFace(pick), !faces.contains(ref), let cyl = try? result?.body(ref.body)?.faceCylinder(ref.face)
            else { continue }
            faces.append(ref)
            specs.append(ThreadSpec.suggested(forDiameter: 2 * cyl.radius, hole: cyl.isHole))
        }
        guard let first = specs.first else { return false }
        var thread = ThreadFeature(face: faces[0], moreFaces: Array(faces.dropFirst()), moreSpecs: Array(specs.dropFirst()),
                                   standard: first.standard, size: first.size, diameter: first.diameter, pitch: first.pitch)
        if !thread.isMixed { thread.moreSpecs = [] }
        // A nut's thread (in a hole) is made the gap that slides (the fit test's, or its filament's own) larger all round, so it turns.
        if let ref = faces.first, let cyl = try? result?.body(ref.body)?.faceCylinder(ref.face),
           let offset = ThreadFeature.suggestedTolerance(hole: cyl.isHole, fit: fitClearance(of: ref.body)) {
            thread.tolerance = offset.tolerance
            thread.toleranceUnit = offset.unit
        }
        add(Feature(name: document.nextName("Thread"), .thread(thread)))
        return true
    }

    /// The round face to thread for a picked face: the face itself, or for a flat face (a shaft's end,
    /// a face with a hole in it) the round face next to it, the one nearest the pointer's `ray` (by
    /// default the click's) when there are several.
    func roundFace(_ pick: PickID, ray: (origin: SIMD3<Double>, direction: SIMD3<Double>)? = nil) -> FaceRef? {
        guard let ref = faceRef(pick), let body = result?.body(ref.body) else { return nil }
        let round: [(face: String, cylinder: KCylinder)]
        if let known = roundNeighbors[ref] {
            round = known
        } else if let c = try? body.faceCylinder(ref.face) {
            round = [(ref.face, c)]
            roundNeighbors[ref] = round
        } else {
            var found: [(face: String, cylinder: KCylinder)] = []
            for edge in (try? body.faceEdges(ref.face)) ?? [] {
                for face in (try? body.edgeFaces(edge)) ?? [] where face != ref.face && !found.contains(where: { $0.face == face }) {
                    if let c = try? body.faceCylinder(face) { found.append((face, c)) }
                }
            }
            round = found
            roundNeighbors[ref] = found
        }
        guard round.count > 1 else { return round.first.map { FaceRef(body: ref.body, face: $0.face) } }
        // Several (a plate with holes): the one whose axis passes nearest the pointer on the face.
        guard let ray = ray ?? clickRay, let frame = try? body.faceFrame(ref.face), let uv = Self.intersect(ray: ray, with: frame)
        else { return nil }
        let p = frame.point(uv.x, uv.y)
        func distance(_ c: KCylinder) -> Double {
            let d = p - c.start
            return simd_length(d - simd_dot(d, c.direction) * c.direction)
        }
        return round.min { distance($0.cylinder) < distance($1.cylinder) }.map { FaceRef(body: ref.body, face: $0.face) }
    }

    /// What shows in blue for a feature being edited: while the Thread tool waits, the round face a
    /// click would thread; while a feature is selected, the faces it made (kernel faces are named
    /// after the feature that created them). Moves, turns, scales, combines and sketches make none.
    var threadHighlight: [UInt32] {
        guard sketchSession == nil else { return [] }
        if pendingTool == .thread {
            guard let h = hovered, h.isFace, let ref = roundFace(h, ray: hoverRay) else { return [] }
            return facePicks { $0.id == ref.body ? $1 == ref.face : false }
        }
        if pendingTool == .bolt {
            guard let hole = boltHole(hovered, ray: hoverRay) else { return [] }
            return facePicks { $0.id == hole.face.body && $1 == hole.face.face }
        }
        guard pendingTool == nil, let id = selectedFeature, let f = document.features.first(where: { $0.id == id }),
              !f.suppressed else { return [] }
        switch f.kind {
        case .sketch, .plane, .move, .rotate, .scale, .combine: return []
        default: break
        }
        if case .draft(let d) = f.kind {  // a draft makes no faces of its own: it shows the ones it leans
            return facePicks { m, name in m.id == d.body && d.faces.contains { $0.face == name } }
        }
        let prefix = "\(id)."
        return facePicks { _, name in name.hasPrefix(prefix) }
    }

    /// Pick IDs of the faces (on shown bodies) that pass the test.
    private func facePicks(_ test: (BodyMesh, String) -> Bool) -> [UInt32] {
        visibleMeshes.flatMap { m in
            m.mesh.faceNames.enumerated().filter { test(m, $0.element) }.map { PickID(body: m.index, face: $0.offset).raw }
        }
    }

    // MARK: helpers

    // MARK: Pattern picks

    /// A round (cylindrical) face as a reference: a pattern can go round its axis.
    func cylinderFaceRef(_ pick: PickID) -> FaceRef? {
        guard pick.isFace, !pick.isWholeBody, let ref = faceRef(pick), let body = result?.body(ref.body),
              let g = (try? body.measure(.face(ref.face)))?.geometry, g == .cylinder || g == .plane else { return nil }
        return ref
    }

    /// What a pick gives a pattern to go by, and the kind that suits it: a straight edge is a direction for a row;
    /// a circular edge or a round face is an axis to go round; any other edge, a sketch curve (with those joined to
    /// it) or a profile's outline is a path to follow.
    func patternGuide(for pick: PickID) -> (axis: PatternAxis, kind: PatternKind, along: PatternPath?)? {
        if let edge = straightEdgeRef(pick) { return (.edge(edge), .linear, nil) }
        if pick.isEdge, let edge = edgeRef(of: pick), let body = result?.body(edge.body),
           (try? body.edgeCircle(edge.edge)) != nil {
            return (.edge(edge), .circular, nil)
        }
        if let face = cylinderFaceRef(pick) { return (.cylinder(face), .circular, nil) }
        if let path = patternPath(for: pick) { return (.x, .linear, path) }
        return nil
    }

    /// The pick as a path to follow, if it is one: an edge, sketch curves that make one chain, or a profile's outline.
    func patternPath(for pick: PickID) -> PatternPath? {
        guard let source = patternPathSource(pick), let result, (try? PatternTrack(source, result)) != nil else { return nil }
        return PatternPath(source)
    }

    private func patternPathSource(_ pick: PickID) -> PatternPath.Source? {
        if pick.isEdge, !pick.isWholeBody, let edge = edgeRef(of: pick) { return .edge(edge) }
        if let curve = curve(of: pick), let ref = pathRef([curve]) { return .curves(ref) }
        if let profile = profile(of: pick) { return .curves(CurveRef(sketch: profile.sketch, curves: profile.ref.curves)) }
        return nil
    }

    /// Why a curve or profile that was clicked can't be followed.
    private func patternPathProblem(_ pick: PickID) -> String? {
        guard pick.kind == .sketchCurve || pick.kind == .region, let source = patternPathSource(pick), let result else { return nil }
        do { _ = try PatternTrack(source, result); return nil }
        catch { return pick.kind == .region ? "That outline isn't one loop · click one of its curves instead" : "That can't be a path: \(error)" }
    }

    /// Whether the pick can only mean where the copies go, never what to copy.
    private func isPatternGuide(_ pick: PickID) -> Bool { pick.isEdge || pick.kind == .sketchCurve || pick.kind == .region }

    func resetPatternPicks() {
        patternSource = .bodies
        patternChoosingAxis = false
        patternFeatures = []
        patternAxisPick = nil
        patternMissReason = nil
    }

    func setPatternSource(_ source: PatternSource) {
        guard source != patternSource else { return }
        patternSource = source
        patternFeatures = []
        selection.removeAll()  // the picks of the other kind mean nothing here
        toolMissed = false
        overlayRevision += 1
    }

    func setPatternChoosingAxis(_ on: Bool) {
        patternChoosingAxis = on
        toolMissed = false
        overlayRevision += 1
    }

    func togglePatternFeature(_ id: FeatureID) {
        toolMissed = false
        if let i = patternFeatures.firstIndex(of: id) { patternFeatures.remove(at: i) } else { patternFeatures.append(id) }
        overlayRevision += 1
    }

    /// A click while the Pattern tool waits: an edge, sketch curve or profile is always the direction, axis or path; a face is an axis while the axis is being chosen,
    /// else a body (Bodies) or the feature that made it (Features).
    func patternClick(_ pick: PickID) {
        toolMissed = false
        patternMissReason = nil
        if isPatternGuide(pick) || patternChoosingAxis {
            guard !pick.isWholeBody, patternGuide(for: pick) != nil else {
                toolMissed = true
                patternMissReason = patternPathProblem(pick) ?? "That can't guide the copies · click an edge, a round or flat face, a sketch curve or a profile"
                return
            }
            patternAxisPick = patternAxisPick == pick ? nil : pick
            return
        }
        guard pick.isFace else { return }
        switch patternSource {
        case .bodies:
            toggle([pick])
        case .features:
            guard !pick.isWholeBody, let id = creatingFeature(of: pick), canRepeat(id) else { toolMissed = true; return }
            togglePatternFeature(id)
            // The face stays lit while its feature is picked.
            if patternFeatures.contains(id) { selection.append(pick) } else { selection.removeAll { creatingFeature(of: $0) == id } }
        }
    }

    /// Bodies with a picked face, in the order they were picked (edges are left for other uses).
    var faceBodies: [FeatureID] {
        var bodies: [FeatureID] = []
        for pick in selection where pick.isFace {
            if let id = meshes[safe: pick.body]?.id, !bodies.contains(id) { bodies.append(id) }
        }
        return bodies
    }

    /// The picked edge as a reference, if it is straight (a line to mirror or pattern along).
    func straightEdgeRef(_ pick: PickID) -> EdgeRef? {
        guard pick.isEdge, let m = meshes[safe: pick.body], let name = self.name(of: pick),
              let body = result?.body(m.id), (try? body.edgeLine(name)) != nil else { return nil }
        return EdgeRef(body: m.id, edge: name)
    }

    /// Bodies with a picked face or edge, in the order they were picked.
    var pickedBodies: [FeatureID] {
        var bodies: [FeatureID] = []
        for pick in selection where pick.isFace || pick.isEdge {
            if let id = meshes[safe: pick.body]?.id, !bodies.contains(id) { bodies.append(id) }
        }
        return bodies
    }

    /// A size that suits the model on screen: 20 mm, or about a fifth of the model.
    private var defaultPrimitiveSize: String {
        guard let b = sceneBounds else { return "20 mm" }
        let extent = Double(simd_reduce_max(b.max - b.min))
        let nice = [5.0, 10, 20, 25, 50, 100, 200, 250, 500].min { abs($0 - extent / 5) < abs($1 - extent / 5) } ?? 20
        return formatDimension(max(nice, 5), kind: .length)
    }

    private func parse(_ text: String) -> Double { (try? parameterValues.value(of: text, kind: .length)) ?? 20 }

    /// Where the latest click's ray meets a plane, in the plane's (u, v).
    /// The centre of a face's triangles, in the plane's (u, v).
    private func faceCenter(_ pick: PickID, on frame: Frame) -> SIMD2<Double>? {
        guard pick.isFace, let m = meshes[safe: pick.body]?.mesh else { return nil }
        var sum = SIMD3<Double>.zero, n = 0.0
        for (t, face) in m.triangleFace.enumerated() where Int(face) == pick.element {
            for k in 0..<3 {
                let v = Int(m.indices[t * 3 + k]) * 3
                sum += SIMD3(Double(m.positions[v]), Double(m.positions[v + 1]), Double(m.positions[v + 2]))
                n += 1
            }
        }
        guard n > 0 else { return nil }
        let p = sum / n - frame.origin
        return SIMD2(simd_dot(p, frame.xAxis), simd_dot(p, frame.yAxis))
    }

    private func isLine(_ curve: EntityID, in sketch: FeatureID) -> Bool {
        if case .line? = result?.sketches[sketch]?.solved.curve(curve)?.geometry { return true }
        return false
    }

    /// A revolve axis when none was picked: the sketch's first construction line, else its vertical axis.
    private func defaultAxis(_ sketch: FeatureID) -> AxisRef {
        let s = result?.sketches[sketch]?.solved
        if let line = s?.curves.first(where: { c in
            if case .line = c.geometry { return c.construction }
            return false
        }) { return .line(line.id) }
        return .sketchY
    }

    /// A path from picked curves: those picked in the first curve's sketch, or, when only one was
    /// picked, the chain of curves joined end to end with it.
    func pathRef(_ curves: [(sketch: FeatureID, curve: EntityID)]) -> CurveRef? {
        guard let first = curves.first else { return nil }
        var ids: [EntityID] = []
        for c in curves where c.sketch == first.sketch && !ids.contains(c.curve) { ids.append(c.curve) }
        if ids.count == 1, let s = result?.sketches[first.sketch]?.solved { ids = Self.chain(from: ids[0], in: s) }
        return CurveRef(sketch: first.sketch, curves: ids)
    }

    /// The curves of the sketch selected in the timeline, when they join into one path: nothing to choose, so no click is asked for.
    var selectedSketchPath: CurveRef? {
        guard selection.isEmpty, let id = selectedFeature, let s = result?.sketches[id]?.solved else { return nil }
        let drawn = s.curves.filter { !$0.construction }.map(\.id)
        guard let first = drawn.first, let path = pathRef([(id, first)]), Set(path.curves) == Set(drawn) else { return nil }
        return path
    }

    /// The path a loft through profiles of these sketches would follow:the selected curves that are not in one of them
    /// (a curve of a profile's own sketch lies in the profile's plane and can't lead to the next one).
    func loftPath(for sketches: [FeatureID]) -> CurveRef? {
        pathRef(selectedCurves.filter { !sketches.contains($0.sketch) })
    }

    /// Curves joined end to end with `seed`, following each end while exactly two curves meet there.
    static func chain(from seed: EntityID, in s: Sketch) -> [EntityID] {
        func ends(_ id: EntityID) -> [SIMD2<Double>] {
            switch s.curve(id)?.geometry {
            case .line(let a, let b)?, .arc(_, let a, let b)?, .bezier(let a, _, _, let b)?: return [a, b].compactMap { s.position($0) }
            default: return []
            }
        }
        let candidates = s.curves.filter { !$0.construction || $0.id == seed }.map(\.id)
        func near(_ p: SIMD2<Double>, _ q: SIMD2<Double>) -> Bool { simd_length(p - q) < 1e-6 }
        var chain = [seed]
        var frontier = ends(seed)
        while let p = frontier.popLast() {
            let touching = candidates.filter { id in ends(id).contains { near($0, p) } }
            guard touching.count == 2, let next = touching.first(where: { !chain.contains($0) }) else { continue }
            chain.append(next)
            frontier += ends(next).filter { !near($0, p) }
        }
        return chain
    }
}

extension ChamferMode {
    /// A tool icon's name (ToolGlyphs.swift).
    var symbol: String {
        switch self {
        case .equalDistance: return "chamfer-equal"
        case .distanceAngle: return "chamfer-angle"
        case .twoDistances: return "chamfer-two"
        }
    }

    /// The tooltip: what it does, and how it is worked.
    var help: String {
        let how = "bevel the selected edges, or every edge around a selected face"
        let name = Shortcuts.label(.tool(.chamfer)).map { "\(title) (\($0))" } ?? title
        switch self {
        case .equalDistance: return "\(name): \(how), the same distance on both faces"
        case .distanceAngle: return "\(name): \(how), by a distance on one face and the angle to it"
        case .twoDistances: return "\(name): \(how), with a distance on each face"
        }
    }
}

extension ExtrudeMode {
    /// A tool icon's name (ToolGlyphs.swift).
    var symbol: String {
        switch self {
        case .oneDirection: return "extrude"
        case .twoDirections: return "extrude-two"
        case .mirrored: return "extrude-mirrored"
        }
    }

    /// The tooltip: what it does, and how it is worked.
    var help: String {
        let how = "push a profile or a flat face into a solid"
        let name = Shortcuts.label(.tool(.extrude)).map { "\(title) (\($0))" } ?? title
        switch self {
        case .oneDirection: return "\(name): \(how), one distance to one side"
        case .twoDirections: return "\(name): \(how), a distance to each side of it"
        case .mirrored: return "\(name): \(how), the same distance to both sides, half each way"
        }
    }
}
