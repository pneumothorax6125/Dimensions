// The print settings kept with a part (Print ▸ Print settings): walls, infill, layer height, supports, brim and seam, and the spots
// printed solid because they carry the most. Each is only there when the user chose it for this part; the rest stay as they are picked
// in Bambu Studio. They go into the 3MF file as each body's own settings, which Bambu Studio reads from a file another app made (its
// project-wide settings it takes only from its own files).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import simd

/// A ball-shaped spot of a body that is printed as solid plastic, with more walls round it.
public struct SolidSpot: Codable, Hashable, Sendable {
    public var body: FeatureID
    /// Its middle, in the design (mm).
    public var x: Double, y: Double, z: Double
    public var radius: Double
    public var walls: Int

    public init(body: FeatureID, at p: SIMD3<Double>, radius: Double, walls: Int) {
        self.body = body; x = p.x; y = p.y; z = p.z; self.radius = radius; self.walls = walls
    }

    public var at: SIMD3<Double> { SIMD3(x, y, z) }

    /// By the names Bambu Studio gives them.
    public var slicerSettings: [(key: String, value: String)] { [("wall_loops", String(walls)), ("sparse_infill_density", "100%")] }
}

public struct PrintChoices: Codable, Hashable, Sendable {
    /// The flat rim round the first layer that holds a part to the bed ("brim_type"; the raw values are Bambu Studio's).
    public enum Brim: String, Codable, Sendable, CaseIterable {
        case auto = "auto_brim", outside = "outer_only", none = "no_brim"
    }

    /// How many walls each layer has.
    public var walls: Int?
    /// How full the inside is, 0 to 1.
    public var infill: Double?
    /// mm.
    public var layerHeight: Double?
    /// Whether supports are printed under what hangs in the air.
    public var supports: Bool?
    public var brim: Brim?
    /// Where the seam goes, the line up the outside where each layer starts and ends.
    public var seam: BambuStudioProcess.Seam?
    /// Nil or empty: none.
    public var solidSpots: [SolidSpot]?
    /// Every flat top is ironed: the hot nozzle goes over it once more.
    public var ironing: Bool?
    /// One wall that winds up without a seam, with no infill and no top: a vase.
    public var vase: Bool?
    public var colorChanges: [ColorChange]?
    public var layerRanges: [LayerRange]?
    public var facePaint: [FacePaint]?
    /// Bodies printed as another colour inside a body: the inlay, then the body it lies in.
    public var inlays: [FeatureID: FeatureID]?
    /// Which filament (1 is the first) prints a colour, by the colour's hex. The others follow in the order they are used.
    public var colorSlots: [String: Int]?

    public init(walls: Int? = nil, infill: Double? = nil, layerHeight: Double? = nil, supports: Bool? = nil, brim: Brim? = nil,
                seam: BambuStudioProcess.Seam? = nil, solidSpots: [SolidSpot]? = nil, vase: Bool? = nil) {
        self.vase = vase
        self.walls = walls; self.infill = infill; self.layerHeight = layerHeight; self.supports = supports
        self.brim = brim; self.seam = seam; self.solidSpots = solidSpots
    }

    public var isEmpty: Bool { self == PrintChoices() }

    /// The same, printed the normal way.
    public var withoutVase: PrintChoices { var c = self; c.vase = nil; return c }

    /// The settings by the names Bambu Studio gives them, in a fixed order.
    public var slicerSettings: [(key: String, value: String)] {
        var out: [(key: String, value: String)] = []
        if let layerHeight { out.append(("layer_height", String(format: "%g", layerHeight))) }
        if let walls { out.append(("wall_loops", String(walls))) }
        if let infill { out.append(("sparse_infill_density", "\(Int((infill * 100).rounded()))%")) }
        if let supports { out.append(("enable_support", supports ? "1" : "0")) }
        if let brim { out.append(("brim_type", brim.rawValue)) }
        if let seam { out.append(("seam_position", seam.rawValue)) }
        if let ironing { out.append(("ironing_type", ironing ? "top" : "no ironing")) }
        if vase == true {  // what Bambu Studio itself sets along with it
            out.removeAll { ["wall_loops", "sparse_infill_density", "enable_support"].contains($0.key) }
            out += [("spiral_mode", "1"), ("wall_loops", "1"), ("top_shell_layers", "0"), ("top_shell_thickness", "0"), ("sparse_infill_density", "0%"), ("enable_support", "0")]
        }
        return out
    }
}

extension BambuStudioProcess {
    /// The settings the part is really printed with: the ones picked in Bambu Studio (`base`; nil when it can't be read), with the
    /// part's own choices over them. Nil when neither says anything.
    public static func effective(_ base: BambuStudioProcess?, _ choices: PrintChoices) -> BambuStudioProcess? {
        guard choices.walls != nil || choices.infill != nil || choices.layerHeight != nil || choices.supports != nil || choices.seam != nil || choices.vase == true else { return base }
        var p = base ?? BambuStudioProcess(name: "This part", layerHeight: 0.2, lineWidth: 0.42)
        if let walls = choices.walls { p.wallLoops = walls }
        if let infill = choices.infill { p.infill = infill }
        if let layer = choices.layerHeight { p.layerHeight = layer }
        if let seam = choices.seam { p.seam = seam }
        if choices.vase == true { p.wallLoops = 1; p.infill = 0 }
        return p
    }
}
