// The window toolbar's groups are drawn by one rule: a glass capsule 34 pt high, whatever is in it, with its items 28 pt high
// and 3 pt in from the capsule on every side, so a highlight never touches the capsule's edge or sits off-centre in it.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import SimplMaker

@Suite(.serialized) @MainActor struct ToolbarChromeTests {
    private func size<V: View>(_ view: V) -> CGSize {
        let host = NSHostingView(rootView: view.fixedSize())
        return host.fittingSize
    }

    private func section(_ id: String, @ViewBuilder _ view: () -> some View) -> CGSize {
        size(SectionedToolbar.content(ToolSection(id, view)))
    }

    @Test func everyGroupIsACapsuleOfTheSameHeightWithItsItemsThreePointsIn() {
        // One icon button: 28 pt high in a 34 pt capsule, 3 pt in on every side.
        let button = size(ToolButton(title: "Export", icon: "download") {}.environment(\.toolGroupInline, true).environment(\.toolTitles, false))
        let one = section("export") { MoldGroup(title: "Export") { ToolButton(title: "Export", icon: "download") {} } }
        #expect(button.height == 28, "a tool button is \(button)")
        #expect(one.height == 34 && one.width == button.width + 6, "a group of one is \(one), its button \(button)")
        // The same height for a row of buttons, the trace pill and the quality picker.
        let three = section("view") {
            MoldGroup(title: "View") {
                ToolButton(title: "A", icon: "play") {}
                ToolButton(title: "B", icon: "palette", active: true) {}
                ToolButton(title: "C", icon: "sliders-horizontal") {}
            }
        }
        let trace = section("trace") { TraceIndicator(status: TraceStatus()) }
        let picker = size(SectionedToolbar.content(ToolSection("quality", ownBackground: true) {
            CapsuleSegmentedRow(items: [SegmentedRow.Item(title: "Fast", selected: true, action: {}), SegmentedRow.Item(title: "Studio", selected: false, action: {})])
        }))
        #expect(three.height == 34 && trace.height == 34 && picker.height == 34, "row \(three), trace \(trace), picker \(picker)")
    }
}
#endif
