// The tab strip in the title row: what it lists, what clicking it does, how wide it is, and how VoiceOver reads it.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI
import Testing
@testable import Dimensions

extension KeyWindowTests {
    /// Real windows in a real tab group, as the app has them: the strip is only as right as what it reads from AppKit. Selecting a
    /// tab makes its window key, so this runs with the other suites that drive the key window, not alongside them.
    @Suite(.serialized) @MainActor struct WindowTabStripTests {
        private typealias AX = ControlAccessibilityTests.AX

        /// A part window that tabs, on screen (so it is not taken for a new window that still has to join another's tabs).
        private func partWindow(_ title: String) -> NSWindow {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 500), styleMask: [.titled, .closable, .resizable],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.tabbingMode = .preferred
            window.tabbingIdentifier = "WindowTabStripTests"
            window.title = title
            return window
        }

        /// Three windows tabbed together, A first, with a chrome following A's group.
        private func group() async throws -> (WindowChrome, [NSWindow]) {
            let a = partWindow("A"), b = partWindow("B"), c = partWindow("C")
            a.orderFront(nil)
            a.addTabbedWindow(b, ordered: .above)
            b.addTabbedWindow(c, ordered: .above)
            let chrome = WindowChrome()
            chrome.attach(to: a)
            OpenTabs.shared.wake(a)  // (windows that open right after one another wait to see which one stays in front)
            try await Task.sleep(for: .milliseconds(200))
            return (chrome, [a, b, c])
        }

        private func close(_ windows: [NSWindow]) {
            for window in windows { window.close() }
        }

        @Test func theStripListsTheGroupsPartsInOrderAndSelectingOneSelectsItsWindow() async throws {
            let (chrome, windows) = try await group()
            defer { close(windows) }
            let group = try #require(windows[0].tabGroup)
            #expect(chrome.tabs.map(\.title) == group.windows.map(\.title))
            #expect(chrome.tabs.map(\.title) == ["A", "B", "C"])
            #expect(chrome.tabs.filter(\.selected).map(\.title) == [group.selectedWindow?.title])

            chrome.select(windows[2].windowNumber)
            try await Task.sleep(for: .milliseconds(100))
            #expect(group.selectedWindow === windows[2])
            #expect(chrome.tabs.filter(\.selected).map(\.title) == ["C"])
        }

        /// Coming back from the original's tab, a linked part went on saying "Up to date": nothing told it that it was in front again.
        @Test func aTabThatIsPickedAgainSaysSo() async throws {
            let (chrome, windows) = try await group()
            defer { close(windows) }
            var times = 0
            chrome.cameToFront = { times += 1 }
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: windows[1])
            #expect(times == 0, "another part's window")
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: windows[0])
            #expect(times == 1)
        }

        @Test func aSavedPartsTipIsItsFileName() async throws {
            let (chrome, windows) = try await group()
            defer { close(windows) }
            windows[1].representedURL = URL(fileURLWithPath: "/tmp/Shelf Bracket.dimensions")
            windows[1].title = "Shelf Bracket"
            try await Task.sleep(for: .milliseconds(100))
            let tab = try #require(chrome.tabs.first { $0.title == "Shelf Bracket" })
            #expect(tab.toolTip == "Shelf Bracket.dimensions")
            #expect(chrome.tabs.first { $0.title == "A" }?.toolTip == "A", "an unsaved part's tip is its name")
        }

        @Test func aTabCanBeMovedWithinTheGroup() async throws {
            let (chrome, windows) = try await group()
            defer { close(windows) }
            chrome.move(windows[2].windowNumber, to: 0)
            try await Task.sleep(for: .milliseconds(100))
            #expect(windows[0].tabGroup?.windows.map(\.title) == ["C", "A", "B"])
            #expect(chrome.tabs.map(\.title) == ["C", "A", "B"])
        }

        /// The system's tab bar is a titlebar accessory that moves to whichever tab is selected; every tab's copy of that accessory
        /// has to stay hidden, or the bar's row comes back the moment another tab is picked.
        @Test func theSystemTabBarStaysHiddenAsTabsComeAndAreSelected() async throws {
            let a = partWindow("A"), b = partWindow("B")
            defer { close([a, b]) }
            a.orderFront(nil)
            let chrome = WindowChrome()
            chrome.attach(to: a)
            a.addTabbedWindow(b, ordered: .above)
            try await Task.sleep(for: .milliseconds(600))
            func shownBars() -> [String] {
                [a, b].flatMap { window in
                    window.titlebarAccessoryViewControllers.filter { $0.layoutAttribute == .bottom && !$0.isHidden }.map { _ in window.title }
                }
            }
            #expect(shownBars().isEmpty, "no tab bar row in any tab")
            a.tabGroup?.selectedWindow = a
            try await Task.sleep(for: .milliseconds(50))
            #expect(shownBars().isEmpty, "still none right after another tab is picked")
        }

        @Test func pillsShrinkWithMoreTabsThenDropTheirTitles() {
            let one = TabStripLayout(count: 1, windowWidth: 1200)
            #expect(one.showsTitles && one.pillWidth == TabStripLayout.pillMax, "one part: a full pill, so the title row is not empty")
            let three = TabStripLayout(count: 3, windowWidth: 1200)
            #expect(three.showsTitles && three.pillWidth <= TabStripLayout.pillMax && three.pillWidth >= TabStripLayout.pillMin)
            let many = TabStripLayout(count: 14, windowWidth: 1000)
            #expect(!many.showsTitles && many.pillWidth == TabStripLayout.iconOnly, "many tabs: icons only")
            #expect(three.width > one.width && three.width <= TabStripLayout.budget(windowWidth: 1200))
        }

        /// With 91 parts open the strip asked for 3,100 points of a 2,048 point window: the system then put the tabs and all the tools
        /// away in the toolbar's » menu.
        @Test(arguments: [8, 14, 30, 91, 300], [700, 1000, 2048, 3400] as [CGFloat])
        func theStripNeverTakesMoreThanItsShareOfTheWindow(count: Int, windowWidth: CGFloat) {
            let strip = TabStripLayout(count: count, windowWidth: windowWidth)
            #expect(strip.width <= TabStripLayout.budget(windowWidth: windowWidth))
            #expect(strip.showsMenu == (strip.shown < count), "the parts without a pill are in the menu")
            for selected in [0, 1, count / 2, count - 1] {
                let pills = strip.pills(selected: selected, of: count)
                #expect(pills.contains(selected) && pills.count == strip.shown && pills.lowerBound >= 0 && pills.upperBound <= count)
            }
            #expect(strip.pills(selected: 0, of: 1) == 0..<1, "parts closed since the strip was laid out")
            #expect(strip.pills(selected: 0, of: 0).isEmpty)
        }

        @Test func theToolsRoomShrinksByTheStripsWidth() {
            #expect(DocumentWindow.toolRoom(windowWidth: 1200, stripWidth: 0) == 1200 - 2 * DocumentWindow.toolbarSideRoom)
            let strip = TabStripLayout(count: 3, windowWidth: 1200).width
            #expect(strip > 0)
            #expect(DocumentWindow.toolRoom(windowWidth: 1200, stripWidth: strip)
                    == DocumentWindow.toolRoom(windowWidth: 1200, stripWidth: 0) - strip)
        }

        /// VoiceOver reads the strip as a tab group of the parts, the current one selected; pressing a part selects it, and each can
        /// be closed with a named action.
        @Test func theStripIsATabGroupOfTheParts() async throws {
            let (chrome, windows) = try await group()
            defer { close(windows) }
            let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
            host.isReleasedWhenClosed = false
            defer { host.close() }
            host.contentView = NSHostingView(rootView: WindowTabStrip(chrome: chrome, layout: TabStripLayout(count: 3, windowWidth: 1400)))
            host.orderFront(nil)
            NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
            _ = host.contentView?.accessibilityHitTest(.zero)
            try await Task.sleep(for: .milliseconds(300))
            func find(_ name: String) -> AX? {
                var queue = [AX(object: host.contentView!)]
                while !queue.isEmpty {
                    let next = queue.removeFirst()
                    if next.name == name { return next }
                    queue.append(contentsOf: next.children)
                }
                return nil
            }
            let strip = try #require(find("Open Parts"), "the strip, named")
            #expect(strip.role == NSAccessibility.Role.tabGroup.rawValue)
            let a = try #require(find("A")), b = try #require(find("B"))
            #expect(b.role == NSAccessibility.Role.button.rawValue)
            #expect(a.object.value(forKey: "accessibilitySelected") as? Bool == true, "the current part is announced as selected")
            #expect(b.object.value(forKey: "accessibilitySelected") as? Bool != true)
            let actions = b.object.value(forKey: "accessibilityCustomActions") as? [NSAccessibilityCustomAction] ?? []
            #expect(actions.map(\.name) == ["Close"], "each tab can be closed from VoiceOver")
            #expect(find("New Part") != nil, "the + button")
            #expect(b.perform("accessibilityPerformPress"), "VoiceOver can press it")
            try await Task.sleep(for: .milliseconds(100))
            #expect(windows[0].tabGroup?.selectedWindow === windows[1])
        }
    }
}

@MainActor @Suite struct TabPillTests {
    /// The app went down when parts closed while the strip was being drawn: the last pill looked for a neighbour that was gone.
    @Test func aPillDrawnAfterItsNeighbourClosedDoesNotCrash() {
        func tab(_ id: Int, selected: Bool = false) -> WindowChrome.Tab { .init(id: id, title: "\(id)", fileURL: nil, selected: selected) }
        #expect(!WindowTabStrip.divided(tab(3), at: 2, in: [tab(1, selected: true)]))
        #expect(WindowTabStrip.divided(tab(3), at: 2, in: [tab(1, selected: true), tab(2), tab(3)]))
        #expect(!WindowTabStrip.divided(tab(2), at: 1, in: [tab(1, selected: true), tab(2), tab(3)]))
        #expect(!WindowTabStrip.divided(tab(1), at: 0, in: [tab(1)]))
    }
}
