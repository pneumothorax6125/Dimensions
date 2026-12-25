// What the Bolt Fit Test tries and what it found: how wide holes and nut pockets have to be drawn so that a real bolt and nut fit on this
// printer. The board itself is made in CADKernel (BoltFitBoard.swift). A result is only used for what is made afterwards: its sizes are
// written into the hole or bolt as it is added, and a rebuild never looks them up.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

extension BoltSize {
    // The steps are 0.1 mm across: finer than that a home printer doesn't repeat, and a hand doesn't feel. The holes go two steps to each side
    // of the standard size, which is thus always on the board, in the middle: holes come out 0.1 to 0.3 mm small whatever their size, and
    // the standard sizes count on about half of that. The pockets start at the nut's own width, which a nut can't be wider than.

    /// The holes to try for a bolt that cuts its own thread, mm.
    public var bitesSteps: [Double] { Self.steps(pilot, [-0.2, -0.1, 0, 0.1, 0.2]) }
    /// The holes to try for a bolt that slides through, mm.
    public var slidesSteps: [Double] { Self.steps(clearance, [-0.2, -0.1, 0, 0.1, 0.2]) }
    /// The nut pockets to try, across the flats, mm.
    public var pocketSteps: [Double] { Self.steps(nutWidth, [0, 0.1, 0.2, 0.3, 0.4, 0.6]) }

    private static func steps(_ standard: Double, _ off: [Double]) -> [Double] { off.map { ((standard + $0) * 10).rounded() / 10 } }

    /// A step as it is written on the board: "3.4".
    public static func stepLabel(_ mm: Double) -> String { String(format: "%.1f", mm) }

    /// This size with the holes found by a test in place of the standard ones.
    public func tuned(_ t: BoltTuning?) -> BoltSize {
        guard let t else { return self }
        var out = self
        if let c = t.clearance { out.clearance = c }
        if let p = t.pilot { out.pilot = p }
        if let i = t.insert, insertDiameter != nil { out.insertDiameter = i }
        return out
    }
}

/// The hole sizes a bolt was added with, where they are not the standard ones, mm.
public struct BoltTuning: Codable, Hashable, Sendable {
    public var clearance: Double?
    public var pilot: Double?
    public var insert: Double?
    /// The gap each side of a nut that is pressed in.
    public var pressGap: Double?

    public init(clearance: Double? = nil, pilot: Double? = nil, insert: Double? = nil, pressGap: Double? = nil) {
        self.clearance = clearance; self.pilot = pilot; self.insert = insert; self.pressGap = pressGap
    }
}

/// What was clicked for one size of bolt, as the board's labels say it, mm; nil where nothing was: the standard size then stays.
public struct BoltTestResult: Codable, Hashable, Sendable {
    /// "M3"
    public var size: String
    /// The hole the bolt cuts into and holds, and the one it slides through.
    public var bites: Double?
    public var slides: Double?
    /// The pockets, across the flats: the one the nut stays in by itself, and the one it drops in.
    public var pressPocket: Double?
    public var slipPocket: Double?

    public init(size: String, bites: Double? = nil, slides: Double? = nil, pressPocket: Double? = nil, slipPocket: Double? = nil) {
        self.size = size; self.bites = bites; self.slides = slides; self.pressPocket = pressPocket; self.slipPocket = slipPocket
    }

    public var isEmpty: Bool { bites == nil && slides == nil && pressPocket == nil && slipPocket == nil }

    /// A bolt there is, with every size near its standard one. Anything else in the settings is damage.
    var isSane: Bool {
        guard let s = BoltSize.named(size) else { return false }
        func near(_ v: Double?, _ standard: Double) -> Bool { v.map { abs($0 - standard) < 0.75 } ?? true }
        return near(bites, s.pilot) && near(slides, s.clearance) && near(pressPocket, s.nutWidth) && near(slipPocket, s.nutWidth)
            && [pressPocket, slipPocket].allSatisfy { ($0 ?? .infinity) >= s.nutWidth - 1e-9 }
    }

    /// What a new bolt or hole of this size is made with; nil: all standard.
    public var tuning: BoltTuning? {
        guard let s = BoltSize.named(size) else { return nil }
        // An insert goes into a hole a little too narrow for it, as a bolt that cuts its thread does: it is off by as much.
        let insert = bites.flatMap { b in s.insertDiameter.map { Self.round($0 + b - s.pilot) } }
        let out = BoltTuning(clearance: slides, pilot: bites, insert: insert, pressGap: Self.gap(pressPocket, s))
        return out == BoltTuning() ? nil : out
    }

    /// The gap each side of a nut that drops in.
    public var slipGap: Double? { BoltSize.named(size).flatMap { Self.gap(slipPocket, $0) } }

    private static func gap(_ pocket: Double?, _ s: BoltSize) -> Double? { pocket.map { round(($0 - s.nutWidth) / 2) } }
    private static func round(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
}

/// Every result found, as the settings keep them (JSON). It is a list, not one entry a size, so that a result can come to say what it was
/// printed in: a new optional field in `BoltTestResult` still reads the old ones.
public struct BoltTestResults: Hashable, Sendable, RawRepresentable {
    public private(set) var found: [BoltTestResult] = []

    public init() {}

    public init?(rawValue: String) {
        guard let all = try? JSONDecoder().decode([BoltTestResult].self, from: Data(rawValue.utf8)) else { return nil }
        found = all.filter { $0.isSane && !$0.isEmpty }
    }

    public var rawValue: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(found)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    public var isEmpty: Bool { found.isEmpty }

    /// What was found for a size ("M3"). Nil, or a result with nothing in it, takes it away.
    public subscript(size: String) -> BoltTestResult? {
        get { found.first { $0.size == size } }
        set {
            found.removeAll { $0.size == size }
            if let newValue, !newValue.isEmpty { found.append(newValue) }
        }
    }

    /// The sizes there is a result for, smallest first.
    public var sizes: [String] { BoltSize.all.map(\.name).filter { self[$0] != nil } }
}
