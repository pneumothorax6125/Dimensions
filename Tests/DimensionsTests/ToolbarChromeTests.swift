// The window toolbar's groups are drawn by one rule: a glass capsule 34 pt high, whatever is in it, with its items 28 pt high
// and 3 pt in from the capsule on every side, so a highlight never touches the capsule's edge or sits off-centre in it.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import AppKit
import CADCore
import SwiftUI
import Testing
@testable import Dimensions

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

    /// The list of all of a group's tools used to open only from a right-click: its name, or at least an arrow, is always there.
    @Test func aToolGroupShowsItsNameWhereThereIsRoomAndAnArrowWhereThereIsNot() {
        let tools = ["Extrude", "Revolve", "Sweep"].map { GroupTool(id: $0, title: $0, icon: "extrude", help: $0) {} }
        let spec = ToolGroupSpec(title: "Create", id: "test.create", defaults: tools.map(\.id), tools: tools)
        let named = size(SectionedToolbar.content(spec.section(.named(0)))), bare = size(SectionedToolbar.content(spec.section(.trimmed(0))))
        let icons = size(ToolButton(title: "A", icon: "extrude") {}.environment(\.toolGroupInline, true).environment(\.toolTitles, false)).width * 3
        #expect(named.height == 34 && bare.height == 34, "the capsule keeps its height: \(named), \(bare)")
        #expect(bare.width > icons + 6 + 10, "an arrow beside the icons: \(bare) for icons \(icons)")
        #expect(named.width > bare.width + 25, "and the name where there is room: \(named), \(bare)")
    }

    @Test func namesGiveWayBeforeTheToolsRunOut() {
        let widths: [ToolbarLayout: CGFloat] = [.named(0): 1300, .named(1): 1150, .named(2): 1000,
                                                .trimmed(0): 1050, .trimmed(1): 900, .trimmed(2): 750, .single: 80]
        #expect(ToolbarLayout.fitting(1400, widths: widths) == .named(0))
        #expect(ToolbarLayout.fitting(1010, widths: widths) == .named(2))
        #expect(ToolbarLayout.fitting(950, widths: widths) == .trimmed(1))
        #expect(ToolbarLayout.fitting(300, widths: widths) == .single)
    }

    /// Every group gave up as many tools at once, so Inspect hid Exploded View and Compare Size beside a gap wide enough for both.
    @Test func pinnedToolsComeBackWhereThereIsRoomForThem() {
        let model = DocumentModel(document: CADDocument())
        let widths = DocumentWindow.measureToolRows(titled: true) { DesignToolbar(model: model, layout: $0).sections }
        let all = widths[.named(0)] ?? 0, narrowest = widths[.named(2)] ?? 0
        #expect(narrowest > 0 && all > narrowest + 200)
        var gaps: [CGFloat] = []
        for room in stride(from: narrowest, to: all, by: 10) {
            let layout = ToolbarLayout.fitting(room, widths: widths), width = widths[layout] ?? .infinity
            #expect(width <= room && layout.showsNames)
            gaps.append(room - width)
        }
        #expect(gaps.max()! < 60, "never room left for another tool: \(gaps.max()!)")
        // Room for two more tools than the narrowest row with names has: they are Inspect's.
        let two = ToolbarLayout.fitting(narrowest + 110, widths: widths)
        #expect(two.trim(fromEnd: 0) == 0 && two.trim(fromEnd: 5) == 2, "\(two)")
    }

    /// With two parts open in the smallest window the tools fold into one menu, and Sketch and Finish Sketch went in with them.
    @Test func sketchAndFinishSketchStayOutOfTheFoldedMenu() throws {
        let model = DocumentModel(document: CADDocument())
        #expect(DesignToolbar(model: model, layout: .single).sections.map(\.id) == ["solo", "all"])
        model.beginSketch(on: .xy)
        let session = try #require(model.sketchSession)
        #expect(SketchToolbar(model: model, session: session, layout: .single).sections.map(\.id) == ["all", "finish"])
    }

    /// An empty part showed a panel of greyed-out colours over the Inspector.
    @Test func coloursWaitForABody() async throws {
        #expect(!DocumentModel(document: CADDocument()).canColour)
        let model = DocumentModel(document: .demo())
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.canColour)
        model.beginSketch(on: .xy)
        #expect(!model.canColour)
    }
}
#endif
