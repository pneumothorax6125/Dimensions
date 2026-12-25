// Print ▸ Bolt Fit: print a small board for a size of bolt, try the bolt and nut in it, and click what fits. Holes, inserts and nut pockets
// for that size are made that wide from then on (BoltTestResults, in the settings). Mac only, like Print's other panels.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import CADCore
import CADKernel
import SwiftUI

struct BoltFitPanel: View {
    let close: () -> Void
    @AppStorage(Preferences.boltTests) private var tests = BoltTestResults()
    @AppStorage(Preferences.fitClearance) private var fit = 0.2
    @AppStorage("boltFitSize") private var name = "M3"
    @Environment(\.newDocument) private var newDocument

    /// One question about the board.
    struct Row: Identifiable {
        var title: String
        var steps: [Double]
        var standard: Double
        var path: WritableKeyPath<BoltTestResult, Double?>
        var id: String { title }

        /// Which size is used for it now.
        func inUse(_ result: BoltTestResult?) -> String {
            let usual = BoltSize.expression(standard)
            return (result?[keyPath: path]).map { "\(BoltSize.expression($0)), from your test (standard: \(usual))" } ?? "\(usual), the standard size"
        }
    }

    static func rows(_ size: BoltSize, fit: Double) -> [Row] {
        [Row(title: "Back row: the bolt screws in and holds", steps: size.bitesSteps, standard: size.pilot, path: \.bites),
         Row(title: "Middle row: the first hole it slides through", steps: size.slidesSteps, standard: size.clearance, path: \.slides),
         Row(title: "Front row: the nut presses in and stays", steps: size.pocketSteps, standard: size.nutWidth + 0.1, path: \.pressPocket),
         Row(title: "Front row: the nut drops in and out", steps: size.pocketSteps, standard: size.nutWidth + 2 * fit, path: \.slipPocket)]
    }

    var body: some View {
        let size = BoltSize.named(name) ?? BoltSize.all[0]
        VStack(alignment: .leading, spacing: DS.Spacing.space5) {
            Text("Bolt Fit").font(.headline)
            Text("How wide holes and nut pockets have to be on your printer. Find it once for each size of bolt you use.")
                .foregroundStyle(.secondary)
            Picker("Bolt", selection: $name) {
                ForEach(BoltSize.all) { Text(tests[$0.name] == nil ? $0.name : "\($0.name), tested").tag($0.name) }
            }
            Text("1. Print the test: a small board, with the writing up.")
            Button("Open \(size.name) Fit Test") {
                close()
                PartWindows.open { newDocument { CADFile(document: .boltFitTest(size)) } }
            }
            Text("2. Try your bolt and nut, and click the sizes that fit.")
            ForEach(Self.rows(size, fit: fit)) { row in
                VStack(alignment: .leading, spacing: DS.Spacing.space2) {
                    Text(row.title)
                    Picker(row.title, selection: choice(row.path)) {
                        ForEach(row.steps, id: \.self) { Text(BoltSize.stepLabel($0)).tag(Double?.some($0)) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Text("In use: \(row.inUse(tests[size.name]))").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let insert = tests[size.name]?.tuning?.insert {
                Text("Holes for heat-set inserts follow the back row: \(BoltSize.expression(insert)).").font(.caption).foregroundStyle(.secondary)
            }
            Button("Use Standard Sizes for \(size.name)") { tests[size.name] = nil }
                .disabled(tests[size.name] == nil)
            Text("Holes and bolts of this size made from now on use it. What is already in the part stays as it is.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func choice(_ path: WritableKeyPath<BoltTestResult, Double?>) -> Binding<Double?> {
        Binding(get: { tests[name]?[keyPath: path] }, set: { step in
            var result = tests[name] ?? BoltTestResult(size: name)
            result[keyPath: path] = step
            tests[name] = result
        })
    }
}
#endif
