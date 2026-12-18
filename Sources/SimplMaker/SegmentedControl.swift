// One segmented control for the whole app: a quiet track with the chosen segment as a white pill (the system's own look is grey in a dark window).
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A row of segments, one selected: the tabs and the presets. A segment without an action ("Custom") only shows where the
/// settings are, and is not something to click.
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

    @Namespace private var pill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var selectedIndex: Int? { items.firstIndex { $0.selected } }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in segment(item) }
        }
        .padding(2)
        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: DS.Radius.lg))
        .overlay { RoundedRectangle(cornerRadius: DS.Radius.lg).strokeBorder(Color.primary.opacity(0.1), lineWidth: 1) }
        // The pill slides to the chosen segment; with Reduce Motion it just moves there.
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: selectedIndex)
        // One stop in the keyboard loop, as a system segmented control is: the arrow keys move the choice.
        .contentShape(RoundedRectangle(cornerRadius: DS.Radius.lg))
        .focusable()
        .onKeyPress(.leftArrow) { step(-1) }
        .onKeyPress(.rightArrow) { step(1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label.map { Text($0) } ?? Text(""))
    }

    /// Picks the next segment that can be picked, to the left (-1) or right (1) of the chosen one.
    private func step(_ direction: Int) -> KeyPress.Result {
        let start = selectedIndex ?? (direction > 0 ? -1 : items.count)
        var i = start + direction
        while items.indices.contains(i) {
            if let action = items[i].action { action(); return .handled }
            i += direction
        }
        return .ignored
    }

    /// A segment with an action is a real button, so VoiceOver announces and presses it; one without is only a label. The
    /// buttons stay out of the Tab loop: the row is the one stop, and the arrows move along it.
    @ViewBuilder private func segment(_ item: Item) -> some View {
        if let action = item.action {
            Button(action: action) { face(item) }
                .buttonStyle(.plain)
                .focusable(false)
                .accessibilityAddTraits(item.selected ? .isSelected : [])
        } else {
            face(item).accessibilityAddTraits(item.selected ? .isSelected : [])
        }
    }

    private func face(_ item: Item) -> some View {
        Text(item.title)
            // In a tool row the text is as big as the tools' (13 pt, the Mac's control size): the iPad's default text is larger, and the
            // row is scaled up for a finger as well.
            .font(compact ? .system(size: 13) : nil)
            .lineLimit(1)
            .foregroundStyle(item.selected ? Color.black : item.action == nil ? Color.secondary.opacity(0.6) : Color.primary.opacity(0.85))
            .padding(.horizontal, compact ? 10 : 0)
            .frame(maxWidth: compact ? nil : .infinity, minHeight: DS.ControlHeight.large)
            .background {
                if item.selected {
                    RoundedRectangle(cornerRadius: DS.Radius.md).fill(Color.white)
                        .shadow(color: .black.opacity(0.18), radius: 1.5, y: 0.5)
                        .matchedGeometryEffect(id: "pill", in: pill)
                }
            }
            .contentShape(Rectangle())
    }
}

/// Stands in for a `Picker` with the segmented style: the same choices, with the white chosen segment.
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
