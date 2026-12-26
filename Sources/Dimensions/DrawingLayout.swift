// File ▸ Drawing With Sizes: where everything goes on the page. The three views lie on the side they are seen from (the top view above the
// front, the right side to its right), at the largest standard scale that leaves room for the sizes. Sizes between two points stand in
// rows outside their view, the short ones nearest; round ones stand beside it with a line to the circle. Nothing is ever written on the
// part. All in millimetres of paper, from the page's lower left corner; DrawingPage.swift draws it.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import CoreText
import Foundation
import simd

/// A drawing scale as it is written: 1:2 is half size.
struct DrawingScale: Equatable, Sendable {
    var paper: Double
    var real: Double
    var factor: Double { paper / real }
    var title: String { "\(Int(paper)):\(Int(real))" }

    /// The scales drawings are made at (ISO 5455), the largest first.
    static let standard: [DrawingScale] = [50, 20, 10, 5, 2].map { DrawingScale(paper: $0, real: 1) }
        + [1, 2, 5, 10, 20, 50, 100, 200, 500, 1000, 2000, 5000, 10000].map { DrawingScale(paper: 1, real: $0) }
}

/// An upright box on the page.
struct DrawingBox: Equatable, Sendable {
    var lo: SIMD2<Double>
    var hi: SIMD2<Double>
    var size: SIMD2<Double> { hi - lo }
    var center: SIMD2<Double> { (lo + hi) / 2 }

    func grown(_ d: Double) -> DrawingBox { DrawingBox(lo: lo - d, hi: hi + d) }
    func meets(_ o: DrawingBox) -> Bool { lo.x < o.hi.x && o.lo.x < hi.x && lo.y < o.hi.y && o.lo.y < hi.y }
    func contains(_ p: SIMD2<Double>) -> Bool { p.x >= lo.x && p.x <= hi.x && p.y >= lo.y && p.y <= hi.y }
    mutating func add(_ p: SIMD2<Double>) { lo = simd_min(lo, p); hi = simd_max(hi, p) }

    /// The share of the way from `a` to `b` that lies inside, nil when they miss it.
    func inside(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> ClosedRange<Double>? {
        var t0 = 0.0, t1 = 1.0
        for i in 0..<2 {
            let d = b[i] - a[i]
            if abs(d) < 1e-12 {
                if a[i] <= lo[i] || a[i] >= hi[i] { return nil }
            } else {
                let p = (lo[i] - a[i]) / d, q = (hi[i] - a[i]) / d
                t0 = max(t0, min(p, q))
                t1 = min(t1, max(p, q))
            }
        }
        return t0 < t1 ? t0...t1 : nil
    }
}

struct DrawingPage: Equatable, Sendable {
    struct Text: Equatable, Sendable {
        var string: String
        /// Around the letters. `upright`: they read from the bottom to the top.
        var box: DrawingBox
        var size: Double
        var upright = false
        var bold = false
        /// The size it is, for a click on it.
        var id: String?
    }
    enum Style: Sendable { case edge, hidden, thin }
    struct Stroke: Equatable, Sendable {
        var points: [SIMD2<Double>]
        var style: Style
    }
    /// An arrowhead: its tip, and the way it points.
    struct Arrow: Equatable, Sendable {
        var tip: SIMD2<Double>
        var direction: SIMD2<Double>
    }
    /// A view on the page: `corner` is where the part's own `origin` (the view's lower left) lies.
    struct Placed: Equatable, Sendable {
        var origin: SIMD2<Double>
        var corner: SIMD2<Double>
        var box: DrawingBox
        var factor: Double
        func toPage(_ p: SIMD2<Double>) -> SIMD2<Double> { corner + (p - origin) * factor }
        func toPart(_ p: SIMD2<Double>) -> SIMD2<Double> { origin + (p - corner) / factor }
    }
    /// One size, for the list beside the page.
    struct Entry: Equatable, Sendable, Identifiable {
        enum State: Sendable { case shown, off, noRoom, bodyNotShown, gone }
        var id: String
        var title: String
        var value: String
        var state: State
        /// Added by the user, not automatic.
        var added = false
        /// What `DrawingSheet.leftOut` calls an automatic size.
        var keys: [String] = []
    }

    var size: SIMD2<Double>
    var scale: DrawingScale
    var views: [DrawingView: Placed] = [:]
    var texts: [Text] = []
    var strokes: [Stroke] = []
    var arrows: [Arrow] = []
    var entries: [Entry] = []

    static let a4 = SIMD2<Double>(210, 297)
}

struct DrawingLayout {
    /// What the page says besides the part: its name, the day, and how lengths read.
    struct Words {
        var name: String
        var date: String
        var units = MeasureUnits()
        /// The size name a thread step gives a hole ("M8x1.25"), by the name the kernel has for it.
        var thread: (String) -> String? = { _ in nil }
        /// Bodies that are in the part but not on the page.
        var notShown: Set<FeatureID> = []
        /// The body whose own page this is; nil for the page of everything together.
        var body: FeatureID?
        /// Which page this is, and of how many.
        var number = 1
        var count = 1

        /// A length on the page: to a tenth of a millimetre, and under 10 mm (a hole, a gap) to a hundredth. No printer is finer.
        func size(_ mm: Double) -> String { units.sheet(mm) }
        /// What an overall size is called in `DrawingSheet.leftOut`.
        func overall(_ id: String) -> String { body.map { "\($0)/\(id)" } ?? id }
    }

    /// The page shows several bodies together: just what it looks like and how large it is. Their holes and what is behind are on their
    /// own pages, where one can tell what belongs to what.
    private static func isTogether(_ d: PartDrawing, _ words: Words) -> Bool { words.body == nil && d.bodies.count > 1 }

    /// Whether an added size belongs on the page. One added on a body's own page stays when that body is the only one shown.
    static func isOn(_ s: DrawingSize, _ d: PartDrawing, _ body: FeatureID?) -> Bool {
        s.page == body || (body == nil && d.bodies.count == 1 && s.page.map(d.bodies.contains) ?? false)
    }

    // Paper millimetres. Home printers leave up to 6 mm along the edges white.
    static let margin = 10.0
    static let strip = 17.0
    static let letters = 3.5
    private static let firstRow = 8.0
    private static let row = 6.5
    private static let gap = 14.0

    /// The page for a part: A4, upright or on its side, whichever takes the larger scale.
    static func page(_ d: PartDrawing, _ sheet: DrawingSheet, _ words: Words) -> DrawingPage {
        let all = sizes(d, sheet, words)
        func best(_ sizes: [Size], _ dropped: Int) -> DrawingPage {
            let notes = notes(d, all.entries, dropped, words)
            for scale in DrawingScale.standard {
                var layout = DrawingLayout(d, scale)
                // The bare views are measured first: most scales are out at once.
                let bare = d.extent * scale.factor
                guard bare.x + bare.y + gap < 280, bare.y + bare.z < 280 else { continue }
                layout.place(sizes)
                let used = layout.used.size
                let pages = [SIMD2(DrawingPage.a4.y, DrawingPage.a4.x), DrawingPage.a4]
                let fits = pages.compactMap { page -> (SIMD2<Double>, Double)? in
                    let room = SIMD2(page.x - 2 * margin, page.y - 2 * margin - strip - Double(notes.count) * 5)
                    guard used.x <= room.x, used.y <= room.y else { return nil }
                    return (page, max(used.x / room.x, used.y / room.y))
                }
                if let page = fits.min(by: { $0.1 < $1.1 - 1e-9 })?.0 { return layout.finished(page, sheet, notes, words, all.entries) }
            }
            // Larger than ten thousand times the page: nothing a home printer or a workshop makes.
            var layout = DrawingLayout(d, DrawingScale(paper: 1, real: 100_000))
            layout.place(sizes)
            return layout.finished(DrawingPage.a4, sheet, notes, words, all.entries)
        }
        let full = best(all.sizes, 0)
        // Dozens of different holes would push the scale down until the part is a stamp. Then the commonest are kept.
        let holes = all.sizes.filter { $0.isHoles }
        guard holes.count > 8 else { return full }
        let bare = best(all.sizes.filter { !$0.isHoles }, 0)
        guard full.scale.factor < bare.scale.factor / 2.6 else { return full }
        let order = holes.sorted { $0.count > $1.count }
        for keep in stride(from: holes.count - 1, through: 8, by: -1) {
            let kept = Set(order.prefix(keep).map(\.id))
            var page = best(all.sizes.filter { !$0.isHoles || kept.contains($0.id) }, holes.count - keep)
            if page.scale.factor >= bare.scale.factor / 2.6 || keep == 8 {
                for i in page.entries.indices where page.entries[i].state == .shown && holes.contains(where: { $0.id == page.entries[i].id })
                    && !kept.contains(page.entries[i].id) { page.entries[i].state = .noRoom }
                return page
            }
        }
        return full
    }

    // MARK: - the sizes

    /// A size that goes on the page.
    struct Size {
        enum Shape {
            /// Level or upright, between two points of the view, in a row beside it.
            case row(upright: Bool, SIMD2<Double>, SIMD2<Double>)
            /// Beside the view with a line to one of these circles.
            case circles([SIMD2<Double>], radius: Double)
            /// The same, to a point: the middle of an arc.
            case point(SIMD2<Double>)
            /// Slanted: a line between the points, its number beside the view.
            case slant(SIMD2<Double>, SIMD2<Double>)
        }
        var id: String
        var view: DrawingView
        var shape: Shape
        var text: String
        var overall = false
        var isHoles = false
        var count = 1
    }

    private static func sizes(_ d: PartDrawing, _ sheet: DrawingSheet, _ words: Words) -> (sizes: [Size], entries: [DrawingPage.Entry]) {
        var sizes: [Size] = [], entries: [DrawingPage.Entry] = []

        // The overall sizes, once each: width and height at the front, depth at the side.
        func overall(_ name: String, _ title: String, _ axis: Int, _ view: DrawingView, upright: Bool) {
            let id = words.overall(name), lo = view.project(d.lo), hi = view.project(d.hi)
            let text = (d.roundAbout.map { $0 != axis } ?? false ? "Ø" : "") + words.size(d.extent[axis])
            let on = !sheet.leftOut.contains(id)
            entries.append(.init(id: id, title: title, value: text, state: on ? .shown : .off, keys: [id]))
            if on { sizes.append(Size(id: id, view: view, shape: .row(upright: upright, lo, upright ? SIMD2(lo.x, hi.y) : SIMD2(hi.x, lo.y)), text: text, overall: true)) }
        }
        overall("width", "Width", 0, .front, upright: false)
        overall("depth", "Depth", 1, .right, upright: false)
        overall("height", "Height", 2, .front, upright: true)

        for h in isTogether(d, words) ? [] : d.holes {
            let id = "holes " + h.faces[0]
            let count = max(h.centers.count, 1)
            let text = hole(h, words)
            let on = !h.faces.contains(where: sheet.leftOut.contains)
            entries.append(.init(id: id, title: count > 1 ? "Holes" : "Hole", value: text, state: on ? .shown : .off, keys: h.faces))
            guard on, let view = h.view else { continue }  // one at an angle is said in a note
            sizes.append(Size(id: id, view: view, shape: .circles(h.centers, radius: h.bores[0].diameter / 2), text: text, isHoles: true, count: count))
        }

        for s in sheet.added where isOn(s, d, words.body) {
            let title = "\(s.kind.title), \(s.view.title.lowercased())"
            guard let m = d.measure(s) else {
                // A body that is hidden, or there for reference, isn't on the page; its sizes come back with it.
                let away = [s.from.edge.body, s.to?.edge.body].compactMap { $0 }.contains { !d.bodies.contains($0) && words.notShown.contains($0) }
                entries.append(.init(id: s.id, title: title, value: "", state: away ? .bodyNotShown : .gone, added: true))
                continue
            }
            let shape: Size.Shape, text: String
            switch m {
            case .between(let a, let b, let value):
                text = words.size(value)
                let v = b - a
                switch s.kind {
                case .across: shape = .row(upright: false, a, b)
                case .up: shape = .row(upright: true, a, b)
                default: shape = abs(v.y) < 1e-6 ? .row(upright: false, a, b) : abs(v.x) < 1e-6 ? .row(upright: true, a, b) : .slant(a, b)
                }
            case .circle(let c, let radius): (shape, text) = (.circles([c], radius: radius), "Ø" + words.size(2 * radius))
            case .arc(_, let radius, let at): (shape, text) = (.point(at), "R" + words.size(radius))
            }
            entries.append(.init(id: s.id, title: title, value: text, state: .shown, added: true))
            sizes.append(Size(id: s.id, view: s.view, shape: shape, text: text))
        }
        return (sizes, entries)
    }

    /// "2× Ø6, 5 deep", "M8x1.25 thread, 12 deep", and for a hole that gets wider: "4× Ø4.5 hole, Ø8 recess 3 deep".
    static func hole(_ h: DrawingHoles, _ words: Words) -> String {
        let count = h.centers.count > 1 ? "\(h.centers.count)× " : ""
        func width(_ b: DrawingHoles.Bore) -> String {
            let s = "Ø" + words.size(b.diameter)
            return b.thread.map { step in words.thread(step).map { "\($0) thread" } ?? "threaded, \(s) inside" } ?? s
        }
        func deep(_ b: DrawingHoles.Bore) -> String? { b.depth.map { "\(words.size($0)) deep" } }
        guard h.bores.count > 1 else { return count + [width(h.bores[0]), deep(h.bores[0])].compactMap { $0 }.joined(separator: ", ") }
        return count + h.bores.enumerated().map { i, b in
            // The narrowest is the hole; one with a depth of its own is sunk into the face, one without is a wider stretch further in.
            let kind = b.thread != nil ? nil : i == 0 ? "hole" : b.depth != nil ? "recess" : "wider part"
            return [width(b), kind, deep(b)].compactMap { $0 }.joined(separator: " ")
        }.joined(separator: ", ")
    }

    /// What has to be said in words, above the strip at the bottom.
    private static func notes(_ d: PartDrawing, _ entries: [DrawingPage.Entry], _ dropped: Int, _ words: Words) -> [String] {
        var out: [String] = []
        let angled = d.holes.filter { h in h.view == nil && entries.contains { $0.keys == h.faces && $0.state == .shown } }
        if !angled.isEmpty {
            // As many as fit one line, whatever the part.
            let shown = angled.prefix(3).map { hole($0, words) }
            out.append("At an angle to these views: " + shown.joined(separator: "; ") + (angled.count > 3 ? "; and \(angled.count - 3) more" : ""))
        }
        if dropped > 0 { out.append("\(dropped) more hole \(dropped == 1 ? "size" : "sizes") did not fit on this page.") }
        let gone = entries.filter { $0.state == .gone }.count
        if gone > 0 { out.append("Note: \(gone) added \(gone == 1 ? "size is" : "sizes are") missing: the part has changed there.") }
        return out
    }

    // MARK: - placing

    private let drawing: PartDrawing
    private let scale: DrawingScale
    private var page: DrawingPage
    private var used = DrawingBox(lo: .zero, hi: .zero)
    /// The lines from the numbers to the circles: they don't cross.
    private var leaders: [(SIMD2<Double>, SIMD2<Double>)] = []

    private init(_ d: PartDrawing, _ s: DrawingScale) {
        drawing = d
        scale = s
        page = DrawingPage(size: .zero, scale: s)
    }

    private mutating func put(_ view: DrawingView, at corner: SIMD2<Double>) {
        let lo = view.project(drawing.lo), hi = view.project(drawing.hi)
        let box = DrawingBox(lo: corner, hi: corner + (hi - lo) * scale.factor)
        page.views[view] = .init(origin: lo, corner: corner, box: box, factor: scale.factor)
        used.add(box.lo)
        used.add(box.hi)
    }

    private mutating func title(_ view: DrawingView, above y: Double) {
        let at = SIMD2(page.views[view]!.box.lo.x, y + 1.5)
        let size = 3.0
        add(.init(string: view.title, box: DrawingBox(lo: at, hi: at + SIMD2(Self.width(view.title, size), size)), size: size))
    }

    private mutating func add(_ t: DrawingPage.Text) {
        page.texts.append(t)
        used.add(t.box.lo)
        used.add(t.box.hi)
    }

    private mutating func add(_ points: [SIMD2<Double>]) {
        page.strokes.append(.init(points: points, style: .thin))
        points.forEach { used.add($0) }
    }

    /// Everything on an endless sheet, the front's lower left corner at zero.
    private mutating func place(_ sizes: [Size]) {
        let e = drawing.extent * scale.factor
        put(.front, at: .zero)
        put(.top, at: SIMD2(0, e.z + Self.gap))
        title(.front, above: e.z)
        var tops = e.z + Self.gap + e.y
        rows(sizes, .front, upright: false, side: -1)
        rows(sizes, .front, upright: true, side: -1)
        tops = max(tops, rows(sizes, .top, upright: false, side: 1))
        rows(sizes, .top, upright: true, side: -1)
        title(.top, above: tops)
        let front = beside(sizes, .front, from: e.x + 6), _ = beside(sizes, .top, from: e.x + 6)
        // The right side starts clear of what stands beside the front.
        put(.right, at: SIMD2(max(e.x + Self.gap, front + 8, page.texts.first { $0.string == DrawingView.front.title }!.box.hi.x + 6), 0))
        title(.right, above: e.z)
        rows(sizes, .right, upright: false, side: -1)
        let right = rows(sizes, .right, upright: true, side: 1)
        _ = beside(sizes, .right, from: right + 6)
        // A number is never crossed by a line: the thin ones stop short of it.
        page.strokes = page.strokes.flatMap { $0.style == .thin ? broken($0) : [$0] }
    }

    /// The sizes between two points on one side of a view, in rows going outwards; returns how far out they reach.
    @discardableResult
    private mutating func rows(_ sizes: [Size], _ view: DrawingView, upright: Bool, side: Double) -> Double {
        struct Row { var size: Size, a: SIMD2<Double>, b: SIMD2<Double>, from: Double, to: Double, width: Double }
        let placed = page.views[view]!
        // Along the row and across it: x and y, or y and x.
        let i = upright ? 1 : 0, o = 1 - i
        let edge = side > 0 ? placed.box.hi[o] : placed.box.lo[o]
        let mine = sizes.compactMap { s -> Row? in
            guard s.view == view, case .row(upright, let p, let q) = s.shape else { return nil }
            let a = placed.toPage(p), b = placed.toPage(q)
            return Row(size: s, a: a[i] < b[i] ? a : b, b: a[i] < b[i] ? b : a, from: min(a[i], b[i]), to: max(a[i], b[i]), width: Self.width(s.text, Self.letters))
        }.sorted { ($0.to - $0.from, $0.size.overall ? 1 : 0) < ($1.to - $1.from, $1.size.overall ? 1 : 0) }
        var taken: [Int: [ClosedRange<Double>]] = [:]
        var reach = edge
        for (n, s) in mine.enumerated() {
            let later = mine[(n + 1)...].flatMap { [$0.from, $0.to] } + [s.from, s.to]
            let short = s.to - s.from < 7  // no room for the arrows between: they point in from outside
            // The number over the middle of its line, or along it where the lines of the sizes further out don't pass, or beside it.
            var spots = [(s.from + s.to) / 2]
            var at = s.from + s.width / 2 + 1
            while at < s.to - s.width / 2 - 1 { spots.append(at); at += 1 }
            let wide = s.width + 1 > s.to - s.from
            if wide { spots = [s.to + s.width / 2 + 5, s.from - s.width / 2 - 5] }
            spots = spots.filter { c in !later.contains { abs($0 - c) < s.width / 2 + 0.6 } } + spots.prefix(1)
            search: for r in 0..<200 {
                let line = edge + side * (Self.firstRow + Double(r) * Self.row)
                for c in spots {
                    var lo = SIMD2<Double>.zero, hi = SIMD2<Double>.zero
                    lo[i] = c - s.width / 2
                    hi[i] = c + s.width / 2
                    // Over a level line; left of an upright one, where it reads from the right.
                    lo[o] = upright ? line - 0.8 - Self.letters : line + 0.8
                    hi[o] = lo[o] + Self.letters
                    let box = DrawingBox(lo: lo, hi: hi)
                    var range = min(s.from, lo[i])...max(s.to, hi[i])
                    if short { range = min(range.lowerBound, s.from - 5)...max(range.upperBound, s.to + 5) }
                    if (taken[r] ?? []).contains(where: { $0.lowerBound < range.upperBound - 1e-6 && range.lowerBound < $0.upperBound - 1e-6 }) { continue }
                    if page.texts.contains(where: { $0.box.meets(box.grown(0.8)) }) { continue }
                    if page.views.values.contains(where: { $0.box.meets(box.grown(0.8)) }) { continue }
                    taken[r, default: []].append(range)
                    add(.init(string: s.size.text, box: box, size: Self.letters, upright: upright, id: s.size.id))
                    // From just off the point to just past the row.
                    for p in [s.a, s.b] {
                        var start = p, end = p
                        start[o] = p[o] + side
                        end[o] = line + side * 1.5
                        add([start, end])
                    }
                    var a = SIMD2<Double>.zero, b = a, out = a
                    a[i] = short ? min(s.from - 5, wide ? lo[i] : .infinity) : s.from
                    b[i] = short ? max(s.to + 5, wide && c > s.to ? hi[i] : -.infinity) : wide && c > s.to ? hi[i] : s.to
                    if !short, wide, c < s.from { a[i] = lo[i] }
                    a[o] = line
                    b[o] = line
                    add([a, b])
                    out[i] = short ? 1 : -1
                    var tip = SIMD2<Double>.zero
                    tip[o] = line
                    tip[i] = s.from
                    page.arrows.append(.init(tip: tip, direction: out))
                    tip[i] = s.to
                    page.arrows.append(.init(tip: tip, direction: -out))
                    reach = side > 0 ? max(reach, line + 1.5, hi[o]) : min(reach, line - 1.5, lo[o])
                    break search
                }
            }
        }
        return reach
    }

    /// The round sizes of a view (and slanted ones), one under the other to its right; returns how far right they reach.
    private mutating func beside(_ sizes: [Size], _ view: DrawingView, from x: Double) -> Double {
        let placed = page.views[view]!
        struct Beside { var size: Size, spots: [(SIMD2<Double>, Double)] }  // where the line may go, with the circle's radius
        let mine = sizes.compactMap { s -> Beside? in
            guard s.view == view else { return nil }
            switch s.shape {
            case .row: return nil
            // Those furthest right first: a shorter line, across less of the part.
            case .circles(let c, let r): return Beside(size: s, spots: c.map { (placed.toPage($0), r * placed.factor) }.sorted { ($0.0.x, $0.0.y) > ($1.0.x, $1.0.y) }.prefix(24).map { $0 })
            case .point(let p): return Beside(size: s, spots: [(placed.toPage(p), 0)])
            case .slant(let a, let b):
                return Beside(size: s, spots: [((placed.toPage(a) + placed.toPage(b)) / 2, 0)])
            }
        }.sorted { ($0.spots[0].0.y, $0.spots[0].0.x) > ($1.spots[0].0.y, $1.spots[0].0.x) }
        guard !mine.isEmpty else { return placed.box.hi.x }
        for s in mine {
            guard case .slant(let p, let q) = s.size.shape else { continue }
            let a = placed.toPage(p), b = placed.toPage(q), d = simd_normalize(b - a)
            add([a, b])
            page.arrows += [.init(tip: a, direction: -d), .init(tip: b, direction: d)]
        }
        // Each takes the best place that is left, so the order matters: from the top and from the bottom, and the tidier of the two stays.
        let circles = mine.flatMap { m in m.spots }, widths = Dictionary(mine.map { ($0.size.id, Self.width($0.size.text, Self.letters)) }) { a, _ in a }
        var down = self, up = self
        let a = mine.reduce(0) { $0 + down.putBeside($1.size, $1.spots, placed, view, x, widths[$1.size.id]!, circles) }
        // Of holes in one row the right one still goes first, else the left one's line would run across all the others.
        let rising = mine.sorted { (-($0.spots[0].0.y * 100).rounded(), $0.spots[0].0.x) > (-($1.spots[0].0.y * 100).rounded(), $1.spots[0].0.x) }
        let b = rising.reduce(0) { $0 + up.putBeside($1.size, $1.spots, placed, view, x, widths[$1.size.id]!, circles) }
        self = a <= b ? down : up
        let ids = Set(widths.keys)
        return page.texts.filter { $0.id.map(ids.contains) ?? false }.map(\.box.hi.x).max() ?? placed.box.hi.x
    }

    /// Puts one of them down, and returns how far from ideal its place is.
    private mutating func putBeside(_ size: Size, _ spots: [(SIMD2<Double>, Double)], _ placed: DrawingPage.Placed, _ view: DrawingView, _ x: Double,
                                    _ width: Double, _ circles: [(SIMD2<Double>, Double)]) -> Double {
        var best: (cost: Double, box: DrawingBox, from: SIMD2<Double>, elbow: SIMD2<Double>)?
        for (n, spot) in spots.enumerated() {
            for step in 0..<800 {
                // Nearest the circle's own height first, by turns above and below it.
                let y = spot.0.y + Double((step + 1) / 2) * (step % 2 == 0 ? 1.5 : -1.5)
                // The top view's go up into the free corner, the others down: the views never have to make room for them.
                if view == .top ? y < placed.box.lo.y + 2 : y > placed.box.hi.y - 2 { continue }
                let elbow = SIMD2(x, y)
                let off = elbow - spot.0
                var cost = abs(off.y) + max(0, off.x) * 0.3 + Double(n) * 0.1
                if let best, cost >= best.cost { if abs(off.y) >= best.cost { break } else { continue } }
                let box = DrawingBox(lo: SIMD2(x + 2.5, y - Self.letters / 2), hi: SIMD2(x + 2.5 + width, y + Self.letters / 2))
                guard !page.texts.contains(where: { $0.box.meets(box.grown(0.8)) }) else { continue }
                let from = spot.0 + (simd_length(off) > spot.1 ? spot.1 * simd_normalize(off) : .zero)
                guard !page.texts.contains(where: { $0.box.grown(0.5).inside(from, elbow) != nil }) else { continue }
                // Rather not across other holes, and across another line only when there is no other way: a size is never left out unsaid.
                cost += 4 * Double(circles.filter { c in simd_length(c.0 - spot.0) > 1e-6 && Self.distance(c.0, from, elbow) < c.1 }.count)
                cost += 60 * Double(leaders.filter { Self.cross($0.0, $0.1, from, elbow) }.count)
                if cost < best?.cost ?? .infinity { best = (cost, box, from, elbow) }
            }
        }
        guard let best else { return 1e6 }  // 800 steps are 60 cm of paper each way: some place is always free
        add(.init(string: size.text, box: best.box, size: Self.letters, id: size.id))
        add([best.from, best.elbow, best.elbow + SIMD2(1.8, 0)])
        leaders.append((best.from, best.elbow))
        page.arrows.append(.init(tip: best.from, direction: simd_normalize(best.from - best.elbow)))
        return best.cost
    }

    /// The dashed lines worth drawing: where they lie closer together than they can be told apart on paper (a thread seen from the side,
    /// a row of holes), the longest stay.
    private static func legible(_ hidden: [[SIMD2<Double>]]) -> [[SIMD2<Double>]] {
        struct Cell: Hashable { var x: Int, y: Int }
        func length(_ l: [SIMD2<Double>]) -> Double { zip(l, l.dropFirst()).reduce(0) { $0 + simd_length($1.1 - $1.0) } }
        var taken: [Cell: [SIMD2<Double>]] = [:]  // which way the lines through it run
        let grid = 0.6
        return hidden.map { ($0, length($0)) }.sorted { $0.1 > $1.1 }.compactMap { line, _ in
            var samples: [(SIMD2<Double>, SIMD2<Double>)] = []
            for (a, b) in zip(line, line.dropFirst()) where a != b {
                let d = simd_normalize(b - a), n = max(Int(simd_length(b - a) / 0.3), 1)
                for i in 0..<n { samples.append((a + (b - a) * (Double(i) + 0.5) / Double(n), d)) }
            }
            let cells = samples.map { (Cell(x: Int(($0.0.x / grid).rounded(.down)), y: Int(($0.0.y / grid).rounded(.down))), $0.1) }
            let covered = cells.filter { c, d in taken[c]?.contains { abs(simd_dot($0, d)) > 0.8 } ?? false }.count
            guard Double(covered) < 0.6 * Double(max(cells.count, 1)) else { return nil }
            for (c, d) in cells { taken[c, default: []].append(d) }
            return line
        }
    }

    /// The parts of a thin line outside every number.
    private func broken(_ s: DrawingPage.Stroke) -> [DrawingPage.Stroke] {
        var pieces = zip(s.points, s.points.dropFirst()).map { ($0, $1) }
        for t in page.texts {
            let box = t.box.grown(0.4)
            pieces = pieces.flatMap { a, b -> [(SIMD2<Double>, SIMD2<Double>)] in
                guard let r = box.inside(a, b) else { return [(a, b)] }
                return [(a, a + (b - a) * r.lowerBound), (a + (b - a) * r.upperBound, b)].filter { simd_length($0.1 - $0.0) > 0.05 }
            }
        }
        return pieces.map { .init(points: [$0, $1], style: .thin) }
    }

    // MARK: - the finished page

    /// Moves what was laid out into the middle of the page, draws the part, and writes the strip at the bottom.
    private func finished(_ size: SIMD2<Double>, _ sheet: DrawingSheet, _ notes: [String], _ words: Words, _ entries: [DrawingPage.Entry]) -> DrawingPage {
        let m = Self.margin
        let bottom = m + Self.strip + Double(notes.count) * 5
        let room = DrawingBox(lo: SIMD2(m, bottom), hi: size - m)
        let by = room.center - used.center
        var out = DrawingPage(size: size, scale: scale)
        out.entries = entries
        out.views = page.views.mapValues { v in
            .init(origin: v.origin, corner: v.corner + by, box: DrawingBox(lo: v.box.lo + by, hi: v.box.hi + by), factor: v.factor)
        }
        let together = Self.isTogether(drawing, words)
        for (view, lines) in drawing.lines {
            let v = out.views[view]!
            out.strokes += lines.filter { !$0.hidden }.map { .init(points: $0.points.map(v.toPage), style: .edge) }
            guard together ? sheet.behindAll : !sheet.plain else { continue }
            out.strokes += Self.legible(lines.filter(\.hidden).map { $0.points.map(v.toPage) }).map { .init(points: $0, style: .hidden) }
        }
        // A small cross in the middle of each round hole, where a drill goes.
        for h in together ? [] : drawing.holes {
            guard let view = h.view, let v = out.views[view] else { continue }
            let arm = min(h.bores[0].diameter / 2 * scale.factor * 0.6, 1.5)
            for c in h.centers {
                let p = v.toPage(c)
                out.strokes.append(.init(points: [p - SIMD2(arm, 0), p + SIMD2(arm, 0)], style: .thin))
                out.strokes.append(.init(points: [p - SIMD2(0, arm), p + SIMD2(0, arm)], style: .thin))
            }
        }
        out.strokes += page.strokes.map { .init(points: $0.points.map { $0 + by }, style: $0.style) }
        out.arrows = page.arrows.map { .init(tip: $0.tip + by, direction: $0.direction) }
        out.texts = page.texts.map { t in
            var t = t
            t.box = DrawingBox(lo: t.box.lo + by, hi: t.box.hi + by)
            return t
        }
        out.addStrip(notes, words)
        return out
    }

    // MARK: - help

    /// How wide a text is, in millimetres at a letter height in millimetres.
    static func width(_ s: String, _ size: Double, bold: Bool = false) -> Double {
        CTLineGetTypographicBounds(DrawingPage.line(s, size, bold: bold), nil, nil, nil)
    }

    private static func cross(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>, _ d: SIMD2<Double>) -> Bool {
        func side(_ p: SIMD2<Double>, _ q: SIMD2<Double>, _ r: SIMD2<Double>) -> Double { (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x) }
        return side(a, b, c) * side(a, b, d) < 0 && side(c, d, a) * side(c, d, b) < 0
    }

    private static func distance(_ p: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
        let d = b - a, t = min(max(simd_dot(p - a, d) / max(simd_dot(d, d), 1e-12), 0), 1)
        return simd_length(p - a - t * d)
    }
}

extension DrawingPage {
    /// The part's name, the scale and the units, and a line to check the print with.
    fileprivate mutating func addStrip(_ notes: [String], _ words: DrawingLayout.Words) {
        let left = DrawingLayout.margin, right = size.x - left, top = DrawingLayout.margin + DrawingLayout.strip - 4
        func write(_ s: String, at p: SIMD2<Double>, _ h: Double, bold: Bool = false, id: String? = nil) {
            texts.append(.init(string: s, box: DrawingBox(lo: p, hi: p + SIMD2(DrawingLayout.width(s, h, bold: bold), h)), size: h, bold: bold, id: id))
        }
        for (i, n) in notes.enumerated() { write(n, at: SIMD2(left, top + 2 + Double(notes.count - 1 - i) * 5), 3) }
        strokes.append(.init(points: [SIMD2(left, top), SIMD2(right, top)], style: .thin))

        // The projection's sign: a cone from its small end, and from the side, that end towards the circles.
        let c = SIMD2(right - 14, top - 6.5)
        func circle(_ r: Double) -> [SIMD2<Double>] { (0...48).map { c + r * SIMD2(cos(Double($0) * .pi / 24), sin(Double($0) * .pi / 24)) } }
        strokes += [.init(points: circle(3), style: .thin), .init(points: circle(1.5), style: .thin)]
        strokes.append(.init(points: [SIMD2(5, 1.5), SIMD2(13, 3), SIMD2(13, -3), SIMD2(5, -1.5), SIMD2(5, 1.5)].map { c + $0 }, style: .thin))

        // Exactly 50 mm.
        let end = c.x - 3 - 6, rule = top - 9
        strokes += [.init(points: [SIMD2(end - 50, rule), SIMD2(end, rule)], style: .thin),
                    .init(points: [SIMD2(end - 50, rule - 1.5), SIMD2(end - 50, rule + 1.5)], style: .thin),
                    .init(points: [SIMD2(end, rule - 1.5), SIMD2(end, rule + 1.5)], style: .thin)]
        let check = "Print at 100 %: this line is then 50 mm"
        write(check, at: SIMD2(end - 25 - DrawingLayout.width(check, 2.5) / 2, rule + 2.5), 2.5)

        let room = end - 50 - 6 - left
        write(Self.cut(words.name, 5, bold: true, to: room), at: SIMD2(left, top - 7), 5, bold: true)
        let page = words.count > 1 ? " · Page \(words.number) of \(words.count)" : ""
        write("Scale \(scale.title) · Sizes in \(words.units.us ? "inches" : "mm") · \(words.date)\(page)", at: SIMD2(left, top - 12.5), 3)
    }

    /// The text as far as it fits.
    static func cut(_ s: String, _ size: Double, bold: Bool, to width: Double) -> String {
        guard DrawingLayout.width(s, size, bold: bold) > width else { return s }
        var short = s
        while !short.isEmpty, DrawingLayout.width(short + "…", size, bold: bold) > width { short.removeLast() }
        return short + "…"
    }
}

extension DrawingSize.Kind {
    var title: String {
        switch self {
        case .across: "Across"
        case .up: "Up"
        case .straight: "Straight"
        case .round: "Round"
        }
    }
}
