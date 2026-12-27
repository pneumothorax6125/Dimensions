// Builds the mounts (CADCore/PrintMounts.swift): one solid cut from the part or joined to it, like the other Print Shapes.
// Everything is measured from the clicked point: x across the face, y up it, z out of it.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CKernel
import Foundation
import simd

struct PrintMountBuilder {
    private typealias B = PrintShapeBuilder
    let f: PrintShapeFeature
    let body: KBody
    let id: String
    private let at: SIMD3<Double>, n: SIMD3<Double>, x: SIMD3<Double>, y: SIMD3<Double>
    private let rim: [(a: SIMD2<Double>, b: SIMD2<Double>)]
    private let values: (PrintShapeFeature.Field) throws -> Double

    /// How far a shape goes into the face it stands on.
    private static let sunk = PrintShapeBuilder.sunk
    /// The plastic a screw's head hangs behind.
    static let keyholeLip = 2.4
    /// How far the sides of a dovetail lean: 30° from upright, which prints without support.
    static let lean = tan(Double.pi / 6)

    init(_ f: PrintShapeFeature, on body: KBody, frame: Frame, at: SIMD3<Double>, id: String, values: @escaping (PrintShapeFeature.Field) throws -> Double) throws {
        self.f = f; self.body = body; self.id = id; self.at = at; self.values = values
        let up = frame.upright, across = up.xAxis, rising = up.yAxis
        n = simd_normalize(frame.normal)
        x = f.turned ? rising : across
        y = f.turned ? -across : rising
        rim = try B.rim(of: f.face.face, on: body, in: Frame(origin: at, normal: n, xAxis: x))
    }

    // MARK: pieces

    private func point(_ p: SIMD2<Double>, _ z: Double) -> SIMD3<Double> { at + p.x * x + p.y * y + z * n }

    private func rod(_ d: Double, _ p: SIMD2<Double> = .zero, _ from: Double, _ to: Double) throws -> KBody {
        try KBody.primitive(.cylinder(diameter: d, height: to - from), on: Frame(origin: point(p, from), normal: n, xAxis: x), featureID: id)
    }

    private func prism(_ shapes: [[SIMD2<Double>]], _ from: Double, _ to: Double) throws -> KBody {
        try B.solid(shapes, on: Frame(origin: point(.zero, from), normal: n, xAxis: x), along: n, distance: to - from, id: id)
    }

    private func rect(_ x0: Double, _ x1: Double, _ y0: Double, _ y1: Double) -> [SIMD2<Double>] {
        let l = min(x0, x1), r = max(x0, x1), b = min(y0, y1), t = max(y0, y1)
        return [SIMD2(l, b), SIMD2(r, b), SIMD2(r, t), SIMD2(l, t)]
    }

    /// A profile seen from its end, pushed sideways: its points are how far out along `out` and how high over the face. `from` and `to` are
    /// along the direction a quarter turn on from `out`.
    private func bar(_ profile: [SIMD2<Double>], out: SIMD2<Double>, _ from: Double, _ to: Double) throws -> KBody {
        let d = out.x * x + out.y * y, e = -out.y * x + out.x * y
        return try B.solid([profile], on: Frame(origin: at + from * e, normal: -e, xAxis: d), along: e, distance: to - from, id: id)
    }

    /// A round-ended slot between two points.
    private func slot(_ d: Double, _ a: SIMD2<Double>, _ b: SIMD2<Double>, _ from: Double, _ to: Double) throws -> KBody {
        let way = simd_normalize(b - a), side = d / 2 * SIMD2(-way.y, way.x)
        return try all([prism([[a - side, b - side, b + side, a + side]], from, to), rod(d, a, from, to), rod(d, b, from, to)])
    }

    private func all(_ pieces: [KBody]) throws -> KBody {
        guard var out = pieces.first else { throw KernelError(message: "there is nothing to make at these sizes") }
        for p in pieces.dropFirst() { out = try out.boolean(p, SK_FUSE) }
        return out
    }

    // MARK: whether it goes there

    /// Every one of these circles has to be on the face, clear of its edges and holes.
    private func needsRoom(_ spots: [(p: SIMD2<Double>, r: Double)]) throws {
        for s in spots {
            let near = rim.map { B.distance(s.p, $0) }.min() ?? 0
            guard s.r < 1e-9 && near < 1e-3 || B.inside(s.p, rim) && near >= s.r - 1e-6 else {
                throw KernelError(message: "it would come over the edge or over a hole: move it, or make the face bigger")
            }
        }
    }

    private func corners(_ x: Double, _ y: Double) -> [SIMD2<Double>] { [SIMD2(-x, -y), SIMD2(x, -y), SIMD2(-x, y), SIMD2(x, y)] }

    /// How thick the plate is under the thickest of these points.
    private func thickness(_ points: [SIMD2<Double>] = [.zero]) throws -> Double {
        guard let t = points.compactMap({ Regenerator.thickness(of: body, under: f.face.face, at: point($0, 0)) }).max() else {
            throw KernelError(message: "there is no plate under this point")
        }
        return t
    }

    private func needsDepth(_ deep: Double, _ what: String) throws {
        let t = try thickness()
        guard t >= deep - 1e-6 else { throw KernelError(message: "the part is \(B.text(t)) mm thick here, and \(what) needs \(B.text(deep)) mm") }
    }

    private func refuse(_ why: String) -> KernelError { KernelError(message: why) }

    // MARK: the mounts

    func make() throws -> (tool: KBody, operation: BodyOperation) {
        let s = Self.sunk
        func v(_ field: PrintShapeFeature.Field) throws -> Double {
            let value = try values(field)
            guard value > 0, value < 1000 else { throw refuse("every size has to be more than nothing") }
            return value
        }
        switch f.style {
        case .snapClip:
            let reach = try v(.size), thick = try v(.depth), hook = try v(.gap), half = try v(.margin) / 2
            guard thick >= 0.8, half >= 1 else { throw refuse("the clip has to be at least 0.8 mm thick and 2 mm wide") }
            // How far the plastic at its foot is stretched when the hook is pushed aside.
            guard 1.5 * thick * hook / (reach * reach) <= 0.05 else { throw refuse("the clip would snap off when it bends: make it longer or thinner, or its hook smaller") }
            try needsRoom(([-1.5 * thick, 0] as [Double]).flatMap { y in [(SIMD2(-half, y), 0), (SIMD2(half, y), 0)] })
            let tip = reach + 0.6 + 1.8 * hook
            // Straight under the hook so that it holds, slanted over it so that it slips in, and thicker at the foot.
            return (try bar([SIMD2(-1.5 * thick, -s), SIMD2(0, -s), SIMD2(0, reach), SIMD2(hook, reach), SIMD2(hook, reach + 0.6), SIMD2(-0.3 * thick, tip), SIMD2(-thick, tip),
                             SIMD2(-thick, thick), SIMD2(-1.5 * thick, 0)], out: SIMD2(0, 1), -half, half), .join)

        case .dovetailRail, .dovetailSlot:
            let wide = try v(.size) / 2, high = try v(.depth), long = try v(.margin) / 2, foot = wide - Self.lean * high
            guard high >= 1, foot >= 1.5 else { throw refuse("the dovetail gets too narrow at its foot: make it wider or lower") }
            if f.style == .dovetailRail {
                try needsRoom(corners(foot, long).map { ($0, 0) })
                return (try bar([SIMD2(-foot, 0), SIMD2(-foot, -s), SIMD2(foot, -s), SIMD2(foot, 0), SIMD2(wide, high), SIMD2(-wide, high)], out: SIMD2(1, 0), -long, long), .join)
            }
            let gap = try values(.gap), deep = high + gap, mouth = foot + gap / cos(.pi / 6)
            guard gap >= 0 else { throw refuse("the gap can't be less than nothing") }
            try needsDepth(deep + 0.8, "the slot")
            try needsRoom([(SIMD2(0, -long - gap), 0), (.zero, mouth)])
            // Open at the top, so that the rail slides in, and only as far as this face goes.
            let far = rim.map { max(simd_length($0.a), simd_length($0.b)) }.max() ?? 0
            let cut = try bar([SIMD2(-mouth, 0), SIMD2(-mouth - Self.lean * deep, -deep), SIMD2(mouth + Self.lean * deep, -deep), SIMD2(mouth, 0)], out: SIMD2(1, 0), -long - gap, far + 1)
            return (try cut.boolean(KBody.extrude([body.faceOutline(f.face.face)], direction: -n, distance: deep + 1, featureID: "\(id).field"), SK_COMMON), .cut)

        case .keyhole:
            let head = try v(.size), narrow = try v(.gap), room = try v(.depth), slide = try v(.margin), deep = Self.keyholeLip + room, up = SIMD2(0, slide)
            guard head > narrow + 1 else { throw refuse("the slot has to be narrower than the screw's head, or it falls off the screw") }
            guard slide >= (head + narrow) / 2 else { throw refuse("the part has to come down at least \(B.text((head + narrow) / 2)) mm to hang on the screw") }
            try needsDepth(deep + 0.4, "the screw's head")
            try needsRoom([(.zero, head / 2), (up, head / 2)])
            return (try all([rod(head, .zero, -deep, 0.5), slot(narrow, .zero, up, -deep, 0.5), slot(head, .zero, up, -deep, -Self.keyholeLip)]), .cut)

        case .motor, .fan, .monitor:
            let half = try v(.size) / 2, screw = try v(.gap), holes = corners(half, half)
            let opening = f.style == .monitor ? 0 : try v(.depth)
            guard half * 2.0.squareRoot() >= (opening + screw) / 2 + 0.6 else { throw refuse("the screw holes run into the hole in the middle: make that smaller") }
            try needsRoom(holes.map { ($0, screw / 2 + 0.8) } + (opening > 0 ? [(.zero, opening / 2)] : []))
            let through = -(try thickness(holes + (opening > 0 ? [.zero] : []))) - 0.02
            return (try all(holes.map { try rod(screw, $0, through, 0.5) } + (opening > 0 ? [rod(opening, .zero, through, 0.5)] : [])), .cut)

        case .tripod:
            let across = try v(.size), deep = try v(.depth), screw = try v(.gap)
            guard across > screw + 1 else { throw refuse("the pocket is hardly wider than the hole, so the nut would fall through") }
            try needsDepth(deep + 1.5, "the nut, with 1.5 mm to hold it,")
            try needsRoom([(.zero, across / 3.0.squareRoot() + 0.8)])
            return (try all([prism([B.hexagon(at: .zero, across: across)], -deep, 0.5), rod(screw, .zero, -thickness() - 0.02, 0.5)]), .cut)

        case .actionCamera:
            let bolt = try v(.size), high = try v(.depth), gap = try v(.gap), round = 7.5
            // The two halves go into each other when a prong and a gap together are 6.2 mm.
            let prong = (6.2 - gap) / 2, middles: [Double] = f.variant == "Two prongs" ? [-3.1, 3.1] : [-6.2, 0, 6.2]
            guard prong >= 1 else { throw refuse("the gap leaves no room for the prongs: 3.2 mm is usual") }
            guard high >= round + 0.5 else { throw refuse("the bolt has to be at least 8 mm over the part, or the other half can't turn") }
            guard bolt <= 9 else { throw refuse("the bolt hole is too wide for the prongs") }
            try needsRoom(corners(middles.last! + prong, round).map { ($0, 0) })
            var made = try all(middles.map { m in
                try all([prism([rect(m - prong, m + prong, -round, round)], -s, high), cross(2 * round, high, m - prong, m + prong)])
            })
            made = try made.boolean(cross(bolt, high, -20, 20), SK_CUT)
            return (made, .join)

        case .usbPort:
            let wide = try v(.size), high = try v(.gap)
            guard wide > high else { throw refuse("the opening has to be wider than it is high. Turn it to stand it up") }
            let end = SIMD2((wide - high) / 2, 0)
            try needsRoom([(-end, high / 2 + 0.8), (end, high / 2 + 0.8)])
            return (try slot(high, -end, end, -thickness() - 0.02, 0.5), .cut)

        case .boardPosts:
            let post = try v(.size), screw = try v(.gap), high = try v(.depth), holes = MountBoard.named(f.variant).holes
            guard post >= screw + 1.6 else { throw refuse("the posts need at least 0.8 mm of plastic round the screw hole") }
            guard high >= 2 else { throw refuse("the posts have to be at least 2 mm high for the screws to hold") }
            try needsRoom(holes.map { ($0, post / 2) })
            return (try all(holes.map { try rod(post, $0, -s, high).boolean(rod(screw, $0, 0.5, high + 1), SK_CUT) }), .join)

        case .boardHolder:
            let gap = try values(.gap), a = try v(.size) / 2 + gap, b = try v(.margin) / 2 + gap, room = try v(.depth), wall = 1.6, arm = 4.0, ledge = 1.5
            guard gap >= 0, a > arm, b > arm else { throw refuse("the board is too small for the corners of the holder") }
            try needsRoom(corners(a + wall, b + wall).map { ($0, 0) })
            // An angle at each corner as high as the board's top, and in it a ledge at the short side, clear of the rows of pins.
            return (try all(corners(1, 1).map { c in
                try all([prism([[SIMD2(a - arm, b), SIMD2(a, b), SIMD2(a, b - arm), SIMD2(a + wall, b - arm), SIMD2(a + wall, b + wall), SIMD2(a - arm, b + wall)].map { $0 * c }], -s, room + 2.6),
                         prism([rect((a - ledge) * c.x, (a + 0.4) * c.x, (b - arm) * c.y, (b + 0.4) * c.y)], -s, room)])
            }), .join)

        case .pegboardHook:
            let half = try v(.size) / 2, board = try v(.gap), drop = try v(.depth), bar = 5.0, leg = 3.0
            guard 2 * half <= 4.9, bar + drop <= 12 else { throw refuse("the hooks wouldn't go through the board's slots, which are 5 mm wide and 15 mm high") }
            let places = f.variant == "One hook" ? [0.0] : [-20, 20]
            try needsRoom(places.flatMap { p in [0, bar].flatMap { y in [(SIMD2(p - half, y), 0), (SIMD2(p + half, y), 0)] } })
            return (try all(places.map { p in
                // Sideways is the other way round from `up`, which makes no difference to hooks that are alike.
                try self.bar([SIMD2(0, -s), SIMD2(bar, -s), SIMD2(bar, board + leg), SIMD2(-drop, board + leg), SIMD2(-drop, board), SIMD2(0, board)], out: SIMD2(0, 1), p - half, p + half)
            }), .join)

        case .honeycombWall:
            let across = try v(.size), long = try v(.depth), catching = try v(.gap), h = across / 2, wall = 1.4, base = 1.5
            guard long >= 6.8, long <= 8 else { throw refuse("the plug has to be 6.8 to 8 mm long to catch in the wall") }
            guard across >= 12, catching <= 1.2 else { throw refuse("the catches would break off: 0.5 mm is usual") }
            // Flat sides at the top and the bottom, as in the wall.
            func hex(_ across: Double) -> [SIMD2<Double>] { (0..<6).map { across / 3.0.squareRoot() * SIMD2(cos(Double($0) * .pi / 3), sin(Double($0) * .pi / 3)) } }
            try needsRoom(hex(across).map { ($0, 0) })
            var plug = try prism([hex(across)], -s, long)
            for k in 0..<6 {
                let a = (Double(k) + 0.5) * .pi / 3
                // It slips in over the slope at the tip and catches where the hole gets wider, 5 mm in.
                plug = try plug.boolean(bar([SIMD2(h - 0.5, 5.2), SIMD2(h, 5.2), SIMD2(h + catching, 5.2 + catching), SIMD2(h + catching, long - 0.9), SIMD2(h, long), SIMD2(h - 0.5, long)],
                                            out: SIMD2(cos(a), sin(a)), -1.5, 1.5), SK_FUSE)
            }
            // Hollow, and cut at the corners, so that each side gives way by itself.
            plug = try plug.boolean(prism([hex(across - 2 * wall)], base, long + 1), SK_CUT)
            for k in 0..<3 {
                let a = Double(k) * .pi / 3, way = SIMD2(cos(a), sin(a)), side = 0.5 * SIMD2(-sin(a), cos(a))
                plug = try plug.boolean(prism([[-across * way - side, across * way - side, across * way + side, -across * way + side]], base, long + 1), SK_CUT)
            }
            return (plug, .join)

        case .openGrid:
            let across = try v(.size), deep = try v(.depth), catching = try v(.gap), h = across / 2
            guard across >= 20, across <= 25.2, deep >= 3, catching <= 0.8 else { throw refuse("it wouldn't go into an openGrid board: the snap is 24.8 mm wide, 3.4 mm deep, with catches of 0.4 mm") }
            /// Square with its corners cut off at `corner` from the middle.
            func octagon(_ corner: Double) -> [SIMD2<Double>] {
                let k = corner * 2.0.squareRoot() - h
                return [SIMD2(h, -k), SIMD2(h, k), SIMD2(k, h), SIMD2(-k, h), SIMD2(-h, k), SIMD2(-h, -k), SIMD2(-k, -h), SIMD2(k, -h)]
            }
            let inset = (24.8 - across) / 2, plate = octagon(15.229 - inset)
            try needsRoom(plate.map { ($0, 0) })
            var snap = try all([prism([octagon(14.129 - inset)], -s, deep), prism([plate], -s, 0.4)])
            for out in [SIMD2(1.0, 0), SIMD2(0, 1), SIMD2(-1, 0), SIMD2(0, -1)] {
                let side = SIMD2(-out.y, out.x)
                func patch(_ o0: Double, _ o1: Double, _ s0: Double, _ s1: Double) -> [SIMD2<Double>] { [o0 * out + s0 * side, o1 * out + s0 * side, o1 * out + s1 * side, o0 * out + s1 * side] }
                snap = try snap.boolean(bar([SIMD2(h - 0.3, 1.4), SIMD2(h, 1.4), SIMD2(h + catching, 2), SIMD2(h + catching, deep - 0.8), SIMD2(h, deep - 0.2), SIMD2(h - 0.3, deep - 0.2)],
                                            out: out, -4.5, 4.5), SK_FUSE)
                // A slot behind each side and a slit at both its ends: a thin tongue that gives way.
                for p in [patch(h - 1.3, h - 0.7, -6.5, 6.5), patch(h - 1.3, h + 1, -6.5, -6.1), patch(h - 1.3, h + 1, 6.1, 6.5)] {
                    snap = try snap.boolean(prism([p], 0.6, deep + 1), SK_CUT)
                }
            }
            return (snap, .join)

        case .teardrop, .bridge, .grip, .honeycomb, .lattice, .livingHinge, .ball, .socket, .nutPocket:
            throw refuse("this is no mount")
        }
    }

    /// A rod lying across, `high` over the face.
    private func cross(_ d: Double, _ high: Double, _ from: Double, _ to: Double) throws -> KBody {
        try KBody.primitive(.cylinder(diameter: d, height: to - from), on: Frame(origin: point(SIMD2(from, 0), high), normal: x, xAxis: y), featureID: id)
    }
}
