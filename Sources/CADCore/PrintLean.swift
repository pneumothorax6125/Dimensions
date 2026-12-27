// A part that prints leaning, on one of its edges, instead of on a flat face. `CADDocument.printDown` keeps a face's name for each body; a
// leaning one keeps the direction itself there, written as text. An older Dimensions finds no face of that name and lays the part flat.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import simd

public enum PrintLean {
    private static let mark = "lean:"

    /// `down`: the direction, in the body as drawn, that faces the bed.
    public static func text(_ down: SIMD3<Double>) -> String {
        let d = simd_normalize(down)
        return mark + [d.x, d.y, d.z].map { String(format: "%.6f", $0) }.joined(separator: ",")
    }

    /// Nil for the name of a face.
    public static func direction(_ text: String) -> SIMD3<Double>? {
        guard text.hasPrefix(mark) else { return nil }
        let v = text.dropFirst(mark.count).split(separator: ",").compactMap { Double($0) }
        guard v.count == 3, v.allSatisfy(\.isFinite) else { return nil }
        let d = SIMD3(v[0], v[1], v[2])
        return simd_length(d) > 0.5 ? simd_normalize(d) : nil
    }

    /// Halfway between two sides that meet at a right angle, for every such pair: 45° to both, so neither needs support.
    public static func between(_ sides: [SIMD3<Double>]) -> [SIMD3<Double>] {
        var out: [SIMD3<Double>] = []
        for i in sides.indices {
            for j in sides.indices where j > i && abs(simd_dot(sides[i], sides[j])) < 0.02 {
                let d = simd_normalize(sides[i] + sides[j])
                if !out.contains(where: { simd_dot($0, d) > 0.999 }) { out.append(d) }
            }
        }
        return out
    }
}
