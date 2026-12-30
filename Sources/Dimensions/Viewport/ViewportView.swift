// The 3D viewport: an MTKView subclass for input, wrapped for SwiftUI.
//
// Navigation (see README):
//   trackpad: two-finger scroll = pan, ⇧ = orbit, pinch = zoom, rotate = spin
//   mouse:    left-drag on empty space = orbit, right/middle-drag = pan, wheel = zoom
//   All of it can be changed in Settings → Navigation (see NavigationConfig).
//   click = select face/edge/profile (⌘ to add), ⇧-click = the whole part, Esc = clear selection
// In sketch mode, clicks go to the active sketch tool; see SketchSession.
//
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import CADKernel
import MetalKit
import SwiftUI
import SwiftUI

final class ViewportMTKView: MTKView, NSPopoverDelegate, NSTextFieldDelegate {
    /// Brings its own multisampled buffer and depth buffer (see `Renderer.fitPass`), so the view makes none.
    var renderer: Renderer?
    weak var model: DocumentModel?

    private var lastDrag: NSPoint?
    private var lastPoint: NSPoint?
    private var dragged = false
    /// Where the button went down: a press that wanders less than a few points is still a click.
    private var downPoint: NSPoint?
    /// The left button went down in the view itself, so its release is a click.
    private var pressedHere = false
    private var sketchDrag = false
    /// Drag-select in a sketch: where the drag began (nil when none is going) and the rectangle drawn for it.
    private var marqueeStart: NSPoint?
    private var marqueeAdditive = false
    private var marqueeView: MarqueeView?
    private var handleDrag = false {
        didSet {
            guard handleDrag != oldValue else { return }
            if handleDrag {
                // While an arrow is dragged the viewport takes the mouse at window level: a field or panel that
                // moves under the pointer must not strand the drag (it then stopped at some height).
                handleDragMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] event in
                    guard let self, self.handleDrag, event.window === self.window else { return event }
                    if event.type == .leftMouseDragged { self.mouseDragged(with: event) } else { self.mouseUp(with: event) }
                    return nil
                }
            } else if let m = handleDragMonitor {
                NSEvent.removeMonitor(m)
                handleDragMonitor = nil
            }
        }
    }
    private var handleDragMonitor: Any?
    /// A hole's move dot is being dragged.
    private var holeMoveDrag = false
    private var sectionDrag = false
    private var pathPlaneDrag = false
    private var planeResizeDrag = false
    /// The Move/Rotate manipulator: what it draws, the part under the pointer, and the drag in progress.
    private var manipulatorView: ManipulatorView?
    private var manipulatorLayout: ManipulatorLayout?
    private var manipulatorHover: ManipulatorPart?
    private var manipulatorDrag: ManipulatorDrag?
    /// The mouse went down on the toolbar strip (the view extends under it): the window is being dragged
    /// by it, so the view stays out of it until the button comes up.
    private var windowDrag = false
    private var labels: [EntityID: DimensionLabelView] = [:]
    private var glyphViews: [String: ConstraintGlyphView] = [:]
    private var mouseInside = false
    var showConstraints = true
    private var popover: NSPopover?
    private var popoverID: EntityID?
    /// The room the options bar was last laid out for, and the step it was for.
    private struct HUDRoom: Equatable { var feature: FeatureID, width: CGFloat }
    private var hudRoom: HUDRoom?
    /// The drag handles' sizes, typed beside their arrows, by slot (a hole has one for its depth, one for its diameter).
    private var handleFields: [Int: ValueField] = [:]
    /// The feature whose size each handle field shows, and the size it showed.
    private var handleFieldFeatures: [Int: (id: FeatureID, text: String)] = [:]
    private var seenHandleFieldReset = 0
    private var seenHandleFocusRequest = 0
    private var handlePreviewTask: Task<Void, Never>?
    /// Where Text tool input is typed, at the clicked spot, and the size field beside it.
    private var textEntryField: ValueField?
    private var textHeightField: ValueField?
    /// The text the typing box is changing (nil: a new text), to refill it when that changes.
    private var textEntryFor: EntityID?
    /// Options for the selected feature (Join/Cut, Flip, OK, Cancel), below the size field.
    private var featureHUD: SelfSizingHostingView<FeatureHUD>?
    /// The sketch Pattern tool's options (grid or circle, OK, Cancel), under its fields.
    private var patternHUD: SelfSizingHostingView<SketchPatternHUD>?
    /// Strength: the bar over the picked faces, and the marks on the held faces and the weights.
    private var strengthBar: SelfSizingHostingView<StrengthFaceBar>?
    private var strengthMarkViews: [String: NSHostingView<StrengthMarkView>] = [:]
    /// Typed values for the sketch step in progress (a line's length and angle, ...), beside the cursor.
    private var sketchPanel: SketchFieldPanel?
    private var sketchFields: [SketchInput: ValueField] = [:]
    private var sketchFieldOrder: [SketchInput] = []
    /// Beside the size fields: makes the value being typed a parameter.
    private var sketchParameterButton: NSButton?
    /// Holds the controls typed into or clicked (the handle's field and options, the sketch fields,
    /// the Text tool's box) above the floating panels, which cover the viewport's own subviews.
    private let controlsLayer = ControlsLayer()

    /// False while the view is disabled (the Start page is over it), so Tab skips it.
    /// The view cube, its turn arrows, the labels and the typing fields are controls of this view (and of the layer above the
    /// window's content), so hiding both takes them out of the Tab loop and the clicks too.
    var allowsFocus = true {
        didSet {
            guard allowsFocus != oldValue else { return }
            isHidden = !allowsFocus
            controlsLayer.isHidden = !allowsFocus
            if allowsFocus { needsDisplay = true }
        }
    }
    override var acceptsFirstResponder: Bool { allowsFocus }

    /// What waited for a click in the view at the last update: a tool, or the choice of a sketch plane.
    private var waitingFor: String?
    /// A tool that starts waiting for a click takes the keyboard, so Esc and Return reach it whatever had the keyboard before (a size
    /// field, or nothing at all in a new part). Only as it starts: a field clicked while it waits keeps the keyboard.
    func waiting(for tool: String?) {
        guard tool != waitingFor else { return }
        waitingFor = tool
        if tool != nil, allowsFocus, let window, window.firstResponder !== self { window.makeFirstResponder(self) }
    }

    /// Whether a point (in this view) is on the toolbar strip at the top, which drags the window.
    private func isOnToolbar(_ p: NSPoint) -> Bool { topInset > 0 && p.y < topInset }

    /// Only the strip under the toolbar moves the window; the rest of the view is for the model.
    override var mouseDownCanMoveWindow: Bool {
        guard let window else { return false }
        return isOnToolbar(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    /// The layer for controls, on top of the window's content. Its controls are placed in the
    /// viewport's coordinates (see fitControls). Called before each placement, so it stays on top
    /// as panels come and go. It sits beside the content view, in the window's frame view: AppKit
    /// doesn't support subviews added to a SwiftUI hosting view.
    @discardableResult
    private func raiseControls() -> NSView {
        guard let content = window?.contentView?.superview ?? window?.contentView else { return self }
        if controlsLayer.superview !== content || content.subviews.last !== controlsLayer {
            content.addSubview(controlsLayer, positioned: .above, relativeTo: nil)
        }
        return controlsLayer
    }

    /// Shrinks the layer to just around its controls, so it covers nothing else (a click beside them
    /// must reach the viewport or a panel). Its bounds start where they do, so they keep the
    /// viewport's coordinates.
    private func fitControls() {
        let shown = controlsLayer.subviews.filter { !$0.isHidden }
        guard let content = controlsLayer.superview, let first = shown.first else {
            controlsLayer.frame = .zero
            return
        }
        let area = shown.dropFirst().reduce(first.frame) { $0.union($1.frame) }
        let frame = convert(area, to: content)
        if controlsLayer.frame != frame { controlsLayer.frame = frame }
        if controlsLayer.bounds.origin != area.origin { controlsLayer.setBoundsOrigin(area.origin) }
    }

    // MARK: appearance

    /// While a sketch is open the background is tinted like drafting paper (a setting).
    var sketching = false
    /// The viewport is in a dark appearance. The labels over it pick their own colours from this, so
    /// they stay readable over the sketch paper whatever the window around them is doing.
    private(set) var isDark = false
    var sketchPaper = Preferences.SketchPaper.blue

    /// Picks viewport colours for light/dark mode and Increase Contrast.
    func applyAppearance() {
        guard let renderer else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        isDark = dark
        labels.values.forEach { $0.dark = dark }
        glyphViews.values.forEach { $0.dark = dark }
        renderer.palette = .make(dark: dark, increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,
                                 paper: sketching ? sketchPaper.color(dark: dark) : nil)
        let b = renderer.palette.background
        clearColor = MTLClearColor(red: Double(b.x), green: Double(b.y), blue: Double(b.z), alpha: 1)
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { controlsLayer.removeFromSuperview() } else if !controlsLayer.subviews.isEmpty { raiseControls() }
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(displayOptionsChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(becameKey), name: NSWindow.didBecomeKeyNotification, object: window)
            NotificationCenter.default.addObserver(self, selector: #selector(sightChanged),
                                                   name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        applyAppearance()
        if let m = sketchKeyMonitor { NSEvent.removeMonitor(m); sketchKeyMonitor = nil }
        if window != nil {
            sketchKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.forwardSketchKey(event) else { return event }
                return nil
            }
        }
    }

    private var sketchKeyMonitor: Any?
    private var pointerWasOverShortcuts = false

    /// Single-key sketch shortcuts (tool letters, Esc, ⌫) work wherever the keyboard focus happens to be: after a click in
    /// the browser, the Parameters list or a panel, the viewport is no longer the first responder and its own `keyDown`
    /// never saw the key. Text being edited keeps its keys.
    private func forwardSketchKey(_ event: NSEvent) -> Bool {
        guard let window, event.window === window, window.attachedSheet == nil, window.isKeyWindow,
              let session = model?.sketchSession, window.firstResponder !== self,
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        if let text = window.firstResponder as? NSText, text.isEditable || text.isFieldEditor { return false }
        if window.firstResponder is NSTextField { return false }
        let isTool = event.charactersIgnoringModifiers?.lowercased().first
            .flatMap { SketchTool.forKey($0, current: session.tool, lastMode: session.mode(of:)) } != nil
        let inList = window.firstResponder is NSTableView  // ⌫ there deletes the list's own row
        guard isTool || (!inList && [53, 51, 117].contains(event.keyCode)) || (session.pendingText == nil && Shortcuts.matches(.sketchPanel, event)) else { return false }
        window.makeFirstResponder(self)
        keyDown(with: event)
        return true
    }

    @objc private func displayOptionsChanged(_ note: Notification) { applyAppearance() }

    /// Out of sight (a tab behind another, a covered window) the view lets go of its picture's buffers; back in sight it draws anew.
    @objc private func sightChanged(_ note: Notification) {
        if window?.occlusionState.contains(.visible) == true { needsDisplay = true } else { letGoOfBuffers() }
    }

    private func letGoOfBuffers() {
        renderer?.releaseViewSizedTextures()
        guard kept == nil, drawableSize.width > 1 else { return }
        // The view holds on to its last frame's picture until the next one, so it gets a next one, with nothing drawn in it.
        drawsNothing = true
        draw()
        drawsNothing = false
        // And its layer keeps the picture it shows, with the one it would show next: the second one goes. (The first stays, 34 MB for a
        // window that fills a 4K screen. Never set the layer's `contents`: it shows nothing any more from then on, whatever is drawn.)
        kept = (drawableSize, autoResizeDrawable)
        autoResizeDrawable = false
        drawableSize = CGSize(width: 1, height: 1)
        releaseDrawables()
        needsDisplay = false
    }

    /// The size of the view's pictures before it let go of them, and whether that followed the view's own.
    private var kept: (size: CGSize, follows: Bool)?
    private var drawsNothing = false

    /// Takes the pictures up again, for a frame that is about to be drawn.
    private func takeUpBuffers() {
        guard let kept else { return }
        self.kept = nil
        drawableSize = kept.size
        autoResizeDrawable = kept.follows
    }

    /// Behind another tab nothing is drawn: it is once the tab is picked. (A picture asked for is.)
    private var isBehindAnotherTab: Bool {
        guard let window, let group = window.tabGroup, group.windows.count > 1, group.selectedWindow !== window else { return false }
        return renderer?.captureHandler == nil && renderer?.rawCaptureHandler == nil && !window.occlusionState.contains(.visible)
    }

    /// The tab is picked: it draws now, before the window is on screen, as its last picture is gone.
    @objc private func becameKey(_ note: Notification) { if kept != nil { needsDisplay = true } }

    private var letsGoSoon = false
    /// The same after a frame drawn out of sight (a part opened or changed behind another tab): nothing says that the view went out of
    /// sight, as it never was in it. A second later, so that several such frames in a row share their buffers.
    private func letGoSoonIfOutOfSight() {
        guard !letsGoSoon, window?.occlusionState.contains(.visible) != true else { return }
        letsGoSoon = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.letsGoSoon = false
                if self.window?.occlusionState.contains(.visible) != true { self.letGoOfBuffers() }
            }
        }
    }
    override var isFlipped: Bool { true }  // origin top-left, like the ID texture

    /// How much of the view the floating panels cover: left, right, and at the bottom (timeline, status).
    /// A change glides (see `shownInsets`), so hiding a panel slides the picture to the middle of the new free space
    /// along with the panel, instead of jumping.
    var panelInsets: (left: CGFloat, right: CGFloat, bottom: CGFloat) = (0, 0, 0) {
        didSet {
            guard panelInsets != oldValue else { return }
            glideInsets(to: panelInsets)
        }
    }

    /// The insets the camera is centred on right now: `panelInsets`, or on the way to them.
    private var shownInsets: (left: CGFloat, right: CGFloat, bottom: CGFloat) = (0, 0, 0)
    /// How far the ribbon reaches down from the top of the window (see `ViewportView.chromeTop`): the camera centres under it, and
    /// the view cube sits below it.
    var chromeTop: CGFloat = 0 {
        didSet {
            guard chromeTop != oldValue else { return }
            updateCameraInsets()
            needsLayout = true
        }
    }
    private var insetAnimation: Task<Void, Never>?
    /// Whether a frame has been drawn, so the first insets (the window opening) are taken at once.
    private var hasDrawn = false

    private func glideInsets(to goal: (left: CGFloat, right: CGFloat, bottom: CGFloat)) {
        insetAnimation?.cancel()
        insetAnimation = nil
        let start = shownInsets
        if !hasDrawn || window == nil || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            shownInsets = goal
            needsDisplay = true
            return
        }
        let began = Date()
        let duration = DS.Duration.base
        insetAnimation = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let t = CGFloat(min(Date().timeIntervalSince(began) / duration, 1))
                let e = 1 - (1 - t) * (1 - t)  // ease out, like the panels
                self.shownInsets = (start.left + (goal.left - start.left) * e,
                                    start.right + (goal.right - start.right) * e,
                                    start.bottom + (goal.bottom - start.bottom) * e)
                self.needsDisplay = true
                if t >= 1 { break }
                await FramePace.next(on: self.window?.screen)
            }
            if !Task.isCancelled { self?.insetAnimation = nil }
        }
    }

    /// Points our window covers at the top (the toolbar, which the view extends under).
    private var topInset: CGFloat {
        guard let window else { return 0 }
        let frame = convert(bounds, to: nil)  // window coordinates, origin bottom-left
        return max(0, frame.maxY - window.contentLayoutRect.maxY)
    }

    /// Centres the camera on the part of the view the panels and toolbar leave uncovered.
    func updateCameraInsets() {
        guard let renderer, bounds.width > 1, bounds.height > 1 else { return }
        let w = bounds.width, h = bounds.height
        let top = min(max(topInset, chromeTop), h * 0.3)
        // Where the picture is centred follows the gliding insets; how big a fit makes it uses the final ones.
        let sl = min(shownInsets.left, w * 0.45), sr = min(shownInsets.right, w * 0.45), sb = min(shownInsets.bottom, h * 0.3)
        renderer.camera.centerShift = SIMD2(Float((sl - sr) / w), Float((sb - top) / h))
        let left = min(panelInsets.left, w * 0.45), right = min(panelInsets.right, w * 0.45)
        let bottom = min(panelInsets.bottom, h * 0.3)
        renderer.camera.visibleFraction = SIMD2(Float((w - left - right) / w), Float((h - top - bottom) / h))
    }

    var viewAspect: Float { Float(bounds.width / max(bounds.height, 1)) }

    /// Brings a box into view. A view that was only just made (a tab shown for the first time, whose part is long built) has no size
    /// yet, and fitted to nothing the part was a speck: then this waits for the first frame.
    func fitCamera(min lo: SIMD3<Float>, max hi: SIMD3<Float>) {
        guard bounds.width > 1, bounds.height > 1 else {
            waitingFit = (lo, hi)
            return
        }
        waitingFit = nil
        updateCameraInsets()
        renderer?.camera.fit(min: lo, max: hi, aspect: viewAspect)
    }

    fileprivate var waitingFit: (min: SIMD3<Float>, max: SIMD3<Float>)?

    override func draw(_ dirtyRect: NSRect) {
        guard !drawsNothing, !isBehindAnotherTab else { return }
        takeUpBuffers()
        if let waitingFit { fitCamera(min: waitingFit.min, max: waitingFit.max) }
        updateCameraInsets()
        updateSketchGrid()
        syncSketchScale()
        pickAgainAfterMove()
        renderer?.draw(in: self)
        letGoSoonIfOutOfSight()
        hasDrawn = true
        updateLabels()
        updateSketchRulers()
        layoutViewCube()
    }

    /// The picture of what the view shows now (what is drawn in it, not the panels and buttons over it), as PNG data at
    /// the view's full pixel size. Draws one frame for it; nil if the frame could not be read. With `frames` above 1
    /// the picture is made from that many, each shifted by a part of a pixel and with its own sample patterns, and
    /// averaged: smooth edges, and the soft shadows and occlusion of the Render view lose their grain.
    func exportPNG(frames: Int = 1, _ done: @escaping @MainActor @Sendable (Data?) -> Void) {
        guard let renderer else { done(nil); return }
        if frames <= 1 {
            framebufferOnly = false  // the drawable is read back, which a view that only displays it does not allow
            renderer.captureHandler = done
            draw(bounds)
            framebufferOnly = true
            if let unused = renderer.captureHandler {  // nothing was drawn (the view has no size)
                renderer.captureHandler = nil
                unused(nil)
            }
            return
        }
        Task { @MainActor [weak self] in
            done(await self?.exportImage(.png, transparent: false, frames: frames))
        }
    }

    /// `frames` pictures of the view, each shifted by a part of a pixel (none for a single one) and with its own sample patterns,
    /// averaged, as BGRA bytes. With `matte` the backdrop is that colour and the Render view's floor and effects over it are left out
    /// (see `Renderer.matte`). The pictures are drawn into a view of the same size that nobody sees, from the renderer's state as the
    /// view on screen left it, so nothing of them flashes in the view. Every one is drawn as `shot` says, whatever the view does
    /// between them. Nil if a frame could not be read, or the task was cancelled.
    private func captureFrames(_ frames: Int, matte: SIMD3<Float>? = nil, shot: Shot, progress: (Double) -> Void = { _ in }) async
        -> (bytes: [UInt8], width: Int, height: Int)? {
        guard let renderer, shot.pixels.width >= 1, shot.pixels.height >= 1 else { return nil }
        // A traced preview is made as large as the dialog shows it: every pixel costs as much as one of the picture's.
        let pixels = shot.preview && renderer.tracesExports ? Self.previewPixels(of: shot.pixels) : shot.pixels
        let glowReach = Float(pixels.width / shot.pixels.width)
        let hidden = MTKView(frame: bounds, device: renderer.device)
        hidden.colorPixelFormat = Renderer.colorFormat
        hidden.framebufferOnly = false
        hidden.autoResizeDrawable = false
        hidden.isPaused = true
        hidden.enableSetNeedsDisplay = true
        let window = NSWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hidden
        ViewportSnapshot.pin(hidden, width: Int(pixels.width), height: Int(pixels.height))
        defer { withExtendedLifetime(window) {} }
        // The Ray Traced quality exports one picture path traced to the end (its samples already spread over each pixel), each
        // export with its own sample patterns. The quality says how many samples rather than how many pictures.
        var frames = frames
        var export: Renderer.TraceExport?
        /// Draws one frame into the hidden view as the picture is to be, and leaves the renderer as it was for the view on screen.
        func draw(shift: SIMD2<Float>, number: Int) {
            // Nothing is picked or pointed at in a saved picture; in the view it stays as it is.
            let live = (renderer.camera, renderer.renderSettings), lit = (renderer.hovered, renderer.hoverGroup, renderer.selected)
            (renderer.camera, renderer.renderSettings) = (shot.camera, shot.settings)
            (renderer.hovered, renderer.hoverGroup, renderer.selected) = (0, [], [])
            renderer.matte = matte
            renderer.jitter = shift
            renderer.frameNumber = Float(number)
            renderer.traceExport = export
            renderer.glowReach = glowReach
            renderer.draw(in: hidden)  // all of it before anything else can draw with these set
            renderer.glowReach = 1
            renderer.traceExport = nil
            renderer.matte = nil
            renderer.jitter = .zero
            renderer.frameNumber = 0
            (renderer.hovered, renderer.hoverGroup, renderer.selected) = lit
            (renderer.camera, renderer.renderSettings) = live
        }
        if renderer.tracesExports {
            let samples = shot.preview ? Renderer.previewTraceSamples : Renderer.exportTraceSamples(frames: frames)
            frames = 1
            exportSeed &+= 1
            guard let job = renderer.makeTraceJob(sharing: exportTracer) else { return nil }
            exportTracer = job.tracer
            export = Renderer.TraceExport(samples: samples, seed: exportSeed, job: job, preview: shot.preview)
            // The first frame hands over the scene (a fresh view's first drawables may be slow to come).
            for _ in 0..<5 where job.frame == nil {
                draw(shift: .zero, number: 0)
                if job.frame == nil { try? await Task.sleep(for: .milliseconds(40)) }
            }
            renderer.holdsTracing = true
            let traced = await job.run(samples: samples, progress: progress)
            renderer.holdsTracing = false
            needsDisplay = true  // it goes on with its own picture
            renderer.noteExport(job)
            guard traced else { return nil }
        }
        let sum = FrameSum()
        var size = (w: 0, h: 0)
        for i in 0..<max(frames, 1) {
            guard !Task.isCancelled else { return nil }
            var shift = SIMD2<Float>.zero
            if frames > 1 {
                // A low-discrepancy spread of shifts (Halton 2 and 3) over one pixel.
                func halton(_ index: Int, _ base: Int) -> Float {
                    var f: Float = 1, r: Float = 0, n = index + 1
                    while n > 0 { f /= Float(base); r += f * Float(n % base); n /= base }
                    return r
                }
                shift = SIMD2((halton(i, 2) - 0.5) * 2 / Float(pixels.width), (halton(i, 3) - 0.5) * 2 / Float(pixels.height))
            }
            // A frame of another size, or none (a fresh view's first drawables may be slow to come), is drawn again.
            var frame: ([UInt8], Int, Int)?
            for _ in 0..<5 {
                frame = await withCheckedContinuation { continuation in
                    renderer.rawCaptureHandler = { continuation.resume(returning: $0) }
                    draw(shift: shift, number: i)
                    if let unused = renderer.rawCaptureHandler {  // nothing was drawn
                        renderer.rawCaptureHandler = nil
                        unused(nil)
                    }
                }
                if let frame, frame.1 == Int(pixels.width), frame.2 == Int(pixels.height) { break }
                frame = nil
                try? await Task.sleep(for: .milliseconds(40))
            }
            guard let (bytes, w, h) = frame else { break }
            guard await sum.add(bytes) else { break }
            size = (w, h)
            if export == nil { progress(Double(i + 1) / Double(frames)) }
        }
        guard !Task.isCancelled, let bytes = await sum.average() else { return nil }
        return (bytes, size.w, size.h)
    }

    /// What an export takes a picture of, as it was when it started: the view may turn, change size or quality meanwhile.
    private struct Shot {
        var camera: Camera
        var settings: RenderSettings?
        var pixels: CGSize
        var preview: Bool
    }

    /// Adds up the frames of a picture, away from the main thread: there are tens of millions of numbers in each.
    private actor FrameSum {
        private var sum: [Float] = []
        private var count = 0

        /// False for a frame of another size than the ones before.
        func add(_ bytes: [UInt8]) -> Bool {
            if sum.isEmpty { sum = [Float](repeating: 0, count: bytes.count) }
            guard bytes.count == sum.count else { return false }
            for k in 0..<bytes.count { sum[k] += Float(bytes[k]) }
            count += 1
            return true
        }

        func average() -> [UInt8]? {
            guard count > 0 else { return nil }
            let scale = 1 / Float(count)
            return sum.map { UInt8(min(max($0 * scale + 0.5, 0), 255)) }
        }
    }

    /// The tracer of the export being made, kept from its black picture to its white one.
    private var exportTracer: PathTracer?
    /// The size of the picture an export makes, in pixels.
    var exportPixels: CGSize {
        takeUpBuffers()  // (a view out of sight has let go of its pictures, and is one pixel large)
        return renderer?.fullPixels(of: self) ?? drawableSize
    }
    /// The room the export dialog has for its preview, in points.
    static let previewRoom = CGSize(width: 380, height: 220)

    /// The size a traced preview of a picture of `size` pixels is made in: the same shape, just filling the dialog's room on a screen
    /// with two pixels to a point, and never larger than the picture.
    static func previewPixels(of size: CGSize) -> CGSize {
        let scale = min(previewRoom.width * 2 / size.width, previewRoom.height * 2 / size.height, 1)
        return CGSize(width: max((size.width * scale).rounded(), 1), height: max((size.height * scale).rounded(), 1))
    }

    private var isExporting = false
    /// Turns the sample patterns of each Ray Traced export, so two exports are independent pictures.
    private var exportSeed: UInt32 = 0

    /// The view's picture as a file's data: PNG or JPEG, from `frames` pictures averaged. With `transparent` (PNG only) the backdrop is
    /// left out: the view is drawn twice, over black and over white, and what the white one shows more of than the black one is what the
    /// bodies do not cover, so every pixel's opacity and colour follow from the two (soft edges and glass included).
    ///
    /// `progress` hears how much of it is done, 0 to 1. Cancelling the task stops it, and gives nil. A `preview` at Ray Traced is
    /// traced only as large and as far as the small picture in the dialog needs.
    func exportImage(_ format: PictureFormat, transparent: Bool, frames: Int, preview: Bool = false,
                     progress: (Double) -> Void = { _ in }) async -> Data? {
        // One picture at a time (the dialog's preview may still be being made when Export is pressed): they share the renderer's state.
        while isExporting {
            guard !Task.isCancelled else { return nil }
            try? await Task.sleep(for: .milliseconds(30))
        }
        guard let renderer, !Task.isCancelled else { return nil }
        isExporting = true
        defer { isExporting = false; exportTracer = nil }
        let shot = Shot(camera: renderer.camera, settings: renderer.renderSettings, pixels: exportPixels, preview: preview)
        guard transparent, format.hasAlpha else {
            guard let picture = await captureFrames(frames, shot: shot, progress: progress) else { return nil }
            return await Task.detached {
                ViewportSnapshot.image(bgra: picture.bytes, width: picture.width, height: picture.height, format: format)
            }.value
        }
        guard let black = await captureFrames(frames, matte: .zero, shot: shot, progress: { progress($0 / 2) }),
              let white = await captureFrames(frames, matte: SIMD3(repeating: 1), shot: shot, progress: { progress(0.5 + $0 / 2) }),
              black.bytes.count == white.bytes.count, black.width == white.width else { return nil }
        return await Task.detached { Self.seeThrough(black: black.bytes, white: white.bytes, width: black.width, height: black.height) }.value
    }

    private nonisolated static func seeThrough(black: [UInt8], white: [UInt8], width: Int, height: Int) -> Data? {
        var out = black
        for i in stride(from: 0, to: out.count, by: 4) {
            // Over black a pixel is colour x opacity, over white that plus what the opacity lets through (1 - opacity).
            var alpha: Float = 0
            for c in 0..<3 { alpha += 1 - (Float(white[i + c]) - Float(black[i + c])) / 255 }
            alpha = min(max(alpha / 3, 0), 1)
            let a = UInt8(alpha * 255 + 0.5)
            for c in 0..<3 { out[i + c] = a == 0 ? 0 : min(black[i + c], a) }  // premultiplied: never above the opacity
            out[i + 3] = a
        }
        return ViewportSnapshot.image(bgra: out, width: width, height: height, format: .png, premultipliedAlpha: true)
    }

    // MARK: view cube

    private(set) var viewCube: ViewCubeView?
    /// The top bar's height as last seen, kept for the cube while the bar is hidden.
    private var toolbarInset: CGFloat = 52
    private var cameraAnimation: Task<Void, Never>?
    /// Whether the view is moving by itself (a turn to a view, leaving a sketch).
    var isAnimatingCamera: Bool { cameraAnimation != nil }

    private var spinTask: Task<Void, Never>?
    /// The turntable's pace: about one turn in 45 seconds.
    static let spinRate: Float = 2 * .pi / 45

    /// Starts or stops the turntable: the camera circles the target about the vertical axis, so the part turns in
    /// front of it. A move to a view waits for the spin to pass; the user can still orbit, pan and zoom meanwhile.
    func setSpinning(_ on: Bool) {
        if !on { spinTask?.cancel(); spinTask = nil; return }
        guard spinTask == nil else { return }
        // The camera circles its target, so the target has to be the middle of the part: otherwise the part swings
        // around the spin axis instead of turning on the spot. Zoom and angle stay as they are.
        if let renderer, let b = renderer.sceneBounds {
            var goal = renderer.camera.pose
            goal.target = (b.min + b.max) / 2
            animateCamera(to: goal, duration: 0.4)
        }
        spinTask = Task { @MainActor [weak self] in
            var last = Date()
            while !Task.isCancelled {
                await FramePace.next(on: self?.window?.screen)
                guard let self, let renderer = self.renderer else { return }
                let now = Date()
                let dt = Float(min(now.timeIntervalSince(last), 0.1))  // a slow frame doesn't jump
                last = now
                // It stands still while a picture is made: redrawing the view all the time would only slow that down.
                if self.cameraAnimation != nil || self.isExporting { continue }
                renderer.camera.yaw = remainder(renderer.camera.yaw - Self.spinRate * dt, 2 * .pi)
                self.needsDisplay = true
            }
        }
    }

    func stopCameraAnimation() {
        cameraAnimation?.cancel()
        cameraAnimation = nil
    }

    /// The navigation cube, in the top-right corner of the part of the view the panels leave free.
    private func layoutViewCube() {
        guard renderer != nil else { return }
        let cube = viewCube ?? {
            let c = ViewCubeView(frame: NSRect(origin: .zero, size: ViewCubeView.size))
            c.camera = { [weak self] in self?.renderer?.camera }
            c.lookAlong = { [weak self] n in self?.animateCamera(along: n) }
            c.orbit = { [weak self] dx, dy in
                self?.cameraAnimation?.cancel()
                self?.renderer?.camera.orbit(dx: dx, dy: dy)
                self?.needsDisplay = true
            }
            c.home = { [weak self] in self?.model?.show(.home) }
            c.turn = { [weak self] direction in
                guard let self, let renderer = self.renderer else { return }
                var goal = renderer.camera.pose
                goal.roll = renderer.camera.quarterTurnedRoll(direction)
                self.animateCamera(to: goal, duration: 0.25)
            }
            c.accent = { [weak self] in Preferences.nsAccent(sketching: self?.model?.sketchSession != nil) }
            addSubview(c)
            viewCube = c
            return c
        }()
        let right = min(shownInsets.right, bounds.width * 0.45)
        // With the toolbar hidden (Hide UI) the cube stays where it was, so the button that brings the UI back has the corner.
        let top = max(topInset, chromeTop)
        if top > 0 { toolbarInset = top }
        cube.frame.origin = NSPoint(x: bounds.width - right - ViewCubeView.size.width - DS.Spacing.space4,
                                    y: max(top, toolbarInset) + DS.Spacing.space4)
        cube.offersTurning = true
        cube.needsDisplay = true
    }

    /// Turns the camera smoothly to look from `direction` (a unit vector from the model toward the
    /// eye), about the same target and at the same distance.
    private func animateCamera(along direction: SIMD3<Float>) {
        guard let renderer else { return }
        var goal = renderer.camera
        goal.look(along: direction, at: goal.target)
        animateCamera(to: goal.pose, duration: 0.3)
    }

    /// The time a camera animation goes by, in seconds; tests step it by hand.
    var cameraClock: () -> TimeInterval = { Date().timeIntervalSinceReferenceDate }

    /// Moves the camera smoothly to `goal`. The user taking hold of the view (orbit, pan, zoom, a new view)
    /// ends it where it is; with Reduce Motion on, it jumps.
    func animateCamera(to goal: CameraPose, duration: TimeInterval = 0.5) {
        guard let renderer else { return }
        stopCameraAnimation()
        let start = renderer.camera.pose
        guard !start.isClose(to: goal) else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            renderer.camera.pose = goal
            needsDisplay = true
            return
        }
        let began = cameraClock()
        cameraAnimation = Task { @MainActor [weak self] in
            var last = start
            while !Task.isCancelled {
                guard let self, let renderer = self.renderer else { return }
                if renderer.camera.pose != last { break }  // moved by something else in between: let it be
                let t = Float(min((self.cameraClock() - began) / duration, 1))
                last = start.blended(to: goal, CameraPose.eased(t))
                renderer.camera.pose = last
                self.needsDisplay = true
                if t >= 1 { break }
                await FramePace.next(on: self.window?.screen)
            }
            if !Task.isCancelled { self?.cameraAnimation = nil }  // a newer animation is not ours to clear
        }
    }

    // MARK: sketch grid and rulers

    /// Tells the sketch session the zoom, so what is too small to be worth showing goes away (and comes back
    /// when zoomed in), and sizes drawn in pixels follow.
    private func syncSketchScale() {
        guard let session = model?.sketchSession else { return }
        let c = NSPoint(x: bounds.midX, y: bounds.midY)
        guard let a = sketchUV(c), let b = sketchUV(NSPoint(x: c.x + 1, y: c.y)),
              session.setViewScale(mmPerPixel: simdLength(b - a)) else { return }
        DispatchQueue.main.async { [weak self] in self?.refreshOverlay() }
    }

    /// Rulers along the sketch axes (keyed "u:25", "v:-50") and the origin marker.
    var gridSetting = ""
    private var rulerLabels: [String: AxisLabelView] = [:]
    private var originMarker: OriginMarkerView?

    /// Sketch grid spacing at the current zoom (see gridSteps).
    private func sketchGridSteps() -> (minor: Double, major: Double, snap: Double)? {
        let c = NSPoint(x: bounds.midX, y: bounds.midY)
        guard let a = sketchUV(c), let b = sketchUV(NSPoint(x: c.x + 1, y: c.y)) else { return nil }
        return Self.gridSteps(mmPerPixel: simdLength(b - a))
    }

    /// Grid spacing for a zoom (see `GridSteps`).
    static func gridSteps(mmPerPixel: Double) -> (minor: Double, major: Double, snap: Double) {
        GridSteps.steps(mmPerPixel: mmPerPixel)
    }

    /// The grid in the plane of the sketch being edited, over the part of it that's in view.
    private func updateSketchGrid() {
        guard let renderer else { return }
        guard let session = model?.sketchSession, let steps = sketchGridSteps() else { renderer.setSketchGrid(nil); return }
        let corners = [NSPoint(x: 0, y: 0), NSPoint(x: bounds.width, y: 0), NSPoint(x: 0, y: bounds.height),
                       NSPoint(x: bounds.width, y: bounds.height), NSPoint(x: bounds.midX, y: bounds.midY)].compactMap { sketchUV($0) }
        let reach = 60 * steps.major  // cap: a plane seen edge-on reaches to the horizon
        let center = corners.last ?? .zero
        func span(_ values: [Double], _ mid: Double) -> ClosedRange<Double> {
            let lo = max((values.min() ?? mid) - steps.major, mid - reach), hi = min((values.max() ?? mid) + steps.major, mid + reach)
            return (lo / steps.major).rounded(.down) * steps.major...(hi / steps.major).rounded(.up) * steps.major
        }
        renderer.setSketchGrid(SketchGrid(frame: session.frame, minor: steps.minor, major: steps.major,
                                          u: span(corners.map(\.x), center.x), v: span(corners.map(\.y), center.y),
                                          lines: renderer.showGrid))
    }

    /// Numbers at the major grid lines along the sketch's axes, and the origin marker.
    private func updateSketchRulers() {
        guard let renderer, let grid = renderer.sketchGrid else {
            rulerLabels.values.forEach { $0.removeFromSuperview() }
            rulerLabels = [:]
            originMarker?.removeFromSuperview()
            originMarker = nil
            return
        }
        func anywhere(_ u: Double, _ v: Double) -> CGPoint? {
            let w = grid.frame.point(u, v)
            return renderer.camera.project(SIMD3(Float(w.x), Float(w.y), Float(w.z)), viewSize: bounds.size)
        }
        func screen(_ u: Double, _ v: Double) -> CGPoint? {
            guard let p = anywhere(u, v), bounds.insetBy(dx: -40, dy: -40).contains(p) else { return nil }
            return p
        }
        // Which way the numbers sit off their axis on screen: below the horizontal one, right of the vertical one,
        // or the nearest to that once the view is rolled.
        func offset(alongU: Bool) -> CGVector {
            guard let a = anywhere(0, 0), let b = alongU ? anywhere(1, 0) : anywhere(0, 1) else { return alongU ? CGVector(dx: 0, dy: 1) : CGVector(dx: 1, dy: 0) }
            let len = max(hypot(b.x - a.x, b.y - a.y), 1e-9)
            var n = CGVector(dx: -(b.y - a.y) / len, dy: (b.x - a.x) / len)  // across the axis
            if alongU ? (n.dy < -1e-6 || (abs(n.dy) <= 1e-6 && n.dx < 0)) : (n.dx < -1e-6 || (abs(n.dx) <= 1e-6 && n.dy < 0)) {
                n = CGVector(dx: -n.dx, dy: -n.dy)
            }
            return n
        }
        let acrossU = offset(alongU: true), acrossV = offset(alongU: false)
        var wanted: [String: (text: String, point: CGPoint, alongU: Bool)] = [:]
        for (alongU, range) in [(true, grid.u), (false, grid.v)] {
            var k = (range.lowerBound / grid.major).rounded()
            while k * grid.major <= range.upperBound + 1e-9 {
                let value = k * grid.major
                k += 1
                guard abs(value) > 1e-9, let p = alongU ? screen(value, 0) : screen(0, value) else { continue }
                let text = Preferences.rulerText(value, us: Preferences.unitSystemSetting.isUS)
                wanted[(alongU ? "u:" : "v:") + text] = (text, p, alongU)
            }
        }
        for (key, view) in rulerLabels where wanted[key] == nil {
            view.removeFromSuperview()
            rulerLabels[key] = nil
        }
        for (key, w) in wanted {
            let view = rulerLabels[key] ?? {
                let v = AxisLabelView(text: w.text)
                addSubview(v, positioned: .below, relativeTo: nil)
                rulerLabels[key] = v
                return v
            }()
            let size = view.frame.size
            // Off the axis by 6 points, whichever way it runs: the label's own size decides how far its middle goes.
            let n = w.alongU ? acrossU : acrossV
            let reach = 6 + abs(n.dx) * size.width / 2 + abs(n.dy) * size.height / 2
            view.setFrameOrigin(NSPoint(x: w.point.x + n.dx * reach - size.width / 2, y: w.point.y + n.dy * reach - size.height / 2))
        }
        if let p = screen(0, 0) {
            let marker = originMarker ?? {
                let m = OriginMarkerView(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
                addSubview(m, positioned: .below, relativeTo: nil)
                originMarker = m
                return m
            }()
            marker.isHidden = false
            marker.setFrameOrigin(NSPoint(x: p.x - 10, y: p.y - 10))
        } else {
            originMarker?.isHidden = true
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect,
                                                               .mouseEnteredAndExited, .cursorUpdate],
                                       owner: self))
    }

    // MARK: pointer

    /// Crosshair while drawing, hands over draggable geometry, arrow otherwise.
    private var currentCursor: NSCursor {
        guard let model else { return .arrow }
        if model.pointerOverSketchShortcuts { return .arrow }  // a panel floats over the viewport here
        if model.pickingRenderFocus || model.moldPicking != nil { return .crosshair }
        if manipulatorDrag != nil { return .closedHand }
        if manipulatorHover != nil { return .openHand }
        if sketchDrag, model.sketchSession?.tool == .select { return .closedHand }
        if let session = model.sketchSession {
            switch session.tool {
            case .select: return session.hoverIsDraggable ? .openHand : session.hoverIsAxis ? .pointingHand : .arrow
            case .dimension, .distance, .trim, .extend, .fillet: return session.hoverEntity != nil ? .pointingHand : .arrow
            default: return .crosshair
            }
        }
        if model.isPickingSketchPlane {
            switch model.hovered?.kind {
            case .plane, .face: return .pointingHand
            default: return .arrow
            }
        }
        if let tool = model.pendingTool {
            guard let h = model.hovered, tool.accepts(h.kind) else { return .arrow }
            return .pointingHand
        }
        if planeResizeDrag { return .closedHand }
        if model.plateDrag != nil { return .closedHand }
        if model.workspace == .print, model.arrangingPlate, model.hovered != nil { return .openHand }
        if let h = model.hovered, h.kind == .face || h.kind == .edge, let id = model.meshes[safe: h.body]?.id, model.canPressMotion(id) { return .pointingHand }
        if model.hovered?.kind == .handle || model.hovered?.kind == .planeEdge { return handleDrag || holeMoveDrag || sectionDrag || pathPlaneDrag ? .closedHand : .openHand }
        return .arrow
    }

    override func cursorUpdate(with event: NSEvent) { currentCursor.set() }
    /// Sets the cursor for the pointer being here. A rebuild or a pick coming in while the pointer is elsewhere
    /// (dragging a parameter's name in the sidebar) must not take its cursor away.
    private func updateCursor() {
        guard let window, window.isKeyWindow else { return }
        let inside = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
        if inside || lastDrag != nil { currentCursor.set() }
    }

    // MARK: picking and sketch-plane coordinates

    private func location(_ event: NSEvent) -> NSPoint { convert(event.locationInWindow, from: nil) }

    private func pickPixel(_ p: NSPoint) -> SIMD2<Int> {
        takeUpBuffers()  // (out of sight it has none, and no scale)
        let scale = CGFloat(pixelScale)  // the picture's own pixels: fewer while a moving Render view is drawn smaller
        return SIMD2(Int(p.x * scale), Int(p.y * scale))
    }

    func requestPick(at p: NSPoint) {
        guard let renderer else { return }
        setWhatCanBePicked(in: renderer)
        // Nothing waiting to be drawn: the picture on screen is what the pointer is over. (While sketching or picking for a tool, what
        // is drawn follows the pointer itself.)
        let follows = model.map { $0.sketchSession != nil || $0.pendingTool != nil || $0.isPickingSketchPlane } ?? false
        if !follows, !needsDisplay, renderer.pickFromShownPicture(pickPixel(p), in: self) { return }
        renderer.pickRequest = pickPixel(p)
        needsDisplay = true
    }

    /// The view moved under a pointer that stands still (scrolled, zoomed, turned to another view): what is under it now is
    /// asked for with this frame, so what lights up, and what a click takes, is what is there.
    private func pickAgainAfterMove() {
        guard let renderer, mouseInside, lastDrag == nil, hoveredPlaneLabel == nil, renderer.pickRequest == nil, let lastPoint,
              askedPose != renderer.camera.pose else { return }
        askedPose = renderer.camera.pose
        guard pickedPose != askedPose else { return }
        setWhatCanBePicked(in: renderer)
        renderer.pickRequest = pickPixel(lastPoint)
    }

    private func setWhatCanBePicked(in renderer: Renderer) {
        renderer.edgesPickable = model?.edgesCanBePicked ?? true
        let rounding = model?.pendingTool == .fillet || model?.pendingTool == .chamfer
        renderer.edgeReach = rounding ? Renderer.wantedEdgeReach : Renderer.sharedEdgeReach
        renderer.skippedEdges = rounding ? model?.smoothEdgePicks() ?? [] : []
        guard let tool = model?.pendingTool else { renderer.curvePickWidth = Renderer.sharedCurvePickWidth; return }
        renderer.curvePickWidth = !tool.accepts(.sketchCurve) ? 0 : tool.accepts(.region) ? Renderer.sharedCurvePickWidth : Renderer.onlyCurvePickWidth
    }
    /// The camera `pickAgainAfterMove` last looked at, so each place it stops at is asked about once.
    private var askedPose: CameraPose?

    /// The pixel whose pick result `renderer.hovered` holds, and where the camera was for it.
    fileprivate(set) var pickedPixel: SIMD2<Int>?
    private var pickedPose: CameraPose?
    /// A click waiting for the pick under the pointer, which the pointer's last move may not have delivered yet.
    private var pendingClick: (pixel: SIMD2<Int>, action: () -> Void)?

    /// The origin plane whose name the pointer is over (while the planes are offered): that plane lights up, not
    /// whichever plane happens to lie under the label in this view.
    private var hoveredPlaneLabel: OriginPlane?

    private func labelHover(_ id: EntityID, inside: Bool) {
        guard let model, let renderer else { return }
        let plane = inside && model.showsOriginPlanes ? OriginPlane(labelID: id) : nil
        guard hoveredPlaneLabel != plane else { return }
        hoveredPlaneLabel = plane
        if let plane {
            renderer.hovered = plane.pickID.raw
            model.hover(plane.pickID)
            needsDisplay = true
        } else {
            if let lastPoint { requestPick(at: lastPoint) }  // back to what is under the pointer
        }
    }

    func pickResult(_ result: UInt32, at pixel: SIMD2<Int>?) {
        pickedPixel = pixel
        pickedPose = renderer?.pickedPose ?? renderer?.camera.pose
        applyPick(result)
        if let pending = pendingClick, pending.pixel == pixel {
            pendingClick = nil
            pending.action()
        }
    }

    private func applyPick(_ result: UInt32) {
        var raw = hoveredPlaneLabel?.pickID.raw ?? result
        if raw != 0, model?.passesOver(PickID(raw: raw)) == true { raw = 0 }  // a locked body or sketch is not there to hover
        // The Mold and Split scenes are not the part's: nothing in them is picked, except while a body is being chosen: then the faces of
        // the bodies light up (whole), though the model's own hover is left alone.
        let inWorkspace = model?.workspace == .mold || model?.workspace == .split
        let choosing = inWorkspace && model?.choosingWorkspaceBody == true
        if inWorkspace, !choosing || ![.face, .edge].contains(PickID(raw: raw).kind) { raw = 0 }
        // A rebuild clears the view's own light but not the model's, so nothing under the pointer still has to be told to the model.
        guard let renderer, renderer.hovered != raw || (raw == 0 && model?.hovered != nil) else { return }
        renderer.hovered = raw
        model?.hover(raw == 0 || inWorkspace ? nil : PickID(raw: raw))
        updateHoverGroup()
        if let model, model.pendingTool == .thread { renderer.selected = model.highlighted }  // the face it would thread
        if model?.sketchSession != nil { sketchEvent(.moved, at: nil, additive: false) }
        updateCursor()
        needsDisplay = true
    }

    /// Lights up the rest of a text with the letter under the cursor, since a click picks them all. ⌥ held: just the letter.
    private func updateHoverGroup() {
        guard let renderer else { return }
        var group: [UInt32] = []
        if let model, model.sketchSession == nil, let h = model.hovered, h.kind == .region, !NSEvent.modifierFlags.contains(.option) {
            let picks = model.profileGroup(of: h)
            if picks.count > 1 { group = picks.map(\.raw) }
        }
        guard renderer.hoverGroup != group else { return }
        renderer.hoverGroup = group
        needsDisplay = true
    }

    /// Cursor position on the active sketch plane, in sketch (u, v) coordinates.
    private func sketchUV(_ p: NSPoint) -> SIMD2<Double>? {
        guard let renderer, let frame = model?.sketchSession?.frame else { return nil }
        let ray = renderer.camera.ray(at: p, viewSize: bounds.size)
        let o = SIMD3<Double>(Double(ray.origin.x), Double(ray.origin.y), Double(ray.origin.z))
        let d = SIMD3<Double>(Double(ray.direction.x), Double(ray.direction.y), Double(ray.direction.z))
        let n = frame.normal
        let denom = (d * n).sum()
        guard abs(denom) > 1e-9 else { return nil }
        let t = ((frame.origin - o) * n).sum() / denom
        let hit = o + t * d - frame.origin
        return SIMD2((hit * frame.xAxis).sum(), (hit * frame.yAxis).sum())
    }

    @discardableResult
    private func sketchEvent(_ phase: SketchMouse.Phase, at p: NSPoint?, additive: Bool) -> Bool {
        guard let model, let renderer else { return false }
        let point = p ?? lastPoint
        let hovered = renderer.hovered == 0 ? nil : PickID(raw: renderer.hovered)
        // Snap within about 8 pixels; the grid step is a round number of mm, at least 12 pixels apart.
        var tolerance: Double?, gridStep: Double?
        if let point, let a = sketchUV(point), let b = sketchUV(NSPoint(x: point.x + 1, y: point.y)) {
            let mmPerPixel = simdLength(b - a)
            tolerance = 8 * mmPerPixel
            // The same spacing as the drawn grid, so points snap onto its lines.
            if Preferences.snapsToGrid { gridStep = sketchGridSteps()?.snap ?? Self.niceStep(12 * mmPerPixel) }
        }
        let handled = model.sketchMouse(SketchMouse(phase: phase, uv: point.flatMap { sketchUV($0) },
                                                    pick: hovered, additive: additive, tolerance: tolerance,
                                                    gridStep: gridStep, snapping: !NSEvent.modifierFlags.contains(.option)))
        refreshOverlay()
        updateCursor()
        return handled
    }

    /// The smallest of 1, 2 or 5 × 10ⁿ mm that is at least `minimum`.
    nonisolated static func niceStep(_ minimum: Double) -> Double { GridSteps.niceStep(minimum) }

    override func flagsChanged(with event: NSEvent) {
        if let renderer {  // ⇧ / ⌘ make the sketch's fills clickable again, to add or take away profiles
            let adding = event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.command)
            if renderer.regionsPickableNow != adding {
                renderer.regionsPickableNow = adding
                if let lastPoint { requestPick(at: lastPoint) }
                needsDisplay = true
            }
        }
        // ⌥ turns snapping off and on while drawing: update the preview right away.
        if model?.sketchSession != nil { sketchEvent(.moved, at: nil, additive: false) }
        updateHoverGroup()
        updateWholeHover()
        super.flagsChanged(with: event)
    }

    /// Whether all of a part lights up under the pointer: a tool wants bodies, or ⇧ is held, since a ⇧-click picks the whole part.
    var hoverTakesWholePart: Bool {
        guard let model else { return false }
        return model.picksWholeBodies || model.shiftPicksWholePart && NSEvent.modifierFlags.contains(.shift)
    }

    private func updateWholeHover() {
        guard let renderer, renderer.wholeBodies != hoverTakesWholePart else { return }
        renderer.wholeBodies = hoverTakesWholePart
        needsDisplay = true
    }

    // MARK: mouse

    override func mouseMoved(with event: NSEvent) {
        let p = location(event)
        lastPoint = p
        if let model, model.pointerOverSketchShortcuts != pointerWasOverShortcuts {  // moving onto or off the shortcut panel
            pointerWasOverShortcuts = model.pointerOverSketchShortcuts
            updateCursor()
        }
        requestPick(at: p)
        updateWholeHover()
        updatePrompt()  // the prompt drops out once the pointer moves onto the toolbar
        if manipulatorDrag == nil {
            let over = manipulatorLayout?.hit(p)
            if over != manipulatorHover {
                manipulatorHover = over
                manipulatorView?.hover = over
                updateCursor()
            }
        }
        if let renderer, let model, model.pendingTool == .thread {
            // The hole nearest the pointer lights up on a face with several.
            let ray = renderer.camera.ray(at: p, viewSize: bounds.size)
            model.hoverRay = (SIMD3(Double(ray.origin.x), Double(ray.origin.y), Double(ray.origin.z)),
                              SIMD3(Double(ray.direction.x), Double(ray.direction.y), Double(ray.direction.z)))
            renderer.selected = model.highlighted
        }
        if model?.sketchSession != nil { sketchEvent(.moved, at: p, additive: false) }
    }

    override func mouseEntered(with event: NSEvent) { mouseInside = true }
    override func mouseExited(with event: NSEvent) {
        mouseInside = false
        pickResult(0, at: nil)
        updatePrompt()
        needsDisplay = true  // hides the cursor prompt
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { return showContextMenu(event) }  // ⌃-click = right-click
        window?.makeFirstResponder(self)
        let p = location(event)
        windowDrag = isOnToolbar(p)
        if windowDrag { return }  // the window follows the mouse; the view must not react to it as well
        if let model, model.showSketchShortcuts {
            // A click outside the shortcut panel only closes it. The panel has no backdrop of its own, so that scrolling,
            // pinching and right/middle-drag still pan, zoom and orbit the sketch while it is open.
            model.showSketchShortcuts = false
            windowDrag = true  // swallows the rest of this press (drag and release) like a click that closed something
            return
        }
        let additive = event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.command)
        if let model, let layout = manipulatorLayout, let part = layout.hit(p), let start = model.manipulatorDragStart,
           let drag = ManipulatorDrag(part: part, at: p, layout: layout, start: start) {
            model.beginManipulatorDrag(part)
            manipulatorDrag = drag
            lastDrag = p
            dragged = false
            updateCursor()
            refreshOverlay()
            return
        }
        // (In Test ▸ Motion two quick clicks are a press and a release.)
        if event.clickCount == 2, model?.sketchSession == nil, model?.motionOpen != true, let renderer {
            if event.modifierFlags.contains(.shift), model?.shiftPicksWholePart == true { return }  // the first click picked the whole part
            let f = renderer.camera.forward
            model?.doubleClick(renderer.hovered == 0 ? nil : PickID(raw: renderer.hovered),
                               viewDirection: SIMD3(Double(f.x), Double(f.y), Double(f.z)), additive: additive)
            refreshOverlay()
            return
        }
        if event.clickCount == 2, let session = model?.sketchSession, session.tool == .select || session.tool == .text,
           let h = session.hover, session.beginEditingText(anchoredAt: h) {
            refreshOverlay()  // a text's dot or letters: change its words in place
            return
        }
        if event.clickCount == 2, let session = model?.sketchSession, session.tool == .select, session.hover.flatMap({ session.sketch.curve($0) }) != nil {
            session.selectConnected(additive: additive)  // the whole chain of joined curves
            refreshOverlay()
            return
        }
        lastDrag = p
        downPoint = p
        pressedHere = true
        dragged = false
        sketchDrag = false
        if model?.sketchSession != nil {
            let additive = event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.command)
            if let tool = model?.sketchSession?.tool, SketchTool.references.contains(tool) {  // they take the edge or body under the pointer
                sketchDrag = true
                whenPicked(at: p) { [weak self] in
                    if self?.model?.sketchSession?.tool == tool { self?.sketchEvent(.down, at: p, additive: additive) }
                }
                return
            }
            sketchDrag = sketchEvent(.down, at: p, additive: additive)
            if !sketchDrag, model?.sketchSession?.tool == .select, !dragRollsSketch(event) {  // empty space: a drag selects what it covers
                marqueeStart = p
                marqueeAdditive = additive
            }
        } else if let renderer, let model, model.workspace == .print, model.arrangingPlate, renderer.hovered != 0,
                  let body = model.meshes[safe: PickID(raw: renderer.hovered).body]?.id {
            let ray = renderer.camera.ray(at: p, viewSize: bounds.size)
            _ = model.beginPlateDrag(origin: SIMD3<Double>(ray.origin), direction: SIMD3<Double>(ray.direction), body: body)
            updateCursor()
        } else if let renderer, renderer.hovered == PickID.moveHandle.raw {
            holeMoveDrag = true
            model?.beginHoleMove()
            updateCursor()
        } else if let renderer, PickID(raw: renderer.hovered).kind == .planeEdge {
            planeResizeDrag = true
            model?.beginPlaneResize(PickID(raw: renderer.hovered))
            updateCursor()
        } else if let renderer, renderer.hovered == PickID.pathHandle.raw {
            pathPlaneDrag = true
            model?.beginPathPlaneDrag()
            updateCursor()
        } else if let renderer, renderer.hovered == PickID.sectionHandle.raw {
            let ray = renderer.camera.ray(at: p, viewSize: bounds.size)
            sectionDrag = true
            model?.beginSectionDrag(rayOrigin: SIMD3(Double(ray.origin.x), Double(ray.origin.y), Double(ray.origin.z)),
                                    direction: SIMD3(Double(ray.direction.x), Double(ray.direction.y), Double(ray.direction.z)))
            updateCursor()
        } else if let renderer, PickID(raw: renderer.hovered).kind == .handle {
            handleDrag = true
            model?.beginHandleDrag(slot: PickID(raw: renderer.hovered).handleSlot)
            updateCursor()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if windowDrag { return }
        if manipulatorDrag != nil, let renderer {
            if let v = manipulatorDrag?.values(at: location(event), camera: renderer.camera, viewSize: bounds.size) {
                model?.previewManipulator(v)
            }
            refreshOverlay()
            return
        }
        if sketchDrag {
            let p = location(event)
            lastPoint = p
            sketchEvent(.dragged, at: p, additive: false)
            return
        }
        if model?.plateDrag != nil, let renderer, let model {
            let ray = renderer.camera.ray(at: location(event), viewSize: bounds.size)
            model.dragOnPlate(origin: SIMD3<Double>(ray.origin), direction: SIMD3<Double>(ray.direction))
            return
        }
        if holeMoveDrag, let renderer, let model {
            let ray = renderer.camera.ray(at: location(event), viewSize: bounds.size)
            // How long 1 mm on the hole's face looks here, so the hole moves in round steps.
            var pointsPerMM: Double?
            if let (id, hole) = model.selectedHole, let face = model.holeFace(id, hole), let a = model.holeMoveDot {
                let b = a + face.xAxis
                if let pa = renderer.camera.project(SIMD3(Float(a.x), Float(a.y), Float(a.z)), viewSize: bounds.size),
                   let pb = renderer.camera.project(SIMD3(Float(b.x), Float(b.y), Float(b.z)), viewSize: bounds.size) {
                    pointsPerMM = Double(hypot(pb.x - pa.x, pb.y - pa.y))
                }
            }
            model.moveHole(rayOrigin: SIMD3(Double(ray.origin.x), Double(ray.origin.y), Double(ray.origin.z)),
                           direction: SIMD3(Double(ray.direction.x), Double(ray.direction.y), Double(ray.direction.z)),
                           pointsPerMM: pointsPerMM)
            refreshOverlay()
            return
        }
        if pathPlaneDrag, let renderer, let model {
            let ray = renderer.camera.ray(at: location(event), viewSize: bounds.size)
            model.dragPathPlane(rayOrigin: SIMD3(Double(ray.origin.x), Double(ray.origin.y), Double(ray.origin.z)),
                                direction: SIMD3(Double(ray.direction.x), Double(ray.direction.y), Double(ray.direction.z)),
                                snapping: !event.modifierFlags.contains(.option))  // ⌥ turns the snapping off
            refreshOverlay()
            return
        }
        if sectionDrag, let renderer, let model {
            let ray = renderer.camera.ray(at: location(event), viewSize: bounds.size)
            model.dragSection(rayOrigin: SIMD3(Double(ray.origin.x), Double(ray.origin.y), Double(ray.origin.z)),
                              direction: SIMD3(Double(ray.direction.x), Double(ray.direction.y), Double(ray.direction.z)),
                              snapping: !event.modifierFlags.contains(.option))  // ⌥ turns the snapping off, as in sketches
            refreshOverlay()
            return
        }
        if planeResizeDrag, let renderer, let model {
            let ray = renderer.camera.ray(at: location(event), viewSize: bounds.size)
            // How long 1 mm in the side's way looks here, so it moves in round steps.
            var pointsPerMM: Double?
            if let l = model.planeResizeLine {
                let a = l.point, b = l.point + l.direction
                if let pa = renderer.camera.project(SIMD3(Float(a.x), Float(a.y), Float(a.z)), viewSize: bounds.size),
                   let pb = renderer.camera.project(SIMD3(Float(b.x), Float(b.y), Float(b.z)), viewSize: bounds.size) {
                    pointsPerMM = Double(hypot(pb.x - pa.x, pb.y - pa.y))
                }
            }
            model.dragPlaneEdge(rayOrigin: SIMD3(Double(ray.origin.x), Double(ray.origin.y), Double(ray.origin.z)),
                                direction: SIMD3(Double(ray.direction.x), Double(ray.direction.y), Double(ray.direction.z)),
                                pointsPerMM: pointsPerMM)
            refreshOverlay()
            return
        }
        if handleDrag, let renderer {
            let ray = renderer.camera.ray(at: location(event), viewSize: bounds.size)
            // How long 1 mm along the arrow looks here, so the size can go in round steps.
            var pointsPerMM: Double?
            if let h = model?.dragHandle {
                let a = h.base, b = h.base + h.direction
                if let pa = renderer.camera.project(SIMD3(Float(a.x), Float(a.y), Float(a.z)), viewSize: bounds.size),
                   let pb = renderer.camera.project(SIMD3(Float(b.x), Float(b.y), Float(b.z)), viewSize: bounds.size) {
                    pointsPerMM = Double(hypot(pb.x - pa.x, pb.y - pa.y))
                }
            }
            model?.dragHandle(rayOrigin: SIMD3(Double(ray.origin.x), Double(ray.origin.y), Double(ray.origin.z)),
                              direction: SIMD3(Double(ray.direction.x), Double(ray.direction.y), Double(ray.direction.z)),
                              pointsPerMM: pointsPerMM)
            refreshOverlay()
            return
        }
        if model?.sketchSession != nil {  // in a sketch a drag never turns the view: it selects (the view cube turns it)
            if let a = marqueeStart {
                let b = location(event)
                let rect = NSRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
                if rect.width > 3 || rect.height > 3 {
                    if marqueeView == nil {
                        let v = MarqueeView(frame: bounds)
                        addSubview(v)
                        marqueeView = v
                    }
                    marqueeView?.rect = rect
                    marqueeView?.crossing = b.x < a.x
                }
            } else if dragRollsSketch(event) {
                navigateByDragging(event, bindings: navigation.left)  // ⌥ (⇧⌥ in steps) turns the sketch on its paper
            }
            return
        }
        navigateByDragging(event, bindings: navigation.left)
    }

    /// The drag-select rectangle is let go: select what it covers (a plain click on empty space only cleared).
    private func endMarquee(at end: NSPoint) {
        defer { marqueeStart = nil; marqueeView?.removeFromSuperview(); marqueeView = nil }
        guard let a = marqueeStart, marqueeView != nil, let session = model?.sketchSession else { return }
        let corners = [NSPoint(x: min(a.x, end.x), y: min(a.y, end.y)), NSPoint(x: max(a.x, end.x), y: min(a.y, end.y)),
                       NSPoint(x: max(a.x, end.x), y: max(a.y, end.y)), NSPoint(x: min(a.x, end.x), y: max(a.y, end.y))]
        let quad = corners.compactMap { sketchUV($0) }
        guard quad.count == 4 else { return }
        session.marqueeSelect(quad, crossing: end.x < a.x, additive: marqueeAdditive)
        model?.overlayRevision += 1
        refreshOverlay()
    }

    /// Edit ▸ Select All: everything in the sketch being edited, else every body that shows.
    @objc override func selectAll(_ sender: Any?) {
        guard let session = model?.sketchSession else {
            model?.selectShownBodies()
            refreshOverlay()
            return
        }
        session.selectEverything()
        model?.overlayRevision += 1
        refreshOverlay()
    }

    override func mouseUp(with event: NSEvent) {
        if windowDrag { windowDrag = false; return }
        defer { lastDrag = nil; pressedHere = false; rollDragRaw = nil; sketchDrag = false; handleDrag = false; holeMoveDrag = false; sectionDrag = false; pathPlaneDrag = false; planeResizeDrag = false; manipulatorDrag = nil; updateCursor() }
        if manipulatorDrag != nil {
            model?.endManipulatorDrag()
            refreshOverlay()
            return
        }
        if model?.plateDrag != nil {
            model?.endPlateDrag()
            updateCursor()
            refreshOverlay()
            return
        }
        if pathPlaneDrag {
            model?.endPathPlaneDrag()
            refreshOverlay()
            return
        }
        if sectionDrag {
            model?.endSectionDrag()
            refreshOverlay()
            return
        }
        if holeMoveDrag {
            model?.endHoleMove()
            refreshOverlay()
            return
        }
        if planeResizeDrag {
            model?.endPlaneResize()
            refreshOverlay()
            return
        }
        if handleDrag {
            model?.endHandleDrag()
            refreshOverlay()
            return
        }
        if marqueeStart != nil {
            endMarquee(at: location(event))
            return
        }
        if sketchDrag {
            sketchEvent(.up, at: location(event), additive: false)
            return
        }
        // A double-click's second release isn't a click: the double-click already did its job.
        // Nor is a release whose press wasn't here: a field over the part that has the caret hands its mouse-ups on to the view.
        guard !dragged, pressedHere, let renderer, let model, model.sketchSession == nil, event.clickCount < 2 || model.motionOpen else { return }
        let p = location(event)
        if model.choosingWorkspaceBody, model.workspace == .mold || model.workspace == .split {  // the body to work on is clicked in the scene
            let ray = renderer.camera.ray(at: p, viewSize: bounds.size)
            model.chooseWorkspaceBody(origin: SIMD3(Double(ray.origin.x), Double(ray.origin.y), Double(ray.origin.z)),
                                      direction: SIMD3(Double(ray.direction.x), Double(ray.direction.y), Double(ray.direction.z)))
            refreshOverlay()
            return
        }
        if model.workspace == .split { return }  // the pieces are looked at here, not picked
        if model.workspace == .mold {  // a vent or the gate waits for its spot on the body; otherwise a click does nothing here
            if model.moldPicking != nil {
                let ray = renderer.camera.ray(at: p, viewSize: bounds.size)
                if let hit = model.focusPoint(origin: SIMD3(Double(ray.origin.x), Double(ray.origin.y), Double(ray.origin.z)),
                                              direction: SIMD3(Double(ray.direction.x), Double(ray.direction.y), Double(ray.direction.z))) {
                    model.placeMoldPoint(hit)
                    refreshOverlay()
                }
            }
            return
        }
        if model.pickingRenderFocus {  // Select focus point: this click puts the sharp spot where it lands
            let ray = renderer.camera.ray(at: p, viewSize: bounds.size)
            if let hit = model.focusPoint(origin: SIMD3(Double(ray.origin.x), Double(ray.origin.y), Double(ray.origin.z)),
                                          direction: SIMD3(Double(ray.direction.x), Double(ray.direction.y), Double(ray.direction.z))) {
                model.setRenderFocus(hit)
                refreshOverlay()
            }
            return
        }
        let additive = event.modifierFlags.contains(.command), whole = event.modifierFlags.contains(.shift)
        let single = event.modifierFlags.contains(.option)  // one letter of a text, not all of it
        whenPicked(at: p) { [weak self] in self?.performClick(at: p, additive: additive, single: single, whole: whole) }
    }

    /// A click acts on what is under the pointer now: if the last move's pick hasn't come back (or was for
    /// another pixel, or from before the view moved), this asks again and does `action` when it arrives.
    private func whenPicked(at p: NSPoint, _ action: @escaping () -> Void) {
        guard let renderer else { return }
        let pixel = pickPixel(p)
        let inside = pixel.x >= 0 && pixel.y >= 0 && p.x <= bounds.width && p.y <= bounds.height
        if (pickedPixel == pixel && pickedPose == renderer.camera.pose) || !inside {
            pendingClick = nil
            action()
        } else {
            pendingClick = (pixel, action)
            requestPick(at: p)
            // Should the pick never come back, click on what is known.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, let pending = self.pendingClick, pending.pixel == pixel else { return }
                self.pendingClick = nil
                pending.action()
            }
        }
    }

    private func performClick(at p: NSPoint, additive: Bool, single: Bool = false, whole: Bool = false) {
        guard let renderer, let model, model.sketchSession == nil else { return }
        let ray = renderer.camera.ray(at: p, viewSize: bounds.size)
        model.clickRay = (SIMD3(Double(ray.origin.x), Double(ray.origin.y), Double(ray.origin.z)),
                          SIMD3(Double(ray.direction.x), Double(ray.direction.y), Double(ray.direction.z)))
        let next = renderer.camera.ray(at: CGPoint(x: p.x + 1, y: p.y), viewSize: bounds.size)
        model.clickRayNext = (SIMD3(Double(next.origin.x), Double(next.origin.y), Double(next.origin.z)),
                              SIMD3(Double(next.direction.x), Double(next.direction.y), Double(next.direction.z)))
        var pick = renderer.hovered == 0 ? nil : PickID(raw: renderer.hovered)
        // While a plane is being asked for, the grid floor (the XY plane) answers too.
        if pick == nil, renderer.showGrid, model.showsOriginPlanes, let ray = model.clickRay,
           ray.direction.z.magnitude > 1e-9, -ray.origin.z / ray.direction.z > 0 {
            pick = OriginPlane.xy.pickID
        }
        // Test ▸ Motion: the piece that went in may no longer be under the pointer. Clicked at the same spot again, it comes out.
        if model.motionOpen, !additive, !whole, model.pendingTool == nil, model.motion.pressedIn, let last = lastPress, last.pose == renderer.camera.pose,
           hypot(p.x - last.at.x, p.y - last.at.y) < 6, let piece = model.motion.piece, model.pressMotion(piece) {
            refreshOverlay()
            return
        }
        model.click(pick, additive: additive, single: single, whole: whole)
        lastPress = model.motionOpen && model.motion.pressedIn ? (p, renderer.camera.pose) : nil
        refreshOverlay()
    }
    /// Where a piece was last pressed in, and the view then.
    private var lastPress: (at: NSPoint, pose: CameraPose)?

    override func rightMouseDown(with event: NSEvent) { lastDrag = location(event); downPoint = lastDrag; dragged = false; rollDragRaw = nil }
    /// A right-click without dragging (dragging pans) opens the menu for what's under the cursor.
    override func rightMouseUp(with event: NSEvent) {
        defer { lastDrag = nil }
        if !dragged { showContextMenu(event) }
    }

    private func showContextMenu(_ event: NSEvent) {
        guard let model, let renderer else { return }
        let p = location(event)
        let pick = renderer.hovered == 0 ? nil : PickID(raw: renderer.hovered)
        let r = renderer.camera.ray(at: p, viewSize: bounds.size)
        let ray = (SIMD3(Double(r.origin.x), Double(r.origin.y), Double(r.origin.z)),
                   SIMD3(Double(r.direction.x), Double(r.direction.y), Double(r.direction.z)))
        // For "Hole Here": how big a point is where the right-click lands (see clickRayNext).
        let next = renderer.camera.ray(at: CGPoint(x: p.x + 1, y: p.y), viewSize: bounds.size)
        model.clickRayNext = (SIMD3(Double(next.origin.x), Double(next.origin.y), Double(next.origin.z)),
                              SIMD3(Double(next.direction.x), Double(next.direction.y), Double(next.direction.z)))
        var items = model.contextItems(for: pick, ray: ray)
        if model.sketchSession == nil, model.pendingTool == nil {
            items += [.separator, .action(model.sectionActive ? "Turn Off Section Analysis" : "Section Analysis",
                                          symbol: DesignTool.sectionAnalysis.symbol) {
                model.setSectionAnalysis(!model.sectionActive)
            }]
        }
        if model.sketchSession == nil, model.pendingTool == nil {
            items += [.separator, .action(model.explodeOn ? "Leave Exploded View" : "Exploded View",
                                          symbol: "rectangle.expand.vertical") { model.setExplodedView(!model.explodeOn) }]
            items += [.separator, .action(model.renderView ? "Leave Render View" : "Render View",
                                          symbol: "camera") { model.setRenderView(!model.renderView) }]
            if model.renderView, !model.showRenderOptions {
                items += [.action("Show Render Options", symbol: "slider.horizontal.3") { model.showRenderOptions = true }]
            }
        }
        if model.sketchSession == nil, model.pendingTool == nil, model.visualStyle.isShaded {
            items += [.separator, .action(model.printPreview ? "Leave 3D Print Preview" : "FDM 3D Print Preview",
                                          symbol: "square.stack.3d.up") { model.setPrintPreview(!model.printPreview) }]
        }
        let menu = ContextMenuBuilder.menu(items) { [weak self] in self?.refreshOverlay() }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
    override func rightMouseDragged(with event: NSEvent) { navigateByDragging(event, bindings: navigation.right) }
    override func otherMouseDown(with event: NSEvent) { lastDrag = location(event); downPoint = lastDrag; dragged = false; rollDragRaw = nil }
    override func otherMouseDragged(with event: NSEvent) { navigateByDragging(event, bindings: navigation.middle) }

    /// The navigation settings, read again only when they change (this is asked for on every mouse move).
    private var navigation: NavigationConfig {
        let raw = UserDefaults.standard.string(forKey: Preferences.navigation)
        if let cachedNavigation, cachedNavigationSource == raw { return cachedNavigation }
        let config = Preferences.navigationConfig
        cachedNavigation = config
        cachedNavigationSource = raw
        return config
    }
    private var cachedNavigation: NavigationConfig?
    private var cachedNavigationSource: String?

    /// Orbits, pans or zooms by a drag, as the settings bind the button and the modifier keys held.
    private func navigateByDragging(_ event: NSEvent, bindings: NavBindings) {
        var action = navAction(bindings[NavModifier(event.modifierFlags)])
        // ⇧ with the key that rolls snaps the roll; ⇧ alone is its own binding.
        let snapping = event.modifierFlags.contains(.shift)
        if snapping, event.modifierFlags.contains(.option), navAction(bindings.option) == .roll { action = .roll }
        let config = navigation
        let before = lastDrag
        drag(event) { dx, dyUp in  // `drag` gives dy upward-positive
            guard let renderer else { return }
            if action == .roll {
                // The picture follows the pointer round the middle of the free part of the view; with ⇧ it
                // lands on every 15°, however the pointer wandered between.
                guard let before, let angle = turnAroundCenter(from: before, to: location(event)) else { return }
                let raw = (rollDragRaw ?? renderer.camera.roll) + angle
                rollDragRaw = raw
                renderer.camera.roll = snapping ? (raw / Self.rollSnap).rounded() * Self.rollSnap : remainder(raw, 2 * .pi)
                return
            }
            config.navigate(&renderer.camera, action, input: .drag, dx: dx, dy: -dyUp, viewHeight: Float(bounds.height))
        }
    }

    /// A drag on empty space in a sketch with the keys that roll (⌥, or ⇧⌥ to land on round angles): it turns the
    /// sketch on its paper instead of selecting. Any other drag in a sketch selects, and never turns the view.
    private func dragRollsSketch(_ event: NSEvent) -> Bool {
        guard model?.sketchSession != nil else { return false }
        let bindings = navigation.left
        if navAction(bindings[NavModifier(event.modifierFlags)]) == .roll { return true }
        return event.modifierFlags.contains(.shift) && event.modifierFlags.contains(.option) && navAction(bindings.option) == .roll
    }

    /// Where a roll drag would have the picture without snapping, so the snapping doesn't eat small movements.
    private var rollDragRaw: Float?
    static let rollSnap = Float.pi / 12

    /// Rolling turns a sketch's picture; with nothing to roll, the input does nothing.
    private func navAction(_ action: NavAction) -> NavAction {
        action == .roll && model?.sketchSession == nil ? .none : action
    }

    /// How far, counter-clockwise on screen, the pointer went round the middle of the view between two points.
    private func turnAroundCenter(from a: NSPoint, to b: NSPoint) -> Float? {
        guard let shift = renderer?.camera.centerShift else { return nil }
        let c = NSPoint(x: bounds.midX + CGFloat(shift.x) * bounds.width / 2, y: bounds.midY - CGFloat(shift.y) * bounds.height / 2)
        let va = CGVector(dx: a.x - c.x, dy: c.y - a.y), vb = CGVector(dx: b.x - c.x, dy: c.y - b.y)  // y up
        guard hypot(va.dx, va.dy) > 8, hypot(vb.dx, vb.dy) > 8 else { return nil }  // too near the middle to have a direction
        let turn = atan2(va.dx * vb.dy - va.dy * vb.dx, va.dx * vb.dx + va.dy * vb.dy)
        return Float(turn)
    }

    private func drag(_ event: NSEvent, _ apply: (Float, Float) -> Void) {
        let p = location(event)
        guard let last = lastDrag else { lastDrag = p; return }
        let dx = Float(p.x - last.x), dy = Float(p.y - last.y)
        if let down = downPoint, hypot(p.x - down.x, p.y - down.y) > 4 { dragged = true }  // a click may jitter a little
        apply(dx, -dy)  // view is flipped: screen-up is negative y
        lastDrag = p
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        guard let renderer else { return }
        let config = navigation
        let touch = ScrollMovement(event).input == .trackpad
        let action = navAction((touch ? config.trackpad : config.wheel)[NavModifier(event.modifierFlags)])
        let scroll = ScrollMovement(event, sideways: action == .pan)
        config.navigate(&renderer.camera, action, input: scroll.input, dx: scroll.dx, dy: scroll.dy, viewHeight: Float(bounds.height),
                        cursor: ZoomAnchor(point: location(event), viewSize: bounds.size))
        needsDisplay = true
    }

    override func rotate(with event: NSEvent) {
        guard let renderer else { return }
        navigation.rotate(&renderer.camera, degrees: event.rotation, sketching: model?.sketchSession != nil)
        needsDisplay = true
    }

    override func magnify(with event: NSEvent) {
        guard let renderer else { return }
        navigation.pinch(&renderer.camera, magnification: Float(event.magnification),
                         cursor: ZoomAnchor(point: location(event), viewSize: bounds.size))
        needsDisplay = true
    }

    // MARK: keyboard

    override func keyDown(with event: NSEvent) {
        guard let model else { return super.keyDown(with: event) }
        let plainKey = event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        if plainKey, event.keyCode == 53, OpenToolLists.closeLast() { return }
        if let session = model.sketchSession, plainKey {
            if session.pendingText == nil, Shortcuts.matches(.sketchPanel, event) {                      // the shortcut panel's key (Space)
                if !event.isARepeat { model.showSketchShortcuts.toggle() }
                return
            }
            switch event.keyCode {
            case 53: session.escape(); refreshOverlay(); return                                      // Esc
            case 51, 117:                                                                             // ⌫ ⌦
                model.deleteInSketch()
                refreshOverlay()
                return
            case 36, 76:                                                                              // Return
                if session.typed.isEmpty, !session.isPatterning, !session.isMirroring, !session.isOffsetting, !session.canFinishControlSpline { model.finishSketch() } else { model.commitSketchTyped(); refreshOverlay() }
                return
            case 125 where session.hasSideCount, 126 where session.hasSideCount:             // ↓ ↑: fewer or more sides
                session.adjustSides(by: event.keyCode == 126 ? 1 : -1)
                refreshOverlay()
                return
            case 48 where !session.inputFields.isEmpty:                                               // Tab
                focusSketchField(session.inputFields[0], typing: nil)
                return
            default: break
            }
            // Typing a number while drawing goes into the first field that has no value yet.
            let fields = session.inputFields
            if !fields.isEmpty, let chars = event.characters, chars.count == 1, "0123456789.-".contains(chars) {
                focusSketchField(fields.first { session.typed[$0] == nil } ?? fields[0], typing: chars)
                return
            }
            if let key = event.charactersIgnoringModifiers?.lowercased().first,
               let tool = SketchTool.forKey(key, current: session.tool, lastMode: session.mode(of:)) {
                model.setSketchTool(tool)
                refreshOverlay()
                return
            }
        } else if event.keyCode == 53 {
            if model.moldPicking != nil { model.moldPicking = nil }
            else if model.pickingRenderFocus { model.togglePickingRenderFocus() }
            else if model.isPickingSketchPlane { model.cancelSketchPlanePick() }
            else if model.pickingSideDown { model.endSideDownPick() }
            else if model.paintBrush != nil { model.endPainting() }
            else if model.pickingFitSpot { model.endFitSpotPick() }
            else if model.makingMove != nil { model.endMakingMove() }
            else if model.pendingTool != nil { model.cancelTool() }
            else if model.selection.isEmpty, model.dragHandle != nil || model.featureWithoutHandle != nil { model.leaveFeatureEdit() }
            else if model.selection.isEmpty, model.section != nil { model.endSection() }
            else { model.clearSelection() }
            refreshOverlay()
            return
        } else if plainKey, event.keyCode == 36 || event.keyCode == 76, model.pendingTool != nil || model.dragHandle != nil || model.featureWithoutHandle != nil {  // Return
            if model.pendingTool != nil { model.confirmTool() } else { model.finishFeatureEdit() }
            refreshOverlay()
            return
        } else if Shortcuts.matches(.tool(.extrude), event) {
            model.run(.extrude)
            refreshOverlay()
            return
        }
        super.keyDown(with: event)
    }

    /// Edit ▸ Delete (sent down the responder chain): the same as ⌫ while sketching, else the selected step.
    @objc func delete(_ sender: Any?) {
        guard let model, model.deleteSelected() else { return NSSound.beep() }
        refreshOverlay()
    }

    /// A click on a viewport label: picks the plane it names, or opens the dimension it belongs to.
    private func labelClicked(_ id: EntityID) {
        guard let model else { return }
        if model.showsOriginPlanes, let plane = OriginPlane(labelID: id) {
            model.clickRay = nil  // a label click places things at the plane's origin
            model.click(plane.pickID, additive: false)
            refreshOverlay()
        } else if let curve = DimensionLabel.curve(ofReference: id) {
            model.sketchCommand { $0.dimensionReference(curve) }  // a measured size becomes a dimension
            refreshOverlay()
        } else if let session = model.sketchSession, session.sketch.dimensions.contains(where: { $0.id == id }) {
            session.editingDimension = id  // only a real dimension: the pending readouts are not one to edit
        }
    }

    func refreshOverlay() {
        guard let renderer, let model else { return }
        renderer.setOverlay(model.sketchOverlay())
        renderer.selected = model.highlighted
        renderer.wholeBodies = hoverTakesWholePart
        needsDisplay = true
    }

    // MARK: dimension editor popover

    /// Shows the dimension editor as a popover on the label being edited, and closes it when done.
    private func syncPopover() {
        guard let model, let session = model.sketchSession, let id = session.editingDimension,
              let label = labels[id], !label.isHidden else {
            if popover != nil { closePopover() }
            return
        }
        guard popoverID != id || popover?.isShown != true else { return }
        popover?.close()
        let p = NSPopover()
        p.behavior = .transient
        p.delegate = self
        p.contentViewController = NSHostingController(rootView: DimensionEditor(
            model: model, session: session, dimensionID: id,
            onDone: { [weak self] in self?.closePopover() }))
        p.show(relativeTo: label.bounds, of: label, preferredEdge: .maxY)
        popover = p
        popoverID = id
    }

    private func closePopover() {
        let p = popover
        popover = nil
        popoverID = nil
        p?.close()
        model?.sketchSession?.editingDimension = nil
        refreshOverlay()
    }

    func popoverDidClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover, closed === popover else { return }
        popover = nil
        popoverID = nil
        model?.sketchSession?.editingDimension = nil
        needsDisplay = true
    }

    // MARK: dimension labels

    func updateLabels() {  // not private: tests lay the controls out with it
        guard let renderer, let model else { return }
        let wanted = model.dimensionLabels()
        let ids = Set(wanted.map(\.id))
        for (id, view) in labels where !ids.contains(id) {
            view.removeFromSuperview()
            labels[id] = nil
            // A label that goes away under the pointer (clicked, say) never hears that the pointer left it.
            if hoveredPlaneLabel?.labelID == id { labelHover(id, inside: false) }
        }
        // Where each label goes: on its anchor, or for a radius or diameter standing clear of the curve; and
        // never on top of a label placed before it (dimensions first, then the lighter measured sizes).
        var placed: [CGRect] = []
        let clicksThrough = model.sketchSession.map { !$0.tool.clicksOpenSizes } ?? false
        for l in wanted {
            let view: DimensionLabelView
            if let existing = labels[l.id] {
                view = existing
            } else {
                view = DimensionLabelView(frame: .zero)
                view.dark = isDark
                let id = l.id
                view.onClick = { [weak self] in self?.labelClicked(id) }
                view.onHover = { [weak self] inside in self?.labelHover(id, inside: inside) }
                addSubview(view)
                labels[l.id] = view
            }
            // Only what changed: this runs for every label on every frame.
            let tip = l.reference ? "Measured size · click to make it a dimension you can set"
                : l.isDimension ? "Dimension · click to change its value" : nil
            if view.stringValue != l.text {
                view.stringValue = l.text
                view.sizeToFit()
            }
            view.isReference = l.reference
            view.isDimension = l.isDimension
            view.isEditingHighlight = l.editing
            view.passesClicks = l.passesClicks || clicksThrough  // the tool's click may land on a value: it is meant for what is under it
            if view.toolTip != tip { view.toolTip = tip }
            guard let p = renderer.camera.project(l.world, viewSize: bounds.size) else {
                view.isHidden = true
                continue
            }
            view.isHidden = false
            var center = p
            if let out = l.outward, let tip = renderer.camera.project(l.world + out, viewSize: bounds.size) {
                let d = CGVector(dx: tip.x - p.x, dy: tip.y - p.y), len = hypot(d.dx, d.dy)
                if len > 1e-3 {
                    let u = CGVector(dx: d.dx / len, dy: d.dy / len)
                    // Half the label's extent along that direction, plus a gap: its near edge clears the curve.
                    let reach = abs(u.dx) * view.frame.width / 2 + abs(u.dy) * view.frame.height / 2 + 8
                    center = CGPoint(x: p.x + u.dx * reach, y: p.y + u.dy * reach)
                }
            }
            var frame = CGRect(x: center.x - view.frame.width / 2, y: center.y - view.frame.height / 2,
                               width: view.frame.width, height: view.frame.height)
            for _ in 0..<8 {
                guard let hit = placed.first(where: { $0.insetBy(dx: -2, dy: -2).intersects(frame) }) else { break }
                frame.origin.y = hit.maxY + 4  // below the one in the way
            }
            view.setFrameOrigin(frame.origin)
            placed.append(frame)
        }
        // Labels sit above the constraint glyphs, so they stay clickable.
        if updateGlyphs(avoiding: placed) { for view in labels.values { addSubview(view) } }
        updatePrompt()
        syncPopover()
        syncManipulator()
        syncDialView()
        syncHandleField()
        syncSketchFields()
        syncPatternHUD()
        syncTextEntry()
        syncStrengthHUD()
        fitControls()
    }

    /// Shows the Move/Rotate manipulator on the selected Move feature, or takes it away.
    private func syncManipulator() {
        guard let renderer, let model, let place = model.manipulatorPlacement,
              let layout = ManipulatorLayout(middle: place.middle, turn: place.turn, frame: place.frame, camera: renderer.camera, viewSize: bounds.size) else {
            manipulatorView?.removeFromSuperview()
            manipulatorView = nil
            manipulatorLayout = nil
            if manipulatorHover != nil { manipulatorHover = nil; updateCursor() }
            return
        }
        let view: ManipulatorView
        if let existing = manipulatorView {
            view = existing
        } else {
            view = ManipulatorView(frame: bounds)
            view.autoresizingMask = [.width, .height]
            addSubview(view)
            manipulatorView = view
        }
        view.frame = bounds
        view.hover = manipulatorHover
        view.active = model.manipulatorActivePart
        view.layout = layout
        manipulatorLayout = layout
    }

    /// The Text tool's fields: the words and, beside them, the size of the letters. They appear where the tool was
    /// clicked, the words focused, until Return or Esc.
    private func syncTextEntry() {
        guard let renderer, let session = model?.sketchSession, let at = session.pendingText?.position else {
            for f in [textEntryField, textHeightField].compactMap({ $0 }) {
                if f.currentEditor() != nil { window?.makeFirstResponder(self) }
                f.removeFromSuperview()
            }
            textEntryField = nil
            textHeightField = nil
            return
        }
        let field: ValueField, sizeField: ValueField
        if let existing = textEntryField, let existingSize = textHeightField {
            field = existing
            sizeField = existingSize
            if textEntryFor != session.editingText {  // now editing another text: show its words and size
                field.stringValue = session.textEntryInitial
                sizeField.stringValue = session.textHeightDraft
                sizeField.textColor = .labelColor
                field.currentEditor()?.selectAll(nil)
            }
        } else {
            field = ValueField(frame: .zero)
            field.alignment = .left
            field.font = .systemFont(ofSize: 13)
            field.placeholderString = "Type the text, then Return"
            field.stringValue = session.textEntryInitial  // editing: the words as they are
            field.delegate = self
            sizeField = ValueField(frame: .zero)
            sizeField.placeholderString = "Size"
            sizeField.toolTip = "Height of the capital letters · a length such as 12 or 12 mm, or a parameter · Tab switches between the text and its size"
            sizeField.stringValue = session.textHeightDraft
            sizeField.completions = { [weak self] in self?.model?.completionCandidates() ?? [] }
            sizeField.delegate = self
            let layer = raiseControls()
            layer.addSubview(field)
            layer.addSubview(sizeField)
            textEntryField = field
            textHeightField = sizeField
            DispatchQueue.main.async { [weak self, weak field] in
                guard let field, field.superview != nil else { return }
                self?.window?.makeFirstResponder(field)
                field.selectText(nil)
            }
        }
        textEntryFor = session.editingText
        raiseControls()
        let w = session.frame.point(at.x, at.y)
        guard let p = renderer.camera.project(SIMD3(Float(w.x), Float(w.y), Float(w.z)), viewSize: bounds.size) else { return }
        let wordsWidth: CGFloat = 220, sizeWidth: CGFloat = 84, gap: CGFloat = 6, height: CGFloat = 24
        let width = min(wordsWidth + gap + sizeWidth, bounds.width)
        // Below the baseline: the letters appear above it as they are typed, and the boxes must not hide them.
        let x = min(max(p.x, 0), max(bounds.width - width, 0))
        let y = min(max(p.y + 16, 0), max(bounds.height - height, 0))
        let sizeFieldWidth = min(sizeWidth, max(width - gap - 40, 40))
        field.frame = NSRect(x: x, y: y, width: width - gap - sizeFieldWidth, height: height)
        sizeField.frame = NSRect(x: x + width - sizeFieldWidth, y: y, width: sizeFieldWidth, height: height)
    }

    // MARK: typed values

    /// Keeps each arrow's size field just right of its tip, showing the stored size (or the size being dragged).
    /// Tells the taper dial how the camera sees it (which way to spread its arc, and how big to draw it), and redraws
    /// it when that changes.
    private func syncDialView() {
        guard let renderer, let model, model.showsDial else { return }
        let cam = renderer.camera
        func tenth(_ v: SIMD3<Float>) -> SIMD3<Double> { SIMD3(Double((v.x * 10).rounded() / 10), Double((v.y * 10).rounded() / 10), Double((v.z * 10).rounded() / 10)) }
        // How long 1 mm looks, where the dial is.
        let at = cam.target, size = bounds.size
        guard let a = cam.project(at, viewSize: size), let b = cam.project(at + cam.right, viewSize: size) else { return }
        let pointsPerMM = Double(hypot(b.x - a.x, b.y - a.y))
        guard pointsPerMM > 1e-6 else { return }
        let mmPerPoint = exp((log(1 / pointsPerMM) * 10).rounded() / 10)  // to about 10%
        if model.updateDialView(DocumentModel.DialView(forward: tenth(cam.forward), right: tenth(cam.right), mmPerPoint: mmPerPoint)) {
            refreshOverlay()
        }
    }

    private func syncHandleField() {
        guard let renderer, let model, case let handles = model.dragHandles.filter({ model.showsField($0) }), !handles.isEmpty else {
            if !handleFields.isEmpty {
                if handleFields.values.contains(where: { $0.currentEditor() != nil }) { window?.makeFirstResponder(self) }
                handleFields.values.forEach { $0.removeFromSuperview() }
                handleFields = [:]
                handleFieldFeatures = [:]
                featureHUD?.removeFromSuperview()
                featureHUD = nil
            }
            return
        }
        let layer = raiseControls()
        if featureHUD == nil {
            let hud = SelfSizingHostingView(rootView: FeatureHUD(model: model))
            layer.addSubview(hud)
            featureHUD = hud
        }
        let slots = Set(handles.map(\.slot))
        for (slot, field) in handleFields where !slots.contains(slot) {
            if field.currentEditor() != nil { window?.makeFirstResponder(self) }
            field.removeFromSuperview()
            handleFields[slot] = nil
            handleFieldFeatures[slot] = nil
        }
        for slot in slots where handleFields[slot] == nil {
            let field = ValueField(frame: .zero)
            field.handleSlot = slot
            field.completions = { [weak self] in self?.model?.completionCandidates() ?? [] }
            field.delegate = self
            field.onFocus = { [weak self, weak field] in
                self?.model?.activeHandleSlot = slot
                field?.toolTip = nil
            }
            layer.addSubview(field)
            handleFields[slot] = field
        }
        raiseControls()
        let reset = model.handleFieldReset != seenHandleFieldReset
        if reset {
            // An option beside the fields changed the feature; what was typed is stored already.
            seenHandleFieldReset = model.handleFieldReset
            for (slot, field) in handleFields where field.currentEditor() != nil {
                handlePreviewTask?.cancel()
                handleFieldFeatures[slot]?.text = field.stringValue  // or it is stored again, on whatever size the field is for by now
                window?.makeFirstResponder(self)
            }
        }
        var placed: [NSRect] = []
        // The room a hole's move dot needs around it (about 22 points each way), where no field goes.
        let moveDotZone: NSRect? = model.holeMoveDot.flatMap {
            renderer.camera.project(SIMD3(Float($0.x), Float($0.y), Float($0.z)), viewSize: bounds.size)
        }.map { NSRect(x: $0.x - 22, y: $0.y - 22, width: 44, height: 44) }
        // The room the taper dial's arc takes on screen: no arrow's field or the options panel sits on it.
        let dialZone: NSRect? = model.dragHandles.lazy.compactMap { h -> NSRect? in
            guard let dial = h.dial, !dial.wraps else { return nil }  // a revolve's dot sits on the body, its field beside it
            let points = (0...16).compactMap { i -> CGPoint? in
                let a = -dial.reach + 2 * dial.reach * Double(i) / 16
                let q = h.base + dial.radius * (cos(a) * h.direction + sin(a) * dial.side)
                return renderer.camera.project(SIMD3(Float(q.x), Float(q.y), Float(q.z)), viewSize: self.bounds.size)
            }
            guard let minX = points.map(\.x).min(), let maxX = points.map(\.x).max(),
                  let minY = points.map(\.y).min(), let maxY = points.map(\.y).max() else { return nil }
            return NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).insetBy(dx: -10, dy: -10)
        }.first
        for h in handles {
            guard let field = handleFields[h.slot], let text = model.handleFieldText(for: h.slot) else { continue }
            // The same field for another size (a hole's depth gone, its first field is the diameter's): what it holds is no answer to that.
            let otherSize = field.caption != h.label && field.currentEditor() != nil && handleFieldFeatures[h.slot]?.text != text
            field.caption = h.label
            let size = NSSize(width: 110 + field.captionRoom, height: 24)
            // Not while typing in it: a new step's field opens under the pointer, and the tip would cover Cancel and Create.
            let words = field.currentEditor() == nil ? "\(h.label): type a size or an expression, then press Return · Tab for the next · Esc cancels" : nil
            if field.toolTip != words { field.toolTip = words }
            // Another feature took the field over (picked in the timeline, which leaves focus where it was):
            // end editing first, which stores what was typed on the feature it was for, then show the new one's size.
            let otherFeature = handleFieldFeatures[h.slot].map { $0.id != h.featureID } ?? false
            if otherFeature, field.currentEditor() != nil {
                handlePreviewTask?.cancel()
                window?.makeFirstResponder(self)
                if field.currentEditor() != nil { field.abortEditing() }
            }
            if otherSize, !otherFeature {
                handlePreviewTask?.cancel()
                field.abortEditing()
                window?.makeFirstResponder(self)
            }
            if reset || otherFeature || otherSize { handleFieldFeatures[h.slot] = (h.featureID, text); field.stringValue = text }
            let editor = field.currentEditor()
            // In hand but not typed in: a size changed elsewhere (the Inspector, Undo) shows here too, or Return puts the old one back.
            let untouched = model.handleDraft == nil && field.stringValue == handleFieldFeatures[h.slot]?.text
            if editor == nil || (untouched && field.stringValue != text) {
                field.stringValue = text
                handleFieldFeatures[h.slot] = (h.featureID, text)
                editor?.selectAll(nil)
            }
            field.textColor = model.previewInvalid && h.slot == model.activeHandleSlot ? .systemRed : .labelColor
            let tip = h.anchor
            var anchor = renderer.camera.project(SIMD3(Float(tip.x), Float(tip.y), Float(tip.z)), viewSize: bounds.size)
            if h.slot == 0, let layout = manipulatorLayout, let part = model.manipulatorActivePart {
                // On the manipulator's arrow or ring; up beside the middle when that one points at the viewer.
                anchor = layout.anchor(for: part) ?? CGPoint(x: layout.center.x + 40, y: layout.center.y - 40)
            }
            guard let p = anchor else {
                field.isHidden = true
                continue
            }
            field.isHidden = false
            // Never on the floating browser or inspector, where it would look like part of them.
            let minX = min(panelInsets.left, bounds.width * 0.45)
            let maxX = max(bounds.width - min(panelInsets.right, bounds.width * 0.45) - size.width, minX)
            var x = min(max(p.x + 26, minX), maxX)
            let maxY = max(clearBottom - size.height, clearTop)
            var y = min(max(p.y - size.height / 2, clearTop), maxY)
            // A hole's move dot has to stay easy to grab: a field that would crowd it moves out to the side of it.
            if let dot = moveDotZone, dot.intersects(NSRect(origin: NSPoint(x: x, y: y), size: size)) {
                x = dot.maxX <= maxX ? dot.maxX : max(dot.minX - size.width, minX)
            }
            // An arrow's field stays off the dial's arc: it moves out to the side of it.
            if h.dial == nil, let zone = dialZone, zone.intersects(NSRect(origin: NSPoint(x: x, y: y), size: size)) {
                x = zone.maxX + 6 <= maxX ? zone.maxX + 6 : max(zone.minX - size.width - 6, minX)
            }
            // Two arrows can end close together: the later field steps down out of the earlier one's way.
            for _ in 0..<4 where placed.contains(where: { $0.insetBy(dx: -2, dy: -2).intersects(NSRect(origin: NSPoint(x: x, y: y), size: size)) }) {
                y = min(y + size.height + 4, maxY)
            }
            field.frame = clearOfDraggers(NSRect(origin: NSPoint(x: x, y: y), size: size), also: placed.map { $0.insetBy(dx: -2, dy: -2) },
                                          minX: minX, maxX: maxX, maxY: maxY)
            placed.append(field.frame)
        }
        if let hud = featureHUD, let first = placed.first {  // the options panel sits just below the first field
            // Kept clear of the floating browser and inspector: it moves left of the inspector rather than onto it, and goes
            // in two rows when one is wider than the room between them. One row is tried again when the room or the step changes.
            let hudMinX = min(panelInsets.left, bounds.width * 0.45)
            let room = HUDRoom(feature: handles[0].featureID, width: bounds.width - hudMinX - min(panelInsets.right, bounds.width * 0.45))
            if hudRoom != room {
                hudRoom = room
                hud.rootView = FeatureHUD(model: model)
            }
            if !hud.rootView.stacked, hud.fittingSize.width > room.width { hud.rootView = FeatureHUD(model: model, stacked: true) }
            let s = hud.fittingSize
            let below = placed.map(\.maxY).max() ?? first.maxY
            let hudMaxX = max(bounds.width - min(panelInsets.right, bounds.width * 0.45) - s.width, hudMinX)
            var frame = NSRect(x: min(max(first.minX, hudMinX), hudMaxX),
                               y: min(below + 6, max(clearBottom - s.height, clearTop)), width: s.width, height: s.height)
            if let zone = dialZone, zone.intersects(frame) {  // under the dial's arc, or above it when there's no room
                frame.origin.y = zone.maxY + 6 + s.height <= bounds.height ? zone.maxY + 6 : max(zone.minY - s.height - 6, 0)
            }
            // And off the arrows and ring handles, without landing on the fields or the dial.
            hud.frame = clearOfDraggers(frame, also: arrowZones + placed + (dialZone.map { [$0] } ?? []),
                                        minX: hudMinX, maxX: hudMaxX, maxY: clearBottom - s.height)
        }
        if model.handleFocusRequest != seenHandleFocusRequest {
            // A new feature: select its size so typing replaces it (outside drawing, to be safe).
            seenHandleFocusRequest = model.handleFocusRequest
            let slot = model.handleFocusSlot ?? handles[0].slot
            model.handleFocusSlot = nil
            DispatchQueue.main.async { [weak self] in
                guard let field = self?.handleFields[slot], field.superview != nil else { return }
                self?.window?.makeFirstResponder(field)
                field.selectText(nil)
            }
        }
    }

    /// Previews a typed handle size once typing pauses.
    private func scheduleHandlePreview(_ text: String, slot: Int) {
        handlePreviewTask?.cancel()
        handlePreviewTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self, let model = self.model else { return }
            model.activeHandleSlot = slot
            if !model.previewHandle(text) { self.handleFields[slot]?.textColor = .systemRed }
            self.refreshOverlay()
        }
    }

    /// Shows the fields for the sketch step in progress next to where the next point will go.
    private func syncSketchFields() {
        guard let renderer, let model, let session = model.sketchSession, !session.inputFields.isEmpty,
              let t = session.manipulatorMiddle ?? session.target()?.position else {
            removeSketchFields()
            return
        }
        let inputs = session.inputFields
        if inputs != sketchFieldOrder { buildSketchFields(inputs) }
        guard let panel = sketchPanel else { return }
        raiseControls()
        for input in inputs {
            guard let f = sketchFields[input] else { continue }
            if f.currentEditor() == nil {
                f.stringValue = session.typed[input] ?? session.liveValue(input).map { formatDimension($0, kind: input.unit) } ?? ""
            }
            f.textColor = session.typedIsInvalid(input) ? .systemRed : (session.typed[input] != nil ? .labelColor : .secondaryLabelColor)
        }
        updateSketchParameterButton()
        // Beside where the shape starts (a rectangle's corner, a circle's center), so the sizes are typed where
        // they apply; for the other tools beside the next point.
        let startsAtFirstClick: Set<SketchTool> = [.rectangle, .centerRectangle, .roundedRectangle, .centerRoundedRectangle, .slot, .overallSlot, .slotCenterPoint, .arcSlotCenter, .circle, .circle2Point, .polygon, .circumscribedPolygon, .edgePolygon, .triangle]
        let anchor = session.gearAnchor ?? (session.manipulatorMiddle == nil && startsAtFirstClick.contains(session.tool)
            ? session.clicks.first?.position ?? t : t)
        let world = session.frame.point(anchor.x, anchor.y)
        guard let p = renderer.camera.project(SIMD3(Float(world.x), Float(world.y), Float(world.z)), viewSize: bounds.size) else {
            panel.isHidden = true
            return
        }
        panel.isHidden = false
        let size = panel.fittingSize
        // Beside the next point; under the ring when the manipulator is on.
        let below = session.manipulatorMiddle != nil && !session.isOffsetting
        var x = below ? p.x - size.width / 2 : p.x + 20
        var y = p.y + (below ? ManipulatorLayout.ringRadius + 12 : 20)
        if below, y + size.height > bounds.height - 48 { y = p.y - ManipulatorLayout.ringRadius - 12 - size.height }  // no room: above the ring
        if session.isOffsetting, let tip = manipulatorLayout?.anchor(for: .axis(.x)) {  // beside the arrow's tip
            // Past the tip, on the side the arrow points to, so the field never covers the arrow's body.
            let tail = manipulatorLayout?.arrows.first { $0.axis == .x }?.tail ?? tip
            x = tip.x >= tail.x ? tip.x + 12 : tip.x - 12 - size.width
            y = tip.y - size.height / 2
        }
        // Never under the floating browser or inspector, where it would look like part of them.
        let minX = min(panelInsets.left, bounds.width * 0.45)
        let maxX = max(bounds.width - min(panelInsets.right, bounds.width * 0.45) - size.width, minX)
        x = min(max(x, minX), maxX)
        let maxY = max(bounds.height - min(panelInsets.bottom, bounds.height * 0.3) - size.height, 0)
        y = min(max(y, 0), maxY)
        panel.frame = clearOfDraggers(NSRect(origin: NSPoint(x: x, y: y), size: size), minX: minX, maxX: maxX, maxY: maxY)
    }

    /// The screen areas of the manipulator's draggers (arrows, squares, ring handles, middle dot): no typed-value
    /// field or panel may sit on top of one, or it could not be grabbed.
    private var draggerZones: [NSRect] {
        guard let layout = manipulatorLayout else { return [] }
        func box(_ pts: [CGPoint]) -> NSRect? {
            guard let x0 = pts.map(\.x).min(), let x1 = pts.map(\.x).max(),
                  let y0 = pts.map(\.y).min(), let y1 = pts.map(\.y).max() else { return nil }
            return NSRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0).insetBy(dx: -4, dy: -4)
        }
        var zones = layout.arrows.compactMap { box($0.polygon) } + layout.squares.compactMap { box($0.corners) }
        let r = ManipulatorLayout.handleRadius + 2
        zones += layout.rings.map { NSRect(x: $0.handle.x - r, y: $0.handle.y - r, width: 2 * r, height: 2 * r) }
        let d = ManipulatorLayout.dotRadius + 2
        zones.append(NSRect(x: layout.center.x - d, y: layout.center.y - d, width: 2 * d, height: 2 * d))
        return zones
    }

    /// The same for the arrows of other features (an extrude's distance, a hole's depth): the head and the end
    /// of the shaft, where they are grabbed.
    private var arrowZones: [NSRect] {
        guard let renderer, let model, model.manipulatedFeature == nil else { return [] }
        let size = bounds.size, camera = renderer.camera
        return model.dragHandles.filter { $0.dial == nil }.flatMap { h -> [NSRect] in
            func at(_ q: SIMD3<Double>) -> CGPoint? { camera.project(SIMD3(Float(q.x), Float(q.y), Float(q.z)), viewSize: size) }
            guard let tip = at(h.base + h.direction * h.value), let base = at(h.base) else { return [] }
            let length = hypot(base.x - tip.x, base.y - tip.y)
            var zones = [NSRect(x: tip.x - 16, y: tip.y - 16, width: 32, height: 32)]
            if length > 16 {
                for along in stride(from: CGFloat(16), through: min(length, 52), by: 12) {
                    let t = along / length
                    zones.append(NSRect(x: tip.x + (base.x - tip.x) * t - 6, y: tip.y + (base.y - tip.y) * t - 6, width: 12, height: 12))
                }
            }
            return zones
        }
    }

    /// Moves `rect` the shortest way so it overlaps no dragger (nor anything in `also`), staying inside the
    /// allowed range. Gives it back unchanged when nothing is in the way or nothing clear is found.
    private func clearOfDraggers(_ rect: NSRect, also: [NSRect] = [], minX: CGFloat, maxX: CGFloat, maxY: CGFloat) -> NSRect {
        var rect = rect
        rect.origin.y = max(rect.minY, clearTop)
        return ControlPlacement.clear(rect, of: draggerZones + also, x: minX...max(maxX, minX), y: clearTop...max(maxY, clearTop))
    }

    /// Where the view comes out from under the toolbar: no field or panel over the part goes higher, onto the tools.
    private var clearTop: CGFloat { max(topInset, chromeTop) }
    /// And where the timeline and the status bar begin: none goes lower either.
    private var clearBottom: CGFloat { bounds.height - min(panelInsets.bottom, bounds.height * 0.3) }

    /// Shows the Pattern tool's options just under its fields, or takes them away.
    /// Strength's marks on the part (a lock where it is held, an arrow and the weight where it is pushed) and the bar over
    /// the picked faces. Each mark sits just off its faces on the side the force comes from; the bar above the faces.
    private func syncStrengthHUD() {
        guard let renderer, let model else { return }
        let cam = renderer.camera, size = bounds.size
        func screen(_ p: SIMD3<Double>) -> CGPoint? { cam.project(SIMD3(Float(p.x), Float(p.y), Float(p.z)), viewSize: size) }

        let marks = model.strengthMarks
        let ids = Set(marks.map(\.id))
        for (id, view) in strengthMarkViews where !ids.contains(id) {
            view.removeFromSuperview()
            strengthMarkViews[id] = nil
        }
        var placed: [NSRect] = []
        for mark in marks {
            guard let at = screen(mark.point), bounds.insetBy(dx: -20, dy: -20).contains(at) else {
                strengthMarkViews[mark.id]?.isHidden = true
                continue
            }
            // The arrow as it looks on screen: from a little before the face to the face.
            var angle = 0.0, offset = CGVector(dx: 0, dy: -18)
            if let d = mark.direction, let before = screen(mark.point - d * 10) {
                let v = CGVector(dx: at.x - before.x, dy: at.y - before.y), len = hypot(v.dx, v.dy)
                if len > 2 {
                    angle = atan2(Double(v.dy), Double(v.dx)) - .pi / 2  // the view is flipped: down is +y
                    offset = CGVector(dx: -v.dx / len * 34, dy: -v.dy / len * 34)
                }
            }
            let root = StrengthMarkView(mark: mark, angle: angle, pick: { [weak model] in model?.pickMark(mark) },
                                        peek: { [weak model] inside in
                                            model?.peekStrengthFaces(inside ? mark.faces : nil, ifShowing: inside ? nil : mark.faces)
                                        })
            let view: NSHostingView<StrengthMarkView>
            if let existing = strengthMarkViews[mark.id] {
                view = existing
                if existing.rootView.mark != mark || abs(existing.rootView.angle - angle) > 0.02 { existing.rootView = root }
            } else {
                view = NSHostingView(rootView: root)
                raiseControls().addSubview(view)
                strengthMarkViews[mark.id] = view
            }
            raiseControls()
            view.isHidden = false
            let s = view.fittingSize
            var frame = NSRect(x: at.x + offset.dx - s.width / 2, y: at.y + offset.dy - s.height / 2, width: s.width, height: s.height)
            if mark.kind == .weakest {
                // Right on the spot, whatever else is there.
                frame.origin = CGPoint(x: at.x - s.width / 2, y: at.y - s.height / 2)
                if view.frame != frame { view.frame = frame }
                continue
            }
            for _ in 0..<6 {
                guard let hit = placed.first(where: { $0.insetBy(dx: -2, dy: -2).intersects(frame) }) else { break }
                frame.origin.y = hit.maxY + 3
            }
            if view.frame != frame { view.frame = frame }
            placed.append(frame)
        }

        guard let faces = model.strengthPickedFaces, let anchor = model.faceAnchor(faces), let at = screen(anchor.point),
              !model.stressRunning else {
            strengthBar?.removeFromSuperview()
            strengthBar = nil
            return
        }
        let bar: SelfSizingHostingView<StrengthFaceBar>
        if let strengthBar {
            bar = strengthBar
        } else {
            bar = SelfSizingHostingView(rootView: StrengthFaceBar(model: model))
            raiseControls().addSubview(bar)
            strengthBar = bar
        }
        raiseControls()
        let frame = StrengthPlacement.bar(size: bar.fittingSize, at: at, in: bounds.size, avoiding: placed,
                                          panels: (panelInsets.left, panelInsets.right))
        if bar.frame != frame { bar.frame = frame }
    }

    private func syncPatternHUD() {
        guard model?.sketchSession?.isPatterning == true || model?.sketchSession?.isOffsetting == true,
              let model, let panel = sketchPanel, !panel.isHidden else {
            patternHUD?.removeFromSuperview()
            patternHUD = nil
            return
        }
        let hud: SelfSizingHostingView<SketchPatternHUD>
        if let patternHUD {
            hud = patternHUD
        } else {
            hud = SelfSizingHostingView(rootView: SketchPatternHUD(model: model))
            raiseControls().addSubview(hud)
            patternHUD = hud
        }
        raiseControls()
        let s = hud.fittingSize
        let x = min(max(panel.frame.minX, 0), max(bounds.width - s.width, 0))
        var y = panel.frame.maxY + 6
        if y + s.height > bounds.height { y = max(panel.frame.minY - 6 - s.height, 0) }
        hud.frame = clearOfDraggers(NSRect(x: x, y: y, width: s.width, height: s.height), also: [panel.frame],
                                    minX: 0, maxX: bounds.width - s.width, maxY: bounds.height - s.height)
    }

    private func buildSketchFields(_ inputs: [SketchInput]) {
        removeSketchFields()
        let panel = SketchFieldPanel()
        panel.orientation = .horizontal
        panel.spacing = DS.Spacing.labelGap
        panel.edgeInsets = NSEdgeInsets(top: DS.Spacing.space2, left: DS.Spacing.labelGap, bottom: DS.Spacing.space2, right: DS.Spacing.space2)
        panel.wantsLayer = true
        panel.layer?.cornerRadius = DS.Radius.sm
        panel.installBackdrop(cornerRadius: DS.Radius.sm)
        // An accent outline and a shadow set it apart from the panels around the viewport.
        panel.layer?.borderWidth = 1.5
        panel.applyColors()
        panel.layer?.shadowColor = NSColor.black.cgColor
        panel.layer?.shadowOpacity = 0.25
        panel.layer?.shadowRadius = 6
        panel.layer?.shadowOffset = CGSize(width: 0, height: -2)
        for input in inputs {
            let label = NSTextField(labelWithString: input.symbol)
            label.font = .systemFont(ofSize: 12, weight: .semibold)
            label.textColor = input.axis.map(ManipulatorView.color(of:)) ?? .secondaryLabelColor  // X red, Y green
            label.toolTip = input.rawValue
            let field = ValueField(frame: .zero)
            field.input = input
            field.completions = { [weak self] in self?.model?.completionCandidates() ?? [] }
            field.delegate = self
            field.toolTip = "\(input.rawValue): type a value or an expression · ↑ ↓ change a number (⇧ by ten\(model?.sketchSession?.isPatterning == true ? "" : ", ⌥ by a tenth")) · Tab for the next · Return to place it"
            field.widthAnchor.constraint(equalToConstant: 92).isActive = true
            panel.addArrangedSubview(label)
            panel.addArrangedSubview(field)
            sketchFields[input] = field
        }
        // A plain value being typed becomes a parameter with this (shown only then). It never takes the keyboard from the field.
        let button = NSButton(title: "Add parameter", target: self, action: #selector(addSketchParameter))
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.refusesFirstResponder = true
        button.toolTip = "Make this value a parameter and put its name in the field. Rename it in the Parameters list."
        button.isHidden = true
        panel.addArrangedSubview(button)
        sketchParameterButton = button
        // Start at the size the fields need: added at zero width, its frame would fight the fields'
        // fixed widths the first time it's measured (a "conflicting constraints" log).
        panel.setFrameSize(panel.fittingSize)
        raiseControls().addSubview(panel)
        sketchPanel = panel
        sketchFieldOrder = inputs
    }

    /// The field being typed in, when it holds a plain value.
    private var parameterCandidate: (input: SketchInput, field: ValueField)? {
        guard let (input, field) = sketchFields.first(where: { $0.value.currentEditor() != nil }),
              DocumentModel.parameterSeed(from: field.stringValue, fallback: input.unit) != nil else { return nil }
        return (input, field)
    }

    private func updateSketchParameterButton() {
        guard let button = sketchParameterButton else { return }
        let show = parameterCandidate != nil
        if button.isHidden == show { button.isHidden = !show; sketchPanel?.setFrameSize(sketchPanel?.fittingSize ?? .zero) }
    }

    @objc private func addSketchParameter() {
        guard let model, let session = model.sketchSession, let (input, field) = parameterCandidate else { return }
        let base: String
        switch input {
        case .length: base = "length"
        case .width: base = "width"
        case .height: base = "height"
        case .diameter: base = "diameter"
        case .radius: base = "radius"
        case .angle, .sweep, .turn: base = "angle"
        default: base = "size"
        }
        guard let name = model.addParameter(from: field.stringValue, named: base, fallback: input.unit) else { return }
        session.setTyped(input, name)
        field.stringValue = name
        field.currentEditor()?.selectedRange = NSRange(location: (name as NSString).length, length: 0)
        refreshOverlay()
    }

    private func removeSketchFields() {
        guard let panel = sketchPanel else { return }
        if sketchFields.values.contains(where: { $0.currentEditor() != nil }) { window?.makeFirstResponder(self) }
        panel.removeFromSuperview()
        sketchPanel = nil
        sketchFields = [:]
        sketchFieldOrder = []
        sketchParameterButton = nil
    }

    /// Moves typing into a sketch field, starting it with `typing` or selecting what's there.
    private func focusSketchField(_ input: SketchInput, typing text: String?) {
        guard let session = model?.sketchSession else { return }
        syncSketchFields()
        fitControls()
        guard let field = sketchFields[input] else { return }
        if let text {
            session.setTyped(input, text)
            field.stringValue = text
        }
        window?.makeFirstResponder(field)
        if let text {
            field.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
            refreshOverlay()
        } else {
            field.selectText(nil)
        }
    }

    func controlTextDidChange(_ note: Notification) {
        guard let field = note.object as? ValueField else { return }
        if let slot = field.handleSlot {
            field.textColor = .labelColor
            model?.activeHandleSlot = slot
            model?.handleDraft = field.stringValue
            scheduleHandlePreview(field.stringValue, slot: slot)
        } else if field === textEntryField, let session = model?.sketchSession {
            session.setTextDraft(field.stringValue)  // the letters appear in the sketch as they are typed
            refreshOverlay()
        } else if field === textHeightField, let session = model?.sketchSession {
            session.setTextHeightDraft(field.stringValue)  // and grow or shrink as the size is typed
            field.textColor = session.textHeightIsUsable ? .labelColor : .systemRed
            refreshOverlay()
        } else if let input = field.input, let session = model?.sketchSession {
            session.setTyped(input, field.stringValue)
            refreshOverlay()
            updateSketchParameterButton()
        }
    }

    func controlTextDidEndEditing(_ note: Notification) {
        // Clicking away from the handle's field keeps what was typed, if it's a usable size.
        guard let field = note.object as? ValueField, let slot = field.handleSlot, let model else { return }
        handlePreviewTask?.cancel()
        // Store what was typed on the feature the field was for, even if the handle has just gone.
        let owner = handleFieldFeatures[slot]
        if field.stringValue != (owner?.text ?? model.handleFieldText(for: slot)),
           !model.commitHandle(field.stringValue, for: owner?.id, slot: slot) {
            model.cancelHandleEdit()
        }
        refreshOverlay()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard let field = control as? ValueField, let model else { return false }
        let newline = selector == #selector(NSResponder.insertNewline(_:))
        let cancel = selector == #selector(NSResponder.cancelOperation(_:))
        if field === textEntryField || field === textHeightField, let words = textEntryField, let size = textHeightField {
            let tab = selector == #selector(NSResponder.insertTab(_:)), backtab = selector == #selector(NSResponder.insertBacktab(_:))
            if tab || backtab {  // between the words and their size
                let next = field === words ? size : words
                window?.makeFirstResponder(next)
                next.selectText(nil)
                return true
            }
            guard newline || cancel else { return false }
            if newline, model.sketchSession?.textHeightIsUsable == false {  // keep the boxes, to fix the size
                NSSound.beep()
                size.textColor = .systemRed
                window?.makeFirstResponder(size)
                size.selectText(nil)
                return true
            }
            let text = words.stringValue
            window?.makeFirstResponder(self)
            if newline { model.sketchCommand { $0.placeText(text) } } else { model.sketchSession?.cancelText() }
            syncTextEntry()  // the boxes go now, not whenever the view next draws
            refreshOverlay()
            return true
        }
        if let slot = field.handleSlot {
            let tab = selector == #selector(NSResponder.insertTab(_:)), backtab = selector == #selector(NSResponder.insertBacktab(_:))
            if newline {
                handlePreviewTask?.cancel()
                guard model.commitHandle(field.stringValue, slot: slot) else {
                    NSSound.beep()
                    field.textColor = .systemRed
                    refreshOverlay()  // the options panel grows to say why
                    return true
                }
                field.stringValue = model.handleFieldText(for: slot) ?? field.stringValue
                handleFieldFeatures[slot]?.text = field.stringValue  // stored: nothing left to commit
                window?.makeFirstResponder(self)
                model.finishFeatureEdit()  // done: the handles and their fields go away
            } else if cancel {
                handlePreviewTask?.cancel()
                let typed = field.stringValue != (handleFieldFeatures[slot]?.text ?? model.handleFieldText(for: slot))
                model.cancelHandleEdit()
                field.stringValue = model.handleFieldText(for: slot) ?? ""
                window?.makeFirstResponder(self)
                if !typed, model.newFeature != nil { model.leaveFeatureEdit() }  // nothing to take back but the step itself
            } else if tab || backtab {
                // On to the feature's other size, keeping what was typed here if it's usable.
                let order = handleFields.keys.sorted()
                guard order.count > 1, let i = order.firstIndex(of: slot) else { return true }
                handlePreviewTask?.cancel()
                if field.stringValue != (handleFieldFeatures[slot]?.text ?? model.handleFieldText(for: slot)) {
                    guard model.commitHandle(field.stringValue, for: handleFieldFeatures[slot]?.id, slot: slot) else {
                        NSSound.beep()
                        field.textColor = .systemRed
                        refreshOverlay()
                        return true
                    }
                    handleFieldFeatures[slot]?.text = field.stringValue  // stored: nothing left to commit
                }
                if let next = handleFields[order[(i + (tab ? 1 : order.count - 1)) % order.count]] {
                    window?.makeFirstResponder(next)
                    next.selectText(nil)
                }
            } else {
                return false
            }
            refreshOverlay()
            return true
        }
        guard let input = field.input, let session = model.sketchSession else { return false }
        let tab = selector == #selector(NSResponder.insertTab(_:)), backtab = selector == #selector(NSResponder.insertBacktab(_:))
        // ↑ ↓ move a plain number by one (⇧ ten, ⌥ a tenth), as in the parameters; an expression is left alone.
        if let event = NSApp.currentEvent, event.type == .keyDown, event.keyCode == 126 || event.keyCode == 125 {
            let flags = event.modifierFlags
            let size = flags.contains(.shift) ? 10.0 : flags.contains(.option) && !session.isPatterning ? 0.1 : 1.0
            guard var next = nudgedExpression(field.stringValue, by: event.keyCode == 126 ? size : -size) else { return false }
            if input.isCount, let n = Double(next), n < 1 { next = "1" }
            field.stringValue = next
            session.setTyped(input, next)
            textView.selectedRange = NSRange(location: (next as NSString).length, length: 0)
            refreshOverlay()
            return true
        }
        if newline {
            session.setTyped(input, field.stringValue)
            if session.typedIsInvalid(input) { NSSound.beep(); return true }
            window?.makeFirstResponder(self)
            model.commitSketchTyped()
        } else if cancel {
            session.clearTyped()
            window?.makeFirstResponder(self)
        } else if tab || backtab {
            // Edits already went to the session as they were typed: setting it here too would lock in the
            // live value an untouched field shows, and the shape would stop following the cursor.
            let order = sketchFieldOrder
            guard let i = order.firstIndex(of: input) else { return true }
            let next = order[(i + (tab ? 1 : order.count - 1)) % order.count]
            if let f = sketchFields[next] {
                window?.makeFirstResponder(f)
                f.selectText(nil)
            }
        } else {
            return false
        }
        refreshOverlay()
        return true
    }

    /// Tells the model where the cursor is while a prompt is due; the window draws it (CursorPrompt),
    /// so it lies over the floating panels too.
    private func updatePrompt() {
        let at: CGPoint? = model?.cursorPrompt != nil && mouseInside && pointerOverViewport ? lastPoint : nil
        if model?.cursorPromptAt != at { model?.cursorPromptAt = at }
    }

    /// Whether the pointer is over the viewport itself, not the toolbar or a side panel laid over it. The prompt
    /// would otherwise sit under their buttons and tooltips, so it hides there.
    private var pointerOverViewport: Bool {
        guard let window, let p = lastPoint, !isOnToolbar(p) else { return false }
        let hit = window.contentView?.superview?.hitTest(convert(p, to: nil))
        return hit?.isDescendant(of: self) == true
    }

    /// Places the constraint glyphs; true if a new glyph view was added (above everything, labels included).
    private func updateGlyphs(avoiding labelFrames: [CGRect] = []) -> Bool {
        guard let renderer, let model else { return false }
        var created = false
        // A pattern's button stays when constraint symbols are hidden: it is the way into the pattern.
        let wanted = (showConstraints ? (model.sketchSession.map { SketchOverlayBuilder.glyphs($0) } ?? []) : [])
            + (model.sketchSession.map { SketchOverlayBuilder.patternGlyphs($0) + SketchOverlayBuilder.mirrorGlyphs($0) } ?? [])
        let ids = Set(wanted.map(\.id))
        for (id, view) in glyphViews where !ids.contains(id) {
            view.removeFromSuperview()
            glyphViews[id] = nil
        }
        var placedGlyphs: [CGRect] = []
        for g in wanted {
            let view: ConstraintGlyphView
            if let existing = glyphViews[g.id] {
                view = existing
            } else {
                view = ConstraintGlyphView(frame: .zero)
                view.dark = isDark
                let constraint = g.constraint
                if g.pattern != nil {
                    view.isPatternButton = true
                    view.onClick = { [weak self] _ in
                        self?.model?.beginSketchPattern(editing: constraint)
                        self?.refreshOverlay()
                    }
                } else if g.mirror != nil {
                    view.iconName = "flip-horizontal-2"
                    view.isPatternButton = true
                    view.onClick = { [weak self] _ in
                        self?.model?.beginSketchMirror(editing: constraint)
                        self?.refreshOverlay()
                    }
                } else {
                    view.onClick = { [weak self] additive in
                        self?.model?.selectSketchItem(constraint, additive: additive)
                        self?.refreshOverlay()
                    }
                }
                addSubview(view)
                created = true
                glyphViews[g.id] = view
            }
            // Only what changed: this runs for every glyph on every frame.
            let tip = g.pattern != nil || g.mirror != nil ? "\(g.help) · click to change it"
                : g.problem ? "\(g.help) constraint · it fights other constraints or dimensions · click to select, ⌫ to delete"
                : "\(g.help) constraint · click to select, ⌫ to delete"
            if view.stringValue != g.symbol {
                view.stringValue = g.symbol
                view.sizeToFit()
                view.setFrameSize(NSSize(width: max(view.frame.width, 14), height: view.frame.height))
            }
            if view.toolTip != tip { view.toolTip = tip }
            view.isSelectedGlyph = g.selected
            view.isProblemGlyph = g.problem
            if let p = renderer.camera.project(g.world, viewSize: bounds.size) {
                view.isHidden = false
                // Beside its curve, but not on a value label (or another glyph): moved along until it is clear.
                var frame = CGRect(origin: CGPoint(x: p.x + 8 + CGFloat(g.stack) * 17, y: p.y + 6), size: view.frame.size)
                for _ in 0..<10 {
                    guard let hit = (labelFrames + placedGlyphs).first(where: { $0.insetBy(dx: -1, dy: -1).intersects(frame) }) else { break }
                    frame.origin.x = hit.maxX + 3
                }
                view.setFrameOrigin(frame.origin)
                placedGlyphs.append(frame)
            } else {
                view.isHidden = true
            }
        }
        return created
    }
}

extension DocumentModel {
    /// What ⌫ (and Edit ▸ Delete) does in an open sketch: removes the pattern or mirror being set up, takes back an offset
    /// being set up (rather than deleting what it came from), or deletes the selection. False when no sketch is open.
    @discardableResult
    func deleteInSketch() -> Bool {
        guard let session = sketchSession else { return false }
        if session.isPatterning { commitSketch(session.deletePattern()) }
        else if session.isMirroring { commitSketch(session.deleteMirror()) }
        else if session.isOffsetting { session.cancelOffset() }
        else { sketchCommand { $0.deleteSelection() } }
        return true
    }

    /// Edit ▸ Delete (⌫): what is selected in an open sketch, else the selected step of the timeline. False when there is nothing
    /// to delete: nothing selected, things of several steps picked, or a locked step. What lights up is what goes: a whole part with
    /// all that made it, and for a side or an edge the step that made it, which the timeline lights up.
    @discardableResult
    func deleteSelected() -> Bool {
        if deleteInSketch() { return true }
        let parts = selectedBodies
        if !parts.isEmpty {
            guard !workspace.hidesTimeline, pendingTool == nil, !selection.contains(where: isLockedPick) else { return false }
            let before = documentRevision
            guard askThenDeleteParts(parts) else { return false }
            if documentRevision != before { selection = [] }  // Cancel leaves them picked
            return true
        }
        let picked = selection.isEmpty ? selectedFeature : pickedStep
        guard !workspace.hidesTimeline, pendingTool == nil, let step = picked, !isLocked(step),
              !selection.contains(where: isLockedPick), document.index(of: step) != nil else { return false }
        askThenDeleteFeature(step)
        if document.index(of: step) == nil { selection = [] }  // Cancel leaves it picked
        return true
    }

    /// The one step behind everything picked in the view: what made a face or an edge, the sketch of an area or a curve, a plane.
    private var pickedStep: FeatureID? {
        let steps = selection.map { creatingFeature(of: $0) ?? profile(of: $0)?.sketch ?? curve(of: $0)?.sketch ?? constructionPlane(of: $0) }
        guard let first = steps.first, steps.allSatisfy({ $0 == first }) else { return nil }
        return first
    }
}

/// A small clickable constraint symbol.
final class ConstraintGlyphView: NSTextField {
    var onClick: ((_ additive: Bool) -> Void)?
    var isSelectedGlyph = false { didSet { if isSelectedGlyph != oldValue { updateAppearance() } } }
    var isProblemGlyph = false { didSet { if isProblemGlyph != oldValue { updateAppearance() } } }
    var dark = false { didSet { if dark != oldValue { updateAppearance() } } }
    /// A pattern's button: the Pattern tool's own icon, bigger than a constraint's symbol and outlined in the accent
    /// colour, so it is easy to spot.
    var isPatternButton = false {
        didSet {
            guard isPatternButton != oldValue else { return }
            layer?.cornerRadius = isPatternButton ? DS.Radius.sm : DS.Radius.xs
            setFrameSize(NSSize(width: 28, height: 26))
            updateAppearance()
        }
    }
    private var iconImage: NSImage?
    /// The tool icon the button shows (the Pattern tool's, or the Mirror tool's); set before `isPatternButton`.
    var iconName = "pattern"

    /// A tool's icon in `color`, drawn from the design system's glyph table like the toolbar's.
    @MainActor private static func patternIcon(_ name: String, _ color: NSColor) -> NSImage? {
        let renderer = ImageRenderer(content: Icon(name, size: 18, renderedStroke: 1.4).foregroundStyle(Color(nsColor: color)))
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        return renderer.nsImage
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard isPatternButton, let iconImage else { return }
        let size = iconImage.size
        iconImage.draw(in: NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
                                  width: size.width, height: size.height))
    }

    /// Fixed colours (not the system's dynamic ones), so the symbol keeps its contrast over any sketch paper.
    private func updateAppearance() {
        if isSelectedGlyph {
            backgroundColor = Preferences.sketchAccentNS()  // constraint symbols exist only while sketching
            textColor = .white
        } else if isProblemGlyph {
            backgroundColor = NSColor(srgbRed: 0.86, green: 0.18, blue: 0.16, alpha: 0.95)  // fixed red, readable on any paper
            textColor = .white
        } else {
            backgroundColor = dark ? NSColor(white: 0.14, alpha: 0.92) : NSColor(white: 1, alpha: 0.92)
            textColor = dark ? NSColor(white: 0.85, alpha: 1) : NSColor(white: 0.2, alpha: 1)
        }
        layer?.borderColor = (isPatternButton ? Preferences.sketchAccentNS()
                              : dark ? NSColor(white: 1, alpha: 0.3) : NSColor(white: 0, alpha: 0.3)).cgColor
        layer?.borderWidth = isPatternButton ? 1.5 : 0.5
        if isPatternButton {
            iconImage = Self.patternIcon(iconName, isSelectedGlyph ? .white : dark ? NSColor(white: 0.9, alpha: 1) : NSColor(white: 0.15, alpha: 1))
            needsDisplay = true
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = true
        alignment = .center
        font = .systemFont(ofSize: 10, weight: .semibold)
        wantsLayer = true
        layer?.cornerRadius = DS.Radius.xs
        layer?.borderWidth = 0.5
        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func mouseDown(with event: NSEvent) {
        onClick?(event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.command))
    }

    // It acts as a button, so VoiceOver gets one: named by the tooltip's first part ("Parallel constraint"), not the symbol.
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? {
        toolTip?.components(separatedBy: " · ").first ?? stringValue
    }
    override func accessibilityPerformPress() -> Bool {
        guard let onClick else { return false }
        onClick(false)
        return true
    }
}

/// A small clickable value label for a sketch dimension (an accent-outlined pill), or a measured size (plain grey text).
final class DimensionLabelView: NSTextField {
    var onClick: (() -> Void)?
    /// The pointer went over the label (true) or left it.
    var onHover: ((Bool) -> Void)?
    // The viewport sets all of these on every frame, and a label's colours and outline are only redone when one changes.
    var isReference = false { didSet { if isReference != oldValue { updateAppearance() } } }
    /// A sketch dimension, the only kind of label whose value can be edited.
    var isDimension = false { didSet { if isDimension != oldValue { updateAppearance() } } }
    var isEditingHighlight = false { didSet { if isEditingHighlight != oldValue { updateAppearance() } } }
    /// See ConstraintGlyphView.dark: the colours are fixed, chosen for the viewport's light or dark look.
    var dark = false { didSet { if dark != oldValue { updateAppearance() } } }
    /// The pointer is over the label (or the margin around it that answers a click): it lights up as a button.
    private var isHovered = false { didSet { updateAppearance() } }
    private var tracking: NSTrackingArea?
    /// Clicks go through to the viewport (a readout beside something that is dragged).
    var passesClicks = false { didSet { if passesClicks != oldValue { if passesClicks { isHovered = false }; window?.invalidateCursorRects(for: self) } } }

    private func updateAppearance() {
        if isEditingHighlight {
            backgroundColor = .selectedContentBackgroundColor
            textColor = .alternateSelectedControlTextColor
            layer?.borderWidth = 0
        } else if isHovered {
            backgroundColor = dark ? NSColor(white: 0.14, alpha: 0.95).blended(withFraction: 0.35, of: Preferences.sketchAccentNS())
                : NSColor(white: 1, alpha: 0.95).blended(withFraction: 0.3, of: Preferences.sketchAccentNS())
            textColor = dark ? .white : .black
            layer?.borderColor = Preferences.sketchAccentNS().cgColor
            layer?.borderWidth = 1
        } else {
            let base = dark ? NSColor(white: 0.12, alpha: 0.92) : NSColor(white: 1, alpha: 0.92)
            if isReference {
                // A measurement, not something to edit: plain grey text, no pill, no outline.
                backgroundColor = dark ? NSColor(white: 0.12, alpha: 0.45) : NSColor(white: 1, alpha: 0.45)
                textColor = NSColor(white: dark ? 0.72 : 0.38, alpha: 1)
                layer?.borderWidth = 0
            } else if isDimension {
                // A dimension: a tinted pill with an accent outline, like a field. Opaque enough to read over the grid.
                backgroundColor = base.blended(withFraction: 0.22, of: Preferences.sketchAccentNS())
                textColor = dark ? .white : .black
                layer?.borderColor = Preferences.sketchAccentNS().cgColor
                layer?.borderWidth = 1
            } else {
                backgroundColor = base
                textColor = dark ? .white : .black
                layer?.borderColor = (dark ? NSColor(white: 1, alpha: 0.25) : NSColor(white: 0, alpha: 0.25)).cgColor
                layer?.borderWidth = 0.5
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds.insetBy(dx: -6, dy: -6), options: [.mouseEnteredAndExited, .activeInKeyWindow],
                                  owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { guard !passesClicks else { return }; isHovered = true; NSCursor.pointingHand.set(); onHover?(true) }
    override func mouseExited(with event: NSEvent) { isHovered = false; onHover?(false) }
    override func resetCursorRects() { if !passesClicks { addCursorRect(bounds.insetBy(dx: -6, dy: -6), cursor: .pointingHand) } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = true
        font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        wantsLayer = true
        layer?.cornerRadius = DS.Radius.xs
        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func mouseDown(with event: NSEvent) { onClick?() }

    // A clickable label is a button to VoiceOver; a readout that lets clicks through stays plain text.
    override func accessibilityRole() -> NSAccessibility.Role? { passesClicks ? .staticText : .button }
    override func accessibilityLabel() -> String? {
        isDimension ? "Dimension \(stringValue)" : isReference ? "Measured size \(stringValue)" : stringValue
    }
    override func accessibilityPerformPress() -> Bool {
        guard !passesClicks, let onClick else { return false }
        onClick()
        return true
    }

    /// A little more than the label itself answers a click: a value is small, and often next to a curve.
    override func hitTest(_ point: NSPoint) -> NSView? {
        isHidden || passesClicks ? nil : frame.insetBy(dx: -6, dy: -6).contains(point) ? self : nil
    }
}

/// The rectangle drawn while dragging to select in a sketch: solid when it takes what lies wholly inside, dashed when
/// it also takes what it touches.
final class MarqueeView: NSView {
    var rect: NSRect = .zero { didSet { needsDisplay = true } }
    var crossing = false { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        guard rect.width > 0 || rect.height > 0 else { return }
        let path = NSBezierPath(rect: rect)
        Preferences.sketchAccentNS().withAlphaComponent(crossing ? 0.12 : 0.18).setFill()
        path.fill()
        Preferences.sketchAccentNS().setStroke()
        path.lineWidth = 1
        if crossing { path.setLineDash([5, 3], count: 2, phase: 0) }
        path.stroke()
    }
}

/// Turns right-click menu entries into an NSMenu; each item runs its closure.
@MainActor
enum ContextMenuBuilder {
    final class Target: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
        // Not named perform(_:), which NSObject already has and which the menu then sends to a garbage selector.
        @objc func runAction(_ sender: Any?) { run() }
    }

    static func menu(_ items: [ContextItem], after: @escaping () -> Void) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in items {
            switch item {
            case .separator:
                if !(menu.items.last?.isSeparatorItem ?? true) { menu.addItem(.separator()) }
            case .action(let title, let symbol, let enabled, let action):
                let target = Target { action(); after() }
                let mi = NSMenuItem(title: title, action: #selector(Target.runAction(_:)), keyEquivalent: "")
                mi.target = target
                mi.representedObject = target  // NSMenuItem holds its target weakly
                mi.isEnabled = enabled
                if let symbol { mi.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
                menu.addItem(mi)
            case .submenu(let title, let children):
                let mi = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                mi.submenu = Self.menu(children, after: after)
                menu.addItem(mi)
            }
        }
        if menu.items.last?.isSeparatorItem == true { menu.removeItem(at: menu.items.count - 1) }
        return menu
    }
}

/// A small editable number field in the viewport (a handle's size, a typed sketch value).
final class ValueField: NSTextField, ParameterCompleting {
    /// The words typed here that may be completed (the document's parameters); nil for a field of plain text.
    var completions: (() -> [CompletionCandidate])?
    var completionSource: (() -> [CompletionCandidate])? { completions }
    /// The sketch value this field edits; nil for a drag handle's field.
    var input: SketchInput?
    /// Which of the selected feature's arrows this field sizes; nil for a sketch field.
    var handleSlot: Int?
    /// Called when typing moves into this field (by a click or Tab).
    var onFocus: (() -> Void)?

    /// What the value is ("Diameter"), written small at the start of the field: a hole has two fields that hold only numbers.
    var caption = "" {
        didSet {
            guard caption != oldValue else { return }
            captionLabel.stringValue = caption
            captionLabel.sizeToFit()
            captionLabel.isHidden = caption.isEmpty
            (cell as? CaptionedFieldCell)?.captionRoom = captionRoom
            setAccessibilityLabel(caption)
            needsDisplay = true
        }
    }
    private let captionLabel = PassThroughLabel(labelWithString: "")
    /// The width the caption takes from the value.
    var captionRoom: CGFloat { caption.isEmpty ? 0 : ceil(captionLabel.frame.width) + DS.Spacing.space2 }

    override class var cellClass: AnyClass? {
        get { CaptionedFieldCell.self }
        set {}
    }

    override func layout() {
        super.layout()
        let size = captionLabel.frame.size
        captionLabel.setFrameOrigin(NSPoint(x: DS.Spacing.space3, y: ((bounds.height - size.height) / 2).rounded()))
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocus?() }
        return ok
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isEditable = true
        isSelectable = true
        isBordered = true
        isBezeled = true
        bezelStyle = .roundedBezel
        alignment = .center
        font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        usesSingleLineMode = true
        cell?.isScrollable = true
        cell?.wraps = false
        focusRingType = .exterior
        captionLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        captionLabel.textColor = .secondaryLabelColor
        captionLabel.isHidden = true
        captionLabel.setAccessibilityElement(false)  // the field itself carries the name
        addSubview(captionLabel)
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}

/// Keeps the value, typed or shown, clear of the field's caption.
private final class CaptionedFieldCell: NSTextFieldCell {
    var captionRoom: CGFloat = 0

    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        var r = super.drawingRect(forBounds: rect)
        let room = min(captionRoom, r.width)
        r.origin.x += room
        r.size.width -= room
        return r
    }
}

/// A label that clicks go through, to the field under it.
private final class PassThroughLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The panel of value fields over the sketch. Its fill and outline are layer colours, which are fixed when set,
/// so they are set again whenever the appearance it is drawn in changes; otherwise a fill picked in the light
/// appearance stays under the dark appearance's white text.
final class SketchFieldPanel: NSStackView {
    private var backdrop: NSView?

    /// The system's material behind the fields (Liquid Glass on macOS 26, the HUD material before), instead of a painted fill.
    /// Not an arranged view: it only fills the panel, under the fields.
    func installBackdrop(cornerRadius: CGFloat) {
        guard backdrop == nil else { return }
        let view: NSView
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = cornerRadius
            view = glass
        } else {
            let effect = NSVisualEffectView()
            effect.material = .hudWindow
            effect.blendingMode = .withinWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = cornerRadius
            effect.layer?.masksToBounds = true
            view = effect
        }
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view, positioned: .below, relativeTo: nil)
        backdrop = view
    }

    func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = backdrop == nil ? NSColor.windowBackgroundColor.withAlphaComponent(0.92).cgColor : nil
            layer?.borderColor = Preferences.sketchAccentNS().cgColor  // the accent rim stays: it sets the panel apart
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyColors()
    }
}

/// A see-through layer for the viewport's controls, over the floating panels, just the size of
/// the controls in it.
final class ControlsLayer: NSView {
    override var isFlipped: Bool { true }  // the viewport's coordinates
    /// Its own empty area takes no click: between controls spread over the view (Strength's marks), the view gets it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

/// SwiftUI wrapper. The revision numbers are passed in so SwiftUI calls updateNSView exactly
/// when geometry, selection, overlay or camera requests change.
struct ViewportView: NSViewRepresentable {
    let model: DocumentModel
    let sceneRevision: Int
    let overlayRevision: Int
    let highlighted: [UInt32]
    /// What is picked. Not the same as what is lit: faces pointed at in Test are lit already, and picking them has to bring their bar.
    let picked: [PickID]
    let fitRevision: Int
    let cameraRevision: Int
    let orthographic: Bool
    var visualStyle = VisualStyle.standard
    var printPreview = false
    var printLayer = 0.2
    var printNozzle = 0.4
    /// The Render view's floor and light; nil: not rendering.
    var renderSettings: RenderSettings?
    /// The everyday view's studio light (see Renderer.studioLook).
    var studioLook = false
    /// Goes up when the printed look's real beads change (PrintedModel.revision), so they are handed to the renderer.
    var printedRevision = 0
    /// The supports to draw in Print (see Renderer.supports).
    var supports: SupportMesh?
    /// The Render view's turntable: the camera circles the part by itself.
    var spinning = false
    /// Section analysis: the cutting plane (see Renderer.sectionPlane).
    var sectionPlane: SIMD4<Float>?
    /// The exploded view: how far each shown body is shifted; empty: in place.
    var explodeOffsets: [SIMD3<Float>] = []
    /// Sketching with the slice on: the sketch plane (see Renderer.sketchSlice).
    var sketchSlice: (origin: SIMD3<Float>, normal: SIMD3<Float>)?
    let showGrid: Bool
    /// Grid square and unit setting, so a change in Settings redraws the sketch grid.
    var gridSetting = ""
    var sketchPaper = Preferences.SketchPaper.blue
    var showAxes = true
    let showConstraints: Bool
    /// Widths covered by the floating panels, so the camera centres on what's left.
    var panelInsets: (left: CGFloat, right: CGFloat, bottom: CGFloat) = (0, 0, 0)
    /// How far the ribbon reaches down from the top of the window.
    var chromeTop: CGFloat = 0

    final class Coordinator {
        var sceneRevision = -1
        /// The strength run whose bend the bodies beside the tested ones were last drawn with.
        var bendShown: Int?
        var explodeOffsets: [SIMD3<Float>] = []
        var fitRevision = -1
        var cameraRevision = 0
        var sketchCamera = SketchCameraMemory()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> ViewportMTKView {
        let view = ViewportMTKView(frame: .zero, device: nil)
        guard let renderer = Renderer() else { return view }
        view.device = renderer.device
        view.renderer = renderer
        view.model = model
        model.viewportView = view
        view.colorPixelFormat = Renderer.colorFormat
        view.applyAppearance()
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        renderer.onPick = { [weak view] raw, pixel in view?.pickResult(raw, at: pixel) }
        renderer.traceStatus = model.traceStatus
        return view
    }

    /// What the view waits for a click or a key in (see `ViewportMTKView.waiting`): a tool, the choice of a sketch plane, or an open
    /// sketch, whose tools are single keys (typed into a search box they did nothing, without a word).
    static func waiting(in model: DocumentModel) -> String? {
        if model.isPickingSketchPlane { return "Sketch" }
        return model.pendingTool?.rawValue ?? model.sketchSession.map { "Sketch \($0.featureID)" }
    }

    func updateNSView(_ view: ViewportMTKView, context: Context) {
        guard let renderer = view.renderer else { return }
        let still = model.traceStandsStill
        if model.traceStatus.standsStill != still { Task { @MainActor in model.traceStatus.standsStill = still } }  // not while the view updates
        view.allowsFocus = context.environment.isEnabled
        if !view.allowsFocus, view.window?.firstResponder === view { view.window?.makeFirstResponder(nil) }
        let waiting = Self.waiting(in: model)
        Task { @MainActor in view.waiting(for: waiting) }  // not while the view updates: a field that ends its editing changes the model
        view.panelInsets = panelInsets  // before any fit below
        view.chromeTop = chromeTop
        let c = context.coordinator
        // Closing a sketch turns the flat view back to the one it was opened from. Noted before any camera
        // command below, which moves the camera to the new sketch.
        let before = c.sketchCamera.update(sketching: model.sketchSession != nil, camera: renderer.camera.pose)
        let bend = model.stressOverlay().flatMap { $0.bendScale > 0 ? $0.run : nil }
        if c.sceneRevision != sceneRevision || c.explodeOffsets != explodeOffsets || c.bendShown != bend {
            c.sceneRevision = sceneRevision
            c.explodeOffsets = explodeOffsets
            c.bendShown = bend
            renderer.setScene(bend == nil ? model.visibleMeshes : model.carriedByBend(model.visibleMeshes), offsets: explodeOffsets)
            // (A piece being pressed keeps its light: the bodies are the same, only elsewhere.)
            if !(model.motionOpen && (model.motion.frame != nil || model.motion.step != nil)) { renderer.hovered = 0 }
            renderer.hoverGroup = []
            view.pickedPixel = nil  // a click asks again what is under the pointer, which may have moved away
        }
        // Every update: a colour being picked changes nothing else.
        renderer.bodyColors = model.shownColors.map { color in
            color.map { c -> SIMD4<Float> in
                let (r, g, b) = c.components
                return SIMD4(Float(r), Float(g), Float(b), 1)
            }
        }
        renderer.bodyMaterials = model.visibleMeshes.map { m in
            switch model.displayMaterial(of: m.id) {
            case nil: 0
            case .metal: 1
            case .glass: 2
            case .wood: 3
            case .plastic: 4
            }
        }
        renderer.faceLooks = model.faceLooks(for: model.visibleMeshes)
        renderer.focusPoint = model.renderFocusPoint.map { SIMD3(Float($0.x), Float($0.y), Float($0.z)) }
        renderer.bodyRoughness = model.visibleMeshes.map { m in model.displayRoughness(of: m.id).map { Float($0) } ?? -1 }
        renderer.bodyOpacity = model.visibleMeshes.map { m in Float(model.displayOpacity(of: m.id)) }
        renderer.notPrinted = model.visibleMeshes.map { model.isReference($0.id) }
        // A fit asked for while the part is empty (a new document, at launch) is used up here, so the first body
        // added later doesn't pull the camera to itself.
        if c.fitRevision != fitRevision {
            c.fitRevision = fitRevision
            if let b = model.fitBounds { view.fitCamera(min: b.min, max: b.max) }
        }
        renderer.camera.orthographic = orthographic
        renderer.visualStyle = visualStyle
        renderer.printPreview = printPreview
        renderer.printLayer = Float(printLayer)
        renderer.printNozzle = Float(printNozzle)
        // The Render view's printed look follows the print settings picked in Bambu Studio; without it, the print preview's.
        if renderSettings?.printedLook == true {
            renderer.renderPrint = .render(process: model.printProcess, layer: printLayer, nozzle: printNozzle)
        }
        renderer.renderSettings = renderSettings
        if renderer.studioLook != studioLook {
            renderer.studioLook = studioLook
            view.needsDisplay = true
        }
        // The printed look's real beads: sliced in the background once edits settle, drawn once ready (the drawn print look
        // until then). A body of a translucent filament gets its inside beads too, to show through its walls.
        let printedOn = renderSettings?.printedLook == true && model.sketchSession == nil && visualStyle.isShaded
        let shown = model.visibleMeshes
        let translucent = Set(shown.filter { model.displayMaterial(of: $0.id) == .glass }.map(\.id))
        let painted = Set(zip(shown, renderer.faceLooks).filter { !$1.isEmpty }.map(\.0.id))
        model.printedModel.request(shown.filter { !model.isReference($0.id) }, revision: sceneRevision, active: printedOn, insideShown: translucent, painted: painted,
                                   choices: model.printedChoices)
        // One marked as a reference since it was sliced still has its beads: they are not drawn.
        renderer.printedBeads = printedOn ? zip(shown, model.printedModel.beads(for: shown)).map { model.isReference($0.id) ? nil : $1 } : []
        renderer.colorBands = printedOn ? model.colorBands(for: shown) : []
        renderer.supports = supports
        renderer.sceneBounds = model.explodedSceneBounds
        view.setSpinning(spinning)
        renderer.sectionPlane = sectionPlane
        renderer.sketchSlice = sketchSlice
        renderer.showGrid = showGrid
        renderer.showAxes = showAxes
        if view.gridSetting != gridSetting {
            view.gridSetting = gridSetting
            view.needsDisplay = true
        }
        if view.sketching != (model.sketchSession != nil) || view.sketchPaper != sketchPaper {
            view.sketching = model.sketchSession != nil
            view.sketchPaper = sketchPaper
            view.applyAppearance()
        }
        view.showConstraints = showConstraints
        if let before, !model.sketchClosedKeepingView { view.animateCamera(to: before) }
        if c.cameraRevision != cameraRevision, let cmd = model.cameraCommand {
            c.cameraRevision = cameraRevision
            view.stopCameraAnimation()
            switch cmd.command {
            case .look(let target, let normal):
                view.waitingFit = nil
                renderer.camera.look(along: normal, at: target)
            case .lookFit(let lo, let hi, let normal):
                renderer.camera.look(along: normal, at: (lo + hi) / 2)
                view.fitCamera(min: lo, max: hi)
            case .fit(let lo, let hi):
                view.fitCamera(min: lo, max: hi)
            case .reveal(let lo, let hi, let whole, let all):
                view.updateCameraInsets()
                if !renderer.camera.shows(min: lo, max: hi, viewSize: view.bounds.size, all: all) {
                    view.fitCamera(min: whole.min, max: whole.max)
                }
            case .standard(let v):
                renderer.camera.setStandard(v)
                if let b = model.fitBounds { view.fitCamera(min: b.min, max: b.max) }
            }
        }
        renderer.setOverlay(model.sketchOverlay())
        renderer.setStress(model.stressOverlay())
        renderer.selected = highlighted
        renderer.wholeBodies = view.hoverTakesWholePart
        view.needsDisplay = true
    }
}

/// A ruler number along a sketch axis, turned to read upwards, as in other CAD tools. Clicks go
/// through to the viewport.
final class AxisLabelView: NSView {
    private let text: NSAttributedString

    init(text: String) {
        self.text = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.secondaryLabelColor,
        ])
        let size = self.text.size()
        super.init(frame: NSRect(x: 0, y: 0, width: ceil(size.height) + 2, height: ceil(size.width) + 2))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let size = text.size()
        ctx.translateBy(x: bounds.midX, y: bounds.midY)
        ctx.rotate(by: .pi / 2)  // reads bottom to top
        text.draw(at: NSPoint(x: -size.width / 2, y: -size.height / 2))
    }
}

/// The sketch origin: a grey disc with one quarter light, where the axes cross.
final class OriginMarkerView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 2, dy: 2)
        let disc = NSBezierPath(ovalIn: r)
        NSColor.secondaryLabelColor.withAlphaComponent(0.55).setFill()
        disc.fill()
        let c = NSPoint(x: r.midX, y: r.midY)
        let quarter = NSBezierPath()
        quarter.move(to: c)
        quarter.appendArc(withCenter: c, radius: r.width / 2, startAngle: 90, endAngle: 180)
        quarter.close()
        NSColor.windowBackgroundColor.withAlphaComponent(0.9).setFill()
        quarter.fill()
        NSColor.secondaryLabelColor.setStroke()
        disc.lineWidth = 1.2
        disc.stroke()
    }
}

/// A SwiftUI panel placed by frame that keeps its frame the size of its contents, growing down
/// from its top edge: when a message appears in it later, it gets taller instead of squeezing
/// the message and the buttons into the old height.
final class SelfSizingHostingView<Content: View>: NSHostingView<Content> {
    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.superview != nil else { return }
            let size = self.fittingSize
            if size != self.frame.size { self.setFrameSize(size) }  // the viewport is flipped: the top stays put
        }
    }
}
