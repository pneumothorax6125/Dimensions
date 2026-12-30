// Many parts open at once. The app went down with about 91 of them (SwiftUI's one table for everything it draws was full), and long before
// that every change took seconds, because each window watched all the others.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import AppKit
import CADCore
import SwiftUI
import Testing
@testable import Dimensions

/// What can be told without showing a window.
@Suite(.serialized) @MainActor struct TabsOutOfUseTests {
    @Test func theShownTabTheLastEightAndAnyInUseStayAwake() {
        let recent = Array(1...90)
        func awake(_ selected: [Int], inUse: Set<Int> = []) -> [Int] {
            recent.filter { OpenTabs.staysAwake($0, selected: selected, recent: recent, inUse: inUse.contains($0)) }
        }
        #expect(awake([1]) == Array(1...8))
        #expect(awake([1, 40]) == Array(1...8) + [40], "a second window's tab in front")
        #expect(awake([1], inUse: [77]) == Array(1...8) + [77], "a sketch or a tool left open")
    }

    /// The windows are never shown.
    @Test func manyNewTitlesAreReadOnce() async throws {
        var windows: [NSWindow] = [], chromes: [WindowChrome] = []
        for i in 0..<12 {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 80, height: 60), styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.tabbingMode = .disallowed
            window.title = "Part \(i)"
            let chrome = WindowChrome()
            chrome.attach(to: window)
            windows.append(window)
            chromes.append(chrome)
        }
        try await Task.sleep(for: .milliseconds(600))
        #expect(chromes.allSatisfy { !$0.wasShown && !$0.isAwake }, "nothing is built for a window that was never shown")
        for w in windows { OpenTabs.shared.wake(w) }  // as when its tab is picked
        #expect(chromes.allSatisfy { $0.wasShown })
        #expect(chromes.last?.isAwake == true)
        let before = OpenTabs.shared.passes
        for w in windows { w.title += " renamed" }
        try await Task.sleep(for: .milliseconds(300))
        #expect(chromes.map { $0.tabs.first?.title } == windows.map(\.title))
        #expect((1...3).contains(OpenTabs.shared.passes - before), "\(OpenTabs.shared.passes - before) passes for 12 titles")
        #expect(windows.allSatisfy { !$0.isVisible })
    }

    private struct Marker: NSViewRepresentable {
        final class View: NSView {}
        func makeNSView(context: Context) -> View { View() }
        func updateNSView(_ view: View, context: Context) {}
    }

    /// A tab goes to sleep and wakes: the panels go and come back, the 3D view is the same one all along, and so is the part.
    @Test func theViewStaysWhileThePanelsSleep() async throws {
        let model = DocumentModel(document: .demo()), guide = TutorialGuide()
        func panels(_ on: Bool) -> some View {
            DocumentPanels(model: model, guide: guide, viewport: Marker(), chrome: EmptyView(), showsStartCard: false, showsPanels: on)
                .frame(width: 1200, height: 800)
        }
        let host = NSHostingView(rootView: panels(true))
        host.frame = NSRect(x: 0, y: 0, width: 1200, height: 800)
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        func look(_ on: Bool) async throws -> (marker: NSView?, count: Int) {
            host.rootView = panels(on)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(700))
            host.layoutSubtreeIfNeeded()
            let views = all(host)
            return (views.first { $0 is Marker.View }, views.count)
        }
        let awake = try await look(true)
        let document = model.document
        let asleep = try await look(false)
        let again = try await look(true)
        #expect(awake.marker != nil && awake.marker === asleep.marker && asleep.marker === again.marker)
        #expect(asleep.count < awake.count / 3, "\(awake.count) views, \(asleep.count) asleep")
        #expect(again.count > asleep.count * 3, "\(again.count) awake again")
        #expect(model.document == document)
    }
}

/// These show real windows, so they take the screen and the keyboard: SCREEN_TESTS=1 swift test --filter ManyTabsTests
extension KeyWindowTests {
    @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SCREEN_TESTS"] != nil)) @MainActor struct ManyTabsTests {
        /// 1 GB is all SwiftUI has, and a part window's panels and toolbar take 7 MB of it.
        @Test func aTabFarBackTakesLittleOfSwiftUIsTable() async throws {
            let tabs = PartTabs()
            defer { tabs.close() }
            try await tabs.open(10, showing: .demo())
            let ten = try await PartTabs.tableSize()
            try await tabs.open(16, showing: .demo())
            let sixteen = try await PartTabs.tableSize()
            #expect(ten > 20_000_000, "the last eight have their panels: \(ten / 1_000_000) MB")
            #expect((sixteen - ten) / 6 < 1_500_000, "\((sixteen - ten) / 6 / 1000) KB for each further tab")
        }

        /// As after a restart, when the parts that were open come back all at once: each comes to the front for a moment. With 91 parts
        /// they took minutes and 52 GB, and SwiftUI's table came close to its end.
        @Test func partsOpenedAtOnceBuildOnlyTheOneInFront() async throws {
            let tabs = PartTabs()
            defer { tabs.close() }
            try await tabs.open(8, showing: .demo(), way: .burst)
            func view(_ window: NSWindow) -> ViewportMTKView? {
                func find(_ v: NSView) -> ViewportMTKView? { v as? ViewportMTKView ?? v.subviews.lazy.compactMap(find).first }
                return window.contentView.flatMap(find)
            }
            // (The first has its view too when it came alone, with none opened just before it.)
            #expect(tabs.windows.dropFirst().map { view($0) != nil } == Array(repeating: false, count: 6) + [true])
            // One picked later is made then, with the part as it was changed meanwhile.
            tabs.files[4].model.mutate("Test") { $0.features.removeAll() }
            tabs.windows[4].makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .seconds(1))
            let picked = try #require(view(tabs.windows[4]))
            #expect(picked.model === tabs.files[4].model)
            // Behind another again it keeps its view, and with it where the camera stands.
            picked.renderer?.camera.yaw = 1.25
            tabs.windows[7].makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .seconds(1.5))
            tabs.windows[4].makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .seconds(1))
            #expect(view(tabs.windows[4]) === picked && picked.renderer?.camera.yaw == 1.25)
            #expect(tabs.files[4].model.document.features.isEmpty)
        }

        /// 40 windows that each watched 40 titles.
        @Test func aNewTitleIsCheapWithManyTabs() async throws {
            var windows: [NSWindow] = [], chromes: [WindowChrome] = []
            defer { for w in windows { w.close() } }
            for i in 0..<40 {
                let window = PartTabs.window("Part \(i)")
                if let first = windows.first { first.addTabbedWindow(window, ordered: .above) }
                window.orderFront(nil)
                let chrome = WindowChrome()
                chrome.attach(to: window)
                windows.append(window)
                chromes.append(chrome)
            }
            try await Task.sleep(for: .seconds(1))
            let busy = try await PartTabs.busy { windows[3].title = "Renamed" }
            let front = try #require(chromes.last)
            #expect(front.tabs.count == 40)
            #expect(front.tabs.contains { $0.title == "Renamed" }, "and the strip shows it")
            #expect(busy < 0.02, "\(Int(busy * 1000)) ms of the main thread")
        }
    }
}
#endif
