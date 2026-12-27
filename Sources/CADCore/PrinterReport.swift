// What a Bambu Lab printer says about itself on the home network: what it prints, how far it is, and the spools in its AMS. Only read:
// nothing here can start, stop or change a print.
// Fields as described by the OpenBambuAPI project (github.com/Doridian/OpenBambuAPI, mqtt.md).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The printer's state, put together from its reports: some models send only what changed since the last one.
public struct PrinterReport: Equatable, Sendable {
    public struct Tray: Equatable, Sendable {
        /// "PLA Basic", or just "PLA" for a spool without a chip.
        public var filament = ""
        /// "#RRGGBB".
        public var color = ""
        /// The number on the spool's chip; nil for a spool without one, whose fill the printer can't know.
        public var tag: String?
        /// Percent left, and the grams of a full one.
        public var remain: Double?, weight: Double?

        public var grams: Double? {
            guard tag != nil, let remain, let weight, (0...100).contains(remain), weight > 0 else { return nil }
            return weight * remain / 100
        }
    }

    public enum State: String, Sendable {
        case idle = "IDLE", preparing = "PREPARE", slicing = "SLICING", running = "RUNNING", paused = "PAUSE", finished = "FINISH", failed = "FAILED"
        public var printing: Bool { [.preparing, .slicing, .running, .paused].contains(self) }
    }

    public private(set) var state: State?
    public private(set) var job = ""
    public private(set) var started: Date?
    public private(set) var percent = 0
    public private(set) var minutesLeft: Int?
    /// By the printer's own number: 4 × the AMS + the slot.
    public private(set) var trays: [Int: Tray] = [:]
    /// The tray it prints from; nil for none, or one that is not in an AMS.
    public private(set) var trayNow: Int?

    public init() {}

    /// Takes in one report. False when it says nothing about printing.
    public mutating func take(_ data: Data) -> Bool {
        guard let all = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let p = all["print"] as? [String: Any] else { return false }
        if let s = p["gcode_state"] as? String { state = State(rawValue: s) }
        if let s = p["subtask_name"] as? String { job = s }
        if let t = Self.number(p["gcode_start_time"]) { started = t > 1_600_000_000 && t < 4_000_000_000 ? Date(timeIntervalSince1970: t) : nil }
        if let n = Self.number(p["mc_percent"]) { percent = Int(min(max(n, 0), 100)) }
        if let n = Self.number(p["mc_remaining_time"]) { minutesLeft = Int(min(max(n, 0), 100_000)) }
        if let ams = p["ams"] as? [String: Any] {
            if let n = Self.number(ams["tray_now"]) { trayNow = (0..<128).contains(n) ? Int(n) : nil }
            for unit in ams["ams"] as? [[String: Any]] ?? [] {
                guard let a = Self.number(unit["id"]), (0..<32).contains(a) else { continue }
                for t in unit["tray"] as? [[String: Any]] ?? [] {
                    guard let k = Self.number(t["id"]), (0..<4).contains(k) else { continue }
                    take(t, at: 4 * Int(a) + Int(k))
                }
            }
        }
        return true
    }

    private mutating func take(_ t: [String: Any], at k: Int) {
        // An empty slot has its number and at most a state.
        if Set(t.keys).isSubset(of: ["id", "state"]) { trays[k] = nil; return }
        var tray = trays[k] ?? Tray()
        let type = t["tray_type"] as? String ?? "", brand = t["tray_sub_brands"] as? String ?? ""
        if !brand.isEmpty { tray.filament = brand } else if !type.isEmpty { tray.filament = type }
        if let c = t["tray_color"] as? String, c.count >= 6 { tray.color = "#" + c.prefix(6).uppercased() }
        if let id = t["tray_uuid"] as? String { tray.tag = id.contains { $0 != "0" } ? id : nil }
        if let n = Self.number(t["remain"]) { tray.remain = n }
        if let n = Self.number(t["tray_weight"]) { tray.weight = n }
        trays[k] = tray
    }

    /// The printer sends numbers as numbers in some places and as text in others.
    private static func number(_ v: Any?) -> Double? {
        let n = (v as? NSNumber)?.doubleValue ?? (v as? String).flatMap(Double.init)
        return n.flatMap { $0.isFinite ? $0 : nil }
    }
}

/// A print that came to its end.
public struct FinishedPrint: Equatable, Sendable {
    /// Tells it from every other print, also after the app was closed in between.
    public var id: String
    public var name: String
    public var date: Date
    /// Nil when the app wasn't there from start to end.
    public var seconds: Double?
    /// How far it got when it was stopped or failed; nil when it ran to its end.
    public var stoppedAt: Int?
    /// The AMS spools it printed from.
    public var trays: [PrinterReport.Tray]
}

/// Follows a printer's reports and says when a print is over.
public struct PrinterWatch: Equatable, Sendable {
    public private(set) var report = PrinterReport()
    private struct Job: Equatable, Sendable { var began: Date?, trays: Set<Int> = [], percent = 0, gap = false }
    private var job: Job?

    public init() {}

    /// The connection was lost: what ends meanwhile ended at an unknown time.
    public mutating func lost() { job?.gap = true }

    public mutating func take(_ data: Data, now: Date = Date()) -> FinishedPrint? {
        let before = report.state
        guard report.take(data), let state = report.state else { return nil }
        if state.printing {
            if job == nil || before?.printing == false {
                // Seen starting, or found under way: then only the printer knows since when.
                job = Job(began: before == nil ? report.started : now)
            }
            job?.gap = false
            job?.percent = report.percent
            if state == .running, let k = report.trayNow { job?.trays.insert(k) }
            return nil
        }
        defer { job = nil }
        guard state == .finished || state == .failed, before != state, !report.job.isEmpty else { return nil }
        // Over before the app looked: only told when the printer knows when it began, or an old print would be noted as today's.
        guard let began = job?.began ?? report.started else { return nil }
        // A printer's clock can be ahead of this Mac's: then its start says nothing.
        let sane = began <= now
        return FinishedPrint(id: "\(report.job)|\(Int((report.started ?? began).timeIntervalSince1970))", name: report.job, date: sane ? began : now,
                             seconds: job.flatMap { $0.gap || $0.began == nil || !sane ? nil : now.timeIntervalSince(began) },
                             stoppedAt: state == .failed ? job?.percent ?? report.percent : nil,
                             trays: (job?.trays ?? []).sorted().compactMap { report.trays[$0] })
    }
}

extension PrintLog {
    /// Remembers what was handed to the slicer, so that the print can be told by its name when the printer is done.
    public mutating func sent(_ entry: PrintLogEntry) {
        sentPrints = Array(([entry] + (sentPrints ?? []).filter { $0.part != entry.part }).prefix(20))
    }

    /// Notes a print the printer finished. False when it is in the log already, or was and has been taken out.
    @discardableResult public mutating func note(_ p: FinishedPrint, printer: String) -> Bool {
        guard !(jobs ?? []).contains(p.id) else { return false }
        jobs = Array(([p.id] + (jobs ?? [])).prefix(100))
        let share = p.stoppedAt.map { Double($0) / 100 } ?? 1, said = p.stoppedAt.map { "Stopped at \($0) %" }
        // The user was quicker: that print gets its real time.
        if let mine = entries.first(where: { $0.outcome == .waiting && $0.job == nil && Self.isPrint(p.name, of: $0.part) && $0.date >= p.date && $0.date.timeIntervalSince(p.date) < 3 * 86400 }) {
            change(mine.id) { e in
                e.job = p.id
                if let s = p.seconds { e.seconds = s }
                if let said { e.outcome = .problem; e.grams *= share; if e.note.isEmpty { e.note = said } }
            }
            return true
        }
        let known = (sentPrints ?? []).first { Self.isPrint(p.name, of: $0.part) }, tray = p.trays.count == 1 ? p.trays[0] : nil
        var e = PrintLogEntry(date: p.date, part: known?.part ?? p.name, printer: printer, filament: tray?.filament ?? known?.filament ?? "",
                              grams: (known?.grams ?? 0) * share, seconds: p.seconds ?? (said == nil ? known?.seconds : nil), settings: known?.settings ?? "",
                              outcome: said == nil ? .waiting : .problem, note: said ?? "")
        e.job = p.id
        e.design = known?.design
        if let tag = tray?.tag, let spool = spools.first(where: { $0.tag == tag }) {
            e.spool = spool.id
            insert(e)  // the printer itself says what is left on it
        } else {
            let fitting = spools.filter { $0.tag == nil && $0.isFilament(e.filament) }
            if fitting.count == 1, p.trays.count < 2 { e.spool = fitting[0].id }
            add(e)
        }
        return true
    }

    /// Sets the spools with a chip to what the printer says is left on them; one it hasn't seen is added. `colorName`: a filament's own name
    /// for its colour. True when anything changed.
    @discardableResult public mutating func sync(_ trays: some Sequence<PrinterReport.Tray>, colorName: (_ filament: String, _ hex: String) -> String) -> Bool {
        let before = self
        for t in trays {
            guard let tag = t.tag, let grams = t.grams, let full = t.weight, !t.filament.isEmpty else { continue }
            if let s = spools.first(where: { $0.tag == tag }) {
                // The printer reads whole percents: within that the log's own count is the finer one.
                if abs(s.grams - grams) > 0.015 * full { change(spool: s.id) { $0.grams = grams } }
            } else {
                var s = Spool(filament: t.filament, name: colorName(t.filament, t.color), grams: grams)
                s.tag = tag
                // One the user added by hand is the same spool when nothing else could be.
                let same = spools.filter { $0.tag == nil && $0.filament.lowercased() == s.filament.lowercased() && $0.name.lowercased() == s.name.lowercased() }
                if same.count == 1 { change(spool: same[0].id) { $0.tag = tag; $0.grams = grams } } else { add(s) }
            }
        }
        return self != before
    }

    /// Whether the printer's name for a job is this part: Bambu Studio adds the plate to it when there are several.
    static func isPrint(_ job: String, of part: String) -> Bool {
        func plain(_ s: String) -> String { String(s.lowercased().replacingOccurrences(of: ".3mf", with: "").replacingOccurrences(of: ".gcode", with: "").filter { $0.isLetter || $0.isNumber }) }
        let j = plain(job), p = plain(part)
        guard !p.isEmpty, j.hasPrefix(p) else { return false }
        let rest = j.dropFirst(p.count)
        return rest.isEmpty || (rest.hasPrefix("plate") && rest.dropFirst(5).allSatisfy(\.isNumber))
    }
}
