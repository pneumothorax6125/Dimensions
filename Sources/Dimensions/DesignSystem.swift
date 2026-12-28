// Layout tokens from the "macOS Design System" (Claude Design), so custom-drawn UI here uses the
// same spacing, radius and timing scale as the rest of the design system rather than ad hoc numbers.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import AppKit
#endif
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Design-system tokens. Native SwiftUI/AppKit controls already draw with the real system colors,
/// materials and fonts, so this only covers the numeric scale (spacing, radii, control heights,
/// motion) that hand-built views need to line up with.
enum DS {
    /// Dimensions' own accent colour: the blue of its icon, #5A80F0, the same in light and dark mode (SimplMaker's was orange,
    /// #EB5729). What the UI actually uses is `\.accent` (below), which is this or the system's, by the setting, and always the
    /// system's while sketching.
    static let brandNS = NSColor(srgbRed: 0x5A / 255.0, green: 0x80 / 255.0, blue: 0xF0 / 255.0, alpha: 1)
    static let brand = Color(nsColor: brandNS)

    /// The 8-step spacing scale, in points.
    enum Spacing {
        static let space0: CGFloat = 0
        static let space1: CGFloat = 2
        static let space2: CGFloat = 4
        static let space3: CGFloat = 6
        static let space4: CGFloat = 8
        static let space5: CGFloat = 12
        static let space6: CGFloat = 16
        static let space7: CGFloat = 20
        static let space8: CGFloat = 24
        static let space9: CGFloat = 32
        static let space10: CGFloat = 40
        /// Every step of the scale: gaps and padding in views are one of these (GridLayoutTests checks).
        static let scale: [CGFloat] = [space0, space1, space2, space3, space4, space5, space6, space7, space8, space9, space10]

        /// Window content margin.
        static let windowMargin: CGFloat = 20
        /// Between controls in the same group (a toolbar, a button row).
        static let controlGap: CGFloat = 8
        /// Between distinct groups.
        static let groupGap: CGFloat = 20
        /// Between a control and its label.
        static let labelGap: CGFloat = 6
    }

    /// The window toolbar's groups, all drawn by one rule: a glass capsule with its items `item` high and `inset` in from the
    /// capsule on every side, so a hover, active or chosen highlight is a capsule that sits evenly inside the group's.
    enum Chrome {
        static let inset: CGFloat = 3
        static let item: CGFloat = ControlHeight.large
        /// Either side of a segment's or a pill's text.
        static let textPadding: CGFloat = 14
    }

    /// Standard control heights (mini / small / regular / large / extra-large).
    enum ControlHeight {
        static let mini: CGFloat = 16
        static let small: CGFloat = 20
        static let regular: CGFloat = 24
        static let large: CGFloat = 28
        static let xlarge: CGFloat = 36

        static let titlebar: CGFloat = 28
        static let toolbar: CGFloat = 52
        static let sidebarWidth: CGFloat = 220
        static let sidebarRow: CGFloat = 28
        static let tableRow: CGFloat = 24
    }

    /// Corner radii — concentric: an inner radius is an outer radius minus its padding.
    enum Radius {
        static let xs: CGFloat = 3
        static let sm: CGFloat = 5
        static let md: CGFloat = 6
        static let lg: CGFloat = 8
        static let xl: CGFloat = 10
        static let xl2: CGFloat = 12
        static let xl3: CGFloat = 16

        static let control: CGFloat = 6
        static let checkbox: CGFloat = 4
        static let menu: CGFloat = 10
        static let menuItem: CGFloat = 5
        static let popover: CGFloat = 12
        static let sidebarItem: CGFloat = 6
        static let window: CGFloat = 16
        static let groupbox: CGFloat = 8
    }

    /// Motion durations, in seconds. Short and eased; springy only for switch-knob-style moves.
    enum Duration {
        static let instant: Double = 0.08
        static let fast: Double = 0.15
        static let base: Double = 0.25
        static let slow: Double = 0.4
    }

    static let opacityDisabled: Double = 0.4
    static let opacityPressed: Double = 0.75
}

extension EnvironmentValues {
    /// The highlight colour of the app's own UI (active tools, selections, small details of icons); see
    /// `AccentScope`.
    @Entry var accent: Color = DS.brand
    /// The panel lies over Render's floor, which can be white in dark mode too. The glass takes that on and turns mid-grey, where
    /// blue and grey text can't be read, so it gets a backing (see `DS.floatingBacking`). `floatingMaterial` sets it
    /// for what lies over the part itself.
    @Entry var overStudioFloor = false
}

extension Preferences {
    /// Which accent colour the UI uses: Dimensions' blue, or the one set in System Settings.
    enum AccentSource: String, CaseIterable, Identifiable {
        case dimensions, system
        var id: String { rawValue }
        var title: String { self == .dimensions ? "Dimensions blue" : "Same as system" }
    }
    static let accentSource = "accentSource"
    static var accentSourceSetting: AccentSource {
        AccentSource(rawValue: UserDefaults.standard.string(forKey: accentSource) ?? "") ?? .dimensions
    }

    /// Sketch mode never uses the orange: the sketch paper and its toolbar are tones of the system's colour, or of
    /// the paper chosen in Settings (green paper, green highlights), so the highlight always matches the toolbar.
    static func accent(_ source: AccentSource, sketching: Bool, paper: SketchPaper = sketchPaperSetting) -> Color {
        if sketching { return Color(nsColor: paper.toolbarNSColor) }
        return source == .dimensions ? DS.brand : Color(nsColor: .controlAccentColor)
    }
    static func nsAccent(sketching: Bool) -> NSColor {
        if sketching { return sketchPaperSetting.toolbarNSColor }
        return accentSourceSetting == .dimensions ? DS.brandNS : .controlAccentColor
    }
    /// The system accent colour, or while a sketch is open the one of the chosen sketch paper (see `accent`).
    static func sketchAccentNS() -> NSColor { sketchPaperSetting.toolbarNSColor }
}

/// Gives a window's content the accent colour (the `\.accent` environment value, and the tint of its native
/// controls), following the Settings choice and whether a sketch is open.
struct AccentScope: ViewModifier {
    var sketching = false
    @AppStorage(Preferences.accentSource) private var source = Preferences.AccentSource.dimensions
    @AppStorage(Preferences.sketchPaper) private var paper = Preferences.SketchPaper.blue

    func body(content: Content) -> some View {
        let color = Preferences.accent(source, sketching: sketching, paper: paper)
        content.environment(\.accent, color).tint(color)
    }
}

extension Preferences {
    /// How thick the material behind the floating panels is: how much of what is behind them shows through and how much it is blurred.
    enum PanelMaterial: String, CaseIterable, Identifiable {
        case thin, regular, thick
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
        var material: Material {
            switch self {
            case .thin: .thinMaterial
            case .regular: .regularMaterial
            case .thick: .thickMaterial
            }
        }
        /// On Liquid Glass the thickness picks the glass variant: thin is the clear glass, regular and thick the regular one. Nothing is
        /// painted under the glass, so it keeps sampling the scene behind it.
        @available(macOS 26.0, iOS 26.0, *)
        var glass: Glass {
            switch self {
            case .thin: .clear
            case .regular, .thick: .regular
            }
        }
        /// The choices that look different from each other in a panel style: on Liquid Glass, thick is the same glass as regular.
        static func choices(in style: PanelStyle) -> [PanelMaterial] { style == .glass ? [.thin, .regular] : allCases }
        /// How much white is laid over the material in light mode (the blur fallback only).
        var whiteInLight: Double {
            switch self {
            case .thin: 0.6
            case .regular: 0.8
            case .thick: 0.95
            }
        }
    }
    static let panelMaterial = "panelMaterial"
    /// What a panel is made of until the user picks otherwise: regular Liquid Glass (systems without it fall back to the blur).
    static let defaultPanelMaterial = PanelMaterial.regular

    /// What the panels are made of: the system's blur, or Liquid Glass (macOS 26 and later).
    enum PanelStyle: String, CaseIterable, Identifiable {
        case blur, glass
        var id: String { rawValue }
        var title: String { self == .blur ? "System blur" : "Liquid Glass" }
        /// Liquid Glass needs macOS 26 or iOS 26; before that only the blur is offered.
        static var choices: [PanelStyle] {
            if #available(macOS 26.0, iOS 26.0, *) { return allCases }
            return [.blur]
        }
    }
    static let panelStyle = "panelStyle"
    static let defaultPanelStyle = PanelStyle.glass
}

/// Draws a panel's background in the style the user chose in Settings (Liquid Glass unless they picked the system's blur, which
/// is also what older systems get) and the thickness they chose (regular unless they picked another).
struct PanelMaterialBackground<S: Shape>: ViewModifier {
    let shape: S
    @AppStorage(Preferences.panelMaterial) private var thickness = Preferences.defaultPanelMaterial
    @AppStorage(Preferences.panelStyle) private var style = Preferences.defaultPanelStyle
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.overStudioFloor) private var overStudioFloor

    @ViewBuilder func body(content: Content) -> some View {
        if style == .glass, #available(macOS 26.0, iOS 26.0, *) {
            content
                .background(shape.fill(overStudioFloor ? DS.floatingBacking(colorScheme) : .clear))
                .glassEffect(thickness.glass, in: shape)
        } else {
            content
                .background {
                    shape.fill(thickness.material)
                    // In light mode the system materials come out grey over the grey viewport: white over them brings the panel to white.
                    if colorScheme == .light { shape.fill(Color.white.opacity(thickness.whiteInLight)) }
                }
                .overlay(shape.stroke(Color.primary.opacity(0.12), lineWidth: 0.5).allowsHitTesting(false))
        }
    }
}

extension DS {
    /// What lies between the glass and the words on it where the part itself can be behind: glass takes on the part's colour, and an
    /// accent-blue icon vanished over an accent-blue part.
    /// Dark grey, not black, in dark mode: grey text on black glass was too dim to read.
    static func floatingBacking(_ scheme: ColorScheme) -> Color { scheme == .dark ? Color(white: 0.14).opacity(0.88) : .white.opacity(0.75) }
    static let opacityHover: Double = 0.07
}

struct HoverFill<S: Shape>: ViewModifier {
    let shape: S
    let diameter: CGFloat?
    let ink: Color
    let enabled: Bool
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .background { shape.fill(ink.opacity(hovering && enabled && isEnabled ? DS.opacityHover : 0)).frame(width: diameter, height: diameter) }
            .onHover { hovering = $0 }
    }
}

extension View {
    /// The background of a floating panel: the system material the user chose (Settings > General), in `shape`.
    func panelMaterial<S: Shape>(in shape: S) -> some View {
        modifier(PanelMaterialBackground(shape: shape))
    }

    /// The background of a bar or card that floats over the part itself, which can be any colour: the panel's glass, darkened in dark
    /// mode and whitened in light mode so that its text and blue icons read over any part.
    func floatingMaterial<S: Shape>(in shape: S) -> some View {
        panelMaterial(in: shape).environment(\.overStudioFloor, true)
    }

    /// A toolbar group's own glass: a capsule `DS.Chrome.inset` out from its items, which are at least `DS.Chrome.item` high.
    func chromeGroup() -> some View {
        frame(minHeight: DS.Chrome.item)
            .padding(DS.Chrome.inset)
            .floatingMaterial(in: Capsule())
    }

    /// The highlight under the pointer for a control that draws none of its own: `shape`, or a circle of `diameter` behind a small
    /// icon, which does not change the room the icon takes.
    func hoverFill<S: Shape>(in shape: S, diameter: CGFloat? = nil, ink: Color = .primary, enabled: Bool = true) -> some View {
        modifier(HoverFill(shape: shape, diameter: diameter, ink: ink, enabled: enabled))
    }

    /// Panels that sit side by side share one Liquid Glass container: glass can't sample other glass, so separate panels seam
    /// where they meet and each costs a render pass of its own. Nothing changes on systems without Liquid Glass.
    @ViewBuilder func panelGlassGroup(spacing: CGFloat) -> some View {
        if #available(macOS 26.0, iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { self }
        } else {
            self
        }
    }
}

extension View {
    /// Takes browser drags. macOS 26 has the `dropDestination` modifier; older systems get the same drops
    /// through `onDrop`, loading each item from its provider first.
    @ViewBuilder
    func browserDropDestination(_ action: @escaping ([BrowserDrag]) -> Bool) -> some View {
        if #available(macOS 26.0, iOS 26.0, *) {
            self.dropDestination(for: BrowserDrag.self) { drops, _ in _ = action(drops) }
        } else {
            self.onDrop(of: [.dimensionsBrowserItem], isTargeted: nil) { providers in
                Task { @MainActor in
                    var drops: [BrowserDrag] = []
                    for provider in providers {
                        if let drag = await BrowserDrag.load(from: provider) { drops.append(drag) }
                    }
                    _ = action(drops)
                }
                return true
            }
        }
    }
}

extension BrowserDrag {
    /// The drag in an item provider, read as the JSON that `CodableRepresentation` writes. Used on macOS 15,
    /// where the async `loadTransferable` is not available.
    @MainActor
    static func load(from provider: NSItemProvider) async -> BrowserDrag? {
        await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.dimensionsBrowserItem.identifier) { data, _ in
                continuation.resume(returning: data.flatMap { try? JSONDecoder().decode(BrowserDrag.self, from: $0) })
            }
        }
    }
}

extension ToolbarContent {
    /// Drops the glass pill macOS 26 draws behind a toolbar item; older systems draw none.
    @ToolbarContentBuilder
    func withoutSharedBackground() -> some ToolbarContent {
        if #available(macOS 26.0, iOS 26.0, *) {
            self.sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }

    /// Hides the glass pill behind a toolbar item while `hidden` is set; older systems draw none anyway.
    @ToolbarContentBuilder
    func sharedBackgroundHidden(_ hidden: Bool) -> some ToolbarContent {
        if #available(macOS 26.0, iOS 26.0, *) {
            self.sharedBackgroundVisibility(hidden ? .hidden : .automatic)
        } else {
            self
        }
    }
}

extension DS {
    /// The window and under-page greys as macOS 26 draws them for an app built for 26. A binary whose
    /// deployment target is older gets the pre-26 values for the system's own colours even on 26
    /// (light mode: window 236 instead of 255, under-page 159 instead of 246), so the Start page
    /// asks for the 26 values by hand there. Dark mode and older systems keep the system's colours.
    #if os(macOS)
    static let windowBackground = lightOverride(white: 1.0, system: .windowBackgroundColor)
    static let underPageBackground = lightOverride(white: 246 / 255, system: .underPageBackgroundColor)

    private static func lightOverride(white: CGFloat, system: NSColor) -> Color {
        guard #available(macOS 26.0, iOS 26.0, *) else { return Color(nsColor: system) }
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua ? NSColor(white: white, alpha: 1) : system
        })
    }
    #else
    static let windowBackground = Color(uiColor: .systemBackground)
    static let underPageBackground = Color(uiColor: .secondarySystemBackground)
    #endif
}
