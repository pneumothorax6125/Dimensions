// The print settings kept with a part (Print ▸ Print settings): walls, infill, layer height and supports. Each is only there when the
// user chose it for this part; the rest stay as they are picked in Bambu Studio. They go into the 3MF file as each body's own settings,
// which Bambu Studio reads from a file another app made (its project-wide settings it takes only from its own files).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public struct PrintChoices: Codable, Hashable, Sendable {
    /// How many walls each layer has.
    public var walls: Int?
    /// How full the inside is, 0 to 1.
    public var infill: Double?
    /// mm.
    public var layerHeight: Double?
    /// Whether supports are printed under what hangs in the air.
    public var supports: Bool?

    public init(walls: Int? = nil, infill: Double? = nil, layerHeight: Double? = nil, supports: Bool? = nil) {
        self.walls = walls; self.infill = infill; self.layerHeight = layerHeight; self.supports = supports
    }

    public var isEmpty: Bool { self == PrintChoices() }

    /// The settings by the names Bambu Studio gives them, in a fixed order.
    public var slicerSettings: [(key: String, value: String)] {
        var out: [(key: String, value: String)] = []
        if let layerHeight { out.append(("layer_height", String(format: "%g", layerHeight))) }
        if let walls { out.append(("wall_loops", String(walls))) }
        if let infill { out.append(("sparse_infill_density", "\(Int((infill * 100).rounded()))%")) }
        if let supports { out.append(("enable_support", supports ? "1" : "0")) }
        return out
    }
}

extension BambuStudioProcess {
    /// The settings the part is really printed with: the ones picked in Bambu Studio (`base`; nil when it can't be read), with the
    /// part's own choices over them. Nil when neither says anything.
    public static func effective(_ base: BambuStudioProcess?, _ choices: PrintChoices) -> BambuStudioProcess? {
        guard !choices.isEmpty else { return base }
        var p = base ?? BambuStudioProcess(name: "This part", layerHeight: 0.2, lineWidth: 0.42)
        if let walls = choices.walls { p.wallLoops = walls }
        if let infill = choices.infill { p.infill = infill }
        if let layer = choices.layerHeight { p.layerHeight = layer }
        return p
    }
}
