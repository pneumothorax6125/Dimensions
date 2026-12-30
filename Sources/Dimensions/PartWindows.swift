// Part windows and their tabs. Parts open as tabs of one window (the system's own tab group, so Move Tab to New Window and Merge All
// Windows keep working). The system's tab bar is kept hidden and a strip of our own sits in the title row instead, right of the
// window buttons: a glass track with a pill for each part, the current one raised.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import AppKit
import os
import SwiftUI

/// The parts that are only a Start page (empty, on the Start workspace), by window number. Such a part is a launcher, not a part: it is not
/// a tab, a part made from it takes its place, and a part opened from it closes it.
@MainActor enum StartPageWindows {
    private(set) static var numbers: Set<Int> = []

    static func contains(_ number: Int) -> Bool { numbers.contains(number) }

    static func set(_ number: Int, _ isStartPage: Bool) {
        let changed = isStartPage ? numbers.insert(number).inserted : numbers.remove(number) != nil
        if changed { NotificationCenter.default.post(name: .startPagesChanged, object: nil) }
    }
}

extension Notification.Name {
    /// A part became a Start page, or stopped being one.
    static let startPagesChanged = Notification.Name("dimensions.startPagesChanged")
}

/// What a part window tells the system about itself (whether it is only a Start page), and the tabs of its window's tab group, kept up
/// to date for the strip in the title row.
@MainActor @Observable final class WindowChrome {
    struct Tab: Identifiable, Equatable {
        let id: Int  // the window's number
        let title: String
        /// The part's file, once it has been saved: its icon stands in until the part has a picture of its own.
        let fileURL: URL?
        let selected: Bool
        /// The full file name, which a narrow pill cuts short (the title alone for a part that has no file yet).
        var toolTip: String { fileURL?.lastPathComponent ?? title }
    }

    fileprivate(set) var tabs: [Tab] = []
    /// Whether the window has its panels and its toolbar. A tab that was never shown has none yet, and one that has long been out of use
    /// does without them until it is picked again (see `OpenTabs`): its part, its Undo and its 3D view stay as they are.
    fileprivate(set) var isAwake = false
    /// Whether the window has been shown: until then it has no 3D view either (each one compiles its shaders and holds its buffers, which
    /// took minutes and gigabytes when the app opened 91 parts it had open before).
    fileprivate(set) var wasShown = false
    /// Whether something is going on in the window that its panels are needed for (a sketch, a tool), so that it stays awake.
    @ObservationIgnored var isBusy: (() -> Bool)?
    /// This window's part is only a Start page (see `StartPageWindows`); kept here until the window is known.
    @ObservationIgnored private var isStartPage = false
    @ObservationIgnored private var pendingIcon: NSImage?
    @ObservationIgnored fileprivate weak var window: NSWindow?
    /// Called when this window becomes the one being worked in, a tab that was picked included. (SwiftUI's `controlActiveState` misses
    /// that: a tab in the background isn't updated, so it never sees itself stop being the active one.)
    @ObservationIgnored var cameToFront: (() -> Void)?

    /// The part's document (what saves it), once its window is known.
    var document: NSDocument? { window?.windowController?.document as? NSDocument }

    /// Gives a part that has no file yet a name, which the title, the tab and the Save panel then use.
    func nameUnsavedPart(_ name: String) {
        guard let document = window?.windowController?.document as? NSDocument, document.fileURL == nil else { return }
        document.displayName = name
        window?.windowController?.synchronizeWindowTitleWithDocumentName()
        refresh()
    }

    /// Starts following the tab group of `window`.
    func attach(to window: NSWindow) {
        guard self.window !== window else { return refresh() }
        self.window = window
        PartWindows.adopt(window)
        StartPageWindows.set(window.windowNumber, isStartPage)
        TabIcons.shared.images[window.windowNumber] = pendingIcon
        OpenTabs.shared.add(self)
    }

    /// Reads the tabs again (see `OpenTabs`).
    func refresh() { OpenTabs.shared.refresh() }

    /// The part's picture for its tab (nil: none yet, an empty part).
    func setIcon(_ png: Data?) {
        pendingIcon = png.flatMap { NSImage(data: $0) }
        if let window { TabIcons.shared.images[window.windowNumber] = pendingIcon }
    }

    /// This window's part is only a Start page, or is not any more.
    func setStartPage(_ on: Bool) {
        isStartPage = on
        if let window { StartPageWindows.set(window.windowNumber, on) }
    }

    private func window(_ id: Int) -> NSWindow? { window?.tabGroup?.windows.first { $0.windowNumber == id } ?? (window?.windowNumber == id ? window : nil) }

    func select(_ id: Int) {
        guard let target = window(id) else { return }
        OpenTabs.shared.wake(target)  // before it shows, so its panels are there when it does
        target.tabGroup?.selectedWindow = target
        target.makeKeyAndOrderFront(nil)
    }

    func close(_ id: Int) { window(id)?.performClose(nil) }

    func closeOthers(than id: Int) {
        for tab in tabs where tab.id != id { window(tab.id)?.performClose(nil) }
    }

    func moveToNewWindow(_ id: Int) { window(id)?.moveTabToNewWindow(nil) }

    /// Moves a tab to `index` in its group: the group has no move of its own, so the window is taken out and put back where it goes.
    /// The tab that was selected stays selected.
    func move(_ id: Int, to index: Int) {
        guard let target = window(id), let group = target.tabGroup, let from = group.windows.firstIndex(of: target) else { return }
        let to = min(max(index, 0), group.windows.count - 1)
        guard from != to else { return }
        let selected = group.selectedWindow
        group.removeWindow(target)
        group.insertWindow(target, at: to)
        if let selected { group.selectedWindow = selected }
        refresh()
    }

    /// A new part, as a tab beside these (made the way File → New makes one).
    func newTab() {
        PartWindows.open(from: window) { NSDocumentController.shared.newDocument(nil) }
    }
}

/// Follows all the part windows and their tab groups, once for the whole app, and tells each window's `WindowChrome` its tabs and whether
/// it is awake. (Each window following all the others made every change cost their number three times over: 40 s with 90 parts open.)
///
/// Only the tabs used last are awake, with their panels and toolbar. SwiftUI keeps everything it draws in one table for the whole app,
/// which can't grow past 1 GB, and a window's panels and toolbar take 7 MB of it: the app went down with about 91 parts open.
@MainActor final class OpenTabs {
    static let shared = OpenTabs()
    /// How many of the tabs used last are kept as they were left, down to a folded list or a name typed halfway.
    static let keptAwake = 8

    private struct Weak<T: AnyObject> { weak var object: T? }
    private let chromes = NSHashTable<WindowChrome>.weakObjects()
    /// The windows, the one used last first.
    private var recent: [Weak<NSWindow>] = []
    /// Windows that are closing: they are still in their tab group while their close notification is sent, but are no tab any more.
    /// Held weakly, so a window that is gone is forgotten.
    private let closing = NSHashTable<NSWindow>.weakObjects()
    /// What is watched, each with the object it is on, held weakly: a new object can come at the address of one that is gone.
    private var groups: [ObjectIdentifier: (group: Weak<NSWindowTabGroup>, watches: [NSKeyValueObservation])] = [:]
    private var windows: [ObjectIdentifier: (window: Weak<NSWindow>, watches: [NSKeyValueObservation])] = [:]
    private var refreshIsDue = false
    /// Parts opening one after another (the ones that were open when the app quit) each come to the front for a moment. Until this time
    /// none that is new gets its panels: the one in front when they are all there does.
    private var settlesAt = ContinuousClock.now
    private var lastOpened: ContinuousClock.Instant?
    /// How often the groups were read (for the tests).
    private(set) var passes = 0

    private init() {
        // The group changes when a window joins or leaves it, and a window's tab group is a different object after that.
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification, NSWindow.willCloseNotification, .startPagesChanged] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                let window = note.object as? NSWindow
                MainActor.assumeIsolated {
                    let tabs = OpenTabs.shared
                    if name == NSWindow.willCloseNotification, let window { tabs.closing.add(window) }
                    if name == NSWindow.didBecomeKeyNotification, let window { tabs.chrome(of: window)?.cameToFront?() }
                    tabs.refresh()
                    tabs.refreshSoon()
                }
            }
        }
        // A window that comes on screen while the app is not the active one doesn't become the key window.
        NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                if let window, let chrome = OpenTabs.shared.chrome(of: window), !chrome.wasShown { OpenTabs.shared.refreshSoon() }
            }
        }
    }

    func add(_ chrome: WindowChrome) {
        chromes.add(chrome)
        let now = ContinuousClock.now
        if let lastOpened, now - lastOpened < .seconds(2) { settle(from: now) }
        lastOpened = now
        refresh()
    }

    private func settle(from now: ContinuousClock.Instant) {
        settlesAt = now + .milliseconds(400)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.41) { MainActor.assumeIsolated { OpenTabs.shared.refreshSoon() } }
    }

    private func chrome(of window: NSWindow) -> WindowChrome? { chromes.allObjects.first { $0.window === window } }

    /// On the next turn of the run loop, once for all that changes until then.
    private func refreshSoon() {
        guard !refreshIsDue else { return }
        refreshIsDue = true
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.refreshIsDue = false
                self.refresh()
            }
        }
    }

    /// Gives a window its panels and toolbar back, just before it is shown.
    func wake(_ window: NSWindow) {
        note(window)
        // Picked by hand, so there is nothing to wait for. (After Revert To a window has a new chrome, and for a moment the old one too.)
        for chrome in chromes.allObjects where chrome.window === window && !chrome.wasShown { chrome.wasShown = true }
        refresh()
    }

    private func note(_ window: NSWindow) {
        guard recent.first?.object !== window else { return }
        recent.removeAll { $0.object == nil || $0.object === window }
        recent.insert(Weak(object: window), at: 0)
    }

    /// Reads every group again: its windows, which is selected, and each window's title (a part gets its name when it is saved). The
    /// system's tab bar is hidden each time (see `SystemTabBar`).
    func refresh() {
        passes += 1
        var byGroup: [ObjectIdentifier: [(chrome: WindowChrome, window: NSWindow)]] = [:]
        for chrome in chromes.allObjects {
            // (A window that is closing keeps what it shows.)
            guard let window = chrome.window, !closing.contains(window) else { continue }
            let key = window.tabGroup.map { ObjectIdentifier($0) } ?? ObjectIdentifier(window)
            byGroup[key, default: []].append((chrome, window))
        }
        var shown: [(chrome: WindowChrome, window: NSWindow, tabs: [WindowChrome.Tab])] = [], selectedOnes: [NSWindow] = []
        var liveGroups = Set<ObjectIdentifier>(), liveWindows = Set<ObjectIdentifier>()
        for members in byGroup.values {
            let group = members[0].window.tabGroup
            // Every window of the group, in the group's order. (Not only the visible ones: a tab in the background is not visible.)
            let all = (group?.windows ?? [members[0].window]).filter { !closing.contains($0) }
            // A Start page is not a tab. (Unless nothing else is there.)
            let parts = all.filter { !StartPageWindows.contains($0.windowNumber) }
            let selected = group?.selectedWindow ?? members[0].window
            let tabs = (parts.isEmpty ? all : parts).map {
                WindowChrome.Tab(id: $0.windowNumber, title: $0.title, fileURL: $0.representedURL, selected: $0 === selected)
            }
            selectedOnes.append(selected)
            shown += members.map { ($0.chrome, $0.window, tabs) }
            if let group {
                liveGroups.insert(ObjectIdentifier(group))
                watch(group)
            }
            for w in all {
                liveWindows.insert(ObjectIdentifier(w))
                watch(w)
            }
        }
        groups = groups.filter { liveGroups.contains($0.key) }
        windows = windows.filter { liveWindows.contains($0.key) }

        for w in selectedOnes where !recent.prefix(selectedOnes.count).contains(where: { $0.object === w }) { note(w) }
        let kept = Array(recent.compactMap(\.object).filter { !closing.contains($0) }.prefix(Self.keptAwake))
        let settled = ContinuousClock.now >= settlesAt
        for (chrome, window, tabs) in shown {
            // (A tab behind another is not visible, nor is a window that is still being set up.)
            if !chrome.wasShown, settled, window.isVisible, selectedOnes.contains(window) { chrome.wasShown = true }
            let awake = chrome.wasShown
                && Self.staysAwake(ObjectIdentifier(window), selected: selectedOnes.map { ObjectIdentifier($0) }, recent: kept.map { ObjectIdentifier($0) },
                                   inUse: isInUse(window) || chrome.isBusy?() == true)
            if awake, chrome.tabs != tabs { chrome.tabs = tabs }
            if chrome.isAwake != awake { chrome.isAwake = awake }
        }
        SystemTabBar.hideSoon()
    }

    /// Whether a window keeps its panels: the one its group shows, those used last (`recent`, the last one first), and any that is in use.
    static func staysAwake<ID: Equatable>(_ window: ID, selected: [ID], recent: [ID], inUse: Bool) -> Bool {
        inUse || selected.contains(window) || recent.prefix(keptAwake).contains(window)
    }

    /// Something is open over the window (a sheet, a popover), or a text in it is being typed.
    private func isInUse(_ window: NSWindow) -> Bool {
        window.attachedSheet != nil || window.childWindows?.isEmpty == false || (window.firstResponder as? NSText)?.isEditable == true
    }

    private func watch(_ group: NSWindowTabGroup) {
        guard groups[ObjectIdentifier(group)]?.group.object !== group else { return }
        groups[ObjectIdentifier(group)] = (Weak(object: group), [
            group.observe(\.windows) { _, _ in Task { @MainActor in OpenTabs.shared.refreshSoon() } },
            group.observe(\.selectedWindow) { _, _ in Task { @MainActor in OpenTabs.shared.refreshSoon() } },
        ])
    }

    private func watch(_ window: NSWindow) {
        guard windows[ObjectIdentifier(window)]?.window.object !== window else { return }
        windows[ObjectIdentifier(window)] = (Weak(object: window), [
            window.observe(\.title) { _, _ in Task { @MainActor in OpenTabs.shared.refreshSoon() } },
            window.observe(\.representedURL) { _, _ in Task { @MainActor in OpenTabs.shared.refreshSoon() } },
        ])
    }
}

/// The pictures of the open parts, by window number, for the tab strip (every window's strip shows all the tabs).
@MainActor @Observable final class TabIcons {
    static let shared = TabIcons()
    var images: [Int: NSImage] = [:]
}

/// How many part windows are open, readable from any thread: the `newDocument:` closure of the DocumentGroup runs on an operation
/// queue, where asking AppKit for its windows crashes. Counted by the windows themselves (see `WindowSizeMemory`).
enum OpenParts {
    private static let count = OSAllocatedUnfairLock(initialState: 0)
    static var any: Bool { count.withLock { $0 > 0 } }
    static func opened() { count.withLock { $0 += 1 } }
    static func closed() { count.withLock { $0 = max(0, $0 - 1) } }
}

/// When the last part closes, the Start page comes back in its place, rather than leaving the app with no window. Not when what
/// closed was the Start page itself (closing it is how to have no window at all), nor while the app quits.
@MainActor enum StartAfterLastClose {
    /// Set once the app has agreed to quit: the windows closing then are not the user closing the last part.
    static var quitting = false

    nonisolated static func opensStart(closedWasStartPage: Bool, partsOpen: Bool, quitting: Bool) -> Bool {
        !closedWasStartPage && !partsOpen && !quitting
    }

    /// A part window closed. Checked a moment later, once a part that replaces it (a Start page closing as its part opens) is counted.
    static func partClosed(wasStartPage: Bool) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            MainActor.assumeIsolated {
                guard opensStart(closedWasStartPage: wasStartPage, partsOpen: OpenParts.any, quitting: quitting) else { return }
                NSDocumentController.shared.newDocument(nil)
            }
        }
    }
}

/// Opens part windows as tabs. A part opened from a button or a menu through SwiftUI's `newDocument` or `openDocument` comes as a
/// window of its own: only File → New (the system's own) joins the front window's tabs. So the window that comes up is joined to
/// the tab group of the window the part was opened from. (The new window is not known to the caller, so it is the one that
/// appears while `create` runs and a moment after.) A Start page, which is only a launcher, is closed once the part it started has opened.
@MainActor enum PartWindows {
    /// The window whose tabs the next part window is to join. A new window joins them the moment it is set up (see `adopt`), before it
    /// is on screen; the wait in `join` is the fallback for a window that did not.
    private static weak var pendingAnchor: NSWindow?

    /// Called by a part window as it is being set up: if a part was opened from `pendingAnchor`, this window joins its tabs now, while
    /// it is still hidden, so it never shows as a window of its own first.
    /// A part opened in a way that does not go through `open` (File → Open, the Start page's Open…, a file dropped on the Dock icon or
    /// opened from Finder) has no `pendingAnchor`: it joins the front part window's tabs all the same, so a part always opens as a tab.
    static func adopt(_ window: NSWindow) {
        guard anchorIsFree(for: window) else { return }
        let explicit = pendingAnchor
        guard let anchor = explicit ?? frontPartWindow(), anchor !== window else { return }
        pendingAnchor = nil
        if window.tabGroup !== anchor.tabGroup { anchor.addTabbedWindow(window, ordered: .above) }
        // A Start page is only a launcher: the part opened from it takes its place (`open` does this for the ones it knows about).
        if explicit == nil, StartPageWindows.contains(anchor.windowNumber) {
            DispatchQueue.main.async { [weak anchor] in anchor?.close() }
        }
    }

    private static func anchorIsFree(for window: NSWindow) -> Bool {
        window.tabbingMode != .disallowed && !window.isVisible
    }

    /// Runs `create`, which opens a part's window, and joins that window to `anchor`'s tabs (the front part window by default).
    static func open(from anchor: NSWindow? = nil, _ create: () -> Void) {
        let anchor = anchor ?? frontPartWindow()
        let before = Set(NSApp.windows.map(\.windowNumber))
        let closesAnchor = anchor.map { StartPageWindows.contains($0.windowNumber) } ?? false
        pendingAnchor = anchor
        create()
        join(after: before, to: anchor, closing: closesAnchor)
    }

    /// The same for something that opens the window asynchronously (opening a file).
    static func openAsync(from anchor: NSWindow? = nil, _ create: () async throws -> Void) async rethrows {
        let anchor = anchor ?? frontPartWindow()
        let before = Set(NSApp.windows.map(\.windowNumber))
        let closesAnchor = anchor.map { StartPageWindows.contains($0.windowNumber) } ?? false
        pendingAnchor = anchor
        try await create()
        join(after: before, to: anchor, closing: closesAnchor)
    }

    /// The front window that is one of the parts' (the Settings window and panels are not).
    static func frontPartWindow() -> NSWindow? {
        // The key or main window, and failing those (the app is not the active one) the frontmost of its windows.
        ([NSApp.keyWindow, NSApp.mainWindow].compactMap { $0 } + NSApp.orderedWindows).first {
            $0.isVisible && $0.styleMask.contains(.titled) && $0.tabbingMode == .preferred && $0.tabGroup != nil
        }
    }

    /// Joins the window that came up to `anchor`'s tabs; `closing`: the anchor was a Start page, which has done its job.
    private static func join(after before: Set<Int>, to anchor: NSWindow?, closing: Bool) {
        Task { @MainActor in
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(50))
                guard let new = NSApp.windows.first(where: { !before.contains($0.windowNumber) && $0.styleMask.contains(.titled) && $0.tabbingMode != .disallowed }) else { continue }
                if let anchor, new.tabGroup !== anchor.tabGroup { anchor.addTabbedWindow(new, ordered: .above) }
                new.makeKeyAndOrderFront(nil)
                if closing, let anchor, new !== anchor { anchor.close() }
                pendingAnchor = nil
                return
            }
            pendingAnchor = nil
        }
    }
}

/// Keeps the system's tab bar hidden. The bar is a titlebar accessory under the toolbar; hiding the accessory takes its row away
/// too. (`NSWindowTabGroup.isTabBarVisible` is read-only, and `toggleTabBar` does not hide the bar of a window with several tabs; it
/// is also one setting for all the app's windows, which every window toggling at once made flip back and forth.)
/// Every tab of a group has such an accessory, and the bar itself moves into the selected tab's: so each part window's accessory is
/// hidden whether the bar is in it yet or not, or its row comes back the moment another tab is picked. A window gets its accessory a
/// moment after it joins a group, so this runs again at those times; and should the system show an accessory again, it is hidden
/// again at once. The app adds no bottom accessory of its own to a part window, so every one there is the system's.
@MainActor enum SystemTabBar {
    /// The accessories being watched, so the system showing one again is undone straight away.
    /// Each with the accessory it is for, held weakly: a new accessory can come at the address of one that is gone.
    private static var watches: [ObjectIdentifier: (accessory: Weak<NSTitlebarAccessoryViewController>, observation: NSKeyValueObservation)] = [:]
    struct Weak<T: AnyObject> { weak var object: T? }

    /// The looks still to come, so that many changes in a row don't look at every window again for each of them.
    private static var due: Set<Double> = []
    private static var lastAsked = ContinuousClock.now

    static func hideSoon() {
        lastAsked = .now
        hideNow()
        for delay in [0.05, 0.2, 0.5] { hide(after: delay) }
    }

    private static func hide(after delay: Double) {
        guard due.insert(delay).inserted else { return }
        let asked = lastAsked
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            due.remove(delay)
            hideNow()
            if lastAsked > asked { hide(after: delay) }  // asked again meanwhile: once more, that long after
        }
    }

    static func hideNow() {
        var live = Set<ObjectIdentifier>()
        for window in NSApp.windows where window.styleMask.contains(.titled) && window.tabbingMode == .preferred {
            for accessory in window.titlebarAccessoryViewControllers where accessory.layoutAttribute == .bottom {
                let key = ObjectIdentifier(accessory)
                live.insert(key)
                if !accessory.isHidden { accessory.isHidden = true }
                if watches[key]?.accessory.object !== accessory {
                    let observation = accessory.observe(\.isHidden) { accessory, _ in
                        MainActor.assumeIsolated { if !accessory.isHidden { accessory.isHidden = true } }
                    }
                    watches[key] = (Weak(object: accessory), observation)
                }
            }
        }
        // Accessories that are gone (their window closed) are not watched any more.
        watches = watches.filter { live.contains($0.key) }
    }
}

/// Put in a document window's content: tells `chrome` which window it is in.
struct WindowChromeAttach: NSViewRepresentable {
    let chrome: WindowChrome

    func makeNSView(context: Context) -> NSView { Finder(chrome: chrome) }
    func updateNSView(_ view: NSView, context: Context) {}

    final class Finder: NSView {
        let chrome: WindowChrome
        init(chrome: WindowChrome) { self.chrome = chrome; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            guard let window else { return }
            chrome.attach(to: window)
        }
    }
}
/// Where the Help menu's links go, and what they say.
enum HelpLinks {
    /// SimplMaker's channel: Dimensions has none of its own.
    static let videos = URL(string: "https://www.youtube.com/@SimplMaker")!
    static let supportTitle = "Support SimplMaker’s Author on GitHub…"
}

/// Opens the GitHub Sponsors page of SimplMaker's author in the browser (from the Help menu).
struct SupportButton: View {
    static let url = URL(string: "https://github.com/sponsors/atlemo")!

    var body: some View {
        Button { NSWorkspace.shared.open(Self.url) } label: {
            HStack(spacing: DS.Spacing.space2) {
                Image(systemName: "heart.fill").font(.system(size: 11)).foregroundStyle(.pink)
                Text("Support this project").font(.system(size: 12))
            }
        }
        // The system's capsule button (shape on macOS 14+), with its own hover and press states.
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .padding(.horizontal, DS.Spacing.space4)
        .fixedSize()  // the accessory is as wide as the label, never squeezed
        .help("Sponsor SimplMaker on GitHub")
        .accessibilityLabel("Support this project")
        .accessibilityHint("Opens GitHub Sponsors in your browser")
    }
}

/// How wide the tab strip and its pills are, for a number of tabs in a window of a width. The strip takes at most a share of the
/// window (`budget`); its pills share that equally, up to `pillMax`. Below `pillMin` (the icon and about eight characters of the
/// title) a pill drops its title and is only its icon, as Safari's compact tabs do. The toolbar's tools are laid out in what the
/// strip leaves (see `DocumentWindow.toolRoom`), so they fold into menus sooner rather than run into the tabs.
struct TabStripLayout: Equatable {
    static let pillMax: CGFloat = 180
    static let pillMin: CGFloat = 104
    static let iconOnly: CGFloat = 32
    static let pillHeight: CGFloat = 26
    static let plusWidth: CGFloat = 28
    /// The track's padding around the pills, and the room between two pills.
    static let inset: CGFloat = 3
    static let spacing: CGFloat = 2

    /// The most the strip may take of a window `windowWidth` wide.
    static func budget(windowWidth: CGFloat) -> CGFloat { min(max(windowWidth * 0.34, 220), 720) }

    /// The menu of all the parts, there when not every part has a pill.
    static let moreWidth: CGFloat = 28

    let pillWidth: CGFloat
    let showsTitles: Bool
    /// How many parts have a pill. The others are in the menu: a strip as wide as all of them would take the window's whole title row,
    /// and the system would put it and every tool away in the toolbar's » menu.
    let shown: Int
    let showsMenu: Bool
    /// The whole strip: its track, the pills, the menu and the + button.
    let width: CGFloat

    init(count: Int, windowWidth: CGFloat) {
        let count = max(count, 1), n = CGFloat(count)
        let room = Self.budget(windowWidth: windowWidth) - 2 * Self.inset - Self.plusWidth
        let share = (room / n - Self.spacing).rounded(.down)
        showsTitles = share >= Self.pillMin
        pillWidth = showsTitles ? min(share, Self.pillMax) : Self.iconOnly
        let pill = pillWidth + Self.spacing, menu = Self.moreWidth + Self.spacing
        showsMenu = n * pill > room
        shown = showsMenu ? max(Int((room - menu) / pill), 1) : count
        width = 2 * Self.inset + CGFloat(shown) * pill + (showsMenu ? menu : 0) + Self.plusWidth
    }

    /// Which of `count` parts have a pill: the selected one, with its neighbours at both sides.
    func pills(selected: Int, of count: Int) -> Range<Int> {
        let n = min(shown, count)
        let first = min(max(selected - n / 2, 0), count - n)
        return first..<(first + n)
    }
}

/// The strip as the window toolbar's leading item, right of the window buttons. It draws its own track, so on macOS 26 the
/// toolbar's shared glass is not put behind it as well.
struct TabStripToolbarItem: ToolbarContent {
    let chrome: WindowChrome
    let layout: TabStripLayout

    var body: some ToolbarContent {
        if #available(macOS 26.0, *) {
            item.sharedBackgroundVisibility(.hidden)
        } else {
            item
        }
    }

    private var item: some ToolbarContent {
        ToolbarItem(id: "tabs", placement: .navigation) {
            if chrome.isAwake { WindowTabStrip(chrome: chrome, layout: layout) }
        }
    }
}

/// The open parts as a row of pills on a capsule track (Liquid Glass on macOS 26, the system's material before), and a + for a new
/// part. The current part's pill is raised; the others are plain, with a faint line between two of them. The raised pill slides to
/// the part picked. Each window shows the tabs of its own group, which the system keeps in its Window menu too.
struct WindowTabStrip: View {
    let chrome: WindowChrome
    let layout: TabStripLayout
    @Namespace private var raised
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: TabStripLayout.spacing) {
            pills
            if layout.showsMenu { AllPartsMenu(chrome: chrome) }
            NewPartButton(chrome: chrome)
        }
        .padding(TabStripLayout.inset)
        .floatingMaterial(in: Capsule())
        .fixedSize()
        .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.15), value: chrome.tabs)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Open Parts")
        .accessibilityAddTraits(.isTabBar)
    }

    private var pills: some View {
        let shown = layout.pills(selected: chrome.tabs.firstIndex(where: \.selected) ?? 0, of: chrome.tabs.count)
        return HStack(spacing: TabStripLayout.spacing) {
            ForEach(Array(chrome.tabs.enumerated())[shown], id: \.element.id) { i, tab in
                TabPill(tab: tab, index: i, chrome: chrome, layout: layout, raised: raised,
                        divided: Self.divided(tab, at: i, in: chrome.tabs))
            }
        }
    }

    /// Whether a faint line stands before the pill: not beside the raised one. While parts close a pill can still be drawn at the place it
    /// had, in a list that is shorter by now.
    static func divided(_ tab: WindowChrome.Tab, at i: Int, in tabs: [WindowChrome.Tab]) -> Bool {
        i > 0 && i <= tabs.count && !tab.selected && !tabs[i - 1].selected
    }
}

/// All the open parts by name, when the strip has no room for a pill for each.
private struct AllPartsMenu: View {
    let chrome: WindowChrome

    var body: some View {
        Menu {
            ForEach(chrome.tabs) { tab in
                // A toggle for its tick: a menu doesn't show a button's icon.
                Toggle(tab.title, isOn: Binding(get: { tab.selected }, set: { _ in chrome.select(tab.id) }))
            }
        } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: 11, weight: .medium))
                .frame(width: TabStripLayout.moreWidth, height: TabStripLayout.pillHeight)
                .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .foregroundStyle(.secondary)
        .help("All \(chrome.tabs.count) open parts")
        .accessibilityLabel("All Open Parts")
    }
}

/// The + at the end of the strip: a new part in a tab beside these, as File → New makes one.
private struct NewPartButton: View {
    let chrome: WindowChrome
    @State private var hovering = false

    var body: some View {
        Button { chrome.newTab() } label: {
            Image(systemName: "plus")
                .font(.system(size: 12, weight: .medium))
                .frame(width: TabStripLayout.plusWidth, height: TabStripLayout.pillHeight)
                .background { if hovering { Capsule().fill(Color.primary.opacity(0.07)) } }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .onHover { hovering = $0 }
        .help("Open a new part in a tab")
        .accessibilityLabel("New Part")
    }
}

/// One part in the strip: its icon and name in a pill, raised while it is the current part. Under the pointer the icon gives way to a
/// close button (the window's own close, so an unsaved part asks first), which keeps the pill the same size as the pointer comes and
/// goes. A pill can be dragged onto another to move it there.
private struct TabPill: View {
    let tab: WindowChrome.Tab
    let index: Int
    let chrome: WindowChrome
    let layout: TabStripLayout
    let raised: Namespace.ID
    /// A faint line at its leading edge, between it and the plain pill before it.
    let divided: Bool
    @State private var hovering = false
    @State private var dropTargeted = false
    @Environment(\.colorScheme) private var colorScheme

    /// What a dragged pill carries: its window's number, marked so other dragged text is not taken for a tab.
    private static let dragPrefix = "dimensions.tab:"

    var body: some View {
        HStack(spacing: 6) {
            iconOrClose
            if layout.showsTitles {
                Text(tab.title)
                    .font(.system(size: 12, weight: tab.selected ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, layout.showsTitles ? 8 : 0)
        .frame(width: layout.pillWidth, height: TabStripLayout.pillHeight)
        .foregroundStyle(tab.selected ? Color.primary : Color.secondary)
        .background { background }
        .overlay(alignment: .leading) {
            if divided {
                Rectangle().fill(Color.primary.opacity(0.14)).frame(width: 1, height: 14)
                    .offset(x: -(TabStripLayout.spacing + 1) / 2)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Capsule())
        .onHover { hovering = $0 }
        .onTapGesture { chrome.select(tab.id) }
        // Reachable from the keyboard with Keyboard Navigation on (activate-only: a click doesn't take focus from the viewport).
        // Space or Return selects the part, the arrow keys its neighbours. The focus ring is the one place the accent shows.
        .focusable(interactions: .activate)
        .platformFocusShape(Capsule())
        .onKeyPress(keys: [.space, .return]) { _ in
            chrome.select(tab.id)
            return .handled
        }
        .onKeyPress(.leftArrow) { selectNeighbour(-1) }
        .onKeyPress(.rightArrow) { selectNeighbour(1) }
        .help(tab.toolTip)
        .draggable(Self.dragPrefix + String(tab.id))
        .dropDestination(for: String.self) { items, _ in
            guard let item = items.first, item.hasPrefix(Self.dragPrefix), let id = Int(item.dropFirst(Self.dragPrefix.count)),
                  id != tab.id, chrome.tabs.contains(where: { $0.id == id }) else { return false }
            chrome.move(id, to: index)
            return true
        } isTargeted: { dropTargeted = $0 }
        .contextMenu {
            Button("Close Tab") { chrome.close(tab.id) }
            Button("Close Other Tabs") { chrome.closeOthers(than: tab.id) }.disabled(chrome.tabs.count < 2)
            Divider()
            Button("Move Tab to New Window") { chrome.moveToNewWindow(tab.id) }.disabled(chrome.tabs.count < 2)
        }
        // One element per part, in the strip's tab group: pressing it selects the part, and Close is a named action on every one.
        // (A tab role proper is not to be had from SwiftUI: the radio buttons of an accessibility representation take no press.)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(tab.selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityLabel(tab.title)
        .accessibilityHint(tab.toolTip == tab.title ? "" : tab.toolTip)
        .accessibilityAction { chrome.select(tab.id) }
        .accessibilityAction(named: "Close") { chrome.close(tab.id) }
    }

    /// The raised pill of the current part, which slides from pill to pill; a faint one under the pointer or a dragged pill.
    @ViewBuilder private var background: some View {
        if tab.selected {
            // Neutral, not the accent: a brighter capsule over the track, lifted by a soft shadow.
            Capsule()
                .fill(Color.white.opacity(colorScheme == .dark ? 0.16 : 0.85))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.12), radius: 1.5, y: 0.5)
                .matchedGeometryEffect(id: "raised", in: raised)
        } else if hovering || dropTargeted {
            Capsule().fill(Color.primary.opacity(0.07))
        }
    }

    /// The part's picture, tiny like a favicon (its file's icon, or a cube, until it has one); a close button under the pointer.
    @ViewBuilder private var iconOrClose: some View {
        if hovering {
            Button { chrome.close(tab.id) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(Color.primary.opacity(0.1)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Close \(tab.title)")
            .accessibilityLabel("Close \(tab.title)")
        } else {
            Group {
                if let image = TabIcons.shared.images[tab.id] {
                    Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                } else if let url = tab.fileURL {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().scaledToFit()
                } else {
                    Image(systemName: "cube").font(.system(size: 11)).foregroundStyle(.tertiary)
                }
            }
            .frame(width: 16, height: 16)
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .accessibilityHidden(true)
        }
    }

    private func selectNeighbour(_ step: Int) -> KeyPress.Result {
        let next = index + step
        guard chrome.tabs.indices.contains(next) else { return .ignored }
        chrome.select(chrome.tabs[next].id)
        return .handled
    }
}
#endif
