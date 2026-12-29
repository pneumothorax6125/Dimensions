// The extrusion beads in sliced G-code: every move that lays plastic, with its feature, line width, layer height and layer.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The beads a slicer lays, read from its G-code so a render can draw what the printer will really print. Bambu Studio's
/// comments name each feature ("; FEATURE: Outer wall"), the line width and the layer; OrcaSlicer's shorter spellings
/// (";TYPE:", ";WIDTH:", ";LAYER_CHANGE") are read as well. A part gives hundreds of thousands of segments, so they are kept
/// in flat arrays of Float that can go straight into a GPU buffer, and the text is scanned byte by byte, not line by line.
public struct GCodeToolpaths: Equatable, Sendable {
    /// What a bead is part of, from the slicer's feature comment. Only the outside ones show on a printed part.
    public enum Feature: UInt8, Sendable, CaseIterable {
        case outerWall, innerWall, overhangWall, topSurface, bottomSurface, sparseInfill, internalSolidInfill, ironing, bridge,
             gapInfill, support, other, supportInterface, primeTower

        /// The feature for a name as the slicer writes it ("Outer wall"); a name not listed here (skirt, brim, the printer's
        /// own start code) is `other`.
        public init(name: some StringProtocol) {
            let n = name.trimmingCharacters(in: .whitespaces).lowercased()
            switch n {
            case "outer wall": self = .outerWall
            case "inner wall": self = .innerWall
            case "overhang wall": self = .overhangWall
            case "top surface": self = .topSurface
            case "bottom surface": self = .bottomSurface
            case "sparse infill": self = .sparseInfill
            case "internal solid infill": self = .internalSolidInfill
            case "ironing": self = .ironing
            case "bridge": self = .bridge
            case "gap infill": self = .gapInfill
            case "support interface": self = .supportInterface
            case "prime tower": self = .primeTower
            default: self = n.hasPrefix("support") ? .support : .other
            }
        }

        /// Broken off after the print.
        public var isSupport: Bool { self == .support || self == .supportInterface }
    }

    /// Six floats per segment: the start's x, y, z, then the end's x, y, z, in the printer's bed coordinates (mm).
    public private(set) var points: [Float] = []
    /// The bead's width (mm), from the slicer's line width comment.
    public private(set) var widths: [Float] = []
    /// The bead's height (mm): the height of the layer it is in.
    public private(set) var heights: [Float] = []
    public private(set) var features: [Feature] = []
    /// The layer each segment is in, from 0. Moves before the first layer (the printer's purge line) are layer -1.
    public private(set) var layers: [Int32] = []
    /// Which object on the plate each segment is laid for, supports included, by the slicer's own number; -1 when it doesn't say.
    public private(set) var objects: [Int32] = []
    /// The top of each layer (mm), by layer index.
    public private(set) var layerZ: [Float] = []

    public var count: Int { widths.count }
    public var layerCount: Int { layerZ.count }

    /// One segment, for reading a few at a time; drawing should use the arrays.
    public struct Segment: Equatable, Sendable {
        public var start: SIMD3<Float>, end: SIMD3<Float>
        public var feature: Feature
        public var width: Float, height: Float
        public var layer: Int
    }

    public subscript(i: Int) -> Segment {
        Segment(start: SIMD3(points[6 * i], points[6 * i + 1], points[6 * i + 2]),
                end: SIMD3(points[6 * i + 3], points[6 * i + 4], points[6 * i + 5]),
                feature: features[i], width: widths[i], height: heights[i], layer: Int(layers[i]))
    }

    public init() {}

    /// Reads a G-code file. The file is mapped rather than copied, since a large part's G-code runs to tens of megabytes.
    public init(contentsOf url: URL) throws {
        self = Self.parse(try Data(contentsOf: url, options: .alwaysMapped))
    }

    public static func parse(_ text: String) -> GCodeToolpaths { parse(Data(text.utf8)) }

    public static func parse(_ data: Data) -> GCodeToolpaths {
        data.withUnsafeBytes { raw in
            var parser = Parser()
            // About one extruding move per 25 bytes of Bambu Studio's G-code; reserving avoids regrowing the arrays.
            parser.out.reserve(data.count / 25)
            parser.run(raw.bindMemory(to: UInt8.self))
            return parser.out
        }
    }

    /// The features that can be seen on the outside of a finished print.
    public static let visibleFeatures: Set<Feature> = [.outerWall, .overhangWall, .topSurface, .bottomSurface, .ironing, .bridge, .gapInfill]

    /// Only the beads that show on the outside of the print.
    public var visible: GCodeToolpaths { filtered(Self.visibleFeatures) }

    /// Only the segments of the given features; the layers stay as they were.
    public func filtered(_ keep: Set<Feature>) -> GCodeToolpaths {
        var out = GCodeToolpaths()
        out.take(from: self) { keep.contains(features[$0]) }
        return out
    }

    /// Adds the segments of `other` that are wanted, and has its layers.
    mutating func take(from other: GCodeToolpaths, where wanted: (Int) -> Bool) {
        layerZ = other.layerZ
        for i in 0..<other.count where wanted(i) {
            points.append(contentsOf: other.points[6 * i ..< 6 * i + 6])
            widths.append(other.widths[i]); heights.append(other.heights[i])
            features.append(other.features[i]); layers.append(other.layers[i]); objects.append(other.objects[i])
        }
    }

    /// The same beads with some segments cut into shorter ones that follow on from each other: by segment, how far along it each cut
    /// is (0 to 1, in order).
    public func divided(at cuts: [Int: [Float]]) -> GCodeToolpaths {
        guard !cuts.isEmpty else { return self }
        var out = GCodeToolpaths()
        out.layerZ = layerZ
        out.reserve(count + cuts.values.reduce(0) { $0 + $1.count })
        for i in 0..<count {
            let a = SIMD3(points[6 * i], points[6 * i + 1], points[6 * i + 2]), b = SIMD3(points[6 * i + 3], points[6 * i + 4], points[6 * i + 5])
            var from = a
            for to in (cuts[i] ?? []).map({ a + (b - a) * $0 }) + [b] {
                out.points.append(contentsOf: [from.x, from.y, from.z, to.x, to.y, to.z])
                out.widths.append(widths[i]); out.heights.append(heights[i])
                out.features.append(features[i]); out.layers.append(layers[i]); out.objects.append(objects[i])
                from = to
            }
        }
        return out
    }

    /// Where an outer wall loop starts: the seam, the small blob or gap the printer leaves where a loop begins and ends.
    public struct Seam: Equatable, Sendable {
        public var layer: Int
        public var point: SIMD3<Float>
    }

    /// The start of every outer wall loop, in print order. A layer has one per outline, so an island or a hole adds its own.
    public func seams() -> [Seam] {
        var out: [Seam] = []
        for i in 0..<count where features[i] == .outerWall {
            let s = SIMD3(points[6 * i], points[6 * i + 1], points[6 * i + 2])
            // A loop goes on from the segment before when that one was outer wall in the same layer and ended here.
            if i > 0, features[i - 1] == .outerWall, layers[i - 1] == layers[i],
               SIMD3(points[6 * i - 3], points[6 * i - 2], points[6 * i - 1]) == s { continue }
            out.append(Seam(layer: Int(layers[i]), point: s))
        }
        return out
    }

    /// The features that belong to the part itself: everything but the printer's own lines (purge line, skirt, brim) and supports.
    static func isPart(_ f: Feature) -> Bool { f != .other && f != .primeTower && !f.isSupport }

    /// How far to move the beads so they lie on the model they were sliced from, whose box is `modelMin`…`modelMax`. Bambu Studio
    /// centres the part on the bed and stands it on the bed, so the G-code is in bed coordinates. The part's own beads (no purge
    /// line, skirt, brim or support) are centred on the model's box across, and their lowest bead's bottom goes to the model's
    /// bottom. The outer walls lie half a bead inside the model's outline on every side, so their middle is the model's middle.
    /// Nil when there are no beads of the part.
    public func offset(toModelMin modelMin: SIMD3<Float>, max modelMax: SIMD3<Float>) -> SIMD3<Float>? {
        var lo = SIMD2<Float>(repeating: .infinity), hi = SIMD2<Float>(repeating: -.infinity)
        var bottom = Float.infinity
        for i in 0..<count where Self.isPart(features[i]) {
            let a = SIMD2(points[6 * i], points[6 * i + 1]), b = SIMD2(points[6 * i + 3], points[6 * i + 4])
            lo = pointwiseMin(lo, pointwiseMin(a, b))
            hi = pointwiseMax(hi, pointwiseMax(a, b))
            // The G-code's height is the nozzle's, at the top of the bead.
            bottom = Swift.min(bottom, Swift.min(points[6 * i + 2], points[6 * i + 5]) - heights[i])
        }
        guard bottom.isFinite else { return nil }
        let across = (SIMD2(modelMin.x, modelMin.y) + SIMD2(modelMax.x, modelMax.y)) / 2 - (lo + hi) / 2
        return SIMD3(across.x, across.y, modelMin.z - bottom)
    }

    /// Another slice's beads added after these, its layers after these layers (a body sliced piece by piece).
    public mutating func append(_ other: GCodeToolpaths) {
        let base = Int32(layerZ.count)
        points += other.points; widths += other.widths; heights += other.heights; features += other.features; objects += other.objects
        layers += other.layers.map { $0 < 0 ? $0 : $0 + base }
        layerZ += other.layerZ
    }

    /// The same beads moved by `offset` (mm), the layers' heights with them.
    public func translated(by offset: SIMD3<Float>) -> GCodeToolpaths {
        var out = self
        for i in 0..<count {
            for k in 0..<2 {
                out.points[6 * i + 3 * k] += offset.x
                out.points[6 * i + 3 * k + 1] += offset.y
                out.points[6 * i + 3 * k + 2] += offset.z
            }
        }
        out.layerZ = layerZ.map { $0 + offset.z }
        return out
    }

    private mutating func reserve(_ n: Int) {
        points.reserveCapacity(6 * n); widths.reserveCapacity(n); heights.reserveCapacity(n)
        features.reserveCapacity(n); layers.reserveCapacity(n); objects.reserveCapacity(n)
    }

    fileprivate mutating func append(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ feature: Feature, _ width: Float, _ height: Float, _ layer: Int32,
                                     _ object: Int32) {
        points.append(Float(a.x)); points.append(Float(a.y)); points.append(Float(a.z))
        points.append(Float(b.x)); points.append(Float(b.y)); points.append(Float(b.z))
        widths.append(width); heights.append(height); features.append(feature); layers.append(layer); objects.append(object)
    }

    fileprivate mutating func beginLayer(z: Double) { layerZ.append(Float(z)) }
    fileprivate mutating func setLayerZ(_ z: Double) { if !layerZ.isEmpty { layerZ[layerZ.count - 1] = Float(z) } }
}

/// The machine state while scanning: where the nozzle is and what the slicer last said it is printing.
private struct Parser {
    var out = GCodeToolpaths()
    var position = SIMD3<Double>(0, 0, 0)
    var e = 0.0
    /// Absolute extrusion is the firmware default; Bambu Studio switches to relative (M83) in its start code.
    var relativeE = false
    var relativeXYZ = false
    var feature = GCodeToolpaths.Feature.other
    var width: Float = 0
    var height: Float = 0
    var layer: Int32 = -1
    var object: Int32 = -1

    /// How far a chord of a linearised arc may stray from the true arc (mm): well under a bead's width.
    static let arcTolerance = 0.01
    static let newline = UInt8(ascii: "\n")

    mutating func run(_ buf: UnsafeBufferPointer<UInt8>) {
        guard let base = buf.baseAddress else { return }
        let n = buf.count
        var i = 0
        while i < n {
            // memchr finds the line end far faster than a byte loop, and lines are most of the work.
            let end = memchr(base + i, Int32(Self.newline), n - i).map { UnsafeRawPointer($0).assumingMemoryBound(to: UInt8.self) - base } ?? n
            line(base, i, end)
            i = end + 1
        }
    }

    private mutating func line(_ b: UnsafePointer<UInt8>, _ start: Int, _ end: Int) {
        var s = start
        while s < end, b[s] == 32 || b[s] == 9 { s += 1 }
        var e = end
        while e > s, b[e - 1] == 13 || b[e - 1] == 32 || b[e - 1] == 9 { e -= 1 }
        guard s < e else { return }
        switch b[s] {
        case UInt8(ascii: ";"): comment(b, s + 1, e)
        case UInt8(ascii: "G"): move(b, s + 1, e)
        case UInt8(ascii: "M"):
            var k = s + 1
            switch Self.integer(b, &k, e) {
            case 82: relativeE = false
            case 83: relativeE = true
            default: break
            }
        default: break
        }
    }

    // MARK: Comments

    private mutating func comment(_ b: UnsafePointer<UInt8>, _ start: Int, _ end: Int) {
        var s = start
        while s < end, b[s] == 32 { s += 1 }
        guard s < end else { return }
        // Every comment this reads starts with a capital letter; the header's "; key = value" lines are lower case.
        guard b[s] >= UInt8(ascii: "A"), b[s] <= UInt8(ascii: "Z") else { return }
        if Self.equals(b, s, end, "CHANGE_LAYER") || Self.equals(b, s, end, "LAYER_CHANGE") {
            layer += 1
            out.beginLayer(z: position.z)
        } else if let v = Self.value(b, s, end, "FEATURE:") ?? Self.value(b, s, end, "TYPE:") {
            let name = String(decoding: UnsafeBufferPointer(start: b + v, count: end - v), as: UTF8.self)
            feature = GCodeToolpaths.Feature(name: name)
        } else if let v = Self.value(b, s, end, "Z_HEIGHT:") ?? Self.value(b, s, end, "Z:") {
            var k = v
            if let z = Self.number(b, &k, end) { out.setLayerZ(z) }
        } else if let v = Self.value(b, s, end, "LAYER_HEIGHT:") ?? Self.value(b, s, end, "HEIGHT:") {
            var k = v
            if let h = Self.number(b, &k, end) { height = Float(h) }
        } else if let v = Self.value(b, s, end, "LINE_WIDTH:") ?? Self.value(b, s, end, "WIDTH:") {
            var k = v
            if let w = Self.number(b, &k, end) { width = Float(w) }
        } else if let v = Self.value(b, s, end, "OBJECT_ID:") {
            var k = v
            object = Int32(clamping: Self.integer(b, &k, end))
        }
    }

    private static func equals(_ b: UnsafePointer<UInt8>, _ s: Int, _ end: Int, _ word: StaticString) -> Bool {
        end - s == word.utf8CodeUnitCount && memcmp(b + s, word.utf8Start, word.utf8CodeUnitCount) == 0
    }

    /// Where the value after "KEY:" starts, spaces skipped, when the comment starts with that key.
    private static func value(_ b: UnsafePointer<UInt8>, _ s: Int, _ end: Int, _ key: StaticString) -> Int? {
        let n = key.utf8CodeUnitCount
        guard end - s >= n, memcmp(b + s, key.utf8Start, n) == 0 else { return nil }
        var v = s + n
        while v < end, b[v] == 32 { v += 1 }
        return v
    }

    // MARK: Moves

    private mutating func move(_ b: UnsafePointer<UInt8>, _ start: Int, _ end: Int) {
        var k = start
        let code = Self.integer(b, &k, end)
        var x: Double?, y: Double?, z: Double?, ev: Double?, i: Double?, j: Double?
        while k < end {
            let c = b[k]
            if c == UInt8(ascii: ";") { break }
            k += 1
            switch c {
            case UInt8(ascii: "X"): x = Self.number(b, &k, end)
            case UInt8(ascii: "Y"): y = Self.number(b, &k, end)
            case UInt8(ascii: "Z"): z = Self.number(b, &k, end)
            case UInt8(ascii: "E"): ev = Self.number(b, &k, end)
            case UInt8(ascii: "I"): i = Self.number(b, &k, end)
            case UInt8(ascii: "J"): j = Self.number(b, &k, end)
            default: break
            }
        }
        switch code {
        case 0, 1, 2, 3:
            var target = position
            if relativeXYZ {
                target += SIMD3(x ?? 0, y ?? 0, z ?? 0)
            } else {
                target = SIMD3(x ?? position.x, y ?? position.y, z ?? position.z)
            }
            var extruded = 0.0
            if let ev {
                extruded = relativeE ? ev : ev - e
                e = relativeE ? e + ev : ev
            }
            // A move only lays a bead when it pushes plastic out and goes somewhere: a negative E is a retract (or a wipe,
            // which retracts while it moves), and E with no motion is a retract or unretract on the spot.
            let moved = target.x != position.x || target.y != position.y
            if extruded > 1e-9, moved {
                if code >= 2, let i, let j {
                    arc(to: target, center: SIMD2(position.x + i, position.y + j), clockwise: code == 2)
                } else {
                    out.append(position, target, feature, width, height, layer, object)
                }
            }
            position = target
        case 90: relativeXYZ = false
        case 91: relativeXYZ = true
        case 92:
            if let ev { e = ev }
            if let x { position.x = x }
            if let y { position.y = y }
            if let z { position.z = z }
        default: break
        }
    }

    /// An arc (G2 clockwise, G3 counter-clockwise) as chords short enough to stay within `arcTolerance` of it. Bambu Studio
    /// fits arcs to curved walls, so a round part is mostly arcs.
    private mutating func arc(to target: SIMD3<Double>, center c: SIMD2<Double>, clockwise: Bool) {
        let r = ((position.x - c.x) * (position.x - c.x) + (position.y - c.y) * (position.y - c.y)).squareRoot()
        let a0 = atan2(position.y - c.y, position.x - c.x)
        var sweep = atan2(target.y - c.y, target.x - c.x) - a0
        // An end on the start (or no end given) is a full turn.
        if clockwise { if sweep >= -1e-9 { sweep -= 2 * .pi } } else if sweep <= 1e-9 { sweep += 2 * .pi }
        let step = r > Self.arcTolerance ? 2 * acos(1 - Self.arcTolerance / r) : .pi / 2
        let n = max(1, Int((abs(sweep) / step).rounded(.up)))
        var from = position
        for s in 1...n {
            let t = Double(s) / Double(n)
            let a = a0 + sweep * t
            // The last point is the move's own end, exactly, so the next move starts where this one stops.
            let to = s == n ? target : SIMD3(c.x + r * cos(a), c.y + r * sin(a), position.z + (target.z - position.z) * t)
            out.append(from, to, feature, width, height, layer, object)
            from = to
        }
    }

    // MARK: Numbers

    private static func integer(_ b: UnsafePointer<UInt8>, _ k: inout Int, _ end: Int) -> Int {
        var v = 0
        while k < end, b[k] >= 48, b[k] <= 57 { v = v * 10 + Int(b[k] - 48); k += 1 }
        return v
    }

    private static let powersOfTen: [Double] = (0...18).map { pow(10, Double($0)) }

    /// A decimal such as "-.04" or "99.398". The digits are gathered as one integer and divided once by a power of ten, which
    /// rounds correctly, so "0.42" reads as exactly the Double 0.42.
    private static func number(_ b: UnsafePointer<UInt8>, _ k: inout Int, _ end: Int) -> Double? {
        var negative = false
        if k < end, b[k] == UInt8(ascii: "-") || b[k] == UInt8(ascii: "+") { negative = b[k] == UInt8(ascii: "-"); k += 1 }
        var mantissa: Int64 = 0, digits = 0, fraction = 0, seenPoint = false
        while k < end {
            let c = b[k]
            if c >= 48, c <= 57 {
                if digits < 18 { mantissa = mantissa * 10 + Int64(c - 48); digits += 1; if seenPoint { fraction += 1 } }
            } else if c == UInt8(ascii: "."), !seenPoint {
                seenPoint = true
            } else { break }
            k += 1
        }
        guard digits > 0 else { return nil }
        let v = Double(mantissa) / powersOfTen[fraction]
        return negative ? -v : v
    }
}
