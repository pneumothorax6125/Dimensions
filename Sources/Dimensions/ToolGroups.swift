// Toolbar tool groups: each group shows the tools pinned to it as buttons, with the group's name
// underneath. The name opens the whole group, where any tool can be run, and pinned to the
// toolbar or unpinned, so the toolbar needn't grow as tools are added.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Which of a group's tools show as toolbar buttons (the rest are in the group's list), saved per
/// group as comma-separated tool ids. Nothing saved means the group's defaults.
struct ToolPins: Equatable {
    private(set) var ids: [String]

    /// The saved pins, keeping only tools the group still has.
    init(stored: String?, available: [String], defaults: [String]) {
        let saved = stored.map { $0.split(separator: ",").map(String.init) } ?? defaults
        var ids: [String] = []
        for id in saved where available.contains(id) && !ids.contains(id) { ids.append(id) }
        self.ids = ids
    }

    var stored: String { ids.joined(separator: ",") }
    func contains(_ id: String) -> Bool { ids.contains(id) }

    /// Pins the tool, or unpins it.
    mutating func toggle(_ id: String) {
        if let i = ids.firstIndex(of: id) { ids.remove(at: i) } else { ids.append(id) }
    }

    /// The groups whose defaults changed, with what they were. A group saved exactly as it came was never really chosen, so once
    /// (`adoptedKey`) it is given the new defaults; after that whatever is saved is the user's own, even when it is the same.
    static let formerDefaults: [String: [String]] = [
        "design.create": ["Extrude", "Revolve", "Sweep", "Loft"],
        "design.modify": ["Fillet", "Chamfer", "Hole", "Thread", "Shell", "Draft", "Project", "Move", "Scale", "Lay on Floor", "Combine", "Split Body"],
        "design.inspect": ["Measure", "Section Analysis"],
        "sketch.create": ["Lines", "Point", "Rectangles", "Circles", "Arcs", "Sketch Dimension"],
    ]
    static let adoptedKey = "toolbarDefaults2"

    static func adoptNewDefaults(_ store: UserDefaults = .standard) {
        guard !store.bool(forKey: adoptedKey) else { return }
        store.set(true, forKey: adoptedKey)
        for (group, former) in formerDefaults {
            let key = Preferences.toolbarPins(group)
            if let saved = store.string(forKey: key), Set(saved.split(separator: ",").map(String.init)) == Set(former) { store.removeObject(forKey: key) }
        }
    }
}

/// A tool in a toolbar group: its button when pinned, and its row in the group's list.
struct GroupTool: Identifiable {
    let id: String
    let title: String
    let icon: String
    var help: String
    var shortcut: String?
    /// What shows on hover: the help, with the tool's key after it unless the help already names it ("Fillet (F): …").
    var tooltip: String {
        guard let shortcut, !help.contains("(\(shortcut))") else { return help }
        return "\(help) (\(shortcut))"
    }
    /// A small label after the name in the group's list ("Experimental").
    var badge: String?
    var active = false
    var enabled = true
    /// Ways of doing it (a rectangle from two corners, or from its center). The button does the
    /// one used last; a small arrow beside it, or the chips in the group's list, pick another.
    var modes: [GroupTool] = []
    /// The modes are a submenu: the arrow beside the button and the row in the group's list open a list of them by name,
    /// rather than showing them as small icons.
    var modesAsMenu = false
    /// The button has nothing of its own to do: it opens the list of its modes (Import, Compare Size).
    var opensModes = false
    /// A menu beside the button, for more ways than a list of modes can hold (Hole's screws, inserts and magnets).
    var menu: AnyView?
    /// What the arrow says on hover; nil: "Choose how to draw the …".
    var arrowHelp: String?
    /// A popover the tool asks for (the offset distance, the list of constraints). It opens on the
    /// tool's button, or on the group's name while the tool isn't in the toolbar.
    var popover: ToolPopover?
    let action: () -> Void
}

struct ToolPopover {
    let isPresented: Binding<Bool>
    let content: AnyView
}

/// The toolbar lists open now, in the order they opened. The window behind them keeps the keyboard, so the view that gets Esc
/// closes the last one here before it means anything else (in a sketch it ended the tool, and the list stayed).
@MainActor enum OpenToolLists {
    private static var open: [(id: UUID, close: () -> Void)] = []

    static func opened(_ id: UUID, close: @escaping () -> Void) { closed(id); open.append((id, close)) }
    static func closed(_ id: UUID) { open.removeAll { $0.id == id } }
    /// False when none is open.
    static func closeLast() -> Bool {
        guard let last = open.popLast() else { return false }
        last.close()
        return true
    }
}

private struct ClosesOnEscape: ViewModifier {
    let close: () -> Void
    @State private var id = UUID()
    func body(content: Content) -> some View {
        content.onAppear { OpenToolLists.opened(id, close: close) }.onDisappear { OpenToolLists.closed(id) }
    }
}

private extension View {
    /// For the content of a toolbar's popover: Esc closes it.
    func closesOnEscape(_ close: @escaping () -> Void) -> some View { modifier(ClosesOnEscape(close: close)) }
}

/// A group of tools: the pinned ones as buttons, and the group's name underneath, which opens
/// the whole group.
struct ToolGroup: View {
    let title: String
    let tools: [GroupTool]
    private let defaults: [String]
    @AppStorage private var stored: String?
    @State private var listOpen = false
    /// A tool chosen in the list that asks for a popover: it runs once the list's popover has gone, so its own can open in its place.
    @State private var queued: (() -> Void)?
    /// How many of the pinned buttons the window has no room for, taken from the end. The group keeps
    /// at least one; the tools taken out are in the group's list, like any tool that isn't pinned.
    @Environment(\.toolTrim) private var trim
    /// See `ToolGroupSpec.holdsOut`.
    private let holdsOut: Int

    init(_ title: String, id: String, defaults: [String], tools: [GroupTool], holdsOut: Int = 0) {
        self.title = title
        self.tools = tools
        self.defaults = defaults
        self.holdsOut = holdsOut
        _stored = AppStorage(Preferences.toolbarPins(id))
    }

    init(_ spec: ToolGroupSpec) { self.init(spec.title, id: spec.id, defaults: spec.defaults, tools: spec.tools, holdsOut: spec.holdsOut) }

    private var pins: ToolPins { ToolPins(stored: stored, available: tools.flatMap { [$0.id] + $0.modes.map(\.id) }, defaults: defaults) }

    var body: some View {
        let pins = pins
        // A tool pinned as a whole, and any of its ways of working pinned on their own.
        let pinned = tools.flatMap { tool in (pins.contains(tool.id) ? [tool] : []) + tool.modes.filter { pins.contains($0.id) } }
        let shown = Array(pinned.dropLast(min(max(trim - holdsOut, 0), max(pinned.count - 1, 0))))
        let hidden = tools.filter { tool in !shown.contains { $0.id == tool.id } }
        let row = HStack(spacing: DS.Spacing.space1) {
            ForEach(shown) { tool in
                PinnedTool(tool: tool)
                    .contextMenu {
                        Button("Remove from Toolbar") { toggle(tool.id) }
                        Button("Show All \(title) Tools") { listOpen = true }
                    }
            }
        }
        .environment(\.toolTitles, false)
        if inline {
            // The native toolbar: the group is its own glass capsule, and its name (or, on a narrow window, only "…") comes
            // after its tools and opens the full list.
            HStack(spacing: DS.Spacing.space1) {
                row
                groupButton(hidden: hidden)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(title) tools")
        } else {
            VStack(spacing: 0) {
                row
                groupButton(hidden: hidden)
            }
        }
    }

    /// The group sits in the window's native toolbar: its tools and its name in one row.
    @Environment(\.toolGroupInline) private var inline

    /// The group's name: opens the whole group. It also carries the popovers of tools that aren't in the toolbar.
    private func groupButton(hidden: [GroupTool]) -> some View {
        groupPopovers(GroupLabel(title: title, chevron: true,
                                 highlighted: hidden.contains { $0.active }) { listOpen.toggle() }
            .toolTip("All \(title) tools. Pin the ones you use to the toolbar.")
            .tutorialSpot(anyOf: hidden.map(\.title), cornerRadius: DS.Radius.sm, outset: 1)  // a tool the tutorial wants, not pinned: its group
            .accessibilityLabel("\(title) tools"), hidden: hidden)
    }

    /// The group's full list, and the popovers of its tools that aren't in the toolbar, hung from `anchor`.
    private func groupPopovers<V: View>(_ anchor: V, hidden: [GroupTool]) -> some View {
        anchor
            .popover(isPresented: $listOpen, arrowEdge: ToolListMetrics.arrowEdge) {
                ScrollingList {
                    ToolGroupList(title: title, tools: tools, pins: pins, isDefault: stored == nil,
                                  run: run, toggle: toggle, restore: { stored = nil })
                }
                .environment(\.toolsOnTint, false)
                .environment(\.toolTitles, true)
                .closesOnEscape { listOpen = false }
                .onDisappear {
                    let action = queued
                    queued = nil
                    action?()
                }
            }
            .background {
                ForEach(hidden.filter { $0.popover != nil }) { tool in
                    Color.clear.toolPopover(tool.popover)
                }
            }
    }

    private func toggle(_ id: String) {
        var pins = pins
        pins.toggle(id)
        stored = pins.stored
    }

    /// Runs a tool from the list. The list closes first, so a popover the tool asks for can open
    /// in its place: that tool runs when the list's content goes away (`onDisappear` above).
    private func run(_ tool: GroupTool) {
        if tool.popover != nil {
            queued = tool.action
            listOpen = false
        } else {
            listOpen = false
            tool.action()
        }
    }
}

/// What a toolbar group is made of, so the toolbar and its compact forms list the same tools.
struct ToolGroupSpec: Identifiable {
    let title: String
    let id: String
    let defaults: [String]
    let tools: [GroupTool]
    /// How many tools every other group gives up in a narrower window before this one gives up its first.
    var holdsOut = 0

    /// The group as one section of the window's toolbar. `fromEnd`: how many groups are to the right of it.
    @MainActor func section(_ layout: ToolbarLayout, fromEnd: Int = 0) -> ToolSection {
        var section = ToolSection(id) {
            ToolGroup(self)
                .environment(\.toolTrim, layout.trim(fromEnd: fromEnd))
                .environment(\.toolGroupNames, layout.showsNames)
                .fixedSize()
        }
        section.isGroup = true
        return section
    }
}

extension [ToolGroupSpec] {
    @MainActor func sections(_ layout: ToolbarLayout) -> [ToolSection] {
        enumerated().map { $1.section(layout, fromEnd: count - 1 - $0) }
    }
}

/// How much room the toolbar's tools take, widest first: the groups with their names and pinned tools, giving up a
/// tool or two in each group to keep the names; then without the names, with one pinned tool fewer in each group at
/// a time (down to one in each); and last of all one menu holding the groups, with Sketch
/// or Finish Sketch still beside it.
///
/// Every group giving up a tool at once can leave a wide gap, so as many tools as fit in it come `back`: the last group's
/// first (Inspect), then those of the group before it.
enum ToolbarLayout: Hashable {
    case named(Int, back: Int = 0)
    case trimmed(Int, back: Int = 0)
    case single

    static let full = ToolbarLayout.trimmed(0)
    /// How many tools a group gives up before its name does.
    static let namedTrims = 0...2

    /// How many pinned tools a group leaves out, by its place from the end of the row.
    func trim(fromEnd place: Int) -> Int {
        switch self {
        case .named(let n, let back), .trimmed(let n, let back): n - min(max(back - place * n, 0), n)
        case .single: 0
        }
    }

    var showsNames: Bool { if case .named = self { true } else { false } }

    /// The first layout, widest first, that the measured widths say fits.
    static func fitting(_ room: CGFloat, widths: [ToolbarLayout: CGFloat]) -> ToolbarLayout {
        /// With every tool back that there is room for.
        func filled(_ layout: (Int) -> ToolbarLayout) -> ToolbarLayout {
            var back = 0
            while let width = widths[layout(back + 1)], room >= width { back += 1 }
            return layout(back)
        }
        for n in namedTrims {
            if let width = widths[.named(n)], room >= width { return filled { .named(n, back: $0) } }
        }
        var n = 0
        while let width = widths[.trimmed(n)] {
            if room >= width { return filled { .trimmed(n, back: $0) } }
            n += 1
        }
        return .single
    }

    /// The width of every layout with `layout` (trim, back), from its sections' own widths: `rows[n]` holds them with every group
    /// `n` tools short. `groups`: which of the sections are groups of tools.
    static func widths(_ rows: [[CGFloat]], groups: [Bool], layout: (Int, Int) -> ToolbarLayout) -> [ToolbarLayout: CGFloat] {
        var widths: [ToolbarLayout: CGFloat] = [:]
        let count = groups.filter { $0 }.count
        for n in rows.indices {
            for back in 0...(n * count) {
                let made = layout(n, back)
                var place = count, total: CGFloat = 0
                for (i, isGroup) in groups.enumerated() {
                    if isGroup { place -= 1 }
                    total += rows[isGroup ? made.trim(fromEnd: place) : n][i]
                }
                widths[made] = total
            }
        }
        return widths
    }
}

extension EnvironmentValues {
    /// How many pinned tools each toolbar group leaves out for want of room.
    @Entry var toolTrim = 0
    /// Tool groups sit in the window's native toolbar: one row each, no name under it (see `ToolGroup`).
    @Entry var toolGroupInline = false
    /// The toolbar has room for the groups' names beside their tools; without it only "…" is there, which opens the same list.
    @Entry var toolGroupNames = false
}

/// The rows of a tool menu: every tool, pinned or not. A tool with several ways of working
/// (a rectangle from corners or from its center) is a submenu of them.
private struct ToolMenuRows: View {
    let tools: [GroupTool]

    var body: some View {
        ForEach(tools) { tool in
            if let menu = tool.menu {
                Menu(tool.title) {
                    Button(tool.title) { run(tool) }
                    menu
                }
                .disabled(!tool.enabled)
            } else if tool.modes.isEmpty {
                Toggle(tool.title, isOn: Binding(get: { tool.active }, set: { _ in run(tool) }))
                    .disabled(!tool.enabled)
            } else {
                Menu(tool.title) {
                    ForEach(tool.modes) { mode in
                        Toggle(mode.title, isOn: Binding(get: { mode.active }, set: { _ in mode.action() }))
                    }
                }
                .disabled(!tool.enabled)
            }
        }
    }

    /// Runs a tool. The menu closes first, so a popover the tool asks for can open in its place.
    private func run(_ tool: GroupTool) {
        guard tool.popover != nil else { return tool.action() }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            tool.action()
        }
    }
}

private extension View {
    /// The popovers of tools that sit in a menu, which open on the menu's button.
    func toolPopovers(_ tools: [GroupTool]) -> some View {
        background {
            ForEach(tools.filter { $0.popover != nil }) { tool in
                Color.clear.toolPopover(tool.popover)
            }
        }
    }
}

/// The tool groups as one menu, for a window too narrow even for one tool in each: every tool of every group. The button the
/// workspace starts or ends with (Sketch, Finish Sketch) stays beside it. A tool that asks for a popover gets it on the menu's button.
struct ToolsMenu: View {
    /// A tool of no group that can wait in the menu (Select).
    var solo: GroupTool?
    let groups: [ToolGroupSpec]

    var body: some View {
        Menu {
            if let solo { ToolMenuRows(tools: [solo]) }
            ForEach(groups) { group in
                Section(group.title) { ToolMenuRows(tools: group.tools) }
            }
        } label: {
            Label("Tools", systemImage: "wrench.and.screwdriver")
        }
        .menuIndicator(.visible)
        .help("All the tools")
        .accessibilityLabel("Tools")
        .tutorialSpot(anyOf: tools.map(\.title), cornerRadius: DS.Radius.sm, outset: 1)  // the tool the tutorial wants is in here
        .toolPopovers(tools)
    }

    private var tools: [GroupTool] { (solo.map { [$0] } ?? []) + groups.flatMap(\.tools) }
}

/// A tool that stands alone (Select, Sketch), laid out like a group so its icon lines up with
/// theirs: the icon, and its name underneath, which runs it too.
struct SoloTool: View {
    let tool: GroupTool
    @Environment(\.toolGroupInline) private var inline

    var body: some View {
        VStack(spacing: 0) {
            PinnedTool(tool: tool).environment(\.toolTitles, false)
            if !inline {  // in the native toolbar no tool has its name under it
                GroupLabel(title: tool.title, chevron: false, highlighted: tool.active, fillsWhenHighlighted: false, action: tool.action)
                    .toolTip(tool.tooltip)
                    .accessibilityHidden(true)  // the button above says the same
            }
        }
    }
}

/// A group's name under its tools, with an arrow when it opens the group.
private struct GroupLabel: View {
    @Environment(\.accent) private var accent
    let title: String
    let chevron: Bool
    let highlighted: Bool
    /// Whether a highlighted label gets the soft fill: not the title of a tool whose icon already has one.
    var fillsWhenHighlighted = true
    let action: () -> Void
    @Environment(\.toolsOnTint) private var onTint
    @Environment(\.toolsInk) private var toolsInk
    @Environment(\.toolGroupInline) private var inline
    @Environment(\.toolGroupNames) private var named
    @State private var hovering = false

    private var ink: Color { onTint ? toolsInk : .primary }
    /// In the window's toolbar as high and as round as the tools beside it.
    private var shape: RoundedRectangle {
        inline ? RoundedRectangle(cornerRadius: DS.Chrome.item / 2) : RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Spacing.space1) {
                if !inline || named { Text(title).font(inline ? .body : .system(size: 11)).lineLimit(1).fixedSize() }
                if inline && !named {
                    Icon("ellipsis", size: 14, weight: .medium)  // "more": an arrow alone looks like the one of the tool before it
                } else if chevron {
                    Icon("chevron-down", size: inline ? 10 : 9, weight: .medium)
                }
            }
            .padding(.horizontal, inline && named ? DS.Spacing.space3 : ToolListMetrics.labelPadding)
            .frame(minHeight: inline ? DS.Chrome.item : ToolListMetrics.labelMinHeight)
            .foregroundStyle(highlighted && !onTint ? accent : ink.opacity(highlighted ? 1 : 0.8))
            .background(background, in: shape)
            .contentShape(Rectangle())
            .platformFocusShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }

    private var background: Color {
        if highlighted && fillsWhenHighlighted { return onTint ? toolsInk.opacity(0.24) : accent.opacity(0.16) }
        return hovering ? ink.opacity(onTint ? 0.14 : 0.07) : .clear
    }
}

/// A tool's button in the toolbar; a tool with several ways of working gets a small arrow beside
/// it to choose the way.
private struct PinnedTool: View {
    let tool: GroupTool
    @State private var modesOpen = false
    @Environment(\.toolsOnTint) private var onTint
    @Environment(\.toolsInk) private var toolsInk
    @Environment(\.accent) private var accent
    @Environment(\.toolGroupInline) private var inline
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    /// In the window's toolbar the tool and its arrow are one control: one capsule lights up behind both.
    private var fill: Color {
        guard inline else { return .clear }
        if tool.active { return onTint ? toolsInk.opacity(0.24) : accent.opacity(0.16) }
        return hovering && isEnabled && tool.enabled ? (onTint ? toolsInk : Color.primary).opacity(onTint ? 0.14 : 0.07) : .clear
    }

    var body: some View {
        if let menu = tool.menu {
            HStack(spacing: 0) {
                button(bare: inline)
                ToolMenuArrow(tool: tool, menu: menu)
                    .foregroundStyle(onTint ? toolsInk : Color.primary)
            }
            .padding(.trailing, inline ? DS.Spacing.space2 : 0)
            .background(fill, in: Capsule())
            .onHover { hovering = $0 }
        } else if tool.modes.isEmpty {
            button(bare: false)
        } else {
            HStack(spacing: 0) {
                button(bare: inline)
                Button { modesOpen = true } label: {
                    Icon("chevron-down", size: 10)
                        .frame(width: ToolListMetrics.arrowSize.width, height: ToolListMetrics.arrowSize.height)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(onTint ? toolsInk : Color.primary)
                .toolTip(tool.arrowHelp ?? "Choose how to draw the \(tool.title.lowercased())")
                .accessibilityLabel("\(tool.title) options")
                .popover(isPresented: $modesOpen, arrowEdge: ToolListMetrics.arrowEdge) {
                    Group {
                    if tool.modesAsMenu {
                        ModeList(tool: tool, isPinned: nil, togglePin: nil) { modesOpen = false; $0.action() }
                    } else {
                    HStack(spacing: DS.Spacing.space1) {
                        ForEach(tool.modes) { mode in
                            ToolButton(title: mode.title, icon: mode.icon, active: mode.active, help: mode.help) {
                                modesOpen = false
                                mode.action()
                            }
                        }
                    }
                    .environment(\.toolTitles, true)
                    .environment(\.toolsOnTint, false)
                    .padding(DS.Spacing.space3)
                    }
                    }
                    .closesOnEscape { modesOpen = false }
                }
            }
            .padding(.trailing, inline ? DS.Spacing.space2 : 0)
            .background(fill, in: Capsule())
            .onHover { hovering = $0 }
        }
    }

    private func button(bare: Bool) -> some View {
        ToolButton(title: tool.title, icon: tool.icon, active: tool.active, help: tool.tooltip, bare: bare) {
            if tool.opensModes { modesOpen = true } else { tool.action() }
        }
        .disabled(!tool.enabled)
        .toolPopover(tool.popover)
    }
}

/// The small arrow beside a tool that opens its menu.
private struct ToolMenuArrow: View {
    let tool: GroupTool
    let menu: AnyView

    var body: some View {
        Menu { menu } label: {
            Icon("chevron-down", size: 10)
                .frame(width: ToolListMetrics.arrowSize.width, height: ToolListMetrics.arrowSize.height)
                .contentShape(Rectangle())
        }
        .ribbonMenuStyle()
        .fixedSize()
        .disabled(!tool.enabled)
        .toolTip(tool.arrowHelp ?? "More ways to use \(tool.title)")
        .accessibilityLabel("\(tool.title) options")
    }
}

/// Everything in a group, opened from its name: click a tool to use it, or its pin to show it in
/// the toolbar or take it out.
private struct ToolGroupList: View {
    let title: String
    let tools: [GroupTool]
    let pins: ToolPins
    let isDefault: Bool
    let run: (GroupTool) -> Void
    let toggle: (String) -> Void
    let restore: () -> Void
    /// The row whose submenu is open: only ever one, and the pointer entering another row changes it at once.
    @State private var openSub: String?
    @State private var overSub = false
    @State private var generation = 0
    /// The row whose tool button has the keyboard. The system puts it on the first row as the list opens; the ring shows only once
    /// focus has moved from there (`focusMoved`), so opening the list with the mouse doesn't ring a row.
    @FocusState private var focusedRow: String?
    @State private var focusPlaced = false
    @State private var focusMoved = false

    /// The pointer came onto or left a row (`id`), or its submenu (`id` nil).
    private func hover(_ id: String?, row: GroupTool? = nil, entered: Bool) {
        generation += 1
        if let id { overSub = false; if entered { openSub = (row?.modes.isEmpty ?? true) ? nil : id } else { scheduleClose() } }
        else { overSub = entered; if !entered { scheduleClose() } }
    }

    /// Closes the open submenu a moment after the pointer has left the row and the submenu (the moment lets it cross the gap).
    private func scheduleClose() {
        let mine = generation
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            if mine == generation, !overSub { openSub = nil }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(tools) { tool in
                ToolGroupRow(tool: tool, pinned: pins.contains(tool.id), run: run, toggle: { toggle(tool.id) },
                             isPinned: pins.contains, togglePin: toggle, subOpen: openSub == tool.id,
                             onHover: { hover(tool.id, row: tool, entered: $0) }, onSubHover: { hover(nil, entered: $0) },
                             closeSub: { if openSub == tool.id { openSub = nil } },  // only its own: another row's popover dismissing must not close the new one
                             focus: $focusedRow, ringed: focusMoved && focusedRow == tool.id)
            }
            Divider().padding(.vertical, DS.Spacing.space3)
            HStack(alignment: .firstTextBaseline) {
                Text("Pinned tools show in the toolbar.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: DS.Spacing.space4)
                Button("Restore Defaults", action: restore)
                    .buttonStyle(.platformLink)
                    .font(.caption)
                    .disabled(isDefault)
            }
            .padding(.horizontal, DS.Spacing.space3)
        }
        .padding(DS.Spacing.space3)
        .frame(width: ToolListMetrics.listWidth)
        .onChange(of: focusedRow) { _, new in
            if focusPlaced { focusMoved = true } else if new != nil { focusPlaced = true }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(title) tools")
    }
}

/// A popover's content that scrolls when it is taller than the room (the iPad's long Modify list); on the Mac it is just the content.
private struct ScrollingList<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var height: CGFloat = 400
    @Environment(\.windowHeight) private var windowHeight

    var body: some View {
#if os(macOS)
        content
#else
        ScrollView {
            content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        // Never taller than the room the popover has below the toolbar: a taller one is cropped at the top and the bottom alike, and the
        // first tool cannot be reached. The rest scrolls.
        .frame(height: min(height, max(min(560, windowHeight - 270), 240)))
        .scrollBounceBehavior(.basedOnSize)
#endif
    }
}

/// Sizes of the lists the toolbar opens: roomy on the iPad, where a finger taps them.
enum ToolListMetrics {
#if os(macOS)
    /// The edge of the popover that carries its arrow: on the Mac `.bottom` opens it below the toolbar.
    static let arrowEdge = Edge.bottom
    /// Where a submenu's arrow sits: `.trailing` opens it to the right of its row.
    static let subArrowEdge = Edge.trailing
    static let rowHeight: CGFloat = 28
    static let smallButton: CGFloat = 22
    static let listWidth: CGFloat = 290
    static let labelMinHeight: CGFloat = 14
    static let toolMinWidth: CGFloat = 28
    static let toolMinHeight: CGFloat = 24
    static let titledToolPadding: CGFloat = DS.Spacing.space1
    static let labelPadding: CGFloat = DS.Spacing.space2
    static let arrowSize = CGSize(width: 12, height: 24)
#else
    /// On the iPad the edge names where the arrow sits on the popover, so `.top` opens it below the button.
    static let arrowEdge = Edge.top
    /// The same naming on the iPad: the arrow on the submenu's leading edge opens it to the right of its row (`.trailing` put it
    /// on the left, over the screen's edge, cut off).
    static let subArrowEdge = Edge.leading
    static let rowHeight: CGFloat = 52
    static let smallButton: CGFloat = 44
    static let listWidth: CGFloat = 360
    /// The group names and the arrows beside tools sit in a bar drawn 1.3 times bigger: 34 points here is 44 on the screen.
    static let labelMinHeight: CGFloat = 34
    static let toolMinWidth: CGFloat = 38
    static let toolMinHeight: CGFloat = 36
    static let titledToolPadding: CGFloat = 8
    static let labelPadding: CGFloat = 14
    static let arrowSize = CGSize(width: 24, height: 36)
#endif
}

private struct ToolGroupRow: View {
    @Environment(\.accent) private var accent
    let tool: GroupTool
    let pinned: Bool
    let run: (GroupTool) -> Void
    let toggle: () -> Void
    let isPinned: (String) -> Bool
    let togglePin: (String) -> Void
    /// Whether this row's submenu is open (the list decides), and the hover reports that decide it.
    let subOpen: Bool
    let onHover: (Bool) -> Void
    let onSubHover: (Bool) -> Void
    let closeSub: () -> Void
    /// The list's keyboard focus, which the row's tool button takes part in, and whether the row shows it.
    let focus: FocusState<String?>.Binding
    let ringed: Bool
    @State private var hovering = false

    private var rowShape: RoundedRectangle { RoundedRectangle(cornerRadius: DS.Radius.menuItem, style: .continuous) }

    var body: some View {
        Group {
            if tool.modesAsMenu && !tool.modes.isEmpty { submenuRow } else { plainRow }
        }
        // The row's own focus cue, in the accent (as the toolbar's buttons draw theirs); the pin and the chips keep the system's.
        .overlay { if ringed { rowShape.strokeBorder(accent.opacity(0.75), lineWidth: 2).allowsHitTesting(false) } }
    }

    /// A tool with ways of drawing it: its name, and a submenu of them that opens as the pointer rests on the row.
    private var submenuRow: some View {
        HStack(spacing: DS.Spacing.space2) {
            Button { onHover(true) } label: {
                HStack(spacing: DS.Spacing.space4) {
                    Icon(tool.icon, size: 16, renderedStroke: Icon.toolStroke).frame(width: 20)
                    Text(tool.title).lineLimit(1)
                    Spacer(minLength: DS.Spacing.space4)
                }
                .foregroundStyle(tool.active ? accent : .primary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused(focus, equals: tool.id)
            .focusEffectDisabled()  // the row draws the ring (`ringed`)
            Text(tool.shortcut ?? "")
                .foregroundStyle(.secondary)
                .frame(minWidth: 16)
                .accessibilityHidden(true)
            pinButton
            Icon("chevron-right", size: 10)
                .foregroundStyle(.secondary)
                .frame(width: 12)
        }
        .padding(.horizontal, DS.Spacing.space3)
        .frame(height: ToolListMetrics.rowHeight)
        .background(hovering || subOpen ? Color.primary.opacity(0.07) : .clear,
                    in: RoundedRectangle(cornerRadius: DS.Radius.menuItem, style: .continuous))
        .popover(isPresented: Binding(get: { subOpen }, set: { if !$0 { closeSub() } }), arrowEdge: ToolListMetrics.subArrowEdge) {
            ModeList(tool: tool, isPinned: isPinned, togglePin: togglePin) { closeSub(); run($0) }
                .onHover(perform: onSubHover)
                .closesOnEscape(closeSub)
                .interactiveDismissDisabled()  // a click on its own row counted as a click outside, and shut it for good
        }
        .onHover { hovering = $0; onHover($0) }
    }

    private var pinButton: some View {
        Button(action: toggle) {
            Image(systemName: pinned ? "pin.fill" : "pin")
                .font(.system(size: 11))
                .frame(width: ToolListMetrics.smallButton, height: ToolListMetrics.smallButton)
                .foregroundStyle(pinned ? accent : .secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .platformFocusShape(Circle())
        .help(pinned ? "Remove from the toolbar" : "Show in the toolbar")
        .accessibilityLabel(pinned ? "Unpin \(tool.title)" : "Pin \(tool.title)")
    }

    private var plainRow: some View {
        HStack(spacing: DS.Spacing.space2) {
            Button { run(tool) } label: {
                HStack(spacing: DS.Spacing.space4) {
                    Icon(tool.icon, size: 16, renderedStroke: Icon.toolStroke).frame(width: 20)
                    Text(tool.title).lineLimit(1)
                    if let badge = tool.badge {
                        Text(badge)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.85), in: Capsule())
                    }
                    Spacer(minLength: DS.Spacing.space4)
                }
                .foregroundStyle(tool.active ? accent : .primary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused(focus, equals: tool.id)
            .focusEffectDisabled()  // the row draws the ring (`ringed`)
            .disabled(!tool.enabled)
            .opacity(tool.enabled ? 1 : DS.opacityDisabled)
            .help(tool.tooltip)
            ForEach(tool.modes) { mode in
                ModeChip(tool: tool, mode: mode) { run(mode) }
            }
            if let menu = tool.menu { ToolMenuArrow(tool: tool, menu: menu) }
            Text(tool.shortcut ?? "")
                .foregroundStyle(.secondary)
                .frame(minWidth: 16)
                .accessibilityHidden(true)
            pinButton
        }
        .padding(.horizontal, DS.Spacing.space3)
        .frame(height: ToolListMetrics.rowHeight)
        .background(hovering ? Color.primary.opacity(0.07) : .clear, in: rowShape)
        .onHover { hovering = $0; onHover($0) }
    }
}

/// One way of working, as a small round button after its tool's name: only the glyph at rest, a soft fill under the pointer,
/// and the accent fill when it is the way in use.
private struct ModeChip: View {
    let tool: GroupTool
    let mode: GroupTool
    let action: () -> Void
    @Environment(\.accent) private var accent
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Icon(mode.icon, size: 14, renderedStroke: Icon.toolStroke)
                .frame(width: ToolListMetrics.smallButton, height: ToolListMetrics.smallButton)
                .background(fill, in: Circle())
                .foregroundStyle(mode.active ? accent : .primary)
                .contentShape(Circle())
                .platformFocusShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.smooth(duration: 0.18), value: hovering)
        .help(mode.help)
        .accessibilityLabel("\(tool.title), \(mode.title)")
        .accessibilityAddTraits(mode.active ? .isSelected : [])
    }

    private var fill: Color {
        if mode.active { return accent.opacity(0.16) }
        return hovering ? Color.primary.opacity(0.08) : .clear
    }
}

private extension View {
    /// Shows a tool's popover on this view, if it has one.
    @ViewBuilder func toolPopover(_ popover: ToolPopover?) -> some View {
        if let popover {
            self.popover(isPresented: popover.isPresented, arrowEdge: ToolListMetrics.arrowEdge) {
                popover.content.closesOnEscape { popover.isPresented.wrappedValue = false }
            }
        } else {
            self
        }
    }
}

extension View {
    /// The shape of the keyboard focus ring: the Mac draws one for a plain button; on the iPad it is left to the system.
    @ViewBuilder func platformFocusShape<S: Shape>(_ shape: S) -> some View {
        #if os(macOS)
        contentShape(.focusEffect, shape)
        #else
        self
        #endif
    }
}

#if os(macOS)
extension PrimitiveButtonStyle where Self == LinkButtonStyle {
    /// A link-looking button: the Mac's `.link`, and a plain one on the iPad.
    static var platformLink: LinkButtonStyle { .link }
}
#else
extension PrimitiveButtonStyle where Self == PlainButtonStyle {
    /// A link-looking button: the Mac's `.link`, and a plain one on the iPad.
    static var platformLink: PlainButtonStyle { PlainButtonStyle() }
}
#endif

extension View {
    /// A tick box on the Mac; the iPad's own switch.
    @ViewBuilder func platformCheckbox() -> some View {
        #if os(macOS)
        toggleStyle(.checkbox)
        #else
        self
        #endif
    }
}

/// A tool's ways of working, listed by name with their icons: what a pinned button's arrow and a group's submenu rows open.
private struct ModeList: View {
    let tool: GroupTool
    /// Whether a way of working is in the toolbar, and a way to put it there or take it out (nil: no pins).
    let isPinned: ((String) -> Bool)?
    let togglePin: ((String) -> Void)?
    let choose: (GroupTool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(tool.modes) { mode in
                ModeRow(mode: mode, pinned: isPinned?(mode.id), togglePin: togglePin.map { t in { t(mode.id) } }) { choose(mode) }
            }
        }
        .padding(DS.Spacing.space3)
        .frame(width: ToolListMetrics.listWidth)
        .environment(\.toolsOnTint, false)
    }
}

private struct ModeRow: View {
    let mode: GroupTool
    let pinned: Bool?
    let togglePin: (() -> Void)?
    let choose: () -> Void
    @Environment(\.accent) private var accent
    @State private var hovering = false

    var body: some View {
        HStack(spacing: DS.Spacing.space2) {
            Button(action: choose) {
                HStack(spacing: DS.Spacing.space4) {
                    Icon(mode.icon, size: 16, renderedStroke: Icon.toolStroke).frame(width: 20)
                    Text(mode.title).lineLimit(1)
                    Spacer(minLength: DS.Spacing.space4)
                }
                .foregroundStyle(mode.active ? accent : .primary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!mode.enabled)
            .opacity(mode.enabled ? 1 : DS.opacityDisabled)
            .help(mode.help)
            Text(mode.shortcut ?? "")
                .foregroundStyle(.secondary)
                .frame(minWidth: 16)
                .accessibilityHidden(true)
            if let pinned, let togglePin {
                Button(action: togglePin) {
                    Image(systemName: pinned ? "pin.fill" : "pin")
                        .font(.system(size: 11))
                        .frame(width: ToolListMetrics.smallButton, height: ToolListMetrics.smallButton)
                        .foregroundStyle(pinned ? accent : .secondary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(pinned ? "Remove from the toolbar" : "Show in the toolbar")
                .accessibilityLabel(pinned ? "Unpin \(mode.title)" : "Pin \(mode.title)")
            }
        }
        .padding(.horizontal, DS.Spacing.space3)
        .frame(height: ToolListMetrics.rowHeight)
        .background(hovering && mode.enabled ? Color.primary.opacity(0.07) : .clear,
                    in: RoundedRectangle(cornerRadius: DS.Radius.menuItem, style: .continuous))
        .onHover { hovering = $0 }
    }
}
