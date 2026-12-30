// Bolts, nuts and washers: their standard metric sizes, and the Bolt feature that puts one in the design with the hole and nut pocket
// it needs. They are bought parts: shown, never printed.
// The sizes are those of the standards: socket heads ISO 4762, button heads ISO 7380-1, flat heads DIN 7991 (90°), hex heads ISO 4017,
// nuts ISO 4032, square nuts DIN 562, washers ISO 7089, clearance holes ISO 273 (medium, a little wider on the smaller sizes: holes print
// small). The holes for cutting into plastic and for heat-set inserts are the usual ones for printed parts.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public enum BoltHead: String, Codable, Hashable, Sendable, CaseIterable {
    case socket, button, flat, hex

    public var title: String {
        switch self {
        case .socket: return "Socket"
        case .button: return "Button"
        case .flat: return "Flat"
        case .hex: return "Hex"
        }
    }

    public var summary: String {
        switch self {
        case .socket: return "Round, with a hex key hole"
        case .button: return "Low and rounded, with a hex key hole"
        case .flat: return "Sinks level with the surface"
        case .hex: return "Six-sided, for a spanner"
        }
    }
}

/// One head on one size of bolt, mm.
public struct BoltHeadSize: Hashable, Sendable {
    /// Across the head: the diameter, or a hex head's flats.
    public var width: Double
    public var height: Double
    /// The hex key: across its flats, and how deep it goes. 0 on a hex head.
    public var key: Double = 0
    public var keyDepth: Double = 0

    /// The widest across: a hex head's corners.
    public func across(_ head: BoltHead) -> Double { head == .hex ? width * 2 / 3.0.squareRoot() : width }
}

/// A size of bolt with what goes with it, mm.
public struct BoltSize: Hashable, Sendable, Identifiable {
    /// "M3"
    public var name: String
    public var diameter: Double
    public var pitch: Double
    /// The hole it goes through freely, and the one it cuts its own thread in.
    public var clearance: Double
    public var pilot: Double
    /// The hole for a heat-set insert and the insert's length; nil where there is no usual one.
    public var insert: (diameter: Double, length: Double)? { insertDiameter.map { ($0, insertLength) } }
    var insertDiameter: Double?
    var insertLength: Double = 0
    public var heads: [BoltHead: BoltHeadSize]
    /// Across the flats of the nut (hex and square alike), and how thick each is.
    public var nutWidth: Double
    public var nutHeight: Double
    public var squareNutHeight: Double
    public var washerHole: Double
    public var washerDiameter: Double
    public var washerHeight: Double
    /// The shortest and longest standard length.
    var shortest: Double
    var longest: Double

    public var id: String { name }

    /// The standard lengths it is sold in.
    public var lengths: [Double] { Self.standardLengths.filter { $0 >= shortest && $0 <= longest } }

    /// The room round a sunk head: 0.5 mm each side and below.
    public static let sinkRoom = 0.5
    /// The round recess for a head (with a washer under it, when it is the wider one).
    public func recess(_ head: BoltHead, washer: Bool) -> (diameter: Double, depth: Double)? {
        guard let h = heads[head], head != .flat else { return nil }
        return (max(h.across(head), washer ? washerDiameter : 0) + 2 * Self.sinkRoom, h.height + (washer ? washerHeight : 0) + Self.sinkRoom)
    }

    /// The mouth of the 90° countersink for a flat head: a little wider than the head, so it ends just below the surface.
    public var countersink: Double? { heads[.flat].map { $0.width + min($0.width / 10, 0.8) } }

    /// A size as a feature holds it: "12 mm".
    public static func expression(_ mm: Double) -> String { String(format: "%g mm", mm) }

    public static func named(_ name: String) -> BoltSize? { all.first { $0.name == name } }

    private static let standardLengths: [Double] = [3, 4, 5, 6, 8, 10, 12, 16, 20, 25, 30, 35, 40, 45, 50, 55, 60, 65, 70, 80]

    private static func head(_ width: Double, _ height: Double, _ key: Double = 0, _ keyDepth: Double = 0) -> BoltHeadSize {
        BoltHeadSize(width: width, height: height, key: key, keyDepth: keyDepth)
    }

    public static let all: [BoltSize] = [
        BoltSize(name: "M2", diameter: 2, pitch: 0.4, clearance: 2.4, pilot: 1.7, insertDiameter: 3.2, insertLength: 4,
                 heads: [.socket: head(3.8, 2, 1.5, 1), .hex: head(4, 1.4)],
                 nutWidth: 4, nutHeight: 1.6, squareNutHeight: 1.2, washerHole: 2.2, washerDiameter: 5, washerHeight: 0.3, shortest: 3, longest: 20),
        BoltSize(name: "M2.5", diameter: 2.5, pitch: 0.45, clearance: 2.9, pilot: 2.1, insertDiameter: 3.6, insertLength: 5.7,
                 heads: [.socket: head(4.5, 2.5, 2, 1.1), .hex: head(5, 1.7)],
                 nutWidth: 5, nutHeight: 2, squareNutHeight: 1.6, washerHole: 2.7, washerDiameter: 6, washerHeight: 0.5, shortest: 4, longest: 25),
        BoltSize(name: "M3", diameter: 3, pitch: 0.5, clearance: 3.4, pilot: 2.6, insertDiameter: 4, insertLength: 5.7,
                 heads: [.socket: head(5.5, 3, 2.5, 1.3), .button: head(5.7, 1.65, 2, 1.04), .flat: head(6, 1.7, 2, 1.2), .hex: head(5.5, 2)],
                 nutWidth: 5.5, nutHeight: 2.4, squareNutHeight: 1.8, washerHole: 3.2, washerDiameter: 7, washerHeight: 0.5, shortest: 5, longest: 30),
        BoltSize(name: "M4", diameter: 4, pitch: 0.7, clearance: 4.5, pilot: 3.5, insertDiameter: 5.6, insertLength: 8.1,
                 heads: [.socket: head(7, 4, 3, 2), .button: head(7.6, 2.2, 2.5, 1.3), .flat: head(8, 2.3, 2.5, 1.8), .hex: head(7, 2.8)],
                 nutWidth: 7, nutHeight: 3.2, squareNutHeight: 2.2, washerHole: 4.3, washerDiameter: 9, washerHeight: 0.8, shortest: 6, longest: 40),
        BoltSize(name: "M5", diameter: 5, pitch: 0.8, clearance: 5.5, pilot: 4.4, insertDiameter: 6.4, insertLength: 9.5,
                 heads: [.socket: head(8.5, 5, 4, 2.5), .button: head(9.5, 2.75, 3, 1.56), .flat: head(10, 2.8, 3, 2.3), .hex: head(8, 3.5)],
                 nutWidth: 8, nutHeight: 4.7, squareNutHeight: 2.7, washerHole: 5.3, washerDiameter: 10, washerHeight: 1, shortest: 8, longest: 50),
        BoltSize(name: "M6", diameter: 6, pitch: 1, clearance: 6.6, pilot: 5.3,
                 heads: [.socket: head(10, 6, 5, 3), .button: head(10.5, 3.3, 4, 2.08), .flat: head(12, 3.3, 4, 2.5), .hex: head(10, 4)],
                 nutWidth: 10, nutHeight: 5.2, squareNutHeight: 3.2, washerHole: 6.4, washerDiameter: 12, washerHeight: 1.6, shortest: 10, longest: 60),
        BoltSize(name: "M8", diameter: 8, pitch: 1.25, clearance: 9, pilot: 7,
                 heads: [.socket: head(13, 8, 6, 4), .button: head(14, 4.4, 5, 2.6), .flat: head(16, 4.4, 5, 3.5), .hex: head(13, 5.3)],
                 nutWidth: 13, nutHeight: 6.8, squareNutHeight: 4, washerHole: 8.4, washerDiameter: 16, washerHeight: 1.6, shortest: 12, longest: 80),
    ]

    /// The bolt for a hole there already, `diameter` mm across: the size whose clearance hole it is, or else the one it was made for
    /// another way (cut into plastic, an insert, drawn at the bolt's own size), the nearest. Nil when it suits none. `screw`: the one a
    /// ready-made hole was picked for, which it is as long as the hole is still about as wide as it was made (a tested hole is up to 0.2 off).
    public static func best(forHole diameter: Double, screw: String? = nil) -> BoltSize? {
        // In order of how likely each is, for a hole that is two of them (Ø4 is an M3 insert's, and an M4's own).
        func error(_ s: BoltSize) -> Double {
            [abs(s.clearance - diameter), abs(s.pilot - diameter) + 0.01, s.insertDiameter.map { abs($0 - diameter) + 0.02 } ?? .infinity,
             abs(s.diameter - diameter) + 0.03].min()!
        }
        if let made = screw.flatMap(named), error(made) < 0.25 { return made }
        guard let near = all.min(by: { error($0) < error($1) }), error(near) <= 0.6 else { return nil }
        return near
    }
}

/// What holds a bolt that has no nut, which says the hole it gets.
public enum BoltHold: String, Codable, Hashable, Sendable, CaseIterable {
    case passes, plastic, insert

    public var title: String {
        switch self {
        case .passes: return "Lets the bolt through"
        case .plastic: return "Bolt cuts into the plastic"
        case .insert: return "Heat-set insert"
        }
    }
}

public enum NutPlace: String, Codable, Hashable, Sendable, CaseIterable {
    case surface, hexPocket, squareSlot

    public var title: String {
        switch self {
        case .surface: return "On the surface"
        case .hexPocket: return "In a hex pocket"
        case .squareSlot: return "Square nut in a side slot"
        }
    }
}

public enum PocketFit: String, Codable, Hashable, Sendable, CaseIterable {
    case press, slip

    public var title: String { self == .press ? "Press fit" : "Slip fit" }
}

/// A bolt, with an optional nut and washers, and the hole and nut pocket it needs. On a flat face at (u, v) it cuts its hole through every
/// part it passes; in a hole there already (`inHole`, `face` the hole's round wall) the hole stays as it is.
public struct BoltFeature: Codable, Hashable, Sendable, PlacedOnFace {
    public var face: FaceRef
    public var u: String
    public var v: String
    public var fromPart: Bool?
    public var inHole: Bool
    /// In a hole: the head is at the other end.
    public var flipped: Bool
    /// In a hole closed at the bottom, like a screw post's: what lies over its mouth, like a lid, gets a hole for the bolt to slip through.
    /// Nil in files from before there was this: the bolt then leaves everything as it is.
    public var throughCover: Bool?
    /// "M3"
    public var size: String
    public var head: BoltHead
    /// The head is sunk into the part. A flat head always is.
    public var sunk: Bool
    /// The length as it is sold (under the head; over all for a flat head); nil: the standard length that suits.
    public var length: String?
    /// A washer under the head (not a flat one), and under a nut on the surface.
    public var washer: Bool
    public var nut: NutPlace?
    public var fit: PocketFit
    /// The gap each side of a nut that slips in.
    public var slipGap: String
    /// Which way the slot opens, in quarter turns from the face's X axis; nil: the nearest side.
    public var slotSide: Int?
    public var hold: BoltHold
    /// The hole sizes the Bolt Fit Test had found when it was added; nil: the standard ones (older files have none).
    public var tuned: BoltTuning?
    /// The parts on it turn on it, as on a hinge, instead of being clamped together. Nil: done up tight, as in files from before there was this.
    public var turns: Bool?

    public init(face: FaceRef, u: String = "0 mm", v: String = "0 mm", inHole: Bool = false, flipped: Bool = false, size: String = "M3",
                head: BoltHead = .socket, sunk: Bool = false, length: String? = nil, washer: Bool = false, nut: NutPlace? = nil,
                fit: PocketFit = .press, slipGap: String = "0.2 mm", slotSide: Int? = nil, hold: BoltHold = .passes, tuned: BoltTuning? = nil) {
        self.face = face; self.u = u; self.v = v; self.inHole = inHole; self.flipped = flipped; self.size = size; self.head = head
        self.sunk = sunk; self.length = length; self.washer = washer; self.nut = nut; self.fit = fit; self.slipGap = slipGap
        self.slotSide = slotSide; self.hold = hold; self.tuned = tuned
    }

    /// Its size, with the holes it was added with. Nil when there is no such bolt here.
    public var boltSize: BoltSize? { BoltSize.named(size)?.tuned(tuned) }

    /// Another size: what that size does not come with goes back to what every size has, and a chosen length to one it is sold in. The
    /// holes found for the size it was say nothing about this one.
    public mutating func setSize(_ new: BoltSize) {
        if new.name != size { tuned = nil }
        size = new.name
        if new.heads[head] == nil { head = .socket }
        if hold == .insert, new.insert == nil { hold = .passes }
        if let l = length, !new.lengths.contains(where: { BoltSize.expression($0) == l }) { length = nil }
    }
}

extension CADDocument {
    /// The body is a bolt, nut or washer that Add Bolt made, a copy of one, or a piece of one: bought, so never part of the print.
    public func isBoltPart(_ id: FeatureID) -> Bool {
        func isBolt(_ id: FeatureID) -> Bool {
            features.contains { if case .bolt = $0.kind { $0.id == id } else { false } }
        }
        // "b~nut~1" is the nut of bolt "b"; "p~b~2" the copy of bolt "b" that pattern "p" made, and "p~m~1" that of "m", itself a
        // mirrored bolt. "p" alone is a bolt only when it copied nothing else.
        return id.split(separator: "~", omittingEmptySubsequences: false).map(String.init).contains { part in
            if isBolt(part) { return true }
            guard let sources = copied(by: part) else { return false }
            return !sources.isEmpty && sources.allSatisfy(isBoltPart)
        }
    }

    /// The bolt whose part, or whose copy's part, a body is, when that bolt is set to turn; nil for any other body.
    public func turningBolt(_ id: FeatureID) -> FeatureID? {
        for part in id.split(separator: "~", omittingEmptySubsequences: false).map(String.init) {
            if let f = features.first(where: { $0.id == part }), case .bolt(let bolt) = f.kind { return bolt.turns == true ? part : nil }
            guard let sources = copied(by: part), !sources.isEmpty, sources.allSatisfy(isBoltPart) else { continue }
            return sources.lazy.compactMap(turningBolt).first
        }
        return nil
    }

    /// The bodies that step `id` copies into a new body, when it is a mirror or pattern that does; only those made before it, so a file
    /// that goes round in circles ends.
    public func copied(by id: FeatureID) -> [FeatureID]? {
        guard let k = features.firstIndex(where: { $0.id == id }) else { return nil }
        let sources: [FeatureID]
        switch features[k].kind {
        case .mirror(let m) where m.operation == .newBody: sources = m.bodies
        case .pattern(let p) where p.operation == .newBody && p.features == nil: sources = p.bodies
        default: return nil
        }
        let made = Set(features[..<k].map(\.id))
        return sources.allSatisfy { made.contains($0.split(separator: "~").first.map(String.init) ?? $0) } ? sources : nil
    }
}
