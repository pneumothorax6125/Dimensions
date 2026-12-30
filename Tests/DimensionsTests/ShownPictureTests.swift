// What the window really shows, read off the screen. A view that lets go of its buffers out of sight came back empty: it drew every frame,
// its camera and its part were right, and nothing of it was to be seen.
// These show real windows, so they take the screen, which must be awake: SCREEN_TESTS=1 swift test --filter ShownPictureTests
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import AppKit
import CADCore
import Testing
@testable import Dimensions

extension KeyWindowTests {
    @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SCREEN_TESTS"] != nil)) @MainActor struct ShownPictureTests {
        private func part() throws -> CADDocument {
            guard let path = ProcessInfo.processInfo.environment["SHOWN_PART"] else { return .demo() }
            return try CADDocument.decode(Data(contentsOf: URL(fileURLWithPath: path)))
        }

        private func view(_ window: NSWindow) -> ViewportMTKView? {
            func find(_ v: NSView) -> ViewportMTKView? { v as? ViewportMTKView ?? v.subviews.lazy.compactMap(find).first }
            return window.contentView.flatMap(find)
        }

        /// The middle of the window as the screen has it: how much of it isn't background (0 to 1), and how wide that is.
        private func look(_ window: NSWindow, _ name: String) async throws -> (filled: Double, width: Double) {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("shown-\(name).png")
            try? FileManager.default.removeItem(at: url)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", url.path]
            try p.run()
            while p.isRunning { try await Task.sleep(for: .milliseconds(20)) }
            let image = try #require(NSBitmapImageRep(data: Data(contentsOf: url)))
            // Clear of the panels, the view cube, the hints and the timeline.
            let xs = Array(stride(from: image.pixelsWide * 28 / 100, to: image.pixelsWide * 72 / 100, by: 4))
            let ys = Array(stride(from: image.pixelsHigh * 25 / 100, to: image.pixelsHigh * 75 / 100, by: 4))
            var counts: [Int: Int] = [:], pixels: [(x: Int, v: Int)] = []
            for y in ys {
                for x in xs {
                    guard let c = image.colorAt(x: x, y: y) else { continue }
                    let v = Int((c.redComponent + c.greenComponent + c.blueComponent) / 3 * 255)
                    counts[v, default: 0] += 1
                    pixels.append((x, v))
                }
            }
            let background = try #require(counts.max { $0.value < $1.value }?.key)
            let other = pixels.filter { abs($0.v - background) > 6 }
            let wide = other.isEmpty ? 0 : Double(other.map(\.x).max()! - other.map(\.x).min()!) / Double(image.pixelsWide)
            let state = view(window).map { "drawable \($0.drawableSize), contents \($0.layer?.contents != nil)" } ?? "no view"
            print("SHOWN \(name): \(String(format: "%.3f filled, %.2f wide", Double(other.count) / Double(pixels.count), wide)); \(state); \(url.path)")
            return (Double(other.count) / Double(pixels.count), wide)
        }

        /// Opens windows as the app does, with an event loop: without one no window hears whether it is in sight.
        /// (One loop for all of them, left running: the process ends with it.)
        private static let events: Void = PartTabs.runEvents()

        private func tabs() -> PartTabs {
            Self.events
            NSApplication.shared.setActivationPolicy(.regular)
            let tabs = PartTabs()
            tabs.floats = true
            return tabs
        }

        /// Counts the frames the view draws.
        private func countFrames(_ window: NSWindow) throws -> () -> Int {
            final class Count { var n = 0 }
            let count = Count()
            try #require(view(window)?.renderer).onFrame = { _ in count.n += 1 }
            return { count.n }
        }

        @Test func aTabPickedAgainShowsItsPart() async throws {
            let tabs = tabs()
            defer { tabs.close() }
            try await tabs.open(1, showing: try part())
            let first = try await look(tabs.windows[0], "tab-first")
            #expect(first.filled > 0.02)
            let frames = try countFrames(tabs.windows[0])
            try await tabs.open(2, showing: try part())
            for round in 1...3 {
                tabs.windows[1].makeKeyAndOrderFront(nil)
                try await Task.sleep(for: .seconds(2))
                #expect(tabs.windows[0].occlusionState.contains(.visible) == false)
                let before = frames()
                tabs.windows[0].makeKeyAndOrderFront(nil)
                try await Task.sleep(for: .seconds(2))
                let again = try await look(tabs.windows[0], "tab-again-\(round)")
                print("SHOWN   \(frames() - before) frames drawn since it was picked")
                #expect(frames() > before)
                #expect(abs(again.filled - first.filled) < 0.01, "round \(round): \(again.filled) of it filled, first \(first.filled), \(frames() - before) frames drawn")
            }
        }

        @Test func aCoveredWindowShowsItsPartOnceUncovered() async throws {
            let tabs = tabs()
            defer { tabs.close() }
            try await tabs.open(1, showing: try part())
            let window = tabs.windows[0], first = try await look(window, "cover-first"), frames = try countFrames(window)
            #expect(first.filled > 0.02)
            let cover = NSWindow(contentRect: window.frame.insetBy(dx: -20, dy: -20), styleMask: [.borderless], backing: .buffered, defer: false)
            cover.isReleasedWhenClosed = false
            cover.backgroundColor = .darkGray
            cover.level = .statusBar
            defer { cover.close() }
            cover.orderFrontRegardless()
            try await Task.sleep(for: .seconds(2))
            #expect(!window.occlusionState.contains(.visible))
            let before = frames()
            cover.orderOut(nil)
            try await Task.sleep(for: .seconds(2))
            let again = try await look(window, "cover-again")
            #expect(abs(again.filled - first.filled) < 0.01, "\(again.filled) of it filled, first \(first.filled), \(frames() - before) frames drawn")
        }

        /// As a part the assistant makes while the app is behind other windows.
        @Test func aPartOpenedOutOfSightShowsOnceItIsInSight() async throws {
            let tabs = tabs()
            defer { tabs.close() }
            let cover = NSWindow(contentRect: try #require(NSScreen.main).frame, styleMask: [.borderless], backing: .buffered, defer: false)
            cover.isReleasedWhenClosed = false
            cover.backgroundColor = .darkGray
            cover.level = .statusBar
            defer { cover.close() }
            cover.orderFrontRegardless()
            try await Task.sleep(for: .milliseconds(500))
            try await tabs.open(1, showing: CADDocument())
            let window = tabs.windows[0]
            #expect(!window.occlusionState.contains(.visible))
            let document = try part()
            tabs.files[0].model.mutate("Test") { $0 = document }
            try await Task.sleep(for: .seconds(3))
            cover.orderOut(nil)
            try await Task.sleep(for: .seconds(2))
            let shown = try await look(window, "opened-behind")
            #expect(shown.filled > 0.02)
        }

        /// The parts that come back after a restart: one whose tab is picked later was tiny, fitted to a view that had no size yet.
        @Test func aTabPickedForTheFirstTimeFitsItsPart() async throws {
            let tabs = tabs()
            defer { tabs.close() }
            try await tabs.open(6, showing: try part(), way: .burst)
            #expect(view(tabs.windows[3]) == nil)
            tabs.windows[3].makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .seconds(2))
            let picked = try await look(tabs.windows[3], "fit-picked")
            let renderer = try #require(view(tabs.windows[3])?.renderer), distance = renderer.camera.distance
            tabs.files[3].model.fitView()
            try await Task.sleep(for: .seconds(1))
            let fitted = try await look(tabs.windows[3], "fit-all")
            print("SHOWN   the camera \(distance) mm away, after Fit All \(renderer.camera.distance)")
            #expect(abs(distance / renderer.camera.distance - 1) < 0.02, "\(distance) mm away, after Fit All \(renderer.camera.distance)")
            #expect(abs(picked.filled - fitted.filled) < 0.01, "\(picked.filled) of it filled, after Fit All \(fitted.filled)")
        }
    }
}
#endif
