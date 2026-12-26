// Ready-made parts to start from: a Gridfinity bin and baseplate, and a corner bracket for 2020 aluminium extrusion. Each opens as an
// ordinary part of ordinary steps, sized by its parameters.
// Gridfinity is Zack Freedman's storage system, which he gave out under the MIT licence (gridfinity.xyz). Only its sizes are used here: a
// 42 mm grid, heights in steps of 7 mm, and the foot that drops into the baseplate.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public enum ReadyMadePart: String, CaseIterable, Identifiable, Sendable {
    case gridBin, gridPlate, cornerBracket

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .gridBin: "Gridfinity Bin"
        case .gridPlate: "Gridfinity Baseplate"
        case .cornerBracket: "2020 Corner Bracket"
        }
    }

    public var help: String {
        switch self {
        case .gridBin: "An open bin for a Gridfinity baseplate. Set how many cells wide and deep it is, and how high"
        case .gridPlate: "The plate Gridfinity bins stand in, as many cells as you need"
        case .cornerBracket: "Joins two 20 × 20 mm aluminium extrusions at a right angle with M5 bolts and slot nuts"
        }
    }

    public var document: CADDocument {
        switch self {
        case .gridBin: Self.bin()
        case .gridPlate: Self.plate()
        case .cornerBracket: Self.bracket()
        }
    }

    // MARK: Gridfinity

    /// A square with round corners about the middle of the first cell, which has its corner at the origin.
    private static func cell(_ side: Double, radius r: Double, id: String) -> (feature: (PlaneRef, FeatureID) -> Feature, profile: ProfileRef) {
        var s = Sketch()
        let lo = 21 - side / 2, hi = 21 + side / 2
        func point(_ x: Double, _ y: Double) -> EntityID {
            let p = s.addPoint(x, y, id: "\(id).p\(s.points.count)")
            s.constrain(.fix(p, x: x, y: y))
            return p
        }
        let corners = [(hi - r, lo + r, 270.0), (hi - r, hi - r, 0), (lo + r, hi - r, 90), (lo + r, lo + r, 180)]
        var ends: [(start: EntityID, end: EntityID)] = [], curves: [EntityID] = []
        for (k, (x, y, from)) in corners.enumerated() {
            func at(_ degrees: Double) -> EntityID { point(x + r * cos(degrees * .pi / 180), y + r * sin(degrees * .pi / 180)) }
            let start = at(from), end = at(from + 90)
            curves.append(s.addArc(center: point(x, y), start: start, end: end, id: "\(id).arc\(k + 1)"))
            ends.append((start, end))
        }
        for k in 0..<4 { curves.append(s.addLine(ends[k].end, ends[(k + 1) % 4].start, id: "\(id).line\(k + 1)")) }
        let sketch = s
        return ({ plane, feature in Feature(id: feature, name: "Outline \(String(format: "%g", side)) mm", .sketch(SketchFeature(plane: plane, sketch: sketch))) },
                ProfileRef(curves: curves, hintU: 21, hintV: 21))
    }

    /// The steps of a Gridfinity foot as a body of its own: out at 45°, straight up, out at 45° again. `bottom`: its side and corner radius
    /// where it is narrowest.
    private static func foot(bottom: Double, radius: Double, first: Double, last: String, name: String) -> [Feature] {
        let low = cell(bottom, radius: radius, id: "low"), mid = cell(bottom + 2 * first, radius: radius + first, id: "mid")
        func pull(_ id: String, _ sketch: FeatureID, _ profile: ProfileRef, _ height: String, leaning: Bool, join: Bool) -> Feature {
            var e = ExtrudeFeature(sketch: sketch, profiles: [profile], extent: .distance(height), operation: join ? .join : .newBody, target: join ? "foot" : nil)
            if leaning { e.taper = "45 deg" }
            return Feature(id: id, name: join ? "\(name) \(id)" : name, .extrude(e))
        }
        return [
            low.feature(.xy, "lowSketch"),
            pull("foot", "lowSketch", low.profile, "\(first) mm", leaning: true, join: false),
            Feature(id: "midPlane", name: "Straight part", .plane(PlaneFeature(base: .xy, offset: "\(first) mm"))),
            mid.feature(.plane("midPlane"), "midSketch"),
            pull("straight", "midSketch", mid.profile, "1.8 mm", leaning: false, join: true),
            Feature(id: "topPlane", name: "Upper slope", .plane(PlaneFeature(base: .xy, offset: "\(first + 1.8) mm"))),
            mid.feature(.plane("topPlane"), "topSketch"),
            pull("slope", "topSketch", mid.profile, last, leaning: true, join: true),
        ]
    }

    private static let hiddenHelpers: Set<FeatureID> = ["lowSketch", "midPlane", "midSketch", "topPlane", "topSketch"]

    /// Repeats the foot over the grid, one body for each cell.
    private static let grid = [
        Feature(id: "row", name: "Cells across", .pattern(PatternFeature(kind: .linear, bodies: ["foot"], axis: .x, count: "CellsWide", spacing: "42 mm", operation: .join))),
        Feature(id: "rows", name: "Cells deep", .pattern(PatternFeature(kind: .linear, bodies: ["foot"], axis: .y, count: "CellsDeep", spacing: "42 mm", operation: .join))),
    ]

    private static func corners(_ body: FeatureID, _ size: String) -> Feature {
        let edges = [("front", "right"), ("right", "back"), ("back", "left"), ("left", "front")]
            .map { EdgeRef(body: body, edge: ["\(body).\($0.0)", "\(body).\($0.1)"].sorted().joined(separator: "|")) }
        return Feature(id: "corners", name: "Round corners", .fillet(EdgeFeature(edges: edges, size: size)))
    }

    static func bin() -> CADDocument {
        var doc = CADDocument()
        doc.parameters = [
            Parameter("CellsWide", "2", unit: .none, comment: "How many 42 mm cells the bin takes from left to right"),
            Parameter("CellsDeep", "1", unit: .none, comment: "How many 42 mm cells the bin takes from front to back"),
            Parameter("HeightSteps", "3", unit: .none, comment: "How high the bin is, in steps of 7 mm, the feet included"),
            Parameter("WallThickness", "1.2 mm", comment: "How thick the walls and the floor are"),
        ]
        doc.features = [
            Feature(id: "footTop", name: "Top of the feet", .plane(PlaneFeature(base: .xy, offset: "4.75 mm"))),
            // Half a millimetre smaller than its cells, so that bins stand side by side.
            Feature(id: "bin", name: "Bin", .primitive(PrimitiveFeature(kind: .box, plane: .plane("footTop"), u: "21 mm * CellsWide", v: "21 mm * CellsDeep",
                                                                       width: "42 mm * CellsWide - 0.5 mm", length: "42 mm * CellsDeep - 0.5 mm", height: "7 mm * HeightSteps - 4.75 mm"))),
            corners("bin", "3.75 mm"),
            Feature(id: "hollow", name: "Hollow", .shell(ShellFeature(body: "bin", faces: [FaceRef(body: "bin", face: "bin.top")], thickness: "WallThickness"))),
        ] + foot(bottom: 35.6, radius: 0.8, first: 0.8, last: "2.15 mm", name: "Foot") + grid + [
            Feature(id: "whole", name: "Feet on the bin", .combine(CombineFeature(target: "bin", tools: ["foot"]))),
        ]
        doc.hidden = hiddenHelpers.union(["footTop"])
        doc.bodyNames = ["bin": "Gridfinity bin"]
        doc.printDown = [:]
        return doc
    }

    static func plate() -> CADDocument {
        var doc = CADDocument()
        doc.parameters = [
            Parameter("CellsWide", "3", unit: .none, comment: "How many bins of one cell stand side by side"),
            Parameter("CellsDeep", "2", unit: .none, comment: "How many bins of one cell stand one behind the other"),
            // At the full 4.65 mm the ridges between the cells would end in a knife's edge, which doesn't print.
            Parameter("PlateHeight", "4.4 mm", comment: "How high the plate is. The ridges between the cells get thinner upwards: 4.4 mm leaves half a millimetre"),
        ]
        doc.features = [
            Feature(id: "plate", name: "Plate", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "21 mm * CellsWide", v: "21 mm * CellsDeep",
                                                                           width: "42 mm * CellsWide", length: "42 mm * CellsDeep", height: "PlateHeight"))),
            corners("plate", "4 mm"),
        ] + foot(bottom: 36.3, radius: 1.15, first: 0.7, last: "PlateHeight - 2.5 mm", name: "Socket") + grid + [
            Feature(id: "whole", name: "Sockets in the plate", .combine(CombineFeature(target: "plate", tools: ["foot"], operation: .cut))),
        ]
        doc.hidden = hiddenHelpers
        doc.bodyNames = ["plate": "Gridfinity baseplate"]
        return doc
    }

    // MARK: 2020 extrusion

    static func bracket() -> CADDocument {
        func box(_ id: FeatureID, _ name: String, u: String, v: String, _ w: String, _ l: String, _ h: String, join: Bool) -> Feature {
            Feature(id: id, name: name, .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: u, v: v, width: w, length: l, height: h,
                                                                   operation: join ? .join : .newBody, target: join ? "bracket" : nil)))
        }
        var doc = CADDocument()
        doc.parameters = [
            Parameter("LegLength", "40 mm", comment: "How far the bracket reaches along each extrusion"),
            Parameter("LegThickness", "5 mm", comment: "How thick the two legs are"),
            Parameter("BoltHole", "5.5 mm", comment: "The holes for the M5 bolts"),
            Parameter("WebThickness", "3 mm", comment: "The plate that joins the two legs at the side. It lies on the bed, so nothing needs support"),
        ]
        // Drawn as it prints: lying on its side, the layers running round the corner without a break. z is along the width.
        var web = Sketch()
        let p = [web.addPoint(0, 0, id: "w0"), web.addPoint(40, 0, id: "w1"), web.addPoint(0, 40, id: "w2")]
        let lines = [web.addLine(p[0], p[1], id: "webBottom"), web.addLine(p[1], p[2], id: "webSlope"), web.addLine(p[2], p[0], id: "webSide")]
        web.constrain(.fix(p[0], x: 0, y: 0))
        web.constrain(.horizontal(lines[0])); web.constrain(.vertical(lines[2]))
        web.dimension(.distance(p[0], p[1]), "LegLength")
        web.dimension(.distance(p[0], p[2]), "LegLength")
        doc.features = [
            box("bracket", "Bracket", u: "LegLength / 2", v: "LegThickness / 2", "LegLength", "LegThickness", "20 mm", join: false),
            box("leg", "Second leg", u: "LegThickness / 2", v: "LegLength / 2", "LegThickness", "LegLength", "20 mm", join: true),
            Feature(id: "webSketch", name: "Side plate outline", .sketch(SketchFeature(plane: .xy, sketch: web))),
            Feature(id: "web", name: "Side plate", .extrude(ExtrudeFeature(sketch: "webSketch", profiles: [ProfileRef(curves: lines, hintU: 10, hintV: 10)],
                                                                          extent: .distance("WebThickness"), operation: .join, target: "bracket"))),
        ]
        // The bolt heads need 5 mm of room to the other leg and to the end.
        let near = "LegThickness + 7 mm", far = "LegLength - 7 mm"
        for (n, u) in [near, far].enumerated() {
            // On both faces u runs up the bracket's width; v runs along the leg, backwards on the front one.
            for (id, face, v) in [("holeA", "bracket.front", "-(\(u))"), ("holeB", "bracket.left", u)] {
                doc.features.append(Feature(id: "\(id)\(n + 1)", name: "Bolt hole", .hole(HoleFeature(
                    face: FaceRef(body: "bracket", face: face), u: "10 mm", v: v, diameter: "BoltHole", depth: nil))))
            }
        }
        doc.hidden = ["webSketch"]
        doc.bodyNames = ["bracket": "2020 corner bracket"]
        return doc
    }
}
