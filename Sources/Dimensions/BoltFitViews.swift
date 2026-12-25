// What the bolt check (BoltCheck) finds, in the bolt's own Inspector. The print check lists the same.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import SwiftUI

extension DocumentModel {
    /// How every bolt fits, once the part has rebuilt. Measured off the main thread: it cuts the bodies many times.
    func boltFits() async -> [BoltFit] {
        await rebuilt()
        guard hasBolts, let result else { return [] }
        return await Task.detached(priority: .userInitiated) { BoltCheck.run(result) }.value
    }
}

extension BoltFit {
    /// How the head sits, in words.
    var headWords: String? {
        guard let stands else { return nil }
        let mm = BoltSize.expression((abs(stands) * 10).rounded() / 10)
        if abs(stands) < 0.05 { return "The head is level with the surface." }
        return stands > 0 ? "The head stands \(mm) above the surface." : "The head is \(mm) below the surface."
    }

    /// What to say in the Inspector of a bolt that has `note` at the top already: not the same again.
    func issues(besides note: String?) -> [Issue] {
        note == nil ? issues : issues.filter { $0.code != .short && $0.code != .bottoms }
    }

    /// Everything about the bolt of this step and its copies, each thing once.
    static func summary(_ fits: [BoltFit], step: FeatureID, note: String?) -> (issues: [Issue], head: String?)? {
        let mine = fits.filter { $0.step == step }
        guard !mine.isEmpty else { return nil }
        var said: Set<String> = []
        let issues = mine.flatMap { $0.issues(besides: note) }.filter { said.insert($0.message).inserted }
        return (issues, mine.first { $0.body == step }?.headWords)
    }
}

struct BoltFitSection: View {
    let model: DocumentModel
    let id: FeatureID
    @State private var fits: [BoltFit]?

    var body: some View {
        let note = model.result?.bolts[id]?.note
        Section("Fit") {
            if let fits {
                if let found = BoltFit.summary(fits, step: id, note: note) {
                    ForEach(found.issues, id: \.message) { issue in
                        PanelMessage(issue.message, tone: issue.code == .unchecked ? .plain : .caution) {
                            Text(issue.advice).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if found.issues.isEmpty, note == nil {
                        PanelMessage("Long enough, with nothing in the way.", tone: .good) {}
                    }
                    if let head = found.head { Text(head).font(.callout) }
                }
                Text("How tight it is in the real print, and whether a screwdriver reaches it, is not checked.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Checking…").foregroundStyle(.secondary)
            }
        }
        .task(id: model.documentRevision) {
            let new = await model.boltFits()
            if !Task.isCancelled { fits = new }
        }
    }
}
