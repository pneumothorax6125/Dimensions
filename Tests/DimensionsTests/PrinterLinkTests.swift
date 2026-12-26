// The printer's reports, what the log makes of them, and the connection against a stand-in printer. No real printer was at hand.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
@testable import CADCore
import Foundation
import Network
import Testing
@testable import Dimensions

@MainActor @Suite struct PrinterLinkTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func report(_ state: String? = nil, job: String? = nil, percent: Int? = nil, started: Int? = nil, tray: String? = nil, remain: Int? = nil) -> Data {
        var p: [String: Any] = ["command": "push_status"]
        p["gcode_state"] = state; p["subtask_name"] = job; p["mc_percent"] = percent
        p["gcode_start_time"] = started.map(String.init)
        var ams: [String: Any] = [:]
        ams["tray_now"] = tray
        if let remain {
            ams["ams"] = [["id": "0", "tray": [
                ["id": "0", "tray_type": "PLA", "tray_sub_brands": "PLA Basic", "tray_color": "000000FF", "tray_uuid": "AB12", "remain": remain, "tray_weight": "1000"],
                ["id": "1", "tray_type": "PETG", "tray_sub_brands": "", "tray_color": "FFFFFFFF", "tray_uuid": "0000", "remain": 0, "tray_weight": "0"],
                ["id": "2"]]]]
        }
        if !ams.isEmpty { p["ams"] = ams }
        return try! JSONSerialization.data(withJSONObject: ["print": p])
    }

    @Test func aPrintIsFollowedToItsEnd() throws {
        var w = PrinterWatch()
        let idle = w.take(report("IDLE", job: "", tray: "255", remain: 80), now: t0)
        #expect(w.report.trays.count == 2 && w.report.trays[0]?.grams == 800 && w.report.trays[1]?.grams == nil, "\(w.report.trays)")
        let under = [w.take(report("PREPARE", job: "Hook", percent: 0), now: t0), w.take(report("RUNNING", tray: "0"), now: t0 + 300),
                     w.take(report(percent: 60), now: t0 + 2000)]  // the last says only what changed
        #expect(idle == nil && under == [nil, nil, nil])
        let end = w.take(report("FINISH", percent: 100, tray: "255"), now: t0 + 3600), done = try #require(end)
        #expect(done.name == "Hook" && done.seconds == 3600 && done.stoppedAt == nil && done.trays.map(\.filament) == ["PLA Basic"], "\(done)")
        let again = w.take(report("FINISH"), now: t0 + 3700)
        #expect(again == nil, "told once")

        // Stopped half way, with the connection lost in between.
        _ = w.take(report("RUNNING", job: "Lid", percent: 40), now: t0 + 5000)
        w.lost()
        let stop = w.take(report("FAILED", percent: 0), now: t0 + 9000), failed = try #require(stop)
        #expect(failed.stoppedAt == 40 && failed.seconds == nil, "\(failed)")

        // Over before the app was opened.
        var late = PrinterWatch()
        let unknown = late.take(report("FINISH", job: "Old", started: 0), now: t0)
        #expect(unknown == nil, "nobody knows when")
        late = PrinterWatch()
        let told = late.take(report("FINISH", job: "Old", started: 1_799_990_000), now: t0), old = try #require(told)
        #expect(old.date == Date(timeIntervalSince1970: 1_799_990_000) && old.seconds == nil)
        #expect(!w.report.trays.isEmpty && !late.report.state!.printing)
        // The printer's clock is ahead.
        var ahead = PrinterWatch()
        _ = ahead.take(report("RUNNING", job: "Hook", started: 1_800_090_000), now: t0)
        let wrong = ahead.take(report("FINISH"), now: t0 + 60), odd = try #require(wrong)
        #expect(odd.seconds == nil && odd.date == t0 + 60, "\(odd)")
        for bad in ["", "nonsense", "[]", #"{"print":{"ams":{"ams":[{"id":"x"},{"id":"1e300","tray":[{"id":"-5"}]}]},"mc_percent":1e99}}"#] { _ = late.take(Data(bad.utf8), now: t0) }
    }

    private func finished(_ name: String, id: String = "1", stoppedAt: Int? = nil, trays: [PrinterReport.Tray] = []) -> FinishedPrint {
        FinishedPrint(id: id, name: name, date: t0, seconds: 3600, stoppedAt: stoppedAt, trays: trays)
    }

    @Test func theLogFillsItself() throws {
        var log = PrintLog(), black = PrinterReport.Tray()
        black.filament = "PLA Basic"; black.color = "#000000"; black.tag = "AB12"; black.remain = 80; black.weight = 1000
        let new = log.sync([black]) { _, _ in "Black" }, same = log.sync([black]) { _, _ in "Black" }
        #expect(new && !same && log.spools.map(\.title) == ["PLA Basic, Black"] && log.spools[0].grams == 800)

        log.sent(PrintLogEntry(part: "Wall Hook", printer: "A1", filament: "PLA Basic", grams: 40, seconds: 3000, settings: "2 walls"))
        let noted = (0..<2).map { _ in log.note(finished("Wall_Hook_plate_1", trays: [black]), printer: "A1 mini") }
        #expect(noted == [true, false] && log.entries.count == 1, "once")
        let e = log.entries[0]
        #expect(e.part == "Wall Hook" && e.grams == 40 && e.seconds == 3600 && e.settings == "2 walls" && e.outcome == .waiting && e.spool == log.spools[0].id, "\(e)")
        #expect(log.spools[0].grams == 800, "the printer says what is left")
        log.remove(e.id)
        log.note(finished("Wall_Hook_plate_1"), printer: "A1 mini")
        #expect(log.entries.isEmpty, "taken out stays out")

        // Failed at a quarter; something this app never sent; one the user noted first.
        log.note(finished("Wall Hook", id: "2", stoppedAt: 25), printer: "A1 mini")
        #expect(log.entries[0].grams == 10 && log.entries[0].outcome == .problem && log.entries[0].note == "Stopped at 25 %")
        log.note(finished("Benchy", id: "3"), printer: "A1 mini")
        #expect(log.entries[0].part == "Benchy" && log.entries[0].grams == 0 && PrintLogPanel.words(log.entries[0]) == "1 h, on A1 mini", "\(PrintLogPanel.words(log.entries[0]))")
        log.add(PrintLogEntry(id: "mine", date: t0 + 3000, part: "Lid", printer: "A1", filament: "PLA", grams: 5, settings: ""))
        let count = log.entries.count
        log.note(finished("Lid", id: "4"), printer: "A1 mini")
        #expect(log.entries.count == count && log.entries.first { $0.id == "mine" }?.seconds == 3600)
        #expect(PrintLog(text: log.text) == log)
        // A log from before there was a printer still opens.
        #expect(PrintLog(text: #"{"spools":[{"id":"s","filament":"PLA","name":"","grams":5}],"entries":[]}"#)?.spools.count == 1)
    }

    @Test func messagesAreCutRight() throws {
        let long = Data(repeating: 65, count: 300), all = Data([0x20, 2, 0, 0]) + MQTT.publish("a/b", long) + Data([0xD0, 0])
        var whole = MQTT.Reader(), bits = MQTT.Reader()
        let want: [MQTT.Message] = [.signedIn(0), .published(topic: "a/b", long), .other]
        let atOnce = try whole.take(all), byByte = try all.flatMap { try bits.take(Data([$0])) }
        #expect(atOnce == want && byByte == want)
        #expect(throws: MQTT.Broken.self) { var r = MQTT.Reader(); _ = try r.take(Data([0x30, 0xFF, 0xFF, 0xFF, 0xFF, 1])) }
        #expect(throws: MQTT.Broken.self) { var r = MQTT.Reader(); _ = try r.take(Data([0x30, 3, 0, 9, 1])) }
        #expect([UInt8](MQTT.connect(client: "c", user: "u", password: "p", keepAlive: 60)) == [0x10, 19, 0, 4, 77, 81, 84, 84, 4, 0xC2, 0, 60, 0, 1, 99, 0, 1, 117, 0, 1, 112])
    }

    /// Signing in, asking for the report and noting the print, over a real connection to a stand-in on this Mac.
    @Test(arguments: [true, false]) func itListensToAPrinter(rightCode: Bool) async throws {
        try await withOwnPrinterSettings { _ in
            let listener = try NWListener(using: .tcp, on: .any)
            let first = report("RUNNING", job: "Hook", percent: 50, started: 1_800_000_000, tray: "0", remain: 70), last = report("FINISH", percent: 100)
            let heard = Heard()
            listener.newConnectionHandler = { c in
                c.start(queue: .main)
                c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
                    heard.add(data)
                    c.send(content: Data([0x20, 2, 0, rightCode ? 0 : 5]), completion: .idempotent)
                    guard rightCode else { return }
                    c.receive(minimumIncompleteLength: 60, maximumLength: 4096) { data, _, _, _ in
                        heard.add(data)
                        c.send(content: MQTT.publish("device/S1/report", first) + MQTT.publish("device/S1/report", last), completion: .idempotent)
                    }
                }
            }
            listener.start(queue: .main)
            defer { listener.cancel() }
            for _ in 0..<400 where listener.port == nil || listener.port == .any { try await Task.sleep(for: .milliseconds(5)) }
            let link = PrinterLink(standIn: (try #require(listener.port), "S1"))
            var log = PrintLog()
            link.readLog = { log }
            link.writeLog = { log = $0 }
            link.open("127.0.0.1", code: "12345678")
            for _ in 0..<600 {
                if case .failed = link.status { break }
                if link.watch.report.state == .finished { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            if rightCode {
                #expect(link.status == .on && link.words == "Connected. Nothing is printing.", "\(link.status)")
                #expect(log.entries.map(\.part) == ["Hook"] && log.spools.first?.grams == 700, "\(log)")
                #expect(heard.text.contains("device/S1/report") && heard.text.contains("pushall"))
            } else {
                #expect(link.words.contains("refused the access code"), "\(link.status)")
            }
            link.close()
        }
    }

    @Test func whatIsSentIsKnownByItsName() async throws {
        for copies in [1, 3] {
            var d = CADDocument(features: [
                Feature(id: "a", name: "Block", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "40 mm", length: "40 mm", height: "20 mm")))])
            d.printPlan.setCount(copies, of: "a")
            let model = DocumentModel(document: d)
            try await Task.sleep(for: .milliseconds(5))
            for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
            let e = try #require(model.sentEntry(name: "Hook"))
            #expect(e.part == "Hook" && (e.grams > 0) == (copies == 1), "copies may take several plates, each a print of its own")
        }
    }
}

private final class Heard: @unchecked Sendable {
    private(set) var text = ""
    func add(_ data: Data?) { text += String(decoding: data ?? Data(), as: UTF8.self) }
}
