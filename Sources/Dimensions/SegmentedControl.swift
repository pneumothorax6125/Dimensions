// One segmented control for the whole app: the system's own (a capsule whose chosen segment slides, in Liquid Glass on macOS 26).
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A row of segments, one selected: the tabs and the presets. A native segmented `Picker`, so the keyboard, VoiceOver, Reduce
/// Motion and the system's look come with it. A segment without an action ("Custom" while the settings match no preset) shows
/// where the settings are: picking it does nothing.
struct SegmentedRow: View {
    struct Item {
        var title: String
        var selected: Bool
        var action: (() -> Void)?
    }
    let items: [Item]
    /// Segments take the width they need (a control that sits in a toolbar) instead of sharing what is offered.
    var compact = false
    /// What the row chooses, for VoiceOver ("Direction", "Quality").
    var label: String?

    /// The chosen segment's index, or -1 (no segment has that tag) when none is chosen.
    private var selection: Binding<Int> {
        Binding(get: { items.firstIndex { $0.selected } ?? -1 },
                set: { i in if items.indices.contains(i) { items[i].action?() } })
    }

    var body: some View {
        Picker(label ?? "", selection: selection) {
            ForEach(items.indices, id: \.self) { i in
                Text(items[i].title).tag(i)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.large)  // the capsule track with a capsule for the chosen segment
        .frame(maxWidth: compact ? nil : .infinity)
        .fixedSize(horizontal: compact, vertical: false)
    }
}

/// A segmented control for the window's toolbar, where macOS shrinks a native picker to its toolbar size (the chosen capsule then
/// sits small in a wide band). The same look as the native one in content: a glass capsule track, the chosen segment a capsule
/// that fills it and slides to the next. One stop in the Tab loop; the arrow keys move the choice.
struct CapsuleSegmentedRow: View {
    let items: [SegmentedRow.Item]
    var label: String?

    @Namespace private var pill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var selectedIndex: Int? { items.firstIndex { $0.selected } }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items.indices, id: \.self) { i in segment(items[i]) }
        }
        .chromeGroup()
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.3), value: selectedIndex)
        .contentShape(Capsule())
        // A Tab stop only with keyboard navigation on, as a system button is: a click doesn't ring it.
        .focusable(interactions: .activate)
        .onKeyPress(.leftArrow) { step(-1) }
        .onKeyPress(.rightArrow) { step(1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label.map { Text($0) } ?? Text(""))
    }

    /// Picks the next segment that can be picked, to the left (-1) or right (1) of the chosen one.
    private func step(_ direction: Int) -> KeyPress.Result {
        var i = (selectedIndex ?? (direction > 0 ? -1 : items.count)) + direction
        while items.indices.contains(i) {
            if let action = items[i].action { action(); return .handled }
            i += direction
        }
        return .ignored
    }

    private func segment(_ item: SegmentedRow.Item) -> some View {
        Button { item.action?() } label: {
            Text(item.title)
                .font(.system(size: 13, weight: item.selected ? .semibold : .regular))
                .lineLimit(1)
                .padding(.horizontal, DS.Chrome.textPadding)
                .frame(minHeight: DS.Chrome.item)
                .background {
                    if item.selected {
                        // Neutral, not the accent: a lighter capsule over the track in a dark window, as the system draws it,
                        // and a darker one in a light window, where a white one cannot be told from the white track.
                        Capsule().fill(colorScheme == .dark ? Color.white.opacity(0.22) : Color.black.opacity(0.09))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.18 : 0), lineWidth: 0.5))
                            .matchedGeometryEffect(id: "pill", in: pill)
                    }
                }
                .hoverFill(in: Capsule(), enabled: !item.selected && item.action != nil)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityAddTraits(item.selected ? .isSelected : [])
    }
}

/// Stands in for a `Picker` with the segmented style: the same choices, through `SegmentedRow`.
struct SegmentedPicker<Value: Hashable>: View {
    let options: [Value]
    let title: (Value) -> String
    @Binding var selection: Value
    var compact = false
    var label: String?

    init(selection: Binding<Value>, options: [Value], compact: Bool = false, label: String? = nil, title: @escaping (Value) -> String) {
        self._selection = selection
        self.options = options
        self.compact = compact
        self.label = label
        self.title = title
    }

    var body: some View {
        SegmentedRow(items: options.map { option in
            SegmentedRow.Item(title: title(option), selected: option == selection) { selection = option }
        }, compact: compact, label: label)
    }
}

extension SegmentedPicker where Value: CaseIterable {
    init(selection: Binding<Value>, compact: Bool = false, label: String? = nil, title: @escaping (Value) -> String) {
        self.init(selection: selection, options: Array(Value.allCases), compact: compact, label: label, title: title)
    }
}
