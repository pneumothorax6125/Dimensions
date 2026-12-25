// Print ▸ Test Piece: a spot of the part that has to fit, what was said about it once printed, and the clearance each filament turned
// out to need. The spots are kept with the part, the clearances in the settings. A clearance is only used for what is made afterwards:
// its number is written into the step as it is added, and a rebuild never looks it up.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// How a printed test piece fitted.
public enum FitAnswer: String, Codable, Hashable, Sendable, CaseIterable {
    case tooTight, good, loose

    public var title: String {
        switch self {
        case .tooTight: "Too Tight"
        case .good: "Good"
        case .loose: "Loose"
        }
    }

    /// In a sentence: "0.2 mm was too tight".
    public var words: String { title.lowercased() }
}

/// One test piece that was tried.
public struct FitTry: Codable, Hashable, Sendable {
    /// The gap on each side it was printed with, mm; nil where the design doesn't show what goes in.
    public var gap: Double?
    public var filament: String
    public var answer: FitAnswer

    public init(gap: Double?, filament: String, answer: FitAnswer) {
        self.gap = gap; self.filament = filament; self.answer = answer
    }

    /// What one answer changes, on each side, mm.
    public static let step = 0.05

    /// The gap to try after the last of these; nil after a good one, or when its gap isn't known. One step on, unless an earlier piece
    /// in the same filament says that is too far: then halfway to that one, so that two answers never send it back and forth.
    public static func next(after tries: [FitTry]) -> Double? {
        guard let last = tries.last, let gap = last.gap, last.answer != .good else { return nil }
        let wider = last.answer == .tooTight
        var to = wider ? gap + step : gap > 1e-6 ? max(gap - step, 0) : gap - step
        for t in tries.dropLast() where t.filament == last.filament && t.answer == (wider ? .loose : .tooTight) {
            guard let known = t.gap, wider ? known > gap + 1e-6 : known < gap - 1e-6 else { continue }
            if wider ? known <= to + 1e-6 : known >= to - 1e-6 { to = (gap + known) / 2 }
        }
        return (to * 1000).rounded() / 1000
    }
}

/// A spot of the part that has to fit, as it was clicked.
public struct FitSpot: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    /// The face that was clicked.
    public var face: FaceRef
    /// Where on it, as a share of the face's box each way, so that the spot stays where it is when the part is given another size.
    public var at: SIMD3<Double>
    /// The test piece opened last, until something is said about it: the gap it has on each side, and its filament.
    public var piece: Piece?
    public var tries: [FitTry] = []

    public struct Piece: Codable, Hashable, Sendable {
        public var gap: Double?
        public var filament: String

        public init(gap: Double?, filament: String) { self.gap = gap; self.filament = filament }
    }

    public init(id: String = UUID().uuidString, face: FaceRef, at: SIMD3<Double> = SIMD3(repeating: 0.5)) {
        self.id = id; self.face = face; self.at = at
    }

    /// Says how the piece fitted. Said again about the same piece, it takes the place of the first answer.
    public mutating func say(_ answer: FitAnswer) {
        guard let piece else { return }
        if let last = tries.last, last.gap == piece.gap, last.filament == piece.filament { tries.removeLast() }
        tries.append(FitTry(gap: piece.gap, filament: piece.filament, answer: answer))
    }

    /// What was said about the piece opened last.
    public var answer: FitAnswer? {
        guard let piece, let last = tries.last, last.gap == piece.gap, last.filament == piece.filament else { return nil }
        return last.answer
    }
}

/// The clearance one filament turned out to need.
public struct FilamentFit: Codable, Hashable, Sendable {
    /// The filament line, as a body is given it ("PETG HF").
    public var filament: String
    /// The gap on each side, mm.
    public var clearance: Double
    /// The gap that was tried, and what was said about it.
    public var tried: Double
    public var answer: FitAnswer

    public init(filament: String, clearance: Double, tried: Double, answer: FitAnswer) {
        self.filament = filament; self.clearance = clearance; self.tried = tried; self.answer = answer
    }
}

/// The clearance found for each filament, as the settings keep them (JSON).
public struct FilamentFits: Hashable, Sendable, RawRepresentable {
    public private(set) var found: [FilamentFit] = []

    /// The gaps that can let two parts slide together. A tighter one is a press fit, drawn that way on purpose, and a wider one is no
    /// fit at all: neither says anything about the filament.
    public static let range = 0.05...0.6

    public init() {}

    public init?(rawValue: String) {
        guard let all = try? JSONDecoder().decode([FilamentFit].self, from: Data(rawValue.utf8)) else { return nil }
        for f in all where Self.range.contains(f.clearance) && !f.filament.isEmpty && self[f.filament] == nil { found.append(f) }
    }

    public var rawValue: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(found)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    public var isEmpty: Bool { found.isEmpty }

    public subscript(filament: String) -> FilamentFit? { found.first { $0.filament == filament } }

    public mutating func forget(_ filament: String) { found.removeAll { $0.filament == filament } }

    /// Takes in what was said about a printed piece; `next`: the gap that comes after it, where it was not good. A gap already found good
    /// stays when the new answer agrees with it: that something tighter was too tight is no news.
    public mutating func learn(_ t: FitTry, next: Double?) {
        guard let gap = t.gap else { return }
        let clearance = t.answer == .good ? gap : next ?? gap
        guard Self.range.contains(gap), Self.range.contains(clearance) else { return }
        if t.answer != .good, let known = self[t.filament], known.answer == .good,
           t.answer == .tooTight ? known.clearance > gap + 1e-6 : known.clearance < gap - 1e-6 { return }
        forget(t.filament)
        found.append(FilamentFit(filament: t.filament, clearance: (clearance * 1000).rounded() / 1000, tried: gap, answer: t.answer))
    }
}
