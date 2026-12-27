// What has to be bought for a part: the bolts, washers and nuts placed in it, and the inserts, magnets, bearings and screws its ready-made
// holes, posts and pockets are for. Copies made by a pattern or a mirror count too.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation

public struct HardwareItem: Equatable, Sendable, Identifiable {
    public enum Kind: Int, Sendable, Comparable {
        case screw, washer, nut, insert, magnet, bearing
        public static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
    }

    public var kind: Kind
    /// As a shop calls it: "M3 × 12 mm socket head screw".
    public var name: String
    public var count: Int
    /// What is still open about it.
    public var note: String?
    public var id: String { name }

    public init(kind: Kind, name: String, count: Int, note: String? = nil) { self.kind = kind; self.name = name; self.count = count; self.note = note }
}

extension RegenResult {
    /// The list, screws first, in the order of their names within a kind.
    public func hardware(of document: CADDocument) -> [HardwareItem] {
        var items: [String: HardwareItem] = [:]
        func add(_ kind: HardwareItem.Kind, _ name: String, _ count: Int, note: String? = nil) {
            guard count > 0 else { return }
            items[name, default: HardwareItem(kind: kind, name: name, count: 0, note: note)].count += count
        }

        var steps: [FeatureID: BoltFeature] = [:]
        for f in document.features { if case .bolt(let b) = f.kind { steps[f.id] = b } }
        var placed: [String: Int] = [:]  // bolts by size
        let pieces = bodies.compactMap { boltPieces[$0.id] } + bodies.flatMap { b in fusedBolts[b.id]?.parts.map(\.piece) ?? [] }
        for piece in pieces {
            guard let step = steps[piece.step], let info = bolts[piece.step] else { continue }
            switch piece.role {
            case .bolt:
                add(.screw, "\(step.size) × \(Self.mm(info.length)) mm \(step.head.title.lowercased()) head screw", 1)
                placed[step.size, default: 0] += 1
                if !step.inHole, step.hold == .insert { add(.insert, Self.insert(step.size), 1) }
            case .washer: add(.washer, "\(step.size) washer", 1)
            case .nut: add(.nut, "\(step.size) \(step.nut == .squareSlot ? "square nut" : "nut")", 1)
            }
        }

        // The face names of everything that prints, to count how often a step's holes were repeated.
        let names = bodies.filter { !boltBodies.contains($0.id) }.map(\.body.faceNames)
        var through: [String: Int] = [:], into: [String: Int] = [:]
        for f in document.features where errors[f.id] == nil {
            switch f.kind {
            case .hole(let h):
                let count = Self.copies(of: f.id, in: names)
                guard count > 0 else { continue }
                if let made = h.hardware.flatMap({ HolePreset.preset($0) }), made.screw == nil {
                    if made.id.hasPrefix("magnet-") { add(.magnet, made.title, count) }
                    else { add(.bearing, "\(made.title), \(made.headDiameter ?? "") across", count) }
                } else if let screw = h.screw {
                    // An insert's pocket is the one with a flat bottom.
                    let insert = h.hardware.map { $0.hasSuffix("-insert") } ?? (h.depth != nil && h.tipAngle.hasPrefix("0"))
                    if insert { add(.insert, Self.insert(screw), count) }
                    if h.depth == nil { through[screw, default: 0] += count } else { into[screw, default: 0] += count }
                }
            case .screwPost(let p): into[p.screw, default: 0] += Self.copies(of: f.id, in: names)
            case .printShape(let s) where s.style == .nutPocket:
                let count = Self.copies(of: f.id, in: names)
                if let screw = s.screw { add(.nut, "\(screw) nut", count); into[screw, default: 0] += count }
            case .printShape(let s) where s.style.isMount:
                let count = Self.copies(of: f.id, in: names)
                guard count > 0 else { continue }
                switch s.style {
                case .motor: add(.screw, "M3 screw", 4 * count, note: "Into the motor: as long as the plate is thick, and 4 mm more.")
                case .fan: add(.screw, ["40 mm", "30 mm"].contains(s.variant) ? "M3 screw" : "M4 screw", 4 * count, note: "Through the fan and the part, with a nut on each.")
                case .monitor: add(.screw, "M4 screw", 4 * count, note: "Into the monitor: as long as the plate is thick, and 8 to 10 mm more.")
                case .tripod: add(.nut, "1/4\"-20 nut", count)
                case .actionCamera: add(.screw, "M5 screw", count, note: "Through both halves, 20 to 25 mm long."); add(.nut, "M5 nut", count)
                case .keyhole: add(.screw, "\(s.variant ?? "4 mm screw"), into the wall", count)
                case .boardPosts: add(.screw, s.variant == "Pico" ? "M2 screw" : "M2.5 screw", 4 * count, note: "5 to 6 mm long. They cut their own thread in the posts.")
                default: break
                }
            default: break
            }
        }
        // A screw goes through one hole and into another, so the two are not added up.
        for size in Set(through.keys).union(into.keys).sorted() {
            add(.screw, "\(size) screw", max(through[size] ?? 0, into[size] ?? 0) - (placed[size] ?? 0), note: "Its length isn't chosen yet: Add Bolt finds the one that fits.")
        }
        return items.values.sorted { $0.kind != $1.kind ? $0.kind < $1.kind : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func insert(_ size: String) -> String {
        "\(size) heat-set insert" + (BoltSize.named(size)?.insert.map { ", \(mm($0.length)) mm long" } ?? "")
    }

    private static func mm(_ x: Double) -> String { String(format: "%g", (x * 100).rounded() / 100) }

    /// How often a step's faces are there: its own, and a set for each copy, whose names have the copy's own words in front.
    private static func copies(of id: FeatureID, in bodies: [[String]]) -> Int {
        var fronts: Set<[Substring]> = []
        for name in bodies.joined() {
            let words = name.split(separator: ".")
            if let at = words.lastIndex(where: { $0 == id }) { fronts.insert(Array(words[..<at])) }
        }
        return fronts.count
    }
}
