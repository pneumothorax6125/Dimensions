// What the Bolt Fit Test found, as it is kept and as the ready-made holes use it.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import CADCore

@Suite struct BoltTestResultTests {
    private var m3: BoltTestResult { BoltTestResult(size: "M3", bites: 2.7, slides: 3.6, pressPocket: 5.7) }

    @Test func resultsAreKeptAndTakenAwayAgain() throws {
        var all = BoltTestResults()
        #expect(all.isEmpty && all["M3"] == nil)
        all["M5"] = BoltTestResult(size: "M5", slides: 5.6)
        all["M3"] = m3
        let back = try #require(BoltTestResults(rawValue: all.rawValue))
        #expect(back == all && back["M3"] == m3 && back.sizes == ["M3", "M5"])
        all["M3"] = BoltTestResult(size: "M3")
        #expect(all.sizes == ["M5"], "nothing clicked is no result")
        all["M5"] = nil
        #expect(all.isEmpty)
    }

    /// A later version may say more about a result, and settings can be damaged.
    @Test func whatIsNotUnderstoodIsLeftOut() throws {
        let more = try #require(BoltTestResults(rawValue: #"[{"size":"M3","slides":3.6,"filament":"PETG"},{"size":"M9","slides":9},{"size":"M4","slides":45},{"size":"M5"}]"#))
        #expect(more.sizes == ["M3"] && more["M3"]?.slides == 3.6)
        #expect(BoltTestResults(rawValue: "") == nil && BoltTestResults(rawValue: "{}") == nil)
    }

    @Test func theReadyMadeHolesUseWhatWasFound() throws {
        var all = BoltTestResults()
        #expect(HolePreset.all(fit: 0.2, bolts: all) == HolePreset.all(fit: 0.2))
        all["M3"] = m3
        func preset(_ id: String) throws -> HolePreset { try #require(HolePreset.preset(id, bolts: all)) }
        #expect(try preset("m3-clearance").diameter == "3.6 mm")
        #expect(try preset("m3-socket-head").diameter == "3.6 mm" && preset("m3-flat-head").diameter == "3.6 mm")
        #expect(try preset("m3-into-plastic").diameter == "2.7 mm")
        #expect(try preset("m3-insert").diameter == "4.1 mm", "as much off as the hole the bolt bites in")
        #expect(try preset("m3-clearance").menuTitle == "M3 clearance hole (3.6 mm, from your test)")
        // Other sizes, the magnets and the depths stay.
        let changed = zip(HolePreset.all, HolePreset.all(fit: 0.2, bolts: all)).filter { $0 != $1 }.map(\.1)
        #expect(changed.map(\.id) == ["m3-clearance", "m3-socket-head", "m3-flat-head", "m3-into-plastic", "m3-insert"])
        #expect(changed.allSatisfy(\.tested) && HolePreset.all.allSatisfy { !$0.tested && $0.menuTitle == $0.title })
    }

    /// Ø3.6 is an M2.5 insert's, and nearer to the hole an M4 cuts into than to the standard M3's.
    @Test func aTestedHoleStillGetsItsOwnBolt() throws {
        #expect(BoltSize.best(forHole: 3.6)?.name == "M2.5")
        for s in BoltSize.all {
            for step in s.slidesSteps + s.bitesSteps { #expect(BoltSize.best(forHole: step, screw: s.name)?.name == s.name, "\(s.name) \(step)") }
        }
        #expect(BoltSize.best(forHole: 5.5, screw: "M3")?.name == "M5", "a hole made wider since is what it is now")
    }

    @Test func anotherSizeOfBoltForgetsTheOldOnesHoles() throws {
        var bolt = BoltFeature(face: FaceRef(body: "b", face: "b.top"), tuned: m3.tuning)
        #expect(bolt.boltSize?.clearance == 3.6 && bolt.boltSize?.insert?.diameter == 4.1)
        bolt.setSize(try #require(BoltSize.named("M4")))
        #expect(bolt.tuned == nil && bolt.boltSize == BoltSize.named("M4"))
    }
}
