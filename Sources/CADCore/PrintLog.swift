// What was printed, with what and how it went, and the spools it came off. Both are the user's, not a part's: every part shares them.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A spool of filament and what is left on it.
public struct Spool: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    /// The filament line ("PETG Basic").
    public var filament: String
    /// "Black", or whatever tells it apart; may be empty.
    public var name: String
    public var grams: Double
    /// The number on its chip, when the printer has read it: then the printer says how much is left.
    public var tag: String?

    public init(id: String = UUID().uuidString, filament: String, name: String = "", grams: Double = 1000) {
        self.id = id; self.filament = filament; self.name = name; self.grams = grams
    }

    public var title: String { name.isEmpty ? filament : "\(filament), \(name)" }

    /// Whether it is this filament: "PLA" is any PLA, "PLA Matte" only that one.
    public func isFilament(_ line: String) -> Bool {
        let a = filament.lowercased(), b = line.lowercased()
        return a == b || a.hasPrefix(b + " ") || b.hasPrefix(a + " ")
    }
}

public struct PrintLogEntry: Codable, Hashable, Identifiable, Sendable {
    public enum Outcome: String, Codable, Sendable, CaseIterable {
        case waiting, good, problem
    }

    public var id: String
    public var date: Date
    public var part: String
    public var printer: String
    public var filament: String
    public var grams: Double
    /// Nil: not known.
    public var seconds: Double?
    /// "15 % infill and 2 walls".
    public var settings: String
    public var outcome: Outcome
    public var note: String
    /// The spool it came off, when one was chosen.
    public var spool: String?
    /// The printer's own print it is, when the printer told of it (FinishedPrint.id).
    public var job: String?
    /// What went wrong, when that was said.
    public var fault: Fault?
    /// The part as it was printed; nil in a log from before this was kept.
    public var design: PrintedDesign?

    /// The ways a print goes wrong that something can be done about.
    public enum Fault: String, Codable, Sendable, CaseIterable {
        case lifted, tight, loose, broke, sagged

        public var title: String {
            switch self {
            case .lifted: "It warped or came off the bed"
            case .tight: "Something was too tight"
            case .loose: "Something was too loose"
            case .broke: "It broke"
            case .sagged: "It sagged or was rough underneath"
            }
        }
    }

    public init(id: String = UUID().uuidString, date: Date = Date(), part: String, printer: String, filament: String, grams: Double,
                seconds: Double? = nil, settings: String, outcome: Outcome = .waiting, note: String = "", spool: String? = nil) {
        self.id = id; self.date = date; self.part = part; self.printer = printer; self.filament = filament; self.grams = grams
        self.seconds = seconds; self.settings = settings; self.outcome = outcome; self.note = note; self.spool = spool
    }
}

/// The spools and the log together, as one text in the app's settings.
public struct PrintLog: Codable, Hashable, Sendable {
    public private(set) var spools: [Spool] = []
    /// Newest first.
    public private(set) var entries: [PrintLogEntry] = []
    /// What was last handed to the slicer, and the printer's prints that were noted. Nil in a log from before there was a printer.
    var sentPrints: [PrintLogEntry]?
    var jobs: [String]?

    /// Older prints than these are dropped.
    public static let most = 500

    public init() {}

    public init?(text: String) {
        guard let log = try? JSONDecoder().decode(PrintLog.self, from: Data(text.utf8)) else { return nil }
        self = log
    }

    public var text: String { (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}" }

    // MARK: prints

    /// Notes a print, and takes what it used off its spool.
    public mutating func add(_ entry: PrintLogEntry) {
        insert(entry)
        take(entry.grams, from: entry.spool)
    }

    /// Notes a print without touching its spool.
    mutating func insert(_ entry: PrintLogEntry) {
        entries.insert(entry, at: 0)
        if entries.count > Self.most { entries.removeLast(entries.count - Self.most) }
    }

    /// Takes a print out of the log again, as if it had not been printed.
    public mutating func remove(_ id: String) {
        guard let k = entries.firstIndex(where: { $0.id == id }) else { return }
        take(-entries[k].grams, from: entries[k].spool)
        entries.remove(at: k)
    }

    public mutating func change(_ id: String, _ change: (inout PrintLogEntry) -> Void) {
        guard let k = entries.firstIndex(where: { $0.id == id }) else { return }
        let before = entries[k]
        change(&entries[k])
        take(-before.grams, from: before.spool)
        take(entries[k].grams, from: entries[k].spool)
    }

    // MARK: spools

    public mutating func add(_ spool: Spool) { spools.append(spool) }

    /// The prints that came off it stay in the log.
    public mutating func removeSpool(_ id: String) { spools.removeAll { $0.id == id } }

    public mutating func change(spool id: String, _ change: (inout Spool) -> Void) {
        guard let k = spools.firstIndex(where: { $0.id == id }) else { return }
        change(&spools[k])
        spools[k].grams = max(0, spools[k].grams)
    }

    private mutating func take(_ grams: Double, from id: String?) {
        guard let k = spools.firstIndex(where: { $0.id == id }) else { return }
        spools[k].grams = max(0, spools[k].grams - grams)
    }

    /// The spools of a filament, the one to use first: the emptiest that still has enough, or else the fullest.
    public func spools(of filament: String, for grams: Double) -> [Spool] {
        spools.filter { $0.isFilament(filament) }.sorted { a, b in
            let ea = a.grams >= grams, eb = b.grams >= grams
            return ea != eb ? ea : ea ? a.grams < b.grams : a.grams > b.grams
        }
    }
}

/// What to know before printing a part in a filament, in plain words, and what to set for it.
public struct FilamentAdvice: Equatable, Sendable {
    /// Something the app can set for the part.
    public enum Remedy: Equatable, Sendable {
        case walls(Int), brim

        public var title: String {
            switch self {
            case .walls(let n): "Use \(n) Walls"
            case .brim: "Add a Brim"
            }
        }
    }

    public var text: String
    public var remedy: Remedy?

    init(_ text: String, _ remedy: Remedy? = nil) { self.text = text; self.remedy = remedy }

    /// `line`: "PETG HF"; nil is PLA. `ownFit`: the gap for sliding parts was tried in this filament. The temperatures are about where Bambu
    /// Lab's data sheets have a loaded bar start to give.
    public static func about(_ line: String?, ownFit: Bool) -> [FilamentAdvice] {
        let word = (line ?? "PLA").uppercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).first.map(String.init) ?? "PLA"
        func fit(_ text: String) -> [FilamentAdvice] { ownFit ? [] : [.init(text)] }
        if word.hasPrefix("PLA") {
            return [.init("Softens from about 55 °C: a car in the sun is too hot for it."),
                    .init("Sags slowly under a weight that stays on, so make shelves and hooks thicker, or use PETG.")]
        }
        if word.hasPrefix("PET") {
            return [.init("Holds its shape to about 70 °C, and doesn't mind rain. Use ASA for years in the sun.")]
                + fit("Comes out a little wider than PLA, so parts that slide need more room. Print a Test Piece in it first.")
        }
        if word.hasPrefix("TPU") {
            return [.init("Bends like rubber. The walls make it firm or soft far more than the infill does: 3 or more for something that keeps its shape.", .walls(3)),
                    .init("Supports hardly come off it, so choose a side down that needs none.")]
                + fit("Grips instead of sliding. Give moving parts at least 0.4 mm of room on each side.")
        }
        if word.hasPrefix("ABS") || word.hasPrefix("ASA") {
            return [.init("Holds its shape to about \(word.hasPrefix("ASA") ? 100 : 85) °C" + (word.hasPrefix("ASA") ? ", and stands years in the sun." : ". Sunlight makes it brittle: ASA is the one for outdoors.")),
                    .init("Shrinks as it cools and pulls its corners up. It needs a closed printer, and a brim helps.", .brim),
                    .init("Smells and gives off fumes while it prints: air the room.")]
        }
        if word.hasPrefix("PC") {
            return [.init("Holds its shape to about 110 °C, and is hard to break."),
                    .init("Needs a closed printer and dry filament, and pulls its corners up: a brim helps.", .brim)]
        }
        if word.hasPrefix("PA") {
            return [.init("Tough and slippery, good for gears and hinges. It takes up water from the air: dry it before every print."),
                    .init("Pulls its corners up: a brim helps.", .brim)]
        }
        return []
    }
}
