// Real part windows as tabs of one window, and what they cost. SwiftUI keeps everything it draws in one table for the whole app, which
// can't grow past 1 GB: the app went down with about 91 parts open.
// The probe is not a test of its own, and shows its windows, so it takes the screen and the keyboard: MANY_TABS="5,10,20" MANY_TABS_PART=/path/part.dimensions swift test --filter ManyTabsProbe
// MANY_TABS_WAY says how the tabs open: "picked" (each picked as it comes, and looked at), "burst" (each comes to the front, but the next
// follows at once: the app opening the parts it had) or "behind" (only the first is ever shown).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import AppKit
import CADCore
import Metal
import SwiftUI
import Testing
@testable import Dimensions

@MainActor final class PartTabs {
    enum Way: String { case picked, burst, behind }

    private(set) var windows: [NSWindow] = []
    private(set) var files: [CADFile] = []
    /// The most SwiftUI's table held while parts were opening, in bytes.
    private(set) var tablePeak = 0.0
    private(set) var looks = 0
    /// Above the other apps' windows, so that the front tab is in sight without its app being the active one.
    var floats = false
    /// As large as the screen, which is what the memory a tab takes goes by.
    var fills = false

    static func window(_ title: String, size: NSSize = NSSize(width: 1400, height: 850)) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .preferred
        window.tabbingIdentifier = "PartTabs"
        window.title = title
        return window
    }

    /// Opens parts until there are `count`. `followsTable`: with an eye on how large SwiftUI's table gets meanwhile.
    func open(_ count: Int, showing document: CADDocument, way: Way = .picked, size: NSSize = NSSize(width: 1400, height: 850),
              followsTable: Bool = false) async throws {
        let follower = followsTable ? Task {
            while !Task.isCancelled {
                do {
                    let size = try await Self.tableSize()
                    tablePeak = max(tablePeak, size)
                    looks += 1
                } catch { print("PROBE follower: \(error)") }
            }
        } : nil
        defer { follower?.cancel() }
        while windows.count < count {
            let window = Self.window("Part \(windows.count + 1)", size: size)
            if floats {
                window.level = .floating
                window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            }
            let file = CADFile(document: document, startsInDesign: true)
            let host = NSHostingView(rootView: ContentView(file: file, fileURL: nil).background(WindowSizeMemory()))
            host.sceneBridgingOptions = [.toolbars]
            window.contentView = host
            if let first = windows.first, window.tabGroup !== first.tabGroup { first.addTabbedWindow(window, ordered: .above) }
            if way != .behind || windows.isEmpty { window.makeKeyAndOrderFront(nil) }
            if fills, windows.isEmpty, let screen = NSScreen.main {  // (its content put it where the user's last window was)
                try await Task.sleep(for: .milliseconds(300))
                window.setFrame(screen.visibleFrame, display: true)
            }
            windows.append(window)
            files.append(file)
            if way == .picked { try await Task.sleep(for: .milliseconds(700)) }  // (the others all come before anything can settle)
        }
        try await Task.sleep(for: .seconds(3))
    }

    /// The test process has no event loop, and without one no window ever hears that it is in sight.
    static func runEvents() {
        RunLoop.main.perform { MainActor.assumeIsolated { NSApp.run() } }
    }

    static func stopEvents() {
        NSApp.stop(nil)  // takes effect after the next event
        if let e = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                      subtype: 0, data1: 0, data2: 0) { NSApp.postEvent(e, atStart: true) }
    }

    /// Closes them as when the app quits: closing the last part otherwise opens a Start page, which a test has no document type for.
    func close() {
        StartAfterLastClose.quitting = true
        for w in windows { w.close() }
        windows = []
    }

    /// What `vmmap --summary` says about this process.
    static func memoryMap() async throws -> String {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/vmmap")
        p.arguments = ["--summary", "\(getpid())"]
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        return await Task.detached { String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) }.value
    }

    /// The `n`th number after `name` in the memory map.
    static func field(_ name: String, _ n: Int, in text: String) -> String {
        guard let line = text.split(separator: "\n").first(where: { $0.hasPrefix(name) }) else { return "-" }
        let f = line.dropFirst(name.count).split(separator: " ")
        return f.indices.contains(n) ? String(f[n]) : "-"
    }

    /// The bytes used in SwiftUI's table.
    static func tableSize() async throws -> Double {
        let text = field("AttributeGraph_0x", 6, in: try await memoryMap())
        return (Double(text.dropLast()) ?? 0) * (text.hasSuffix("G") ? 1e9 : text.hasSuffix("M") ? 1e6 : 1e3)
    }

    /// The main thread's own time while it settles after `change`.
    static func busy(_ change: () -> Void) async throws -> Double {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        change()
        try await Task.sleep(for: .seconds(2))
        return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e9
    }
}

extension KeyWindowTests {
    @Suite(.serialized) @MainActor struct ManyTabsProbe {
        nonisolated static let environment = ProcessInfo.processInfo.environment
        nonisolated static var counts: [Int] { (environment["MANY_TABS"] ?? "").split(separator: ",").compactMap { Int($0) } }

        @Test(.enabled(if: !counts.isEmpty)) func run() async throws {
            NSApplication.shared.setActivationPolicy(.regular)
            var document = CADDocument.demo()
            if let path = Self.environment["MANY_TABS_PART"] { document = try CADDocument.decode(Data(contentsOf: URL(fileURLWithPath: path))) }
            let way = PartTabs.Way(rawValue: Self.environment["MANY_TABS_WAY"] ?? "") ?? .picked
            let size = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1400, height: 850)
            let tabs = PartTabs(), device = try #require(MTLCreateSystemDefaultDevice())
            PartTabs.runEvents()
            defer {
                tabs.close()
                PartTabs.stopEvents()
            }
            tabs.floats = true
            tabs.fills = Self.environment["MANY_TABS_FILL"] != nil
            for count in Self.counts {
                let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                try await tabs.open(count, showing: document, way: way, size: size, followsTable: true)
                let busy = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e9
                let map = try await PartTabs.memoryMap()
                func field(_ name: String, _ n: Int) -> String { PartTabs.field(name, n, in: map) }
                let front = try #require(tabs.windows.first?.tabGroup?.selectedWindow)
                print("PROBE \(way) \(count) tabs, \(tabs.windows.filter { $0.occlusionState.contains(.visible) }.count) in sight "
                      + "(front: visible \(front.isVisible), state \(front.occlusionState.rawValue), \(front.frame), app active \(NSApp.isActive)), "
                      + String(format: "%.1f s of the main thread to open: ", busy)
                      + "table \(field("AttributeGraph_0x", 6)), at most \(Int(tabs.tablePeak / 1e6)) MB (\(tabs.looks) looks); graphics \(field("IOAccelerator (graphics)", 0)) + "
                      + "\(field("owned unmapped (graphics)", 0)), the device's own count \(device.currentAllocatedSize / 1_000_000) MB; "
                      + "surfaces \(field("IOSurface", 0)) in \(field("IOSurface", 7)); small \(field("Malloc Small", 0)); footprint \(field("Physical footprint:", 0))")
                if Self.environment["MANY_TABS_MAP"] != nil { print(map.split(separator: "\n").filter { $0.contains("AttributeGraph") }.map { "PROBE map \($0)" }.joined(separator: "\n")) }
                let title = try await PartTabs.busy { tabs.windows[0].title = "Renamed \(count)" }
                let other = try await PartTabs.busy { tabs.windows[1].makeKeyAndOrderFront(nil) }
                print(String(format: "PROBE   the main thread: %.3f s for a new title, %.3f s for picking the second tab", title, other))
                tabs.windows.last?.makeKeyAndOrderFront(nil)
                try await Task.sleep(for: .seconds(1))
            }
        }
    }
}
#endif
