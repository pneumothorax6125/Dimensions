// The Render view: a solid floor and a light you set, to make the model ready for presentation.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import SwiftUI
import simd

/// What the Render view looks like: the floor, and the light. A view setting, kept between launches, not saved
/// in the part.
struct RenderSettings: Codable, Equatable {
    /// The colour of the floor (and, a little darker, of the backdrop it fades into).
    enum Floor: String, Codable, CaseIterable, Identifiable {
        case white, light, mid, charcoal, sand, slate
        /// The colour picked with the colour well (see `RenderSettings.customFloor`); not one of the swatches.
        case custom
        var id: String { rawValue }

        /// The ready-made floors, the swatches of the panel.
        static var presets: [Floor] { allCases.filter { $0 != .custom } }

        var title: String {
            switch self {
            case .white: return "White"
            case .light: return "Silver"
            case .mid: return "Graphite"
            case .charcoal: return "Charcoal"
            case .sand: return "Sand"
            case .slate: return "Slate"
            case .custom: return "Custom"
            }
        }

        var rgb: SIMD3<Float> {
            switch self {
            case .white: return SIMD3(0.97, 0.97, 0.97)
            case .light: return SIMD3(0.78, 0.79, 0.81)
            case .mid: return SIMD3(0.5, 0.51, 0.53)
            case .charcoal: return SIMD3(0.17, 0.175, 0.19)
            case .sand: return SIMD3(0.86, 0.8, 0.69)
            case .slate: return SIMD3(0.36, 0.45, 0.58)
            case .custom: return SIMD3(0.5, 0.51, 0.53)  // not used: RenderSettings.floorRGB takes the picked colour
            }
        }
    }

    /// Light settings to start from.
    enum Preset: String, CaseIterable, Identifiable {
        case studio, soft, dramatic
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
    }

    /// How much work the picture is worth: "Fast" is the quick everyday look; "Studio" switches on, together, the settings of
    /// the Advanced tab that make it look photographed; "Ray Traced" has Studio's settings and has the picture made by a path
    /// tracer once the view is still (`rayTraced`, see PathTracer). Not stored: it is what the settings add up to.
    enum Quality: String, CaseIterable, Identifiable {
        case fast, studio, rayTraced
        var id: String { rawValue }
        var title: String {
            switch self {
            case .fast: return "Fast"
            case .studio: return "Studio"
            case .rayTraced: return "Ray Traced"
            }
        }
        var detail: String {
            switch self {
            case .fast: return "Fast. Flat light, soft shadows and a reflection."
            case .studio: return "Physically based light, occlusion, contact shadows, a little glow."
            case .rayTraced: return "Studio's light, traced ray by ray. Slower; the most lifelike."
            }
        }

        /// A quality by its name, also the names earlier versions used: Simple is Fast, and Realistic and Photo are Studio.
        init?(named name: String) {
            switch name {
            case "simple": self = .fast
            case "realistic", "photo": self = .studio
            default: self.init(rawValue: name)
            }
        }
    }

    /// The room the shiny things reflect, and the light's colour. The first five are drawn by the shader; the others are
    /// photographed rooms (HDRIs from Poly Haven, see Resources/HDRI/CREDITS.md), which light the view with physical light on.
    enum Environment: String, Codable, CaseIterable, Identifiable {
        case studio, lightTent, overcast, sunset, darkStudio
        case softboxStudio, photoStudio, warmStudio, overcastSky
        var id: String { rawValue }
        var title: String {
            switch self {
            case .studio: return "Studio"
            case .lightTent: return "Light tent"
            case .overcast: return "Overcast"
            case .sunset: return "Sunset"
            case .darkStudio: return "Dark studio"
            case .softboxStudio: return "Softbox studio"
            case .photoStudio: return "Photo studio"
            case .warmStudio: return "Warm studio"
            case .overcastSky: return "Overcast sky"
            }
        }

        /// The drawn rooms and the photographed ones, as the picker groups them.
        static var drawn: [Environment] { allCases.filter { $0.hdri == nil } }
        static var photographed: [Environment] { allCases.filter { $0.hdri != nil } }

        /// The photograph a photographed room is lit by.
        var hdri: HDRIAsset? {
            switch self {
            case .studio, .lightTent, .overcast, .sunset, .darkStudio: return nil
            case .softboxStudio: return HDRIAsset(file: "studio_small_09_1k", author: "Sergej Majboroda")
            case .photoStudio: return HDRIAsset(file: "photo_studio_01_1k", author: "Sergej Majboroda")
            case .warmStudio: return HDRIAsset(file: "brown_photostudio_02_1k", author: "Sergej Majboroda")
            case .overcastSky: return HDRIAsset(file: "kloofendal_overcast_puresky_1k", author: "Greg Zaal")
            }
        }

        struct Colors {
            var zenith, skyHorizon, groundHorizon, groundDown: SIMD3<Float>
            /// How bright the tall soft boxes round the room are, and the main light's reflection.
            var strips, key: Float
            /// The colour of the main light.
            var tint: SIMD3<Float>
        }

        /// The drawn room's colours. A photographed room has the drawn room nearest to it: the Fast quality (no physical light)
        /// draws that one, and so does every quality if the photograph cannot be read.
        var colors: Colors {
            switch self {
            case .softboxStudio, .photoStudio: return Environment.studio.colors
            case .warmStudio: return Environment.lightTent.colors
            case .overcastSky: return Environment.overcast.colors
            case .studio:  // the colours the shader always had
                return Colors(zenith: SIMD3(1.05, 1.07, 1.1), skyHorizon: SIMD3(0.34, 0.37, 0.43), groundHorizon: SIMD3(0.62, 0.63, 0.65),
                              groundDown: SIMD3(0.2, 0.21, 0.24), strips: 1.5, key: 2.2, tint: SIMD3(1, 1, 1))
            case .lightTent:
                return Colors(zenith: SIMD3(1.3, 1.3, 1.32), skyHorizon: SIMD3(0.92, 0.92, 0.94), groundHorizon: SIMD3(0.85, 0.85, 0.86),
                              groundDown: SIMD3(0.5, 0.5, 0.52), strips: 0.5, key: 1.2, tint: SIMD3(1, 1, 1))
            case .overcast:
                return Colors(zenith: SIMD3(0.86, 0.9, 0.98), skyHorizon: SIMD3(0.62, 0.66, 0.72), groundHorizon: SIMD3(0.42, 0.4, 0.37),
                              groundDown: SIMD3(0.16, 0.15, 0.15), strips: 0, key: 0.4, tint: SIMD3(0.96, 0.98, 1))
            case .sunset:
                return Colors(zenith: SIMD3(0.28, 0.34, 0.56), skyHorizon: SIMD3(1.0, 0.56, 0.3), groundHorizon: SIMD3(0.4, 0.28, 0.24),
                              groundDown: SIMD3(0.1, 0.08, 0.09), strips: 0.3, key: 3.0, tint: SIMD3(1.0, 0.74, 0.52))
            case .darkStudio:
                return Colors(zenith: SIMD3(0.07, 0.08, 0.11), skyHorizon: SIMD3(0.05, 0.05, 0.07), groundHorizon: SIMD3(0.05, 0.05, 0.06),
                              groundDown: SIMD3(0.02, 0.02, 0.03), strips: 3.0, key: 3.0, tint: SIMD3(0.82, 0.9, 1))
            }
        }
    }

    /// How many pictures an exported render is made from, each a little to one side, averaged: smoother edges, and
    /// the soft effects (occlusion, soft shadows) lose their grain.
    enum ExportQuality: String, Codable, CaseIterable, Identifiable {
        case standard, high, maximum
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
        var frames: Int {
            switch self {
            case .standard: return 1
            case .high: return 16
            case .maximum: return 64
            }
        }
    }

    var floor = Floor.white
    /// The floor's colour when `floor` is `.custom`: any colour from the colour well.
    var customFloor = BodyColor(red: 0.62, green: 0.74, blue: 0.62)
    /// The floor's own colour, before any light falls on it.
    var floorRGB: SIMD3<Float> {
        guard floor == .custom else { return floor.rgb }
        let c = customFloor.components
        return SIMD3(Float(c.red), Float(c.green), Float(c.blue))
    }
    /// The strength of the main light, about 0.2 to 1.5.
    var brightness: Double = 0.8
    /// Where the main light shines from: degrees around the part, from the X axis toward Y.
    var direction: Double = -100
    /// How high the main light stands, in degrees above the floor.
    var height: Double = 50
    /// The light that comes from everywhere, 0 to 1: it keeps the shadowed sides from going black.
    var ambient: Double = 0.5
    /// The body edges stay drawn (off: bodies are drawn as plain shapes, as in a picture).
    var showEdges = false
    /// A little grain over everything in the view (the backdrop, the floor and the bodies), 0 (none) to 1.
    var noise: Double = 0.1
    /// How much of the part shows in the floor, 0 (none) to 1.
    var reflection: Double = 0.35
    /// How blurred the reflection is, 0 (a mirror) to 1: it stays sharp where a body meets the floor and softens with height.
    var reflectionBlur: Double = 0.25
    /// Bodies cast shadows, and how soft their edges are, 0 (sharp) to 1.
    var shadows = true
    var softness: Double = 0.4

    // The quality settings (the Advanced tab). A `Quality` preset sets them all together.
    /// Light worked out in linear colour and shown through a filmic curve, with a rough-to-glossy finish on every body, a
    /// room that reflects in them and a softbox overhead. Off: the fast flat look.
    var physicalLight = false
    /// Brightness of the whole picture, in stops (-2 to +2).
    var exposure: Double = 0
    /// How glossy plain and wooden bodies are, 0 (matte) to 1 (polished). Needs physical light.
    var finish: Double = 0.5
    /// A photographed studio: what makes the Studio quality look like a product photo.
    var environment = Environment.softboxStudio
    /// A photographed room turned about the vertical, in degrees: where its lights (and so the shadows) come from. At 0 its
    /// brightest part stands where the main light does by default (see `keyAzimuth`), whichever room it is.
    var environmentRotation: Double = 0
    /// How bright a photographed room is, 0.25 to 2 (1 = as bright as the drawn Studio room).
    var environmentIntensity: Double = 1
    /// A big soft light overhead, 0 to 1. Needs physical light.
    var softbox: Double = 0
    /// Ambient occlusion: how dark the corners and gaps get (0 = off), and how far it reaches, as a part of the size of the model.
    var occlusion: Double = 0
    var occlusionRadius: Double = 0.5
    /// Short sharp shadows where bodies touch the floor and each other, 0 (off) to 1.
    var contactShadows: Double = 0
    /// Glow round the brightest parts, 0 to 1.
    var bloom: Double = 0
    /// Darker picture corners, 0 to 1.
    var vignette: Double = 0
    /// Blur in front of and behind the part, 0 (off) to 1. The part itself stays sharp. No quality preset sets it: it is off until
    /// it is turned on in the Advanced tab, where the sharp spot is chosen too.
    var depthOfField: Double = 0
    /// Glass bends what is behind it (the floor and the room), and thicker glass is darker.
    var refraction = false
    var exportQuality = ExportQuality.standard
    /// Bodies look FDM printed: layer lines on the walls, the top surface's pattern and the seam, from the print settings picked
    /// in Bambu Studio when it is installed (else the print preview's layer height and nozzle). Not part of a quality preset:
    /// it is what the part is made of, not how much work the picture is worth.
    var printedLook = false
    /// The Ray Traced quality: Studio's settings, with the picture made by a path tracer (PathTracer) once the view has been
    /// still a moment; while it moves, and where the GPU cannot trace rays, it draws as Studio does.
    var rayTraced = false
    /// Ray Traced lights the part with a real key light, a softbox where the photographed room's brightest light is (where the raster
    /// key stands), traced with true soft shadows. Its light is the room's key moved into it, so it lights no more than the room did
    /// at Strength 1. Not part of a quality preset: on until it is turned off.
    var keyLight = true
    /// Ray Traced cleans the grain out of the picture while it is traced (PathTracer's denoiser). Not part of a quality preset: on
    /// until it is turned off. Exports are traced to the end and not denoised.
    var denoise = true
    /// How strong the key light is, 0 to 2, against the photographed room's own key (1).
    var keyLightStrength: Double = 1
    /// How big the softbox is, 0 (small: crisp shadows) to 1 (large: very soft ones).
    var keyLightSoftness: Double = 0.5
    /// Which version of the settings these are, so that settings kept by an older version can be brought up to date as they load
    /// (see `init(from:)`). Always `currentVersion` once loaded.
    var version = RenderSettings.currentVersion
    /// 1: before the photographed rooms (settings of then keep no version). 2: the photographed rooms and the traced key light.
    /// 3: Ray Traced without the glow.
    static let currentVersion = 3

    init() {}

    /// Settings kept by an older version lack the newer ones: those keep their defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = RenderSettings()
        floor = try c.decodeIfPresent(Floor.self, forKey: .floor) ?? d.floor
        customFloor = try c.decodeIfPresent(BodyColor.self, forKey: .customFloor) ?? d.customFloor
        brightness = try c.decodeIfPresent(Double.self, forKey: .brightness) ?? d.brightness
        direction = try c.decodeIfPresent(Double.self, forKey: .direction) ?? d.direction
        height = try c.decodeIfPresent(Double.self, forKey: .height) ?? d.height
        ambient = try c.decodeIfPresent(Double.self, forKey: .ambient) ?? d.ambient
        showEdges = try c.decodeIfPresent(Bool.self, forKey: .showEdges) ?? d.showEdges
        noise = try c.decodeIfPresent(Double.self, forKey: .noise) ?? d.noise
        reflection = try c.decodeIfPresent(Double.self, forKey: .reflection) ?? d.reflection
        reflectionBlur = try c.decodeIfPresent(Double.self, forKey: .reflectionBlur) ?? d.reflectionBlur
        shadows = try c.decodeIfPresent(Bool.self, forKey: .shadows) ?? d.shadows
        softness = try c.decodeIfPresent(Double.self, forKey: .softness) ?? d.softness
        physicalLight = try c.decodeIfPresent(Bool.self, forKey: .physicalLight) ?? d.physicalLight
        exposure = try c.decodeIfPresent(Double.self, forKey: .exposure) ?? d.exposure
        finish = try c.decodeIfPresent(Double.self, forKey: .finish) ?? d.finish
        // A room this version does not know (kept by a newer one) leaves the default, not the whole of the settings.
        environment = (try? c.decodeIfPresent(Environment.self, forKey: .environment)) ?? d.environment
        environmentRotation = try c.decodeIfPresent(Double.self, forKey: .environmentRotation) ?? d.environmentRotation
        environmentIntensity = try c.decodeIfPresent(Double.self, forKey: .environmentIntensity) ?? d.environmentIntensity
        softbox = try c.decodeIfPresent(Double.self, forKey: .softbox) ?? d.softbox
        occlusion = try c.decodeIfPresent(Double.self, forKey: .occlusion) ?? d.occlusion
        occlusionRadius = try c.decodeIfPresent(Double.self, forKey: .occlusionRadius) ?? d.occlusionRadius
        contactShadows = try c.decodeIfPresent(Double.self, forKey: .contactShadows) ?? d.contactShadows
        bloom = try c.decodeIfPresent(Double.self, forKey: .bloom) ?? d.bloom
        vignette = try c.decodeIfPresent(Double.self, forKey: .vignette) ?? d.vignette
        depthOfField = try c.decodeIfPresent(Double.self, forKey: .depthOfField) ?? d.depthOfField
        refraction = try c.decodeIfPresent(Bool.self, forKey: .refraction) ?? d.refraction
        exportQuality = try c.decodeIfPresent(ExportQuality.self, forKey: .exportQuality) ?? d.exportQuality
        printedLook = try c.decodeIfPresent(Bool.self, forKey: .printedLook) ?? d.printedLook
        rayTraced = try c.decodeIfPresent(Bool.self, forKey: .rayTraced) ?? d.rayTraced
        keyLight = try c.decodeIfPresent(Bool.self, forKey: .keyLight) ?? d.keyLight
        denoise = try c.decodeIfPresent(Bool.self, forKey: .denoise) ?? d.denoise
        keyLightStrength = try c.decodeIfPresent(Double.self, forKey: .keyLightStrength) ?? d.keyLightStrength
        keyLightSoftness = try c.decodeIfPresent(Double.self, forKey: .keyLightSoftness) ?? d.keyLightSoftness
        // The Photo quality is gone (folded into Studio): settings kept at it load as Studio, so they keep a quality the toolbar marks.
        if matches(Self.oldPhoto) { apply(Quality.studio) }
        let saved = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        if saved < 2 && environment == .studio {
            // Before the photographed rooms the drawn Studio room was the default, and it was saved like any choice, so the new light
            // never showed for anyone who had opened the Render view. It moves to the photographed studio. Only the room moves: a
            // drawn room other than the default was picked by hand and stays, and so does every other setting. The floor too: its
            // default (white) has not changed, so a floor that is not white was picked from the swatches or the colour well.
            environment = d.environment
        }
        if saved < 3 && rayTraced {
            // Ray Traced had Studio's glow. Settings kept exactly at that quality move to the new one, without the glow, so they
            // stay Ray Traced in the toolbar; anything set by hand makes them the user's own, and those stay as they are.
            var before = self
            before.apply(Quality.rayTraced)
            before.bloom = 0.25
            if matches(before) { bloom = 0 }
        }
        version = Self.currentVersion
    }

    /// The settings the Photo quality of earlier versions set (see `apply`).
    private static var oldPhoto: RenderSettings {
        var s = RenderSettings()
        s.physicalLight = true; s.exposure = 0; s.finish = 0.6; s.softbox = 0.5; s.occlusion = 0.85; s.occlusionRadius = 0.6
        s.contactShadows = 0.8; s.bloom = 0.35; s.vignette = 0.3; s.refraction = true; s.exportQuality = .maximum
        return s
    }

    mutating func apply(_ quality: Quality) {
        switch quality {
        case .fast:
            physicalLight = false; exposure = 0; finish = 0.5; softbox = 0; occlusion = 0; occlusionRadius = 0.5
            contactShadows = 0; bloom = 0; vignette = 0; refraction = false; exportQuality = .standard
        case .studio, .rayTraced:
            physicalLight = true; exposure = 0; finish = 0.5; softbox = 0.35; occlusion = 0.6; occlusionRadius = 0.5
            contactShadows = 0.6; bloom = 0.25; vignette = 0.2; refraction = true; exportQuality = .high
            // No glow over a traced picture: its plastic is as bright as the light makes it, and the glow lifted the whole part
            // into a haze. (It is still there to turn up by hand.)
            if quality == .rayTraced { bloom = 0 }
        }
        rayTraced = quality == .rayTraced
    }

    /// Whether the settings a quality preset sets are the same as `other`'s.
    private func matches(_ other: RenderSettings) -> Bool {
        other.physicalLight == physicalLight && abs(other.exposure - exposure) < 0.01 && abs(other.finish - finish) < 0.01
            && abs(other.softbox - softbox) < 0.01 && abs(other.occlusion - occlusion) < 0.01
            && abs(other.occlusionRadius - occlusionRadius) < 0.01 && abs(other.contactShadows - contactShadows) < 0.01
            && abs(other.bloom - bloom) < 0.01 && abs(other.vignette - vignette) < 0.01
            && other.refraction == refraction && other.rayTraced == rayTraced  // not the export's quality: that is not in the view
    }

    /// The quality preset the settings are exactly at, if any (else they are the user's own: "Custom").
    var matchingQuality: Quality? {
        Quality.allCases.first { quality in
            var t = self
            t.apply(quality)
            return matches(t)
        }
    }

    /// The settings a traced picture depends on: changing any other would start the view's picture over for nothing.
    var traced: RenderSettings {
        var s = self
        s.exportQuality = .standard
        // Nor the ones a traced picture doesn't use (see `unusedReason`).
        let d = RenderSettings()
        s.shadows = d.shadows; s.softness = d.softness; s.noise = d.noise
        s.occlusion = d.occlusion; s.occlusionRadius = d.occlusionRadius; s.contactShadows = d.contactShadows
        return s
    }

    /// Whether a photographed room lights the view: it needs physical light. Its brightest part is then the main light, so the
    /// light's direction and height come from the photograph (turned by `environmentRotation`), not from their own settings.
    var usesHDRI: Bool { physicalLight && environment.hdri != nil }

    /// Whether the traced picture has its key light (a drawn room has its main light drawn in it instead, see Renderer.drawnRoom).
    var tracesKeyLight: Bool { rayTraced && keyLight && usesHDRI }

    /// Whether the picture is made in its own pass and then touched up (glow, blur, darker corners).
    var usesPostEffects: Bool { bloom > 0.005 || vignette > 0.005 || depthOfField > 0.005 }

    mutating func apply(_ preset: Preset) {
        switch preset {
        case .studio: brightness = 0.8; direction = -100; height = 50; ambient = 0.5; softness = 0.4
        case .soft: brightness = 0.5; direction = -100; height = 65; ambient = 0.7; softness = 0.85
        case .dramatic: brightness = 1.2; direction = -130; height = 25; ambient = 0.22; softness = 0.15
        }
        // A photographed room is the light there: it is turned to shine from the same side.
        environmentRotation = direction - RenderSettings().direction
    }

    /// The light controls that not every picture uses.
    enum LightControl: CaseIterable { case height, shadows, softness, noise, occlusion, reach, contact }

    /// Why a control does nothing to the picture as it is set now, for its tooltip; nil when it does something.
    func unusedReason(_ control: LightControl) -> String? {
        if rayTraced, control != .height {
            return control == .noise ? "A ray traced picture has no added grain"
                : "Ray Traced works this out from the light itself. Key light, under Advanced, sets how soft the shadows are"
        }
        switch control {
        case .height: return usesHDRI ? "A photographed room's light stands as high as it was photographed" : nil
        case .softness: return shadows ? nil : "Turn on Shadows under Simple first"
        case .reach: return occlusion == 0 ? "Turn up Occlusion first" : nil
        case .shadows, .noise, .occlusion, .contact: return nil
        }
    }

    /// The preset the light is exactly set to, if any (else it is the user's own: "Custom").
    var matchingPreset: Preset? {
        Preset.allCases.first { preset in
            var t = self
            t.apply(preset)
            // The softness of the shadows is the shadows' own setting: it is set by a preset but leaving it is not leaving the preset.
            // Where the light comes from is the room's turn in a photographed one, and its own direction and height in a drawn one.
            let sameSide = usesHDRI ? abs(t.environmentRotation - environmentRotation) < 0.5
                : abs(t.direction - direction) < 0.5 && abs(t.height - height) < 0.5
            return abs(t.brightness - brightness) < 0.005 && sameSide && abs(t.ambient - ambient) < 0.005
        }
    }

    /// The light's direction as a compass bearing seen from above, for the dial: 0° at the top (+Y), clockwise, 0 to 360.
    var bearing: Double {
        get { (90 - direction).truncatingRemainder(dividingBy: 360) + (90 - direction < 0 ? 360 : 0) }
        set {
            var d = (90 - newValue).truncatingRemainder(dividingBy: 360)
            if d > 180 { d -= 360 } else if d <= -180 { d += 360 }
            direction = d
        }
    }

    /// Where a photographed room's brightest part (its key light) stands, in degrees round the part as `direction` is: the
    /// default light's direction, turned by `environmentRotation`. The room is turned to put its key there.
    var keyAzimuth: Double { RenderSettings().direction + environmentRotation }

    /// The key's place as a compass bearing, for the dial (see `bearing`). Setting it turns the room.
    var keyBearing: Double {
        get { let b = (90 - keyAzimuth).truncatingRemainder(dividingBy: 360); return b < 0 ? b + 360 : b }
        set {
            var r = (90 - newValue - RenderSettings().direction).truncatingRemainder(dividingBy: 360)
            if r > 180 { r -= 360 } else if r <= -180 { r += 360 }
            environmentRotation = r
        }
    }

    /// The way to the main light, as a unit vector (Z up).
    var lightDirection: SIMD3<Float> {
        let az = Float(direction * .pi / 180), el = Float(height * .pi / 180)
        return SIMD3(cos(el) * cos(az), cos(el) * sin(az), sin(el))
    }

    // The physical light's numbers, the same as the shader's (see physicalShade).
    static let keyScale: Float = 1.5
    static let fillScale: Float = 0.25
    static let ambientScale: Float = 0.28
    static let softboxScale: Float = 0.3

    /// sRGB to linear light and back (the gamma 2.2 the shader uses), and the filmic curve (see `display` in the shader).
    static func decode(_ c: SIMD3<Float>) -> SIMD3<Float> { SIMD3(pow(max(c.x, 0), 2.2), pow(max(c.y, 0), 2.2), pow(max(c.z, 0), 2.2)) }
    static func encode(_ c: SIMD3<Float>) -> SIMD3<Float> { SIMD3(pow(max(c.x, 0), 1 / 2.2), pow(max(c.y, 0), 1 / 2.2), pow(max(c.z, 0), 1 / 2.2)) }
    static func filmic(_ x: SIMD3<Float>) -> SIMD3<Float> {
        func curve(_ a: SIMD3<Float>) -> SIMD3<Float> {
            simd_clamp((a * (2.51 * a + 0.03)) / (a * (2.43 * a + 0.59) + 0.14), .zero, SIMD3(repeating: 1))
        }
        // As the shader does it: through the curve as the brightest channel keeps the hue, and only light well past white goes
        // over to the curve on each channel (see `display` there).
        let a = simd_max(x, .zero)
        let peak = max(a.x, a.y, a.z)
        let kept = a * (curve(SIMD3(repeating: peak)).x / max(peak, 1e-5))
        let t = min(max((peak - 0.8) / 2.2, 0), 1)
        return simd_mix(kept, curve(a), SIMD3(repeating: t * t * (3 - 2 * t)))
    }
    /// What a linear colour looks like on the screen.
    func display(_ linear: SIMD3<Float>) -> SIMD3<Float> { Self.encode(Self.filmic(linear * exposureScale)) }
    var exposureScale: Float { Float(pow(2.0, exposure)) }

    /// How light the floor is, the same sum the shader makes for a face turned straight up (see shadeFace), with
    /// or without the main light (in a shadow it is left out).
    private func shade(mainLight: Bool) -> SIMD3<Float> {
        let l = lightDirection
        let across = simd_length(SIMD2(l.x, l.y))
        let fillUp: Float = across > 1e-4 ? 0.35 / (1 + 0.35 * 0.35).squareRoot() : 1  // the fill's Z, as the shader makes it
        if physicalLight {
            let c = environment.colors
            let sky = c.zenith * 0.8 + c.skyHorizon * 0.2
            let key = c.tint * (mainLight ? Float(brightness) * Self.keyScale * max(l.z, 0) : 0)
            let irradiance = key + SIMD3(repeating: Float(brightness) * Self.fillScale * fillUp)
                + sky * Float(ambient) * Self.ambientScale + SIMD3(repeating: Float(softbox) * Self.softboxScale)
            return display(Self.decode(floorRGB) * irradiance)
        }
        let v = Float(ambient) + Float(brightness) * ((mainLight ? 0.7 * max(l.z, 0) : 0) + 0.3 * fillUp)
        return floorRGB * v
    }

    /// The floor as it is lit, in a shadow, and the backdrop it fades into (a little darker, so the model sits in a pool of light).
    var floorColor: SIMD3<Float> { simd_clamp(shade(mainLight: true), SIMD3(repeating: 0), SIMD3(repeating: 1)) }
    var floorShadowColor: SIMD3<Float> { shadows ? simd_clamp(shade(mainLight: false), SIMD3(repeating: 0), SIMD3(repeating: 1)) : floorColor }
    var backdropColor: SIMD3<Float> { floorColor * 0.86 }
    /// Whether white reads better than black on the backdrop: the window's bars and panels then take their dark look.
    var hasDarkBackdrop: Bool { simd_dot(Self.decode(backdropColor), SIMD3(0.2126, 0.7152, 0.0722)) < 0.18 }

    /// How strongly the floor shows the part, as the opacity of the reflection at the foot of a body.
    var reflectionStrength: Float { Float(reflection) * 0.5 }
    /// How wide the light is, as the tangent of the angle it spans: a shadow's edge grows by this much for every mm of
    /// distance between the thing casting it and where it falls.
    var lightWidth: Float { 0.01 + 0.14 * Float(softness) }

    static let key = "renderSettings"

    /// What a new user starts with, and what Reset goes back to: the Studio quality.
    static var fresh: RenderSettings {
        var s = RenderSettings()
        s.apply(Quality.studio)  // not the light preset of the same name
        return s
    }

    static func load() -> RenderSettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let settings = try? JSONDecoder().decode(RenderSettings.self, from: data) else { return fresh }
        return settings
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}
