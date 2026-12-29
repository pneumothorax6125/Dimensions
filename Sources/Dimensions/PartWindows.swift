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

    private(set) var tabs: [Tab] = []
    /// This window's part is only a Start page (see `StartPageWindows`); kept here until the window is known.
    @ObservationIgnored private var isStartPage = false
    @ObservationIgnored private var pendingIcon: NSImage?
    @ObservationIgnored private weak var window: NSWindow?
    /// Windows that are closing: they are still in their tab group while their close notification is sent, but are no tab any more.
    /// Held weakly, so a window that is gone is forgotten.
    @ObservationIgnored private let closing = NSHashTable<NSWindow>.weakObjects()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var watches: [NSKeyValueObservation] = []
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
        observers.forEach(NotificationCenter.default.removeObserver)
        // The group changes when a window joins or leaves it, and a window's tab group is a different object after that.
        observers = [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification, NSWindow.willCloseNotification, .startPagesChanged].map {
            NotificationCenter.default.addObserver(forName: $0, object: nil, queue: .main) { [weak self] note in
                let closed = note.name == NSWindow.willCloseNotification ? note.object as? NSWindow : nil
                let front = note.name == NSWindow.didBecomeKeyNotification ? note.object as? NSWindow : nil
                MainActor.assumeIsolated {
                    if let closed { self?.closing.add(closed) }
                    if let self, let front, front === self.window { self.cameToFront?() }
                    self?.refresh()
                }
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.refresh() } }
            }
        }
        refresh()
    }

    /// Reads the group again and watches it: its windows, which is selected, and each window's title (a part gets its name when it
    /// is saved). The system's tab bar is hidden each time (see `SystemTabBar`).
    func refresh() {
        guard let window else { return }
        let group = window.tabGroup
        // Every window of the group, in the group's order. (Not only the visible ones: a tab in the background is not visible.)
        let all = (group?.windows ?? [window]).filter { $0 === window || !closing.contains($0) }
        // A Start page is not a tab. (Unless nothing else is there.)
        let parts = all.filter { !StartPageWindows.contains($0.windowNumber) }
        let windows = parts.isEmpty ? all : parts
        let selected = group?.selectedWindow ?? window
        let next = windows.map { Tab(id: $0.windowNumber, title: $0.title, fileURL: $0.representedURL, selected: $0 === selected) }
        if next != tabs { tabs = next }
        watches = []
        if let group {
            watches.append(group.observe(\.windows) { [weak self] _, _ in Task { @MainActor in self?.refresh() } })
            watches.append(group.observe(\.selectedWindow) { [weak self] _, _ in Task { @MainActor in self?.refresh() } })
        }
        for w in windows {
            watches.append(w.observe(\.title) { [weak self] _, _ in Task { @MainActor in self?.refresh() } })
            watches.append(w.observe(\.representedURL) { [weak self] _, _ in Task { @MainActor in self?.refresh() } })
        }
        SystemTabBar.hideSoon()
    }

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

    static func hideSoon() {
        hideNow()
        for delay in [0.05, 0.2, 0.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { hideNow() }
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

    let pillWidth: CGFloat
    let showsTitles: Bool
    /// The whole strip: its track, the pills and the + button.
    let width: CGFloat

    init(count: Int, windowWidth: CGFloat) {
        let n = CGFloat(max(count, 1))
        let room = Self.budget(windowWidth: windowWidth) - 2 * Self.inset - Self.plusWidth - Self.spacing * n
        let share = (room / n).rounded(.down)
        showsTitles = share >= Self.pillMin
        pillWidth = showsTitles ? min(share, Self.pillMax) : Self.iconOnly
        width = 2 * Self.inset + n * (pillWidth + Self.spacing) + Self.plusWidth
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
            WindowTabStrip(chrome: chrome, layout: layout)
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
        HStack(spacing: TabStripLayout.spacing) {
            ForEach(Array(chrome.tabs.enumerated()), id: \.element.id) { i, tab in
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
