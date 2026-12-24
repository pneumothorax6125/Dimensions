// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// How set a sketch is, in plain words, for the status line and the inspector: no "DOF" or "over-constrained".
enum SketchStatusWords {
    /// `failed`: the rules can't all hold. `freedom`: how many ways the drawing can still move. `repeated`: rules that only
    /// say again what others already say.
    /// `empty`: there is nothing in it, so nothing is set either.
    nonisolated static func text(failed: Bool, freedom: Int, repeated: Int, empty: Bool = false) -> String {
        if empty { return "Nothing drawn yet" }
        if failed { return "Some rules fight each other: delete the red one" }
        var s = freedom == 0 ? "Fully set" : "\(freedom) \(freedom == 1 ? "thing" : "things") can still move"
        if repeated > 0 {
            s += repeated == 1 ? " · 1 rule repeats another (harmless)" : " · \(repeated) rules repeat others (harmless)"
        }
        return s
    }
}
