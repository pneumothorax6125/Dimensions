// Remembers where the document window was and how big, between launches, and sets how document windows tab.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI

extension Preferences {
    static let windowFrame = "documentWindowFrame"
    /// What versions up to 1.3.0 saved: the size only. Read until a frame has been saved.
    static let windowSize = "documentWindowSize"

    /// Where a document window was last left, if known.
    static var rememberedWindowFrame: NSRect? {
        guard let s = UserDefaults.standard.string(forKey: windowFrame) else { return nil }
        let frame = NSRectFromString(s)
        return isUsable(frame.size) ? frame : nil
    }

    static var rememberedWindowSize: NSSize? {
        guard let s = UserDefaults.standard.string(forKey: windowSize) else { return nil }
        let size = NSSizeFromString(s)
        return isUsable(size) ? size : nil
    }

    static func rememberWindowFrame(_ frame: NSRect) {
        UserDefaults.standard.set(NSStringFromRect(frame), forKey: windowFrame)
    }

    private static func isUsable(_ size: NSSize) -> Bool { size.width >= 200 && size.height >= 200 }
}

/// Where a document window opens when no other one is open.
enum WindowPlacement {
    /// `saved` is the frame the last window was left at, `areas` the usable areas of the screens, the main one first.
    /// The saved frame is passed on as it is while its title bar can still be reached (macOS itself pulls a window that
    /// hangs off its screen back onto it as it is shown). A window too big for its screen is shrunk to fit. With nothing
    /// saved, or its screen gone, the window goes in the middle of the main screen, at the saved size or else `size`.
    static func frame(saved: NSRect?, size: NSSize, areas: [NSRect]) -> NSRect? {
        guard let main = areas.first else { return nil }
        if let saved {
            let titleBar = NSRect(x: saved.minX, y: saved.maxY - 28, width: saved.width, height: 28)
            let reachable = areas.filter {
                let shown = $0.intersection(titleBar)
                return shown.width >= 100 && shown.height >= 14
            }
            if let area = reachable.max(by: { overlap($0, saved) < overlap($1, saved) }) {
                if saved.width <= area.width, saved.height <= area.height { return saved }
                let fitted = fit(saved.size, in: area)
                return NSRect(x: min(max(saved.minX, area.minX), area.maxX - fitted.width),
                              y: min(max(saved.minY, area.minY), area.maxY - fitted.height),
                              width: fitted.width, height: fitted.height)
            }
        }
        let fitted = fit(saved?.size ?? size, in: main)
        return NSRect(x: (main.midX - fitted.width / 2).rounded(), y: (main.midY - fitted.height / 2).rounded(),
                      width: fitted.width, height: fitted.height)
    }

    private static func fit(_ size: NSSize, in area: NSRect) -> NSSize {
        NSSize(width: min(size.width, area.width), height: min(size.height, area.height))
    }

    private static func overlap(_ a: NSRect, _ b: NSRect) -> CGFloat {
        let shared = a.intersection(b)
        return shared.width * shared.height
    }
}

/// Put in a document window's content: opens the window where the last one was left, at its size (in the middle of the
/// screen the first time), and keeps that up to date as the window is moved and resized.
struct WindowSizeMemory: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Tracker() }
    func updateNSView(_ view: NSView, context: Context) {}

    final class Tracker: NSView {
        private var observed = false
        /// From the start of the change to full screen until the window is back out of it.
        private var inFullScreen = false

        override func viewDidMoveToWindow() {
            guard let window, !observed else { return }
            place(window)
            observed = true
            OpenParts.opened()
            let number = window.windowNumber
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
                OpenParts.closed()
                MainActor.assumeIsolated {
                    let wasStartPage = StartPageWindows.contains(number)
                    StartPageWindows.set(number, false)
                    StartAfterLastClose.partClosed(wasStartPage: wasStartPage)
                }
            }
            // Parts open as tabs of one window; the system's tab bar is hidden and our own strip hangs from the title bar (see `WindowChrome`).
            window.tabbingMode = .preferred
            // A standard title bar: the traffic lights and the document's title are the system's. The ribbon floats in the content below.
            for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification,
                         NSWindow.willCloseNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(frameChanged), name: name, object: window)
            }
            NotificationCenter.default.addObserver(self, selector: #selector(willEnterFullScreen),
                                                   name: NSWindow.willEnterFullScreenNotification, object: window)
            NotificationCenter.default.addObserver(self, selector: #selector(didExitFullScreen),
                                                   name: NSWindow.didExitFullScreenNotification, object: window)
        }

        /// Puts a window that is not on screen yet where it belongs. Left alone, it comes up in the screen's bottom left corner.
        private func place(_ window: NSWindow) {
            guard !window.styleMask.contains(.fullScreen) else { return }
            // Another part window is open: the new one takes its frame, as the tab it is about to be (or already is).
            if let sibling = PartWindows.frontPartWindow(), sibling !== window {
                if !sibling.styleMask.contains(.fullScreen) { window.setFrame(sibling.frame, display: true) }
                return
            }
            let screens = ([NSScreen.main].compactMap { $0 } + NSScreen.screens).map(\.visibleFrame)
            if let frame = WindowPlacement.frame(saved: Preferences.rememberedWindowFrame,
                                                 size: Preferences.rememberedWindowSize ?? window.frame.size, areas: screens) {
                window.setFrame(frame, display: true)
            }
        }

        @objc private func frameChanged() {
            // Not before the window is shown (what the system does to it then is not the user's choice), nor for a hidden tab.
            guard let window, window.isVisible, !window.isMiniaturized, !window.inLiveResize,  // a drag is saved when it ends
                  !inFullScreen, !window.styleMask.contains(.fullScreen) else { return }
            Preferences.rememberWindowFrame(window.frame)
        }

        @objc private func willEnterFullScreen() { inFullScreen = true }
        @objc private func didExitFullScreen() {
            inFullScreen = false
            frameChanged()
        }
    }
}

/// Gives the whole document window, toolbar and panels, the dark look while `dark` is set (Render's backdrop is dark, and so is the
/// glass over it); otherwise the window looks as the system does. What is in the window is told its look outright, both ways: left to
/// read it from the window, SwiftUI now and then missed a change, and Design stayed dark after Render.
struct WindowLook: ViewModifier {
    var dark: Bool
    @State private var system = Self.systemScheme

    func body(content: Content) -> some View {
        content
            .background(WindowAppearance(dark: dark))
            .environment(\.colorScheme, dark ? .dark : system)
            .onReceive(NSApplication.shared.publisher(for: \.effectiveAppearance).receive(on: RunLoop.main)) { _ in system = Self.systemScheme }
    }

    @MainActor static var systemScheme: ColorScheme {
        NSApplication.shared.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
    }
}

/// The window's own part of `WindowLook`: its frame, and the menus, popovers and sheets that open from it.
private struct WindowAppearance: NSViewRepresentable {
    var dark: Bool

    func makeNSView(context: Context) -> Setter { Setter() }
    func updateNSView(_ view: Setter, context: Context) { view.dark = dark }

    final class Setter: NSView {
        var dark = false { didSet { if dark != oldValue { apply() } } }
        override func viewDidMoveToWindow() { apply() }
        /// On the next turn of the run loop, not in the middle of SwiftUI's own update.
        private func apply() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let window else { return }
                window.appearance = dark ? NSAppearance(named: .darkAqua) : nil
            }
        }
    }
}

/// Put in a document window's content: while the toolbar is filled with `tint` (Sketch mode's colour),
/// the titlebar (the document title and the toolbar buttons) draws in whichever appearance contrasts
/// with it, white symbols on a deep tint and black on a pale one. The content below keeps the system
/// appearance; nil leaves both as the system draws them.
struct TitlebarAppearance: NSViewRepresentable {
    var tint: NSColor?

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let tint = tint
        // The window isn't known until the view is in it, so apply on the next turn of the run loop.
        DispatchQueue.main.async { [weak view] in
            guard let window = view?.window else { return }
            // The tint is judged as the content draws it (the system appearance), since that is what fills the toolbar.
            let system = NSApp.effectiveAppearance
            window.appearance = tint.flatMap { ContrastColor.appearance(for: $0, in: system) }
            window.contentView?.appearance = tint == nil ? nil : system
            // The title and subtitle labels keep their own colour whatever the appearance, so set it.
            guard let titlebar = window.contentView?.superview else { return }
            Self.recolorTitles(in: titlebar, on: tint, appearance: system)
            // The subtitle ("Edited") can appear a moment after the first edit, so go over them again.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak titlebar] in
                if let titlebar { Self.recolorTitles(in: titlebar, on: tint, appearance: system) }
            }
        }
    }

    /// Colours the title and subtitle for `tint` behind them: whichever of black and white contrasts, the
    /// subtitle a little softer where that still passes. With no tint they go back to the system's colours.
    private static func recolorTitles(in view: NSView, on tint: NSColor?, appearance: NSAppearance) {
        if view.className == "NSToolbarTitleView" {
            for case let label as NSTextField in allSubviews(of: view) {
                let primary = label.className == "_NSToolbarTitleField"
                if let tint {
                    label.textColor = ContrastColor.foreground(on: tint, alpha: primary ? 1 : 0.75, in: appearance)
                } else {
                    label.textColor = primary ? .labelColor : .secondaryLabelColor
                }
            }
            return
        }
        for sub in view.subviews { recolorTitles(in: sub, on: tint, appearance: appearance) }
    }

    private static func allSubviews(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { allSubviews(of: $0) }
    }
}
