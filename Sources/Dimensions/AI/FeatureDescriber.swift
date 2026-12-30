// Tells an AI what a feature is made of: its settings by name, with each size as the expression typed and the value
// it comes to. The names are the ones the interface and the file format use, in snake_case.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation

struct FeatureDescriber {
    let values: ParameterValues

    // MARK: fields

    func length(_ e: String) -> FeatureField { .quantity(expression: e, value: try? values.value(of: e, kind: .length), unit: "mm") }
    func angle(_ e: String) -> FeatureField {
        .quantity(expression: e, value: (try? values.value(of: e, kind: .angle)).map { $0 * 180 / .pi }, unit: "deg")
    }
    func number(_ e: String) -> FeatureField { .quantity(expression: e, value: try? values.value(of: e, kind: .none), unit: "") }

    private func faces(_ list: [FaceRef]) -> FeatureField { .list(list.map { AIEntityRef.face($0).string }) }
    private func profiles(_ list: [ProfileRef], in sketch: FeatureID) -> FeatureField {
        .list(list.map { AIEntityRef.profile(sketch: sketch, curves: $0.curves, copy: 0).string })
    }
    private func path(_ p: CurveRef) -> FeatureField { .list(p.curves.map { AIEntityRef.curve(sketch: p.sketch, id: $0).string }) }

    func plane(_ p: PlaneRef) -> FeatureField { .text(AIEntityRef.text(for: p)) }

    func fields(of feature: Feature) -> [String: FeatureField] {
        var out: [String: FeatureField] = [:]
        func target(_ id: FeatureID?) { if let id { out["target"] = .text(id) } }
        func operation(_ o: BodyOperation) { out["operation"] = .text(Self.snake(o.rawValue)) }
        switch feature.kind {
        case .sketch(let f):
            out["plane"] = plane(f.plane)
        case .extrude(let f):
            if f.face != nil { out["face"] = faces(f.allFaces) } else {
                out["sketch"] = .text(f.sketch)
                out["profiles"] = profiles(f.profiles, in: f.sketch)
            }
            switch f.extent {
            case .distance(let d): out["extent"] = .text("distance"); out["distance"] = length(d)
            case .symmetric(let d): out["extent"] = .text("symmetric"); out["distance"] = length(d)
            case .twoSides(let d, let b): out["extent"] = .text("two_sides"); out["distance"] = length(d); out["back_distance"] = length(b)
            case .throughAll: out["extent"] = .text("through_all")
            case .toFace(let face): out["extent"] = .text("to_face"); out["to_face"] = faces([face])
            }
            if let taper = f.taper { out["taper"] = angle(taper) }
            if let start = f.start { out["start_face"] = faces([start]) }
            out["flipped"] = .flag(f.flipped)
            operation(f.operation); target(f.target)
            if let targets = f.targets { out["targets"] = .list(targets) }
        case .fillet(let f), .chamfer(let f):
            out["size"] = length(f.size)
            if case .chamfer = feature.kind {
                out["mode"] = .text(EdgeFinishOperation.modeName(f.mode))
                if let kind = f.mode.secondKind, !f.second.isEmpty { out["second"] = kind == .angle ? angle(f.second) : length(f.second) }
            }
            out["edges"] = .list(f.edges.map { AIEntityRef.edge($0).string })
            if !f.faces.isEmpty { out["faces"] = faces(f.faces) }
            out["flipped"] = .flag(f.flipped)
            if case .fillet = feature.kind { out["concave"] = .flag(f.concave) }
        case .revolve(let f):
            out["sketch"] = .text(f.sketch); out["profiles"] = profiles(f.profiles, in: f.sketch)
            out["angle"] = angle(f.angle)
            switch f.axis {
            case .x: out["axis"] = .text("x")
            case .y: out["axis"] = .text("y")
            case .z: out["axis"] = .text("z")
            case .sketchX: out["axis"] = .text("sketch_x")
            case .sketchY: out["axis"] = .text("sketch_y")
            case .line(let id): out["axis"] = .text(AIEntityRef.curve(sketch: f.sketch, id: id).string)
            }
            operation(f.operation); target(f.target)
        case .sweep(let f):
            out["sketch"] = .text(f.sketch); out["profiles"] = profiles(f.profiles, in: f.sketch)
            out["path"] = path(f.path); operation(f.operation); target(f.target)
            out["twist"] = angle(f.twist ?? "0 deg")
            if let targets = f.targets { out["targets"] = .list(targets) }
        case .loft(let f):
            out["sections"] = .list(f.sections.map { AIEntityRef.profile(sketch: $0.sketch, curves: $0.profile.curves, copy: 0).string })
            out["ruled"] = .flag(f.ruled); operation(f.operation); target(f.target)
            if let along = f.path { out["path"] = path(along) }
        case .twistSweep(let f):
            out["sketch"] = .text(f.sketch); out["profiles"] = profiles(f.profiles, in: f.sketch)
            out["distance"] = length(f.distance); out["flipped"] = .flag(f.flipped)
            out["start_angle"] = angle(f.startAngle); out["end_angle"] = angle(f.endAngle); out["curve"] = number(f.curve)
            out["shift_u"] = length(f.shiftU); out["shift_v"] = length(f.shiftV)
            if let u = f.pivotU { out["pivot_u"] = length(u) }
            if let v = f.pivotV { out["pivot_v"] = length(v) }
            operation(f.operation); target(f.target)
            if let targets = f.targets { out["targets"] = .list(targets) }
        case .rib(let f):
            out["path"] = path(f.path); out["thickness"] = length(f.thickness); target(f.target)
        case .hole(let f):
            out["kind"] = .text(Self.snake(f.kind.rawValue))
            out["face"] = faces([f.face])
            out["u"] = length(f.u); out["v"] = length(f.v)
            out["diameter"] = length(f.diameter)
            if let depth = f.depth { out["depth"] = length(depth) } else { out["depth"] = .text("through_all") }
            out["tip_angle"] = angle(f.tipAngle)
            if f.kind != .simple {
                out["head_diameter"] = length(f.headDiameter)
                // How deep a countersink goes follows from its width and angle: it has no depth of its own.
                if f.kind == .countersink { out["head_angle"] = angle(f.headAngle) } else { out["head_depth"] = length(f.headDepth) }
            }
        case .bolt(let f):
            out["size"] = .text(f.size); out["head"] = .text(f.head.rawValue); out["face"] = faces([f.face])
            if !f.inHole { out["u"] = length(f.u); out["v"] = length(f.v) }
            if let l = f.length { out["length"] = length(l) } else { out["length"] = .text("automatic") }
            out["nut"] = .text(f.nut.map { Self.snake($0.rawValue) } ?? "none")
            out["joint"] = .text(f.turns == true ? "turns" : "tight")
            out["bought"] = .text("the bolt, nut and washers are reference bodies: never printed or exported")
        case .snapLid(let f):
            out["rim"] = faces([f.rim])
            out["clearance"] = length(f.clearance); out["thickness"] = length(f.thickness); out["depth"] = length(f.depth)
            out["wall"] = length(f.wall); out["snap"] = length(f.snap)
        case .hinge(let f):
            out["faces"] = faces([f.face, f.other])
            out["position"] = length(f.position); out["diameter"] = length(f.diameter); out["pin_diameter"] = length(f.pin)
            out["knuckle_length"] = length(f.knuckle); out["clearance"] = length(f.gap)
        case .screwPost(let f):
            out["screw"] = .text(f.screw); out["face"] = faces([f.face])
            out["u"] = length(f.u); out["v"] = length(f.v); out["diameter"] = length(f.diameter)
            if let h = f.height { out["height"] = length(h) } else { out["height"] = .text("up_to_rim"); out["below_rim"] = length(f.below) }
            out["hole_diameter"] = length(f.hole); out["hole_depth"] = length(f.depth)
        case .printShape(let f):
            out["shape"] = .text(Self.snake(f.style.rawValue)); out["face"] = faces([f.face])
            if f.hasPlace { out["u"] = length(f.u); out["v"] = length(f.v) }
            for s in PrintShapeFeature.sizes(of: f.style) { out[Self.snake(s.field.rawValue)] = length(f[s.field]) }
            if let screw = f.screw { out["screw"] = .text(screw) }
            if let variant = f.variant { out["kind"] = .text(variant) }
        case .thread(let f):
            out["faces"] = faces(f.faces)
            out["standard"] = .text(f.standard.rawValue); out["size"] = .text(f.size)
            if f.standard == .custom, let d = f.diameter, let p = f.pitch { out["diameter"] = length(d); out["pitch"] = length(p) }
            if f.isMixed { out["sizes"] = .text((0..<f.faces.count).map { "\(f.spec(at: $0).size) (\(f.spec(at: $0).standard.rawValue))" }.joined(separator: ", ")) }
            if let l = f.length { out["length"] = length(l) }
            out["flipped"] = .flag(f.flipped); out["left_handed"] = .flag(f.leftHanded)
            if let t = f.tolerance { out["tolerance"] = f.toleranceUnit == .percent ? number(t) : length(t) }
            if f.starts > 1 { out["starts"] = .text("\(f.starts)") }
            if f.trapezoid {
                out["shape"] = .text("trapezoid")
                if let a = f.flank { out["flank_angle"] = angle(a) }
                if let d = f.depth { out["depth"] = length(d) }
            }
        case .primitive(let f):
            out["kind"] = .text(f.kind.rawValue.lowercased())
            out["plane"] = plane(f.plane)
            out["u"] = length(f.u); out["v"] = length(f.v)
            switch f.kind {
            case .box: out["width"] = length(f.width); out["length"] = length(f.length); out["height"] = length(f.height)
            case .cylinder: out["diameter"] = length(f.diameter); out["height"] = length(f.height)
            case .sphere: out["diameter"] = length(f.diameter)
            case .torus: out["diameter"] = length(f.diameter); out["tube"] = length(f.tube)
            case .coil:
                out["diameter"] = length(f.diameter); out["tube"] = length(f.tube)
                out["pitch"] = length(f.pitch); out["turns"] = number(f.turns)
            }
            operation(f.operation); target(f.target)
        case .pipe(let f):
            out["path"] = path(f.path); out["diameter"] = length(f.diameter)
            if let wall = f.wall { out["wall"] = length(wall) }
            operation(f.operation); target(f.target)
        case .move(let f):
            out["bodies"] = .list(f.bodies)
            if !f.sketches.isEmpty { out["sketches"] = .list(f.sketches) }
            out["dx"] = length(f.dx); out["dy"] = length(f.dy); out["dz"] = length(f.dz)
            out["rx"] = angle(f.rx); out["ry"] = angle(f.ry); out["rz"] = angle(f.rz)
        case .rotate(let f):
            out["bodies"] = .list(f.bodies); out["axis"] = .text(f.axis.rawValue.lowercased()); out["angle"] = angle(f.angle)
        case .scale(let f):
            if !f.bodies.isEmpty { out["bodies"] = .list(f.bodies) }
            if !f.sketches.isEmpty { out["sketches"] = .list(f.sketches) }
            out["factor"] = number(f.factor)
        case .combine(let f):
            out["target"] = .text(f.target); out["tools"] = .list(f.tools)
            out["operation"] = .text(Self.snake(f.operation.rawValue)); out["keep_tools"] = .flag(f.keepTools)
        case .split(let f):
            out["bodies"] = .list(f.bodies)
            switch f.tool {
            case .plane(let p): out["tool"] = plane(p)
            case .face(let face): out["tool"] = faces([face])
            case .profile(let sketch): out["tool"] = .text(sketch)
            case .parts: out["tool"] = .text("parts")
            }
        case .layOnFloor(let f):
            out["face"] = faces([f.face])
            if !f.alongside.isEmpty { out["alongside"] = .list(f.alongside) }
        case .plane(let f):
            if let along = f.along {
                out["path"] = path(along.path); out["position"] = number(along.position)
            } else {
                out["base"] = plane(f.base)
            }
            out["offset"] = length(f.offset); out["angle"] = angle(f.angle)
            if let turn = f.turn {
                switch turn.axis {
                case .x: out["about"] = .text("x")
                case .y: out["about"] = .text("y")
                case .z: out["about"] = .text("z")
                case .edge(let e): out["about"] = .text(AIEntityRef.edge(e).string)
                case .cylinder(let face): out["about"] = .text(AIEntityRef.face(face).string)
                }
                out["direction_only"] = .flag(turn.directionOnly)
            } else {
                out["axis"] = .text(f.axis.rawValue.lowercased())
            }
        case .mirror(let f):
            out["bodies"] = .list(f.bodies); operation(f.operation)
            switch f.line {
            case nil: out["plane"] = plane(f.plane)
            case .x?: out["line"] = .text("x")
            case .y?: out["line"] = .text("y")
            case .z?: out["line"] = .text("z")
            case .edge(let e)?: out["line"] = .text(AIEntityRef.edge(e).string)
            case .cylinder(let face)?: out["line"] = .text(AIEntityRef.face(face).string)
            }
        case .pattern(let f):
            out["kind"] = .text(f.kind.rawValue.lowercased()); out["bodies"] = .list(f.bodies)
            if let features = f.features { out["features"] = .list(features) }
            if let along = f.along {
                switch along.source {
                case .curves(let c): out["path"] = .list(c.curves.map { AIEntityRef.curve(sketch: c.sketch, id: $0).string })
                case .edge(let e): out["path"] = .list([AIEntityRef.edge(e).string])
                }
                out["turn"] = .flag(along.turns); out["spread"] = .flag(along.spread)
            } else {
                switch f.axis {
                case .x: out["axis"] = .text("x")
                case .y: out["axis"] = .text("y")
                case .z: out["axis"] = .text("z")
                case .edge(let e): out["axis"] = .text(AIEntityRef.edge(e).string)
                case .cylinder(let face): out["axis"] = .text(AIEntityRef.face(face).string)
                }
            }
            out["count"] = number(f.count)
            if f.along?.spread != true { out["spacing"] = f.kind == .linear ? length(f.spacing) : angle(f.spacing) }
            operation(f.operation)
        case .shell(let f):
            out["body"] = .text(f.body); out["open_faces"] = faces(f.faces)
            out["thickness"] = length(f.thickness); out["inside"] = .flag(f.inside)
        case .draft(let f):
            out["body"] = .text(f.body); out["faces"] = faces(f.faces)
            if let fixed = f.fixed { out["fixed_face"] = faces([fixed]) }
            out["angle"] = angle(f.angle)
        case .project(let f):
            out["sketch"] = .text(f.sketch); out["profiles"] = profiles(f.profiles, in: f.sketch)
            out["target"] = .text(f.target)
            if !f.faces.isEmpty { out["faces"] = faces(f.faces) }
            out["mode"] = .text(f.mode.rawValue.lowercased()); out["height"] = length(f.height); out["flipped"] = .flag(f.flipped)
        case .importBody(let f):
            out["file_name"] = .text(f.fileName)
            if let link = f.link { out["linked_to"] = .text(link.path) }
        case .image(let f):
            out["plane"] = plane(f.plane); out["file_name"] = .text(f.fileName)
            out["u"] = length(f.u); out["v"] = length(f.v); out["width"] = length(f.width); out["angle"] = angle(f.angle)
            out["opacity"] = .quantity(expression: String(f.opacity), value: f.opacity, unit: "")
        }
        return out
    }

    /// "New Body" → "new_body".
    /// "Two Sides" and "twoSides" alike: "two_sides".
    static func snake(_ s: String) -> String {
        s.replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1_$2", options: .regularExpression).lowercased().replacingOccurrences(of: " ", with: "_")
    }

    // MARK: sketches

    func dimensionKind(_ k: SketchDimension.Kind) -> String {
        switch k {
        case .distance: return "distance"
        case .horizontalDistance: return "horizontal_distance"
        case .verticalDistance: return "vertical_distance"
        case .pointLineDistance: return "point_line_distance"
        case .length: return "length"
        case .radius: return "radius"
        case .diameter: return "diameter"
        case .angle: return "angle"
        case .supplementAngle: return "supplement_angle"
        case .lineAngle: return "line_angle"
        case .arcAngle: return "arc_angle"
        case .radialOffset: return "radial_offset"
        case .gap: return "gap"
        }
    }

    func dimensions(of sketch: Sketch) -> [DimensionInfo] {
        sketch.dimensions.map { d in
            DimensionInfo(id: d.id, kind: dimensionKind(d.kind), refs: Sketch.references(d.kind),
                          field: d.unitKind == .angle ? angle(d.expression) : length(d.expression))
        }
    }
}
