// What Print says about a part saved in a file, read without the window: PRINT_PROBE=/path/part.dimensions swift test --filter PrintProbe
// PRINT_SET="ArmReach=160 mm;…" changes parameters first, PRINT_ONLY="a,b" hides the other bodies, PRINT_SUPPORTS=1 turns supports on,
// PRINT_OUT=/path/file.3mf keeps the file Bambu Studio was given, PRINT_QUICK=1 leaves the slicing out.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import CADKernel
@testable import Dimensions

@MainActor @Suite struct PrintProbe {
    nonisolated static let environment = ProcessInfo.processInfo.environment

    @Test(.enabled(if: environment["PRINT_PROBE"] != nil)) func run() async throws {
        let env = Self.environment
        var doc = try CADDocument.decode(Data(contentsOf: URL(fileURLWithPath: env["PRINT_PROBE"]!)))
        for change in (env["PRINT_SET"] ?? "").split(separator: ";") {
            let sides = change.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            let at = try #require(doc.parameters.firstIndex { $0.name == sides[0] })
            doc.parameters[at].expression = sides[1]
        }
        if env["PRINT_SUPPORTS"] != nil { doc.printChoices.supports = env["PRINT_SUPPORTS"] == "1" }
        let model = DocumentModel(document: doc)
        try await Task.sleep(for: .milliseconds(20))
        for _ in 0..<60_000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(10)) }
        if let only = env["PRINT_ONLY"]?.split(separator: ",").map(String.init) {
            model.setHidden(model.bodies.map(\.id).filter { !only.contains($0) }, true)
        }
        model.setWorkspace(.print)
        print("PRINT design says \(PrintToolbar.statusText(model))")
        let scene = try #require(model.printScene)
        for (id, laid) in zip(scene.ids, scene.flat) {
            print("PRINT \(model.bodyName(id)) [\(id)] volume \(String(format: "%.1f", laid.body.volume)) stands \(laid.size), was down \(scene.way(of: id).map { "\($0)" } ?? "-")")
        }
        print("PRINT \(scene.plates.count) plates here")
        for f in model.printFindings(bolts: await model.boltFits()) { print("PRINT finding \(f.severity) \(f.code): \(f.message)") }
        guard env["PRINT_QUICK"] == nil else { return }
        model.printEstimator.pause = .zero
        let keep = env["PRINT_OUT"]
        actor Count { var n = 0; func next() -> Int { n += 1; return n } }
        let plates = Count()
        model.printEstimator.slicer = { file, presets, placed in
            if let keep {  // the plates after the first beside it: "part.3mf", "part-2.3mf"
                let n = await plates.next(), to = URL(fileURLWithPath: n == 1 ? keep : keep.replacing(".3mf", with: "-\(n).3mf"))
                try? FileManager.default.removeItem(at: to)
                try FileManager.default.copyItem(at: file, to: to)
            }
            return try await PrintEstimator.bambuStudio(file, presets, placed)
        }
        await model.estimatePrint()
        guard let e = model.currentEstimate else { print("PRINT no estimate: \(model.estimateStatus)"); return }
        print(String(format: "PRINT sliced: %.2f g, %@ (%.0f s, of that %.0f s getting ready), supports %.2f g, %d plates, thrown away %.2f g", e.grams, PrintEstimate.timeText(e.seconds),
                     e.seconds, e.preparing, e.supportGrams, e.plates, e.purgedGrams))
        for (n, p) in e.each.enumerated() { print(String(format: "PRINT plate %d: %.2f g, %.0f s", n + 1, p.grams, p.seconds)) }
        for w in model.slicerWarnings { print("PRINT Bambu Studio: \(w)") }
        model.setWorkspace(.design)
        print("PRINT design says now \(PrintToolbar.statusText(model))")
    }
}
