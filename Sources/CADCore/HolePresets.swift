// Ready-made holes for the hardware printed parts are fixed with: clearance holes for metric screws (plain, counterbored for socket
// heads, countersunk for flat heads), pilot holes for screws cut into the plastic, pockets for heat-set inserts and for round
// magnets. Picking one fills in a Hole's type and sizes; they stay ordinary numbers that can be changed afterwards.
// The insert pockets follow the common sizes for short brass inserts (hole Ø, insert length + 1 mm so the melt has room); the
// magnet pockets are the magnet plus the fit clearance on each side (the fit test's, 0.2 mm unless found otherwise; holes print
// a little small, so less than that won't take the magnet) and 0.2 mm deeper, to be glued.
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

    /// Fills a hole's type and sizes in; where it is stays.
    public func apply(to hole: inout HoleFeature) {
        hole.kind = kind
        hole.diameter = diameter
        hole.depth = depth
        hole.tipAngle = tipAngle
        if let headDiameter { hole.headDiameter = headDiameter }
        if let headDepth { hole.headDepth = headDepth }
        if let headAngle { hole.headAngle = headAngle }
    }

    public static func preset(_ id: String, fit: Double = defaultFit) -> HolePreset? { all(fit: fit).first { $0.id == id.lowercased() } }

    /// The groups, in the order they are listed.
    public static var groups: [String] { all.reduce(into: []) { if !$0.contains($1.group) { $0.append($1.group) } } }

    /// The gap each side that slides, when no fit test has said otherwise (mm).
    public static let defaultFit = 0.2

    public static var all: [HolePreset] { all(fit: defaultFit) }

    /// The presets, the magnet pockets sized by `fit` (the gap each side that slides, from the fit test).
    public static func all(fit: Double) -> [HolePreset] {
        fixed.map { p in
            guard p.group == magnetGroup, let d = Double(p.diameter.replacingOccurrences(of: " mm", with: "")) else { return p }
            var out = p
            out.diameter = String(format: "%g mm", ((d + 2 * fit) * 100).rounded() / 100)
            return out
        }
    }

    static let magnetGroup = "Magnet pocket"

    /// The magnet pockets hold the magnet's own size here; `all(fit:)` adds the fit.
    private static let fixed: [HolePreset] = {
        func mm(_ v: Double) -> String { String(format: "%g mm", v) }
        var out: [HolePreset] = []
        for (m, d) in [("M2", 2.4), ("M2.5", 2.9), ("M3", 3.4), ("M4", 4.5), ("M5", 5.5)] {
            out.append(HolePreset(id: "\(m.lowercased())-clearance", group: "Screw goes through", title: "\(m) clearance hole", kind: .simple,
                                  diameter: mm(d), depth: nil, tipAngle: "118 deg"))
        }
        for (m, d, head, deep) in [("M3", 3.4, 6.5, 3.5), ("M4", 4.5, 8.0, 4.5), ("M5", 5.5, 9.5, 5.5)] {
            out.append(HolePreset(id: "\(m.lowercased())-socket-head", group: "Screw goes through", title: "\(m) socket head, counterbored",
                                  kind: .counterbore, diameter: mm(d), depth: nil, tipAngle: "118 deg", headDiameter: mm(head), headDepth: mm(deep)))
        }
        for (m, d, head) in [("M3", 3.4, 6.6), ("M4", 4.5, 8.8), ("M5", 5.5, 10.8)] {
            out.append(HolePreset(id: "\(m.lowercased())-flat-head", group: "Screw goes through", title: "\(m) flat head, countersunk",
                                  kind: .countersink, diameter: mm(d), depth: nil, tipAngle: "118 deg", headDiameter: mm(head), headAngle: "90 deg"))
        }
        for (m, d, deep) in [("M2", 1.7, 8.0), ("M2.5", 2.1, 8.0), ("M3", 2.6, 10.0), ("M4", 3.5, 12.0)] {
            out.append(HolePreset(id: "\(m.lowercased())-into-plastic", group: "Screw cuts into the plastic", title: "\(m) screw into plastic",
                                  kind: .simple, diameter: mm(d), depth: mm(deep), tipAngle: "118 deg"))
        }
        for (m, d, length) in [("M2", 3.2, 4.0), ("M2.5", 3.6, 5.7), ("M3", 4.0, 5.7), ("M4", 5.6, 8.1), ("M5", 6.4, 9.5)] {
            out.append(HolePreset(id: "\(m.lowercased())-insert", group: "Heat-set insert", title: "\(m) heat-set insert",
                                  kind: .simple, diameter: mm(d), depth: mm(length + 1), tipAngle: "0 deg"))
        }
        for (d, h) in [(5.0, 2.0), (6.0, 2.0), (6.0, 3.0), (8.0, 2.0), (8.0, 3.0), (10.0, 2.0), (10.0, 3.0), (12.0, 3.0)] {
            out.append(HolePreset(id: "magnet-\(Int(d))x\(Int(h))", group: magnetGroup, title: "\(Int(d)) × \(Int(h)) mm magnet",
                                  kind: .simple, diameter: mm(d), depth: mm(h + 0.2), tipAngle: "0 deg"))
        }
        return out
    }()
}
