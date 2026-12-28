// The buttons over the 3D view can be read whatever lies behind them: a part in the accent's own blue, a white one, a black backdrop.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import AppKit
import CADCore
import SwiftUI
import Testing
@testable import Dimensions

@Suite(.serialized) @MainActor struct BusyBackgroundTests {
    /// The colour a floating control has beside its icon with `behind` under it. The glass itself is not drawn off screen, so this is
    /// what the control's own backing makes of the background: the worst case.
    private func surface<V: View>(_ view: V, over behind: NSColor, dark: Bool) throws -> NSColor {
        let host = NSHostingView(rootView: view.frame(width: 80, height: 40).background(Color(nsColor: behind)))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = CGRect(x: 0, y: 0, width: 80, height: 40)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return try #require(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB))
    }

    private let accent = NSColor(srgbRed: 0x5A / 255, green: 0x80 / 255, blue: 0xF0 / 255, alpha: 1)
    private let shaded = NSColor(srgbRed: 0x44 / 255, green: 0x52 / 255, blue: 0x9A / 255, alpha: 1)

    /// The blue parts of the toolbar's icons vanished when a blue part was behind the toolbar.
    @Test func theAccentShowsOnAToolbarGroupOverAPartOfTheSameBlue() throws {
        let group = Color.clear.frame(width: 60, height: 28).chromeGroup()
        for behind in [accent, shaded] {
            let seen = try surface(group, over: behind, dark: false)
            #expect(ContrastColor.ratio(accent, seen) >= 2.3, "light, over \(behind): \(ContrastColor.ratio(accent, seen))")
        }
        for behind in [accent, NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)] {
            let seen = try surface(group, over: behind, dark: true)
            #expect(ContrastColor.ratio(accent, seen) >= 2.3, "dark, over \(behind): \(ContrastColor.ratio(accent, seen))")
        }
    }

    /// A hidden sketch's row was written in grey, also on the accent colour of a selected row.
    @Test(arguments: [false, true]) func aSelectedBrowserRowIsWrittenInWhite(hidden: Bool) throws {
        let row = BrowserRow(name: "Collar outline", hidden: hidden, selected: true, toggle: {}, locked: false, toggleLock: {},
                             renaming: .constant(false), rename: { _ in }) { Image(systemName: "cylinder") }
        let size = CGSize(width: 220, height: 28)
        let host = NSHostingView(rootView: row.padding(.horizontal, 12).frame(width: size.width, height: size.height).background(Color(nsColor: accent)))
        host.appearance = NSAppearance(named: .aqua)
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        var reds: [CGFloat] = []  // the accent has little red: ink lighter than the row has more, darker ink less
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide { reds.append(rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.redComponent ?? 0) }
        }
        let row0 = try #require(rep.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB)?.redComponent)
        #expect(try #require(reds.max()) > 0.95, "white: \(reds.max() ?? 0)")
        #expect(try #require(reds.min()) > row0 - 0.03, "nothing darker than the row (\(row0)): \(reds.min() ?? 0)")
    }

    /// On the charcoal floor the glass turned dark and the words on it stayed black.
    @Test func aBlackBackdropInRenderGivesTheWindowItsDarkLook() async throws {
        var settings = RenderSettings()
        settings.floor = .white
        #expect(!settings.hasDarkBackdrop)
        settings.floor = .charcoal
        #expect(settings.hasDarkBackdrop)
        settings.floor = .custom
        settings.customFloor = BodyColor(red: 0.0, green: 0.0, blue: 0.0)
        #expect(settings.hasDarkBackdrop)

        // What the words are drawn for, each time Render is entered and left: the look lagged one switch behind.
        @MainActor final class Look: ObservableObject { @Published var dark = false; var seen: ColorScheme? }
        struct Words: View {
            let state: Look
            @Environment(\.colorScheme) private var scheme
            var body: some View {
                let _ = state.seen = scheme
                Text("Fast")
            }
        }
        struct Content: View {
            @ObservedObject var state: Look
            var body: some View { Words(state: state).modifier(WindowLook(dark: state.dark)) }
        }
        let state = Look()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Content(state: state))
        window.orderBack(nil)
        defer { window.close() }
        func soon(_ done: () -> Bool) async throws -> Bool {  // up to 10 s: other tests may keep the Mac busy
            for _ in 0..<500 where !done() { try await Task.sleep(for: .milliseconds(20)) }
            return done()
        }
        #expect(try await soon { state.seen != nil })
        let system = state.seen
        for _ in 0..<2 {
            state.dark = true
            #expect(try await soon { window.appearance?.name == .darkAqua && state.seen == .dark }, "dark in Render")
            state.dark = false
            #expect(try await soon { window.appearance == nil && state.seen == system }, "the system's look again after it")
        }
    }
}
#endif
