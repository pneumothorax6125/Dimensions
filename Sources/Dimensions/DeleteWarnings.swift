// Asking before something other steps are built from is deleted. What nothing uses goes at once, as it always did (Undo brings it back).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import AppKit
#endif
import CADCore

/// What is about to be deleted while something uses it.
struct DeleteQuestion: Equatable {
    /// "Delete Sketch1?"
    var title: String
    /// Who uses it, and what happens to them.
    var message: String
    /// A parameter's number now, which can take its place ("40 mm"); nil when there is nothing to put there.
    var value: String?

    enum Answer { case keepValue, delete, cancel }

    init(deleting name: String, usedBy users: [String], value: String? = nil, isParameter: Bool = false) {
        title = "Delete \(name)?"
        self.value = value
        let fate = isParameter ? "\(users.count == 1 ? "It has" : "They have") no size without it." : "\(users.count == 1 ? "It stops" : "They stop") working without it."
        message = "It is used by \(Self.list(users)). \(fate)"
    }

    /// "Extrude1", "Extrude1 and Fillet1", "Extrude1 and 2 others".
    static func list(_ names: [String]) -> String {
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        case 2: return "\(names[0]) and \(names[1])"
        default: return "\(names[0]) and \(names.count - 1) others"
        }
    }
}

extension DocumentModel {
    /// Deletes a step the user chose to delete, after asking when other steps are built from it.
    func askThenDeleteFeature(_ id: FeatureID) {
        guard !isLocked(id) else { return }
        let users = document.users(ofFeature: id)
        if !users.isEmpty, confirmDelete(DeleteQuestion(deleting: featureName(id), usedBy: users)) == .cancel { return }
        deleteFeature(id)
    }

    /// Deletes a parameter the user chose to delete, after asking when something uses it.
    func askThenRemoveParameter(_ name: String) {
        let users = document.users(ofParameter: name)
        guard !users.isEmpty else { return removeParameter(name) }
        switch confirmDelete(DeleteQuestion(deleting: name, usedBy: users, value: parameterNumber(name), isParameter: true)) {
        case .cancel: return
        case .keepValue: removeParameter(name, keepingValue: true)
        case .delete: removeParameter(name)
        }
    }

    static func askToDelete(_ question: DeleteQuestion) -> DeleteQuestion.Answer {
        #if os(macOS)
        let alert = NSAlert()
        alert.messageText = question.title
        alert.informativeText = question.message
        var answers: [DeleteQuestion.Answer] = []
        if let value = question.value {
            alert.addButton(withTitle: "Put \(value) in Its Place")
            answers.append(.keepValue)
        }
        alert.addButton(withTitle: "Delete Anyway").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        answers += [.delete, .cancel]
        let i = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return answers.indices.contains(i) ? answers[i] : .cancel
        #else
        return .delete  // the iPad deletes at once, as before; Undo is one tap away
        #endif
    }
}
