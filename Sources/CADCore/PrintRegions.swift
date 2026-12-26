// What the user wants different in one place of a body when it is printed: another colour from a height on, a face that is rough or ironed,
// a face that gets no support, thinner layers between two heights. Kept with the part's print settings; nothing of it changes the design.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// From this height up a body is printed in another colour. Heights are measured from the bed, as the body lies there.
public struct ColorChange: Codable, Hashable, Sendable {
    public var body: FeatureID
    public var height: Double
    public var color: BodyColor

    public init(body: FeatureID, height: Double, color: BodyColor) { self.body = body; self.height = height; self.color = color }
}

/// Between these heights over the bed a body's layers have a height of their own.
public struct LayerRange: Codable, Hashable, Sendable {
    public var body: FeatureID
    public var from: Double, to: Double
    public var layer: Double

    public init(body: FeatureID, from: Double, to: Double, layer: Double) { self.body = body; self.from = from; self.to = to; self.layer = layer }
}

/// How one face is printed.
public struct FacePaint: Codable, Hashable, Sendable {
    public enum Support: String, Codable, Sendable { case never, always }

    public var body: FeatureID
    public var face: String
    /// Its walls wobble a little, which hides layer lines and feels rough.
    public var fuzzy: Bool
    /// The hot nozzle goes over it once more, which makes a flat top smooth.
    public var ironed: Bool
    public var support: Support?
    /// The plate behind it is printed without its solid skin, so that the wavy infill shows and air goes through.
    public var open: Bool

    public init(body: FeatureID, face: String, fuzzy: Bool = false, ironed: Bool = false, support: Support? = nil, open: Bool = false) {
        self.body = body; self.face = face; self.fuzzy = fuzzy; self.ironed = ironed; self.support = support; self.open = open
    }

    public var isPlain: Bool { !fuzzy && !ironed && !open && support == nil }

    /// How much stays solid round an open face, mm.
    public static let openRim = 2.0
    /// What makes a place open, by the names Bambu Studio gives them.
    public static let openSettings = [(key: "top_shell_layers", value: "0"), (key: "top_shell_thickness", value: "0"), (key: "bottom_shell_layers", value: "0"),
                                      (key: "bottom_shell_thickness", value: "0"), (key: "sparse_infill_pattern", value: "gyroid"),
                                      (key: "sparse_infill_density", value: "20%")]
}

extension PrintChoices {
    public func colorChanges(of body: FeatureID) -> [ColorChange] { (colorChanges ?? []).filter { $0.body == body }.sorted { $0.height < $1.height } }
    public func layerRanges(of body: FeatureID) -> [LayerRange] { (layerRanges ?? []).filter { $0.body == body }.sorted { $0.from < $1.from } }
    public func paint(of body: FeatureID, face: String) -> FacePaint {
        facePaint?.first { $0.body == body && $0.face == face } ?? FacePaint(body: body, face: face)
    }

    /// Adds a colour change, in place of one at the same height.
    public mutating func add(_ change: ColorChange) {
        colorChanges = (colorChanges ?? []).filter { $0.body != change.body || abs($0.height - change.height) > 0.001 } + [change]
    }

    public mutating func remove(_ change: ColorChange) {
        let left = (colorChanges ?? []).filter { $0 != change }
        colorChanges = left.isEmpty ? nil : left
    }

    /// Adds a layer range; what it covers of the others gives way.
    public mutating func add(_ range: LayerRange) {
        guard range.to > range.from else { return }
        var out: [LayerRange] = []
        for r in layerRanges ?? [] {
            guard r.body == range.body, r.to > range.from, r.from < range.to else { out.append(r); continue }
            if r.from < range.from { out.append(LayerRange(body: r.body, from: r.from, to: range.from, layer: r.layer)) }
            if r.to > range.to { out.append(LayerRange(body: r.body, from: range.to, to: r.to, layer: r.layer)) }
        }
        layerRanges = out + [range]
    }

    public mutating func remove(_ range: LayerRange) {
        let left = (layerRanges ?? []).filter { $0 != range }
        layerRanges = left.isEmpty ? nil : left
    }

    public mutating func setPaint(_ paint: FacePaint) {
        let left = (facePaint ?? []).filter { $0.body != paint.body || $0.face != paint.face } + (paint.isPlain ? [] : [paint])
        facePaint = left.isEmpty ? nil : left
    }

    /// Without what is about one place of one body.
    public var withoutPlaces: PrintChoices {
        var c = self
        c.solidSpots = nil; c.colorChanges = nil; c.layerRanges = nil; c.facePaint = nil; c.inlays = nil
        return c
    }
}

/// How often the printer changes filament when several colours are on one plate, and what it throws away for that.
public struct ColorCost: Equatable, Sendable {
    public var changes: Int
    public var grams: Double
    public var seconds: Double

    /// Plastic pushed through to get the old colour out, and what goes in the prime tower, mm³ a change: about what Bambu Studio's slices
    /// of small two-colour parts came to (0.6 to 0.8 g). From dark to light takes more, and the other way less.
    public static let purge = 400.0, tower = 200.0
    /// Cutting, pulling back, feeding and purging, s.
    public static let changeTime = 120.0

    /// `spans`: where each filament is used on this plate, as heights over the bed.
    public init(spans: [(filament: Int, from: Double, to: Double)], layer: Double, density: Double = 1.24) {
        changes = 0
        var last: Int?
        let top = spans.map(\.to).max() ?? 0
        var z = layer / 2
        while z < top, layer > 0 {
            let used = Set(spans.filter { $0.from < z && $0.to > z }.map(\.filament))
            z += layer
            guard !used.isEmpty else { continue }
            if let l = last {
                changes += used.contains(l) ? used.count - 1 : used.count
            } else {
                changes += used.count - 1
            }
            // It ends on one of the others, when there is another.
            if used.count > 1 { last = used.filter { $0 != last }.min() } else { last = used.first }
        }
        grams = Double(changes) * (Self.purge + Self.tower) / 1000 * density
        seconds = Double(changes) * Self.changeTime
    }

    public init(changes: Int = 0, grams: Double = 0, seconds: Double = 0) { self.changes = changes; self.grams = grams; self.seconds = seconds }

    public static func + (a: ColorCost, b: ColorCost) -> ColorCost {
        ColorCost(changes: a.changes + b.changes, grams: a.grams + b.grams, seconds: a.seconds + b.seconds)
    }
}
