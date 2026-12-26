// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import SwiftUI

/// A field for a plain number (a weight, grams, a height over the bed) that has no use for expressions.
///
/// It takes a dot and a comma alike as the decimal point, as sizes do, and writes a dot, as the rest of the app does. A
/// `TextField(value:format:)` goes by the Mac's region: where that writes a comma, a typed "1.25" became 125.
struct NumberField: View {
    let title: String
    @Binding var value: Double
    /// Decimals shown at most.
    var digits = 2
    /// What a typed number is brought to (a printer's largest bed, nothing below zero).
    var limit: (Double) -> Double = { $0 }
    /// Hands the number on at every key, so a button pressed next to it takes what is written. Off: at Return or when the field is
    /// left, for a row that is made anew when its number changes and would lose the keyboard halfway through.
    var live = true

    @State private var draft = ""
    /// What was handed on and has not come back as `value` yet. A value that comes back is no reason to write over what is typed since.
    @State private var sent: [Double] = []
    @FocusState private var focused: Bool

    var body: some View {
        TextField(title, text: $draft)
            .focused($focused)
            .onAppear { draft = Self.text(value, digits: digits) }
            .onChange(of: draft) { if focused, live { hand() } }
            .onChange(of: value) {
                if focused, let i = sent.lastIndex(of: value) { sent.removeSubrange(...i) } else { settle() }
            }
            .onChange(of: focused) { if !focused { finish() } }
            .onSubmit(finish)
    }

    /// Return, or the field is left: the number typed is the value, and is shown as it was taken.
    private func finish() {
        hand()
        settle()
    }

    private func hand() {
        guard let typed = Self.number(in: draft), draft != Self.text(value, digits: digits) else { return }
        let v = limit(typed)
        guard v != value else { return }
        sent.append(v)
        value = v
    }

    private func settle() {
        sent = []
        draft = Self.text(value, digits: digits)
    }

    static func number(in text: String) -> Double? {
        let t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        return Double(t).flatMap { $0.isFinite ? $0 : nil }
    }

    static func text(_ value: Double, digits: Int) -> String { StrengthWeight.number(value, digits: 0...digits) }
}
