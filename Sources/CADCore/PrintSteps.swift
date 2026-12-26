// A size in what the printer lays down: a wall is so many lines of the nozzle wide, a height so many layers. Said beside a size while it
// is typed, with the nearest sizes that come out whole.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Which way a size runs on the printer.
public enum PrintedSize: Sendable {
    /// Up: counted in layers.
    case height
    /// Across: counted in lines of the nozzle, while it is thin enough to be a wall.
    case wall
    /// Not known: both, for something thin.
    case either
}

public struct PrintSteps: Equatable, Sendable {
    public var layer: Double
    public var line: Double

    public init(layer: Double, line: Double) { self.layer = layer; self.line = line }

    public struct Hint: Equatable, Sendable {
        /// "2.4 lines wide", "between 15 and 16 layers".
        public var text: String
        /// It comes out as drawn.
        public var whole: Bool
        /// The nearest sizes that do, mm, smaller first; none when it is whole.
        public var snaps: [Double]
    }

    /// Wider than this many lines it is not a wall any more: infill makes up the rest.
    static let mostLines = 8.0

    public func hint(_ mm: Double, _ kind: PrintedSize) -> Hint? {
        let size = abs(mm)
        guard size > 1e-6, layer > 0.01, line > 0.01 else { return nil }
        switch kind {
        case .height: return layers(size)
        case .wall: return size <= Self.mostLines * line ? lines(size) : nil
        case .either:
            guard size <= Self.mostLines * line, let across = lines(size), let up = layers(size) else { return nil }
            // Walls are what a thin size nearly always is, so the snaps are theirs.
            return Hint(text: "\(across.text) · \(up.text)", whole: across.whole, snaps: across.snaps)
        }
    }

    private func lines(_ size: Double) -> Hint? {
        let n = size / line
        if n < 0.97 { return Hint(text: "Thinner than one line (\(Self.text(line)) mm): not printed", whole: false, snaps: [line, 2 * line].map(Self.tidy)) }
        // The slicer makes its lines a little wider or narrower: a tenth of a line is taken up unseen.
        let whole = abs(n - n.rounded()) <= 0.1
        let count = whole ? n.rounded() : (n * 10).rounded() / 10
        return Hint(text: "\(Self.text(count)) line\(count == 1 ? "" : "s") wide", whole: whole,
                    snaps: whole ? [] : [n.rounded(.down) * line, n.rounded(.up) * line].map(Self.tidy))
    }

    private func layers(_ size: Double) -> Hint? {
        let n = size / layer
        if abs(n - n.rounded()) <= 0.02 {
            let count = Int(n.rounded())
            return Hint(text: "\(count) layer\(count == 1 ? "" : "s")", whole: true, snaps: [])
        }
        if n < 1 { return Hint(text: "Less than one \(Self.text(layer)) mm layer", whole: false, snaps: [Self.tidy(layer)]) }
        let low = n.rounded(.down)
        return Hint(text: "Between \(Int(low)) and \(Int(low) + 1) layers", whole: false, snaps: [low * layer, (low + 1) * layer].map(Self.tidy))
    }

    private static func tidy(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }
    public static func text(_ x: Double) -> String { String(format: "%g", tidy(x)) }
}
