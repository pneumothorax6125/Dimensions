// The window's content: the viewport with the browser, inspector, timeline, status bar and tool panels floating over it. The Mac
// window and the iPad app share it; each brings its own viewport and the chrome that goes with it (the Mac's toolbar fade).
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import SwiftUI

extension Color {
    /// The system's control background: the Mac's, or the iPad's secondary system background.
    static var platformControlBackground: Color {
        #if os(macOS)
        Color(nsColor: .controlBackgroundColor)
        #else
        Color(uiColor: .secondarySystemBackground)
        #endif
    }
}

/// A toolbar button's tooltip with its shortcut: "Show or hide the browser (⌃⌘S)".
func shortcutHelp(_ text: String, _ command: ShortcutCommand) -> String {
    Shortcuts.label(command).map { "\(text) (\($0))" } ?? text
}

/// The tutorial's card, placed where it floats: the bottom middle on the Mac (the right in a small window), the bottom left on the
/// iPad (with a margin from the edge), above the status bar and the OK bar.
struct TutorialCardLayer: View {
    @Bindable var model: DocumentModel
    let guide: TutorialGuide

    private func leading(width: CGFloat) -> CGFloat {
        let left = model.showSidebar ? Panel.sidebarWidth + Panel.margin : 0
        guard PanelTouch.panelToggleRoom == 0 else { return left + Panel.inset + 4 }  // the iPad: at the left
        return Self.leading(width: width, left: left, right: model.showInspector ? Panel.inspectorWidth + Panel.margin : 0)
    }

    /// The card's height as it lays out, to shrink it when the window is too short to hold it.
    @State private var cardHeight: CGFloat = 0

    var bottomPadding: CGFloat {
        #if os(macOS)
        // Above the workspace button as well, which covered the card's own button in a small window.
        Panel.barInset(timeline: model.showTimeline)
        #else
        (model.showTimeline ? TimelineBar.height + 2 * Panel.inset : Panel.inset)
            + 2 * (Panel.statusBarHeight + Panel.inset) + Panel.inset
        #endif
    }

    /// Where the card's left edge goes in a window this wide, with this much of it under the panels at each side.
    static func leading(width: CGFloat, left: CGFloat, right: CGFloat) -> CGFloat {
        let free = width - left - right
        // In the middle it would lie over what the learner is asked to click, so in a small window it goes to the right edge,
        // over the Inspector, which few steps need.
        guard free >= 2 * TutorialCard.width else { return max(0, width - TutorialCard.width - Panel.inset) }
        return left + (free - TutorialCard.width) / 2
    }

    var body: some View {
        // The empty layer around the card takes no touches: they go through to the view.
        // The layer stays inside the safe area, under the toolbar: a card taller than the room left shrinks to fit rather than
        // running up under the toolbar (which the window draws above everything in it).
        GeometryReader { geo in
            let room = geo.size.height - bottomPadding - Panel.inset
            let scale = cardHeight > 0 && room > 0 ? min(1, room / cardHeight) : 1
            Color.clear
                .allowsHitTesting(false)
                .overlay(alignment: .bottomLeading) {
                    TutorialCard(model: model, guide: guide)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardHeight = $0 }
                        .scaleEffect(scale, anchor: .bottom)
                        .padding(.leading, leading(width: geo.size.width))
                        .padding(.bottom, bottomPadding)
                }
        }
    }
}

struct DocumentPanels<Viewport: View, Chrome: View>: View {
    @Bindable var model: DocumentModel
    let guide: TutorialGuide
    let viewport: Viewport
    let chrome: Chrome
    /// How far the Mac's island bar reaches down from the top: the panels float under it. None on the iPad, whose top bar is its own.
    var topChrome: CGFloat = 0
    /// Whether an empty part shows the small "Start your part" card (the iPad does; the Mac has a Start workspace instead).
    var showsStartCard = true
    /// Off for a tab that has long been out of use: only the 3D view is left, as it was (see `OpenTabs`).
    var showsPanels = true

    /// Whether the tutorial's card is drawn here (the Mac) or by the caller, above everything else (the iPad).
    var cardHere = true
    func withoutTutorialCard() -> Self { var copy = self; copy.cardHere = false; return copy }
    /// Whether an empty part shows the "Start your part" card (not in the iPad's viewer-only window).
    func startCard(_ on: Bool) -> Self { var copy = self; copy.showsStartCard = on; return copy }

    /// The room the iPad's show/hide button for the inspector (or the Render view's own buttons) takes at the top right
    /// when the inspector is closed: what floats there goes left of it. None on the Mac.
    private var toggleRoom: CGFloat {
        PanelTouch.panelToggleRoom == 0 ? 0 : (model.renderView ? 176 : PanelTouch.panelToggleRoom + 10)
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The side panels' and timeline's slide; what floats beside them follows with the same one, so nothing jumps.
    private var panelSlide: Animation { reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.35) }
    /// A floating panel or card fading in or out.
    private var fade: Animation { .easeOut(duration: DS.Duration.fast) }
    /// A palette popping up over the view.
    private var paletteAnimation: Animation { reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.2) }

    /// A side panel slides in from its edge; under Reduce Motion it only fades.
    private func slide(from edge: Edge) -> AnyTransition {
        reduceMotion ? .opacity : .move(edge: edge).combined(with: .opacity)
    }

    private var paletteTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98, anchor: .top))
    }

    /// What there is: the design's browser and parameters, or the workspace's own list.
    @ViewBuilder private var leftColumn: some View {
        switch model.workspace {
        case .split: SplitSidebar(model: model)
        case .mold: MoldSidebar(model: model)
        #if os(macOS)
        case .test: TestSidebar(model: model)
        case .print: PrintSidebar(model: model)
        #endif
        default: Sidebar(model: model)
        }
    }

    /// The job: the design's inspector, or the workspace's own panel.
    @ViewBuilder private var rightColumn: some View {
        switch model.workspace {
        case .split: SplitInspectorColumn(model: model)
        case .mold: MoldInspectorColumn(model: model)
        #if os(macOS)
        case .test: TestColumn(model: model)
        case .print: PrintColumn(model: model)
        // Asked for by itself (View ▸ Show Inspector) the inspector has the column, as in Design.
        case .render where !(model.showInspector && model.inspectorOpen): RenderColumn(model: model)
        #endif
        default: InspectorColumn(model: model)
        }
    }

    var body: some View {
        // The viewport fills the window, under the toolbar too; the browser and the inspector float
        // over it as glass panels, like the sidebars of current macOS apps. The toolbar has no
        // background until the pointer is over it, when one fades in.
        ZStack {
            viewport.ignoresSafeArea()
            if showsPanels { panels }
        }
    }

    /// Everything over the viewport.
    private var panels: some View {
        ZStack {
            chrome
            VStack(spacing: Panel.inset) {
            HStack(alignment: .top, spacing: 0) {
                if model.showSidebar { leftColumn.transition(slide(from: .leading)) }
                Spacer(minLength: 0)  // empty: clicks go through to the viewport
                if model.showsRightColumn { rightColumn.transition(slide(from: .trailing)) }
            }
            // With both panels closed the row holds only a Spacer, which has no height: without this the
            // stack would shrink to the timeline and float in the middle of the window.
            .frame(maxHeight: .infinity, alignment: .top)
            if model.showTimeline {
                TimelineBar(model: model)
                    .transition(slide(from: .bottom))
            }
            }
            .padding(Panel.inset)
            .padding(.top, topChrome)
            .followsPanels(model, panelSlide)
            // The one control left while the UI is hidden: it brings the panels and toolbar back.
            ZStack {
                if model.uiHidden {
                    showUIButton.transition(.opacity)
                }
            }
            .animation(fade, value: model.uiHidden)
            ZStack {
                if model.showPalette, model.workspace != .start {  // over the Start page the window draws it
                    CommandPaletteView(model: model)
                        .transition(paletteTransition)
                }
            }
            .animation(paletteAnimation, value: model.showPalette)
            ZStack {
                if model.showSketchShortcuts, model.sketchSession != nil {
                    SketchShortcutPalette(model: model)
                        .transition(paletteTransition)
                }
            }
            .animation(paletteAnimation, value: model.showSketchShortcuts && model.sketchSession != nil)
        }
        // An empty part says how to begin, in the middle of the free space.
        .overlay {
            ZStack {
                if showsStartCard, model.document.features.isEmpty, model.sketchSession == nil, model.pendingTool == nil,
                   !model.isPickingSketchPlane, !guide.isActive, !model.isImporting {
                    StartCard(model: model, guide: guide)
                        .padding(.leading, model.showSidebar ? Panel.sidebarWidth + Panel.margin : 0)
                        .padding(.trailing, model.showInspector ? Panel.inspectorWidth + Panel.margin : 0)
                        .transition(.opacity)
                }
            }
            .followsPanels(model, panelSlide)
        }
        // A part that takes a while to open says what it is building, until the first model is on screen.
        .overlay {
            ZStack {
                if model.result == nil, let progress = model.regenProgress {
                    LoadingCard(progress: progress)
                        .padding(.leading, model.showSidebar ? Panel.sidebarWidth + Panel.margin : 0)
                        .padding(.trailing, model.showInspector ? Panel.inspectorWidth + Panel.margin : 0)
                        .transition(.opacity)
                }
            }
            .animation(fade, value: model.regenProgress != nil)
            .followsPanels(model, panelSlide)
        }
        // A big mesh being reduced and turned into a solid says so the same way.
        .overlay {
            ZStack {
                if let progress = model.importProgress, model.workspace != .start {
                    LoadingCard(title: progress.title, fraction: progress.fraction, detail: progress.detail)
                        .padding(.leading, model.showSidebar ? Panel.sidebarWidth + Panel.margin : 0)
                        .padding(.trailing, model.showInspector ? Panel.inspectorWidth + Panel.margin : 0)
                        .transition(.opacity)
                }
            }
            .animation(fade, value: model.importProgress != nil)
            .followsPanels(model, panelSlide)
        }
        #if os(macOS)
        // And a picture being made for a file, which at the highest quality can take a minute; the app can be used meanwhile.
        .overlay {
            ZStack {
                if model.makingPicture {
                    LoadingCard(title: "Making the picture…", fraction: model.pictureProgress, detail: "You can go on working meanwhile.",
                                cancel: { model.cancelPicture() })
                        .padding(.leading, model.showSidebar ? Panel.sidebarWidth + Panel.margin : 0)
                        .padding(.trailing, model.showInspector ? Panel.inspectorWidth + Panel.margin : 0)
                        .transition(.opacity)
                }
            }
            .animation(fade, value: model.makingPicture)
            .followsPanels(model, panelSlide)
        }
        // The original of a linked part has changed: said at the top of the view, between the panels.
        .overlay(alignment: .top) {
            ZStack {
                if LinkedPartNotice.shows(model) {
                    LinkedPartNotice(model: model)
                        .padding(.top, Panel.inset + topChrome)
                        .padding(.leading, model.showSidebar ? Panel.sidebarWidth + Panel.margin : Panel.inset)
                        .padding(.trailing, model.showsRightColumn ? Panel.inspectorWidth + Panel.margin : Panel.inset)
                        .transition(.opacity)
                }
            }
            .animation(fade, value: LinkedPartNotice.shows(model))
            .followsPanels(model, panelSlide)
        }
        #endif
        // The status bar floats at the bottom, between the panels. The Render view is for looking at the part, so it goes there, unless
        // a tool or a sketch is waiting for something and the bar is where it says what.
        .overlay(alignment: .bottom) {
            ZStack {
                if !model.viewerOnly, !model.renderView || model.pendingTool != nil || model.sketchSession != nil {
                    StatusBar(model: model)
                        .padding(.leading, model.showSidebar ? Panel.sidebarWidth + Panel.margin : Panel.inset)
                        .padding(.trailing, model.showInspector ? Panel.inspectorWidth + Panel.margin : Panel.inset)
                        .padding(.bottom, model.showTimeline ? TimelineBar.height + 2 * Panel.inset : Panel.inset)
                        .transition(.opacity)
                } else if !model.viewerOnly {
                    BrokenStepsPill(model: model)  // the one thing the Render view says too
                        .padding(.bottom, model.showTimeline ? TimelineBar.height + 2 * Panel.inset : Panel.inset)
                        .transition(.opacity)
                }
            }
            .animation(fade, value: model.renderView)
            .followsPanels(model, panelSlide)
        }
        // The Measure tool's readout floats at the top right, beside the inspector (on the iPad it keeps clear of the inspector's
        // show/hide button, which floats at the corner while the inspector is closed).
        .overlay(alignment: .topTrailing) {
            ZStack {
                if model.pendingTool == .measure, model.sketchSession == nil {
                    MeasurePanel(model: model)
                        .padding(.top, Panel.inset + topChrome)
                        .padding(.trailing, model.showInspector ? Panel.inspectorWidth + Panel.margin : Panel.inset + toggleRoom)
                        .transition(.opacity)
                }
            }
            .animation(fade, value: model.pendingTool == .measure)
            .followsPanels(model, panelSlide)
        }
        // The Plane Along Path tool's options float at the top right too, so the path on the left stays in view.
        .overlay(alignment: .topTrailing) {
            ZStack {
                if model.pathPlane != nil, model.pendingTool == .planeAlongPath, model.sketchSession == nil {
                    PathPlanePanel(model: model)
                        .padding(.top, Panel.inset + topChrome)
                        .padding(.trailing, model.showInspector ? Panel.inspectorWidth + Panel.margin : Panel.inset + toggleRoom)
                        .transition(.opacity)
                }
            }
            .animation(fade, value: model.pendingTool == .planeAlongPath)
            .followsPanels(model, panelSlide)
        }
        // So do the Plane at Angle tool's.
        .overlay(alignment: .topTrailing) {
            ZStack {
                if model.anglePlane != nil, model.pendingTool == .planeAtAngle, model.sketchSession == nil {
                    AnglePlanePanel(model: model)
                        .padding(.top, Panel.inset + topChrome)
                        .padding(.trailing, model.showInspector ? Panel.inspectorWidth + Panel.margin : Panel.inset + toggleRoom)
                        .transition(.opacity)
                }
            }
            .animation(fade, value: model.pendingTool == .planeAtAngle)
            .followsPanels(model, panelSlide)
        }
        // A feature with no drag handle gets its OK and Cancel here, above the status bar.
        .overlay(alignment: .bottom) {
            FeatureDoneBar(model: model)
                .padding(.leading, model.showSidebar ? Panel.sidebarWidth + Panel.margin : Panel.inset)
                .padding(.trailing, model.showInspector ? Panel.inspectorWidth + Panel.margin : Panel.inset)
                .padding(.bottom, Panel.barInset(timeline: model.showTimeline))
                .animation(fade, value: model.featureWithoutHandle)
                .followsPanels(model, panelSlide)
        }
        // The sketch Mirror tool's choices (the axes, Delete, Cancel and OK) float in the same place.
        .overlay(alignment: .bottom) {
            SketchMirrorBar(model: model)
                .padding(.leading, model.showSidebar ? Panel.sidebarWidth + Panel.margin : Panel.inset)
                .padding(.trailing, model.showInspector ? Panel.inspectorWidth + Panel.margin : Panel.inset)
                .padding(.bottom, Panel.barInset(timeline: model.showTimeline))
                .animation(fade, value: model.sketchSession?.isMirroring == true)
                .followsPanels(model, panelSlide)
        }
        // The print preview's, Render and other options float at the top left of the view, above the status bar (a tall
        // panel covers it rather than hiding behind it, and scrolls when the window is shorter still).
        .overlay(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: Panel.inset) {
                if model.printPreview, model.showPrintOptions, model.workspace != .print, model.visualStyle.isShaded, model.sketchSession == nil {
                    PrintPreviewPanel(model: model)
                        .transition(.opacity)
                }
                #if !os(macOS)  // the Mac has them in the right column
                if model.renderView, model.showRenderOptions, model.sketchSession == nil, !model.viewerOnly {  // (the viewer shows them in a sheet)
                    RenderPanel(model: model)
                        .transition(.opacity)
                }
                #endif
                if model.explodeOn, model.showExplodeOptions {
                    ExplodePanel(model: model)
                        .transition(.opacity)
                }
                // The Section Analysis tool's options go under it.
                if model.section != nil, model.sketchSession == nil {
                    SectionPanel(model: model)
                        .transition(.opacity)
                }
#if os(macOS)
                if model.showPrintCheck, model.workspace != .print, model.sketchSession == nil {  // Print has it in its own column
                    PrintCheckPanel(model: model)
                        .transition(.opacity)
                }
#endif
            }
#if os(macOS)
            .padding(.top, Panel.inset + topChrome)
            .padding(.bottom, Panel.inset)  // a tall panel covers the status bar rather than hiding behind it
#else
            // The browser's show/hide button floats in this corner while the browser is closed: the panels start under it.
            .padding(.top, model.showSidebar || model.renderView ? Panel.inset : Panel.inset + 44 + 8)
            // On the iPad the status bar stays readable: the panel ends above it (and scrolls if it is taller). Where the bar is not
            // shown (the Render view) the panel goes down to the bottom.
            .padding(.bottom, (model.showTimeline ? TimelineBar.height + 2 * Panel.inset : Panel.inset)
                              + (!model.renderView || model.pendingTool != nil || model.sketchSession != nil ? Panel.statusBarHeight + Panel.inset : 0))
#endif
            // The stacked panels share one glass layer.
            .panelGlassGroup(spacing: 0)
            .padding(.leading, model.showSidebar ? Panel.sidebarWidth + Panel.margin : Panel.inset)
            .animation(fade, value: model.showPrintOptions && model.printPreview)
            .animation(fade, value: model.showRenderOptions && model.renderView)
            .animation(fade, value: model.section != nil)
            .animation(fade, value: model.showPrintCheck)
            .animation(fade, value: model.explodeOn && model.showExplodeOptions)
            .followsPanels(model, panelSlide)
        }
        // The cursor's prompt goes above everything, panels included.
        .overlay { CursorPrompt(model: model) }
        // The tutorial's card is the last layer of all, above the status bar, the OK bar and every panel, so that nothing floats over it.
        // It sits at the bottom of the free space, clear of what is built at the middle of the view and of the size fields that appear
        // beside it. On the iPad it sits at the bottom left, not the middle: the part and the grid's origin are in the middle of the view, and
        // the number pad comes up there. (The iPad draws it itself, after its own bars: see `TutorialCardLayer`.)
        .overlay {
            if cardHere { TutorialCardLayer(model: model, guide: guide) }
        }
        // (On the iPad the panels stay above the bottom safe area, where the system's swipe bar is: the editor adds that room to `Panel.bottomInset`.)
    }

    /// The button that brings the panels and toolbar back while the UI is hidden: a glass circle where Liquid Glass exists.
    private var showUIButton: some View {
        VStack {
            HStack {
                Spacer()
                if #available(macOS 26, iOS 26, *) {
                    Button { model.toggleUIHidden() } label: {
                        Image(systemName: "rectangle.on.rectangle")
                            .font(.system(size: 16, weight: .medium))
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .controlSize(.large)
                    .help(shortcutHelp("Show the panels and toolbar again", .hideUI))
                    .accessibilityLabel("Show UI")
                } else {
                    Button { model.toggleUIHidden() } label: {
                        Image(systemName: "rectangle.on.rectangle")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.primary)
                            .frame(width: 38, height: 38)
                            .background(Color.platformControlBackground, in: Circle())
                            .overlay(Circle().strokeBorder(.primary.opacity(0.25), lineWidth: 1))
                            .shadow(color: .black.opacity(0.2), radius: 4, y: 1)
                    }
                    .buttonStyle(.plain)
                    .help(shortcutHelp("Show the panels and toolbar again", .hideUI))
                    .accessibilityLabel("Show UI")
                }
            }
            Spacer()
        }
        .padding(.trailing, 62)  // where the toolbar's button was: left of the Inspector button
        .padding(.top, 7)
        .ignoresSafeArea()  // the titlebar's room is still reserved at the top; the button sits in it
    }
}

private extension View {
    /// Moves with the side panels and the timeline: what is padded clear of them slides along instead of jumping.
    func followsPanels(_ model: DocumentModel, _ animation: Animation) -> some View {
        self
            .animation(animation, value: model.showSidebar)
            .animation(animation, value: model.showInspector)
            .animation(animation, value: model.showTimeline)
    }
}
