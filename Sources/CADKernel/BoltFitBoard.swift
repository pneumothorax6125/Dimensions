// The Bolt Fit Test's board: a small plate for one size of bolt with three rows, each step's size written under it. The back row has holes
// the bolt cuts into, the middle row holes it slides through, the front row pockets for its nut. It lies flat with the writing up: nothing
// hangs over, so it prints without supports. A nut pressed in too tight is pushed out again through the hole under it.
// It is made here and not in CADCore because the letters' outlines are needed to lay it out and to cut them.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import simd

extension CADDocument {
    /// The board for one size, as an ordinary part: a plate and three sketches cut into it.
    public static func boltFitTest(_ size: BoltSize) -> CADDocument {
        // Capitals 4 mm tall have strokes 0.8 mm wide, two lines of an ordinary nozzle: the smallest that reads well.
        let labelHeight = 4.0, underLabel = 1.5, betweenRows = 3.0, margin = 3.0, betweenLabels = 2.5
        func g(_ v: Double) -> String { String(format: "%g mm", (v * 1000).rounded() / 1000) }
        func extent(_ text: String) -> (lo: Double, hi: Double) {
            let x = TextOutline.contours(text, fontName: SketchText.defaultFont, height: labelHeight, origin: .zero).flatMap { $0 }.flatMap { $0 }.map(\.x)
            return (x.min() ?? 0, x.max() ?? 0)
        }
        let rows = [(id: "bites", steps: size.bitesSteps), (id: "slides", steps: size.slidesSteps), (id: "pocket", steps: size.pocketSteps)]
        // A pocket stands on a corner: as wide as its flats, and taller.
        func tall(_ row: String, _ step: Double) -> Double { row == "pocket" ? step * 2 / 3.0.squareRoot() : step }
        let columns = rows.map(\.steps.count).max() ?? 0
        let widest = rows.flatMap(\.steps).map { s in let e = extent(BoltSize.stepLabel(s)); return max(e.hi - e.lo, s) }.max() ?? 0
        let pitch = ((widest + betweenLabels) * 2).rounded(.up) / 2
        func x(_ column: Int) -> Double { (Double(column) - Double(columns - 1) / 2) * pitch }
        // The hole rows are a step shorter than the nuts': the size of the bolt goes in the free corner.
        let title = extent(size.name), titleX = x(columns - 1)
        let width = 2 * (titleX + max(title.hi - title.lo, widest) / 2 + margin)
        let depth = 2 * margin + rows.reduce(0) { $0 + tall($1.id, $1.steps.max() ?? 0) + underLabel + labelHeight } + betweenRows * Double(rows.count - 1)

        var holes = Sketch(), pockets = Sketch(), labels = Sketch()
        var holeRefs: [ProfileRef] = [], pocketRefs: [ProfileRef] = []
        func hole(_ id: String, _ at: SIMD2<Double>, _ diameter: Double) {
            let c = holes.addPoint(at.x, at.y, id: id + ".centre")
            holes.constrain(.fix(c, x: at.x, y: at.y))
            holes.addCircle(center: c, radius: diameter / 2, id: id)
            holes.dimension(.diameter(id), g(diameter))
            holeRefs.append(ProfileRef(curves: [id], hintU: at.x, hintV: at.y))
        }
        func pocket(_ id: String, _ at: SIMD2<Double>, _ flats: Double) {
            let centre = pockets.addPoint(at.x, at.y, id: id + ".centre")
            pockets.constrain(.fix(centre, x: at.x, y: at.y))
            // Its first corner up, so the first side is the left upper one and the second stands upright.
            let shape = pockets.addPolygon(center: SketchSnap(at, point: centre), corner: SketchSnap(at + SIMD2(0, flats / 3.0.squareRoot())), sides: 6)
            pockets.constrain(.vertical(shape.lines[1]))
            // Across the flats, as the label says it: from a corner of the upright side to the side opposite.
            if case .line(let corner, _)? = pockets.curve(shape.lines[1])?.geometry {
                pockets.dimension(.pointLineDistance(point: corner, line: shape.lines[4]), g(flats))
            }
            pocketRefs.append(ProfileRef(curves: shape.lines, hintU: at.x, hintV: at.y))
        }
        func label(_ id: String, _ text: String, middle: Double, baseline: Double) {
            let e = extent(text), left = middle - (e.lo + e.hi) / 2
            let p = labels.addPoint(left, baseline, id: id + ".start")
            labels.constrain(.fix(p, x: left, y: baseline))
            labels.texts.append(SketchText(id: id, text: text, position: p, height: g(labelHeight)))
        }
        var top = depth / 2 - margin
        for (r, row) in rows.enumerated() {
            let height = tall(row.id, row.steps.max() ?? 0), y = top - height / 2, baseline = top - height - underLabel - labelHeight
            for (i, step) in row.steps.enumerated() {
                let id = "\(row.id)\(i + 1)", at = SIMD2(x(i), y)
                if row.id == "pocket" {
                    pocket(id, at, step)
                    hole("under\(i + 1)", at, size.clearance)
                } else {
                    hole(id, at, step)
                }
                label("\(id).label", BoltSize.stepLabel(step), middle: x(i), baseline: baseline)
            }
            if r == 0 { label("title", size.name, middle: titleX, baseline: y - labelHeight / 2) }
            top = baseline - betweenRows
        }

        // Which outlines are letters and which the insides of a 0 or a 4, the finished sketch says.
        var letters = CADDocument()
        letters.features = [Feature(id: "labels", name: "Labels", .sketch(SketchFeature(plane: .xy, sketch: labels)))]
        let drawn = Regenerator.regenerate(letters)
        let labelRefs = drawn.sketches["labels"].map { sketch in
            labels.texts.flatMap { sketch.letterRegions(of: $0, parameters: drawn.parameters) }.map { sketch.regions[$0] }
                .map { ProfileRef(curves: $0.tags.split(separator: ",").map(String.init), hintU: $0.sample.x, hintV: $0.sample.y) }
        } ?? []

        func cut(_ id: String, _ name: String, _ sketch: String, _ profiles: [ProfileRef], _ extent: ExtrudeExtent) -> Feature {
            Feature(id: id, name: name, .extrude(ExtrudeFeature(sketch: sketch, profiles: profiles, extent: extent, flipped: extent != .throughAll,
                                                                operation: .cut, target: "board")))
        }
        var doc = CADDocument()
        doc.parameters = [
            Parameter("BoardThickness", "4 mm", comment: "How thick the board is"),
            // Deep enough to feel how a nut sits; a thick nut sticks out, which makes it easy to take out again.
            Parameter("PocketDepth", g(min(size.nutHeight + 0.3, 2.5)), comment: "How deep the nut pockets are"),
            Parameter("LabelDepth", "0.6 mm", comment: "How deep the writing is cut in"),
        ]
        doc.features = [
            Feature(id: "board", name: "Board", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: g(width), length: g(depth), height: "BoardThickness"))),
            Feature(id: "top", name: "Top", .plane(PlaneFeature(base: .xy, offset: "BoardThickness"))),
            Feature(id: "holes", name: "Holes sketch", .sketch(SketchFeature(plane: .xy, sketch: holes))),
            cut("drill", "Holes", "holes", holeRefs, .throughAll),
            Feature(id: "pockets", name: "Nut pockets sketch", .sketch(SketchFeature(plane: .plane("top"), sketch: pockets))),
            cut("nuts", "Nut pockets", "pockets", pocketRefs, .distance("PocketDepth")),
            Feature(id: "labels", name: "Labels sketch", .sketch(SketchFeature(plane: .plane("top"), sketch: labels))),
            cut("letters", "Labels", "labels", labelRefs, .distance("LabelDepth")),
        ]
        doc.hidden = ["top", "holes", "pockets", "labels"]
        doc.bodyNames = ["board": "\(size.name) bolt fit test"]
        doc.printDown = ["board": "board.bottom"]
        return doc
    }
}
