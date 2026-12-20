// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import SwiftUI
import Testing
@testable import Dimensions

/// Controls drawn by hand still have to work for VoiceOver and the keyboard: each is read here the way VoiceOver reads it.
@Suite(.serialized) @MainActor struct ControlAccessibilityTests {
    /// One element as VoiceOver sees it. SwiftUI's elements answer the NSAccessibility methods but don't expose the protocol to
    /// Swift, so they are asked by name.
    struct AX {
        let object: NSObject
        private func get(_ key: String) -> Any? { object.value(forKey: key) }
        var role: String? { (get("accessibilityRole") as? NSAccessibility.Role)?.rawValue ?? get("accessibilityRole") as? String }
        var name: String? {
            [get("accessibilityLabel"), get("accessibilityTitle"), get("accessibilityValue")].compactMap { $0 as? String }.first { !$0.isEmpty }
        }
        var children: [AX] { (get("accessibilityChildren") as? [NSObject] ?? []).map(AX.init) }
        /// Calls one of the `accessibilityPerform…` methods, as VoiceOver does, and returns whether the element handled it.
        @discardableResult func perform(_ method: String) -> Bool {
            let selector = Selector(method)
            guard object.responds(to: selector) else { return false }
            typealias Perform = @convention(c) (AnyObject, Selector) -> Bool
            return unsafeBitCast(object.method(for: selector), to: Perform.self)(object, selector)
        }
    }

    /// Puts `view` in a window and returns its window, which the caller closes. SwiftUI only builds its accessibility tree once an
    /// assistive app asks for it, so the test says it is one, as VoiceOver does.
    private func show<V: View>(_ view: V, size: NSSize = NSSize(width: 400, height: 120)) async throws -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderFront(nil)
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        _ = window.contentView?.accessibilityHitTest(.zero)
        try await Task.sleep(for: .milliseconds(300))
        return window
    }

    /// The first element under `window` whose name is `name`.
    private func find(_ name: String, in window: NSWindow) -> AX? {
        var queue = [AX(object: window.contentView!)]
        while !queue.isEmpty {
            let next = queue.removeFirst()
            if next.name == name { return next }
            queue.append(contentsOf: next.children)
        }
        return nil
    }

    private func segmentedControl(in view: NSView) -> NSSegmentedControl? {
        if let control = view as? NSSegmentedControl { return control }
        for sub in view.subviews { if let found = segmentedControl(in: sub) { return found } }
        return nil
    }

    private static let button = NSAccessibility.Role.button.rawValue

    @Test func eachSegmentIsAButtonThatChoosesIt() async throws {
        var chosen: String?
        let window = try await show(SegmentedRow(items: [
            .init(title: "Studio", selected: true) { chosen = "Studio" },
            .init(title: "Daylight", selected: false) { chosen = "Daylight" },
        ]))
        defer { window.close() }
        let daylight = try #require(find("Daylight", in: window), "a segment VoiceOver can find")
        // The system's segmented control: each segment is a radio button, pressed with the AXPress action.
        #expect(daylight.role == NSAccessibility.Role.radioButton.rawValue, "a segment is announced as one of a set")
        let actions = daylight.object.value(forKey: "accessibilityActionNames") as? [NSAccessibility.Action] ?? []
        #expect(actions.contains(.press), "VoiceOver can press it")
        // AppKit carries the press out as a click with its own event loop, and that loop stops the main run loop when it
        // ends: in a test process that is the loop the tests run on, so the whole run ended there, as if all had passed.
        // The click is the control's own; what it calls is ours, so choose the segment the way the click does.
        let control = try #require(segmentedControl(in: window.contentView!), "the system's segmented control")
        control.selectedSegment = 1
        _ = control.sendAction(control.action, to: control.target)
        #expect(chosen == "Daylight")
    }

    @Test func theLightDialTurnsFromVoiceOver() async throws {
        final class Box { var bearing = 90.0 }
        let box = Box()
        let window = try await show(DirectionDial(bearing: Binding(get: { box.bearing }, set: { box.bearing = $0 }), reset: 0))
        defer { window.close() }
        let dial = try #require(find("Light direction", in: window))
        #expect(dial.perform("accessibilityPerformIncrement"), "VoiceOver can turn it")
        #expect(box.bearing == 95)
        dial.perform("accessibilityPerformDecrement")
        dial.perform("accessibilityPerformDecrement")
        #expect(box.bearing == 85)
    }

    @Test func theUnitHandleIsAPopUpButton() {
        let handle = UnitMenuHandle.Representable.HandleView()
        handle.current = .angle
        #expect(handle.isAccessibilityElement(), "VoiceOver can find it")
        #expect(handle.accessibilityRole() == .popUpButton)
        #expect(handle.accessibilityValue() as? String == "Angle (deg)", "it says which unit is chosen")
    }

    @Test func aTimelineItemIsAButtonThatSelectsItsFeature() async throws {
        var d = CADDocument()
        d.features = [Feature(id: "base", name: "Box", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "10", length: "10", height: "10")))]
        let model = DocumentModel(document: d)
        let window = try await show(TimelineBar(model: model).frame(width: 800), size: NSSize(width: 800, height: 60))
        defer { window.close() }
        let item = try #require(find("Box", in: window))
        #expect(item.role == Self.button)
        #expect(item.perform("accessibilityPerformPress"), "VoiceOver can press it")
        #expect(model.selectedFeature == "base")
    }
}
