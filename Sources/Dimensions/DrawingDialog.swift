// File ▸ Drawing With Sizes: the page as it will be printed, and beside it the list of its sizes. A click on the part adds a size, a click
// on a number takes it off.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import CADKernel
import simd
import SwiftUI

struct DrawingDialog: View {
    @Bindable var model: DocumentModel
    @State private var part: PartDrawing?
    @State private var problem: String?
    /// The first of two points picked.
    @State private var first: Picked?
    /// A click that can mean more than one size.
    @State private var choices: [DrawingSize] = []

    struct Picked: Equatable { var view: DrawingView, spot: DrawingSpot }

    /// `part`: a drawing already made, for a test that looks at the window.
    init(model: DocumentModel, part: PartDrawing? = nil) {
        self.model = model
        _part = State(initialValue: part)
    }

    var body: some View {
        let page = part.map(model.drawingPage)
        HStack(spacing: 0) {
            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                if let part, let page {
                    DrawingSheetView(part: part, page: page, first: first) { clicked($0, part, page) }
                } else if let problem {
                    PanelMessage(problem).padding(DS.Spacing.windowMargin)
                } else {
                    VStack(spacing: DS.Spacing.space4) {
                        ProgressView().controlSize(.small)
                        Text("Drawing the part…").foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 680)
            Divider()
            side(page)
                .frame(width: 270)
        }
        .frame(height: 640)
        .task(id: model.drawnBodies) {
            // The part can change while this is open (Claude can work on it): the page follows.
            do {
                let made = try await model.makeDrawing()
                guard !Task.isCancelled else { return }
                part = made
                (first, choices, problem) = (nil, [], nil)
            } catch is CancellationError {
            } catch {
                part = nil
                problem = "The drawing could not be made. Check that no step of the part has a problem, then try again."
            }
        }
    }

    private func side(_ page: DrawingPage?) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space5) {
            Text("Drawing With Sizes").font(.headline)
            if !choices.isEmpty, let part {
                Text("Which size?")
                ForEach(choices) { c in
                    Button("\(c.kind.title): \(Self.value(c, part))") {
                        model.addToDrawing(c, on: part)
                        choices = []
                        first = nil
                    }
                }
            } else {
                Text(first == nil ? "Click an edge or a circle to add its size, or two points for the distance between them. Click a number to take it off."
                     : "Now click the second point, in the same view.")
                    .foregroundStyle(.secondary)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Spacing.space4) {
                    ForEach(page?.entries ?? []) { row($0) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Toggle("Show edges behind the part (dashed)", isOn: Binding(get: { !model.document.drawing.plain }, set: { on in
                model.mutate("Edges Behind the Part") { $0.drawing.plain = !on }
            }))
            Text("Only the bodies that are shown are drawn, without bolts and bodies for reference." + (page.map { " A4, scale \($0.scale.title)." } ?? ""))
                .font(.callout)
                .foregroundStyle(.tertiary)
            HStack {
                Button(first == nil && choices.isEmpty ? "Close" : "Cancel", role: .cancel) {
                    if first == nil && choices.isEmpty { model.showDrawing = false } else { (first, choices) = (nil, []) }
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Print…") { page.map(model.printDrawing) }
                    .disabled(page == nil)
                Button("Save PDF…") { page.map(model.saveDrawing) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(page == nil)
            }
        }
        .padding(DS.Spacing.windowMargin)
    }

    /// One size: an automatic one with a tick, an added one with a cross.
    @ViewBuilder private func row(_ e: DrawingPage.Entry) -> some View {
        HStack(alignment: .firstTextBaseline) {
            if e.added {
                words(e)
                Spacer(minLength: DS.Spacing.space4)
                Button { model.takeOffDrawing(e) } label: { Icon("x", size: 10) }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove \(e.title) \(e.value)")
                    .help("Take this size off the drawing")
            } else {
                Toggle(isOn: Binding(get: { e.state != .off }, set: { $0 ? model.putBackOnDrawing(e) : model.takeOffDrawing(e) })) { words(e) }
            }
        }
    }

    private func words(_ e: DrawingPage.Entry) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(e.value.isEmpty ? e.title : "\(e.title): \(e.value)")
            switch e.state {
            case .gone: Text("No longer on the part").font(.caption).foregroundStyle(.orange)
            case .bodyNotShown: Text("Its body is not on the page").font(.caption).foregroundStyle(.secondary)
            case .noRoom: Text("No room on the page").font(.caption).foregroundStyle(.secondary)
            case .shown, .off: EmptyView()
            }
        }
    }

    private static func value(_ s: DrawingSize, _ part: PartDrawing) -> String {
        guard case .between(_, _, let v)? = part.measure(s) else { return "" }
        return MeasureUnits(us: Preferences.unitSystemSetting.isUS).length(v)
    }

    private func clicked(_ hit: DrawingTargets.Hit?, _ part: PartDrawing, _ page: DrawingPage) {
        let targets = DrawingTargets(part, page)
        choices = []
        var found: [DrawingSize] = []
        switch hit {
        case .number(let id):
            if let e = page.entries.first(where: { $0.id == id }) { model.takeOffDrawing(e) }
            return
        case .edge(let view, let ref): found = targets.sizes(of: ref, in: view)
        case .point(let view, let spot, _):
            guard let a = first else { first = Picked(view: view, spot: spot); return }
            found = targets.sizes(from: a.spot, to: spot, in: view)
        case nil: break
        }
        if found.count == 1 { model.addToDrawing(found[0], on: part) }
        if found.count > 1 { choices = found }
        first = nil
    }
}

/// The page, white on grey, which a pinch enlarges.
private struct DrawingSheetView: NSViewRepresentable {
    let part: PartDrawing
    let page: DrawingPage
    let first: DrawingDialog.Picked?
    let click: (DrawingTargets.Hit?) -> Void

    func makeNSView(context: Context) -> DrawingScrollView { DrawingScrollView() }

    func updateNSView(_ view: DrawingScrollView, context: Context) {
        let sheet = view.sheet
        sheet.click = click
        if sheet.page != page {
            sheet.page = page
            sheet.targets = DrawingTargets(part, page)
            sheet.under = nil
            view.needsLayout = true
        }
        sheet.first = first
        sheet.needsDisplay = true
    }
}

final class DrawingScrollView: NSScrollView {
    let sheet = DrawingSheetNSView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        contentView = CenteringClipView()
        documentView = sheet
        drawsBackground = false
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        allowsMagnification = true
        minMagnification = 1
        maxMagnification = 10
    }

    required init?(coder: NSCoder) { nil }

    /// At its smallest the whole page is seen.
    override func layout() {
        super.layout()
        guard let size = sheet.page?.size else { return }
        let room = bounds.insetBy(dx: DS.Spacing.space6, dy: DS.Spacing.space6).size
        let scale = max(min(room.width / size.x, room.height / size.y), 0.1)
        let wanted = NSSize(width: size.x * scale, height: size.y * scale)
        if sheet.frame.size != wanted { sheet.setFrameSize(wanted) }
    }
}

/// Keeps a page smaller than the window in its middle.
private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var r = super.constrainBoundsRect(proposed)
        guard let page = documentView?.frame else { return r }
        if r.width > page.width { r.origin.x = page.midX - r.width / 2 }
        if r.height > page.height { r.origin.y = page.midY - r.height / 2 }
        return r
    }
}

final class DrawingSheetNSView: NSView {
    var page: DrawingPage?
    var targets: DrawingTargets?
    var first: DrawingDialog.Picked?
    var click: (DrawingTargets.Hit?) -> Void = { _ in }
    /// What the pointer is over.
    fileprivate(set) var under: DrawingTargets.Hit?

    private var scale: Double { page.map { bounds.width / $0.size.x } ?? 1 }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    private func hit(_ event: NSEvent) -> DrawingTargets.Hit? {
        let p = convert(event.locationInWindow, from: nil)
        // Six points on the screen, however far the page is enlarged.
        let reach = 6 / scale / (enclosingScrollView?.magnification ?? 1)
        return targets?.hit(SIMD2(p.x / scale, p.y / scale), reach: reach, after: first.map { ($0.view, $0.spot) })
    }

    override func mouseMoved(with event: NSEvent) {
        let now = hit(event)
        guard now != under else { return }
        under = now
        (now == nil ? NSCursor.arrow : .pointingHand).set()
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        under = nil
        NSCursor.arrow.set()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) { click(hit(event)) }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirty: NSRect) {
        guard let page, let c = NSGraphicsContext.current?.cgContext else { return }
        c.setFillColor(.white)
        c.fill(bounds)
        c.saveGState()
        defer { c.restoreGState() }
        c.scaleBy(x: scale, y: scale)
        let accent = NSColor.controlAccentColor.cgColor
        var marked: String?
        if case .number(let id)? = under { marked = id }
        page.draw(in: c, marked: marked, accent: accent)

        c.setStrokeColor(accent)
        c.setFillColor(accent)
        c.setLineWidth(0.8)
        if case .edge(let view, let ref)? = under, let line = targets?.line(of: ref, in: view), let start = line.first {
            c.move(to: CGPoint(x: start.x, y: start.y))
            for p in line.dropFirst() { c.addLine(to: CGPoint(x: p.x, y: p.y)) }
            c.strokePath()
        }
        func dot(_ p: SIMD2<Double>) { c.fillEllipse(in: CGRect(x: p.x - 0.9, y: p.y - 0.9, width: 1.8, height: 1.8)) }
        if case .point(_, _, let at)? = under { dot(at) }
        if let first, let at = targets?.place(of: first.spot, in: first.view) { dot(at) }
    }

    // VoiceOver reads the list beside the page; the page itself is a picture.
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func accessibilityLabel() -> String? { "The drawing: front, top and right side of the part" }
}
