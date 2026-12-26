// Ready-made holes for the hardware printed parts are fixed with: clearance holes for metric screws (plain, counterbored for socket
// heads, countersunk for flat heads), pilot holes for screws cut into the plastic, pockets for heat-set inserts and for round
// magnets. Picking one fills in a Hole's type and sizes; they stay ordinary numbers that can be changed afterwards.
// The insert pockets follow the common sizes for short brass inserts (hole Ø, insert length + 1 mm so the melt has room); the
// magnet pockets are the magnet plus the fit clearance on each side (the fit test's, 0.2 mm unless found otherwise; holes print
// a little small, so less than that won't take the magnet) and 0.2 mm deeper, to be glued. The holes for screws and inserts are the
// Bolt Fit Test's where it was done for that size.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public struct HolePreset: Identifiable, Hashable, Sendable {
    public var id: String
    /// The group it is listed under.
    public var group: String
    public var title: String
    public var kind: HoleKind
    public var diameter: String
    /// Nil: through the whole body.
    public var depth: String?
    public var tipAngle: String
    public var headDiameter: String?
    public var headDepth: String?
    public var headAngle: String?
    /// The screw it is for ("M3"); nil for a magnet.
    public var screw: String?
    /// Its diameter is the Bolt Fit Test's, not the standard one.
    public var tested = false

    /// The title in a menu, which says when a size is the user's own.
    public var menuTitle: String { tested ? "\(title) (\(diameter), from your test)" : title }

    /// Fills a hole's type and sizes in; where it is stays.
    public func apply(to hole: inout HoleFeature) {
        hole.screw = screw
        hole.hardware = id
        hole.kind = kind
        hole.diameter = diameter
        hole.depth = depth
        hole.tipAngle = tipAngle
        if let headDiameter { hole.headDiameter = headDiameter }
        if let headDepth { hole.headDepth = headDepth }
        if let headAngle { hole.headAngle = headAngle }
    }

    public static func preset(_ id: String, fit: Double = defaultFit, bolts: BoltTestResults = .init()) -> HolePreset? {
        all(fit: fit, bolts: bolts).first { $0.id == id.lowercased() }
    }

    /// The groups, in the order they are listed.
    public static var groups: [String] { all.reduce(into: []) { if !$0.contains($1.group) { $0.append($1.group) } } }

    /// The gap each side that slides, when no fit test has said otherwise (mm).
    public static let defaultFit = 0.2

    public static var all: [HolePreset] { all(fit: defaultFit) }

    /// The presets, the magnet pockets sized by `fit` (the gap each side that slides, from the fit test) and the holes for screws and inserts
    /// by what the Bolt Fit Test found.
    public static func all(fit: Double, bolts: BoltTestResults = .init()) -> [HolePreset] {
        (bolts.isEmpty ? standard : made(bolts)).map { p in
            if p.group == bearingGroup, let d = p.headDiameter.flatMap({ Double($0.replacingOccurrences(of: " mm", with: "")) }) {
                var out = p  // pressed in, so with half the room of something that slides
                out.headDiameter = String(format: "%g mm", ((d + fit) * 100).rounded() / 100)
                return out
            }
            guard p.group == magnetGroup, let d = Double(p.diameter.replacingOccurrences(of: " mm", with: "")) else { return p }
            var out = p
            out.diameter = String(format: "%g mm", ((d + 2 * fit) * 100).rounded() / 100)
            return out
        }
    }

    static let magnetGroup = "Magnet pocket"
    static let bearingGroup = "Ball bearing seat"

    private static let standard = made(.init())

    /// The magnet pockets hold the magnet's own size here; `all(fit:)` adds the fit.
    private static func made(_ bolts: BoltTestResults) -> [HolePreset] {
        func mm(_ v: Double) -> String { String(format: "%g mm", v) }
        var out: [HolePreset] = []
        // The bolts' own sizes are in Bolts.swift, for Add Bolt too.
        func sizes(_ names: String...) -> [(name: String, size: BoltSize)] {
            names.compactMap { n in BoltSize.named(n).map { (n, $0.tuned(bolts[n]?.tuning)) } }
        }
        func slides(_ m: String) -> Bool { bolts[m]?.slides != nil }
        func bites(_ m: String) -> Bool { bolts[m]?.bites != nil }
        for (m, s) in sizes("M2", "M2.5", "M3", "M4", "M5") {
            out.append(HolePreset(id: "\(m.lowercased())-clearance", group: "Screw goes through", title: "\(m) clearance hole", kind: .simple,
                                  diameter: mm(s.clearance), depth: nil, tipAngle: "118 deg", screw: m, tested: slides(m)))
        }
        for (m, s) in sizes("M3", "M4", "M5") {
            guard let recess = s.recess(.socket, washer: false) else { continue }
            out.append(HolePreset(id: "\(m.lowercased())-socket-head", group: "Screw goes through", title: "\(m) socket head, counterbored",
                                  kind: .counterbore, diameter: mm(s.clearance), depth: nil, tipAngle: "118 deg",
                                  headDiameter: mm(recess.diameter), headDepth: mm(recess.depth), screw: m, tested: slides(m)))
        }
        for (m, s) in sizes("M3", "M4", "M5") {
            guard let countersink = s.countersink else { continue }
            out.append(HolePreset(id: "\(m.lowercased())-flat-head", group: "Screw goes through", title: "\(m) flat head, countersunk",
                                  kind: .countersink, diameter: mm(s.clearance), depth: nil, tipAngle: "118 deg", headDiameter: mm(countersink), headAngle: "90 deg",
                                  screw: m, tested: slides(m)))
        }
        for (m, s) in sizes("M2", "M2.5", "M3", "M4") {
            let deep = s.diameter < 3 ? 8.0 : s.diameter < 4 ? 10 : 12
            out.append(HolePreset(id: "\(m.lowercased())-into-plastic", group: "Screw cuts into the plastic", title: "\(m) screw into plastic",
                                  kind: .simple, diameter: mm(s.pilot), depth: mm(deep), tipAngle: "118 deg", screw: m, tested: bites(m)))
        }
        for (m, s) in sizes("M2", "M2.5", "M3", "M4", "M5") {
            guard let insert = s.insert else { continue }
            out.append(HolePreset(id: "\(m.lowercased())-insert", group: "Heat-set insert", title: "\(m) heat-set insert",
                                  kind: .simple, diameter: mm(insert.diameter), depth: mm(insert.length + 1), tipAngle: "0 deg", screw: m, tested: bites(m)))
        }
        for (d, h) in [(5.0, 2.0), (6.0, 2.0), (6.0, 3.0), (8.0, 2.0), (8.0, 3.0), (10.0, 2.0), (10.0, 3.0), (12.0, 3.0)] {
            out.append(HolePreset(id: "magnet-\(Int(d))x\(Int(h))", group: magnetGroup, title: "\(Int(d)) × \(Int(h)) mm magnet",
                                  kind: .simple, diameter: mm(d), depth: mm(h + 0.2), tipAngle: "0 deg"))
        }
        // The bearing lies in the wide part and rests on its outer ring only: the hole under it is halfway between bore and outside, or a
        // little more, so that the inner ring and the shaft turn free.
        for (name, bore, outside, width) in [("623", 3.0, 10.0, 4.0), ("624", 4, 13, 5), ("625", 5, 16, 5), ("608", 8, 22, 7), ("6000", 10, 26, 8), ("6001", 12, 28, 8)] {
            out.append(HolePreset(id: "bearing-\(name)", group: bearingGroup, title: "\(name) bearing, \(mm(bore)) shaft", kind: .counterbore,
                                  diameter: mm((bore + outside) / 2 + 1), depth: nil, tipAngle: "118 deg", headDiameter: mm(outside), headDepth: mm(width)))
        }
        return out
    }
}
