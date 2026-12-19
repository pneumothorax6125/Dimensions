// Keeps the controls that float over the viewport (value fields, option bars) off the handles you drag.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

enum ControlPlacement {
    /// The place nearest `rect` where it overlaps none of the zones, with its origin kept inside `x` and `y`.
    /// Gives `rect` back unchanged when nothing is in the way or there is no clear place at all.
    static func clear(_ rect: CGRect, of zones: [CGRect], x: ClosedRange<CGFloat>, y: ClosedRange<CGFloat>, gap: CGFloat = 6) -> CGRect {
        func blocked(_ r: CGRect) -> Bool { zones.contains { $0.intersects(r) } }
        guard blocked(rect) else { return rect }
        // Every clear place nearest `rect` lines up with an edge of some zone, or of the allowed range, on each
        // axis, or stays where `rect` is on that axis. A move to one side can run into a second zone, so all
        // combinations are tried, not only the sides of the zones that are in the way now.
        func within(_ v: CGFloat, _ range: ClosedRange<CGFloat>) -> CGFloat { min(max(v, range.lowerBound), range.upperBound) }
        let xs = ([rect.minX, x.lowerBound, x.upperBound] + zones.flatMap { [$0.maxX + gap, $0.minX - gap - rect.width] }).map { within($0, x) }
        let ys = ([rect.minY, y.lowerBound, y.upperBound] + zones.flatMap { [$0.maxY + gap, $0.minY - gap - rect.height] }).map { within($0, y) }
        // The nearest clear place. Between two equally near, below wins, then right: the answer must not
        // depend on the order they were tried in, or a control would flip between them while the view turns.
        var best = rect, bestDistance = CGFloat.infinity
        for px in xs {
            for py in ys {
                let distance = hypot(px - rect.minX, py - rect.minY)
                guard distance < bestDistance + 0.5 else { continue }
                if distance > bestDistance - 0.5, (py, px) <= (best.minY, best.minX) { continue }
                let candidate = CGRect(origin: CGPoint(x: px, y: py), size: rect.size)
                if !blocked(candidate) { best = candidate; bestDistance = distance }
            }
        }
        return best
    }
}
