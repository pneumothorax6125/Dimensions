// Metal renderer: shaded faces, screen-space edges, grid, and an ID buffer for picking.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Metal
import MetalKit
import simd

/// What the pick buffer encodes (0 = nothing):
///   body face  (body+1) << 20 | face           (bodies < 1023)
///   body edge  0x8000_0000 | (body+1) << 20 | edge
///   sketch     0x4000_0000 point, 0x5000_0000 curve, 0x6000_0000 profile region | slot << 16 | index
///              (slot 0 = the sketch being edited, n = the n-th sketch in the document)
///   handle     0x7000_0000 (the extrude drag handle), 0x7000_0001 (the dot that moves a hole),
///              0x7000_0002 (a hole's diameter arrow), 0x7000_0003 (the dot of an extrude's taper dial),
///              0x7000_0004 (the arrow that slides the section analysis's cutting plane)
///   plane      0x7100_0000 | index (an origin plane offered when choosing where to sketch)
///   plane edge 0x7200_0000 | plane << 8 | edge (a construction plane's border: 0 bottom, 1 right, 2 top, 3 left)
struct PickID: Hashable, Sendable {
    enum Kind: Sendable { case none, face, edge, sketchPoint, sketchCurve, region, handle, plane, planeEdge }
    static let edgeFlag: UInt32 = 0x8000_0000
    static let sketchFlag: UInt32 = 0x4000_0000
    static let planeFlag: UInt32 = 0x0100_0000
    static let planeEdgeFlag: UInt32 = 0x0200_0000
    var raw: UInt32

    init(raw: UInt32) { self.raw = raw }
    init(body: Int, face: Int) { raw = UInt32(body + 1) << 20 | UInt32(face) }
    init(body: Int, edge: Int) { raw = PickID.edgeFlag | UInt32(body + 1) << 20 | UInt32(edge) }
    init(sketchPoint i: Int, slot: Int = 0) { raw = 0x4000_0000 | UInt32(slot & 0xFFF) << 16 | UInt32(i & 0xFFFF) }
    init(sketchCurve i: Int, slot: Int = 0) { raw = 0x5000_0000 | UInt32(slot & 0xFFF) << 16 | UInt32(i & 0xFFFF) }
    init(region i: Int, slot: Int = 0) { raw = 0x6000_0000 | UInt32(slot & 0xFFF) << 16 | UInt32(i & 0xFFFF) }
    init(plane i: Int) { raw = 0x7000_0000 | PickID.planeFlag | UInt32(i) }
    init(planeEdge edge: Int, plane i: Int) { raw = 0x7000_0000 | PickID.planeEdgeFlag | UInt32(i & 0xFF) << 8 | UInt32(edge & 0xF) }
    /// A whole body, picked from the browser (no real face has this index). It counts as a face of
    /// the body for tools that pick bodies, and the highlight covers every face.
    init(wholeBody i: Int) { raw = UInt32(i + 1) << 20 | 0xFFFFF }
    var isWholeBody: Bool { isFace && raw & 0xFFFFF == 0xFFFFF }
    static let handle = PickID(raw: 0x7000_0000)
    /// The dot at a selected hole's centre, dragged to slide the hole over its face.
    static let moveHandle = PickID(raw: 0x7000_0001)
    /// A hole's second arrow, for its diameter (the first, `handle`, is its depth).
    static let diameterHandle = PickID(raw: 0x7000_0002)
    /// The dot on an extrude's taper dial (the third handle of the feature).
    static let dialHandle = PickID(raw: 0x7000_0003)
    /// The arrow that slides the section analysis's cutting plane in and out.
    static let sectionHandle = PickID(raw: 0x7000_0004)
    /// The dot slid along the path by the Plane Along Path tool.
    static let pathHandle = PickID(raw: 0x7000_0005)
    /// Which side of a construction plane a plane-edge pick is: 0 bottom, 1 right, 2 top, 3 left.
    var planeEdge: Int { Int(raw & 0xF) }
    /// Which of a feature's arrows this picks (0 for any other pick).
    var handleSlot: Int { self == PickID.dialHandle ? 2 : self == PickID.diameterHandle ? 1 : 0 }

    var kind: Kind {
        if raw == 0 { return .none }
        if raw & PickID.edgeFlag != 0 { return .edge }
        if raw & PickID.sketchFlag != 0 {
            switch (raw >> 28) & 0x3 {
            case 0: return .sketchPoint
            case 1: return .sketchCurve
            case 2: return .region
            default:
                if raw & PickID.planeEdgeFlag != 0 { return .planeEdge }
                return raw & PickID.planeFlag != 0 ? .plane : .handle
            }
        }
        return .face
    }
    var isEdge: Bool { kind == .edge }
    var isFace: Bool { kind == .face }
    /// Body index (faces and edges only).
    var body: Int { Int((raw & 0x3FF0_0000) >> 20) - 1 }
    /// Face/edge index within the body, or the sketch point/curve/region/plane index.
    var element: Int {
        switch kind {
        case .face, .edge: return Int(raw & 0xFFFFF)
        case .plane: return Int(raw & 0xFF)
        case .planeEdge: return Int((raw >> 8) & 0xFF)
        case .sketchPoint, .sketchCurve, .region: return Int(raw & 0xFFFF)
        default: return Int(raw & 0x0FFF_FFFF)
        }
    }
    /// Which sketch a sketch point, curve or region belongs to (see the table above).
    var sketchSlot: Int {
        switch kind {
        case .sketchPoint, .sketchCurve, .region: return Int((raw >> 16) & 0xFFF)
        default: return 0
        }
    }
}

/// A reference image to draw: a picture on a quad in world space.
struct ImageDraw {
    var id: FeatureID
    /// The image file's contents; the texture is made again only when they change.
    var data: Data
    /// Top left, top right, bottom right, bottom left, as the picture reads.
    var corners: [SIMD3<Float>]
    var opacity: Float
}

struct ImageParams {
    var corners: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
    var opacity: Float
    var depthBias: Float
    var pad: SIMD2<Float> = .zero
}

/// Sketch geometry to draw on top of the bodies.
struct SketchOverlay {
    var regionVertices: [FaceVertex] = []
    var regionIndices: [UInt32] = []
    /// False while the fills must not catch the cursor (Project waiting for a face, under profiles already picked).
    var regionsPickable = true
    /// Origin planes offered while choosing where to sketch: 4 vertices and 6 indices per plane.
    var planeVertices: [FaceVertex] = []
    var planeIndices: [UInt32] = []
    /// How many of the planes, the first ones, are origin planes: the planes after them are the user's own
    /// construction planes, drawn over the origin planes so one that overlaps them can still be picked.
    var originPlaneCount = 0
    var planeOutline: [SegmentInstance] = []
    /// The borders of the construction planes, one segment per side, to drag a side and resize the plane.
    var planeEdges: [SegmentInstance] = []
    /// A plane is being asked for: planes show through bodies, and their borders pick through them,
    /// so one that lies under or inside a body (the floor, under a part sitting on it) can still be chosen.
    var planesSeeThrough = false
    /// Reference images, and the border of the one selected.
    var images: [ImageDraw] = []
    var imageBorder: [SegmentInstance] = []
    var curves: [SegmentInstance] = []
    var construction: [SegmentInstance] = []
    /// A sketch axis picked to constrain against, drawn in the selection colour over the sketch's own axis.
    var axisSelected: [SegmentInstance] = []
    var inactive: [SegmentInstance] = []   // finished sketches: thin, pickable as paths and axes
    /// The inactive curves are the backdrop of a sketch being edited: drawn at half strength, so the sketch itself stands out.
    var inactiveFaded = false
    var preview: [SegmentInstance] = []
    var points: [SegmentInstance] = []     // zero-length segments drawn as squares
    var handle: [SegmentInstance] = []     // drag handle: shaft + tip (zero-length)
    var moveHandle: [SegmentInstance] = [] // a hole's move dot (zero-length)
    var dialDot: [SegmentInstance] = []    // the dot on an extrude's taper dial (zero-length)
    var dialArc: [SegmentInstance] = []    // the dial's arc, faded out toward its ends (the id carries the fade, see DrawStyle.fade)
    var snap: [SegmentInstance] = []       // where the cursor snapped: a zero-length marker
    var measure: [SegmentInstance] = []    // the Measure tool's line between two pieces, drawn over the bodies
    var measurePoints: [SegmentInstance] = []  // and its ends (zero-length)
    var section: [SegmentInstance] = []    // the border of the section analysis's cutting plane
    var bed: [SegmentInstance] = []        // Show Printer Bed: the plate's edge all round, with its tabs (BedPlate)
    var bedGrid: [SegmentInstance] = []    // the grid on it
    var bedGridStrong: [SegmentInstance] = []  // its stronger lines, and the border of the area that is printed on
    var bedTooBig = false                  // the part does not fit it: drawn in the invalid colour
    var bedPlate: [FaceVertex] = []        // the bed's plate, filled (ViewportPalette.bedNear, bedFar)
    var bedTop: [FaceVertex] = []          // the build volume's top, a faint layer (Renderer.bedTopFill): two triangles
    var handleInvalid = false               // the previewed size can't be built
    var fullyConstrained = false
}

struct Uniforms {
    var viewProj: simd_float4x4
    var eye: SIMD4<Float>
    var viewport: SIMD2<Float>
    var hovered: UInt32
    var selectedCount: UInt32
    var faceColor: SIMD4<Float>
    var faceHoverColor: SIMD4<Float>
    var faceSelectedColor: SIMD4<Float>
    var regionColor: SIMD4<Float>
    var wholeBodies: UInt32 = 0
    /// Sketching: faces are lit evenly from the camera's side (see shadeFace), so no glare sweeps over them.
    var evenLight: UInt32 = 0
    /// The print preview's layer height and nozzle width, in mm (see printLook in the shader).
    var printLayer: Float = 0.2
    var printNozzle: Float = 0.4
    /// Section analysis: the unit normal and distance of the cutting plane (the side where dot(p, n) > d is cut
    /// away), the camera's direction (w = 1: parallel rays), and whether the cut is on.
    var clipPlane: SIMD4<Float> = .zero
    var viewDir: SIMD4<Float> = .zero
    var clipOn: UInt32 = 0
    /// 1: the everyday view with its studio light (see Renderer.studioLook and satinShade in the shader).
    var satin: Float = 0
    /// How many ids follow the selected ones in the selection buffer: profiles lit like the hovered one (see Renderer.hoverGroup).
    var hoverGroupCount: UInt32 = 0
    var padClip1: UInt32 = 0
    /// The Render view's main light: xyz = the unit vector toward it, w = its strength.
    var lightDir: SIMD4<Float> = .zero
    /// The Render view: x = 1 when it is on, y = the ambient light, z = 1 while the reflection is drawn, w = its strength.
    var renderParams: SIMD4<Float> = .zero
    /// The Render view's shadow map: the main light's view of the bodies.
    var lightViewProj = matrix_identity_float4x4
    /// x = 1 when shadows are on, y = how wide the light is, w = the depth the map covers, in mm.
    var shadowParams: SIMD4<Float> = .zero
    /// xy = what the map covers, in mm, z = a texel of it, in mm, w = the height a reflection fades out at.
    var shadowExtent: SIMD4<Float> = .zero
    /// The camera's right and up, so the everyday key light can sit at a fixed spot in the view (see shadeFace).
    var cameraRight: SIMD4<Float> = SIMD4(1, 0, 0, 0)
    var cameraUp: SIMD4<Float> = SIMD4(0, 0, 1, 0)
    /// The Render view: xyz = the middle of the part, w = the size of the room a shiny face reflects (see shadeFace).
    var sceneCenter: SIMD4<Float> = SIMD4(0, 0, 0, 100)
    /// The Render view: from the screen back to the world (for the depth that occlusion, contact shadows and refraction read).
    var invViewProj = matrix_identity_float4x4
    /// x = 1 for physical light, y = exposure (a multiplier), z = softbox, w = finish (how glossy plain bodies are).
    var look1: SIMD4<Float> = SIMD4(0, 1, 0, 0.5)
    /// x = occlusion strength, y = its reach in mm, z = its samples, w = contact shadow strength.
    var look2: SIMD4<Float> = .zero
    /// x = contact shadow reach in mm, y = this frame's number (turns the sample patterns), z = glass refraction (0 = off).
    var look3: SIMD4<Float> = .zero
    /// The room: overhead (w = how bright the soft boxes are), sky at the horizon (w = the main light's reflection), ground at the
    /// horizon, ground straight down, and the main light's colour. The Studio room is what the shader always had.
    var envZenith = SIMD4<Float>(1.05, 1.07, 1.1, 1.5)
    var envSky = SIMD4<Float>(0.34, 0.37, 0.43, 2.2)
    var envGroundA = SIMD4<Float>(0.62, 0.63, 0.65, 0)
    var envGroundB = SIMD4<Float>(0.2, 0.21, 0.24, 0)
    var envTint = SIMD4<Float>(1, 1, 1, 0)
    /// The floor as drawn (see FloorParams), for what glass shows of it: lit (w = where it starts to fade), in shadow (w = where
    /// the fade ends), the backdrop, and the middle.
    var floorLit: SIMD4<Float> = .zero
    var floorShadow: SIMD4<Float> = .zero
    var floorBack: SIMD4<Float> = .zero
    var floorCenter: SIMD4<Float> = .zero
    /// The print look (see printLook in the shader): x = the top surface's pattern, y = the seam, z = how many walls; and the
    /// seam's ray (xy where it starts, zw its direction). The defaults are the design view's print preview: lines crossing on
    /// every other layer, two walls, no seam.
    var printStyle = SIMD4<Float>(0, 0, 2, 0)
    var printSeam: SIMD4<Float> = .zero
    /// A photographed room (see EnvironmentLight and hdriShade in the shader): x = its brightness (0 = none, the drawn room
    /// lights the view), y = the cube's roughest mip, zw = cos and sin of its turn about Z; its key light (irradiance / π); the
    /// floor's light in linear (what it throws up and what shiny faces show of it); and its diffuse light as SH coefficients.
    var envParams: SIMD4<Float> = .zero
    var envKey: SIMD4<Float> = .zero
    var envFloor: SIMD4<Float> = .zero
    var envSH: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
                SIMD4<Float>) = (.zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero)
}

/// The Render view's finishing touches, as the post shaders read them (see PostParams there).
struct PostParams {
    var effects: SIMD4<Float> = .zero
    var scene: SIMD4<Float> = .zero
    var step: SIMD4<Float> = .zero
}

/// The Render view's floor, as the shader reads it (see floorVertex).
struct FloorParams {
    /// xy = the middle of the part, z = the floor's height, w = half the floor's side.
    var centerHalf: SIMD4<Float>
    /// rgb = the floor's colour as lit, w = where it starts to fade into the backdrop (distance from the middle).
    var lit: SIMD4<Float>
    /// rgb = the backdrop, w = where the fade ends.
    var backdrop: SIMD4<Float>
    /// rgb = the floor where the main light does not reach.
    var shadowed: SIMD4<Float>
}

/// The grid drawn in the plane of the sketch being edited: minor and major lines over the visible
/// area, and the sketch's own axes through its origin. Ranges are in sketch mm, on major lines.
struct SketchGrid: Equatable {
    var frame: Frame
    var minor: Double
    var major: Double
    var u: ClosedRange<Double>
    var v: ClosedRange<Double>
    /// Grid lines (off with View ▸ Show Grid); the axes always show.
    var lines: Bool
}

/// Viewport colours for the current appearance (light/dark) and Increase Contrast.
struct ViewportPalette: Equatable {
    var background: SIMD4<Float>
    var grid: SIMD4<Float>
    /// Sketch mode: faint minor grid lines, and its horizontal / vertical axes.
    var gridMinor: SIMD4<Float>
    var sketchAxisU: SIMD4<Float>, sketchAxisV: SIMD4<Float>
    var axes: (x: SIMD4<Float>, y: SIMD4<Float>, z: SIMD4<Float>)
    var face, faceHover, faceSelected: SIMD4<Float>
    var edge, hover, selection: SIMD4<Float>
    /// A selected sketch curve or point: not a blue, so it stands out from the sketch's own and the hover colour.
    var sketchSelected: SIMD4<Float>
    /// Edges in the wireframe styles, where they're drawn over the background instead of a face.
    var wireEdge: SIMD4<Float>
    var sketch, sketchConstrained, construction, preview, point, inactiveSketch, handle, invalid: SIMD4<Float>
    var region: SIMD4<Float>
    /// Origin planes offered when choosing where to sketch (rgb + fill alpha; outlines are opaque).
    var plane: SIMD4<Float>
    /// Line width multiplier (thicker with Increase Contrast).
    var lineScale: Float
    /// The printer bed's plate, at 90 %: a grey at its front edge that lightens subtly toward the back.
    var bedNear = SIMD4<Float>(0.06, 0.06, 0.06, 0.9)
    var bedFar = SIMD4<Float>(0.24, 0.24, 0.24, 0.9)
    /// The grid on the plate, over whatever light it catches: lighter than a dark plate, darker than a light one.
    var bedGrid: SIMD4<Float> { bedNear.x < 0.5 ? SIMD4(1, 1, 1, 0.13) : SIMD4(0, 0, 0, 0.12) }
    var bedGridStrong: SIMD4<Float> { bedNear.x < 0.5 ? SIMD4(1, 1, 1, 0.28) : SIMD4(0, 0, 0, 0.26) }
    /// The studio look: what the background turns to at its upper edge, and how dark the shadow on the ground gets.
    var backgroundTop: SIMD4<Float> { background.x < 0.5 ? SIMD4(0.215, 0.23, 0.265, 1) : SIMD4(0.80, 0.84, 0.895, 1) }
    var groundShadow: Float { background.x < 0.5 ? 0.5 : 0.26 }

    /// The arrows and dots that are dragged to size a step: the app's accent, a shade deeper under the pointer.
    @MainActor static func dragger(hovered: Bool = false) -> SIMD4<Float> {
        guard let c = Preferences.nsAccent(sketching: false).usingColorSpace(.sRGB) else { return SIMD4(0.353, 0.502, 0.941, 1) }
        let deeper: Float = hovered ? 0.75 : 1
        return SIMD4(Float(c.redComponent) * deeper, Float(c.greenComponent) * deeper, Float(c.blueComponent) * deeper, 1)
    }

    static func == (a: ViewportPalette, b: ViewportPalette) -> Bool {
        a.background == b.background && a.face == b.face && a.lineScale == b.lineScale && a.sketch == b.sketch
    }

    static func make(dark: Bool, increaseContrast: Bool, paper: SIMD3<Float>? = nil) -> ViewportPalette {
        var p: ViewportPalette
        if dark {
            p = ViewportPalette(
                background: SIMD4(0.12, 0.125, 0.14, 1), grid: SIMD4(0.24, 0.25, 0.28, 1),
                gridMinor: SIMD4(0.165, 0.17, 0.19, 1), sketchAxisU: SIMD4(0.5, 0.52, 0.56, 1), sketchAxisV: SIMD4(0.35, 0.78, 0.4, 1),
                axes: (SIMD4(0.9, 0.35, 0.35, 1), SIMD4(0.4, 0.8, 0.45, 1), SIMD4(0.4, 0.55, 1, 1)),
                face: SIMD4(0.56, 0.59, 0.64, 1), faceHover: SIMD4(0.52, 0.66, 0.88, 1), faceSelected: SIMD4(0.25, 0.52, 1, 1),
                edge: SIMD4(0.04, 0.04, 0.05, 1), hover: SIMD4(0.45, 0.72, 1, 1), selection: SIMD4(0.2, 0.55, 1, 1),
                sketchSelected: SIMD4(1, 0.4, 0.75, 1),
                wireEdge: SIMD4(0.8, 0.82, 0.86, 1),
                sketch: SIMD4(0.45, 0.68, 1, 1), sketchConstrained: SIMD4(0.35, 0.9, 0.45, 1),
                construction: SIMD4(1, 0.62, 0.25, 1), preview: SIMD4(0.65, 0.65, 0.7, 1), point: SIMD4(0.85, 0.87, 0.92, 1),
                inactiveSketch: SIMD4(0.5, 0.6, 0.85, 1), handle: SIMD4(1, 0.58, 0.1, 1), invalid: SIMD4(1, 0.3, 0.3, 1),
                region: SIMD4(0.35, 0.6, 1, 0.18), plane: SIMD4(0.353, 0.502, 0.941, 0.22), lineScale: 1)  // the app's accent (DS.brand, #5A80F0)
        } else {
            p = ViewportPalette(
                background: SIMD4(0.95, 0.96, 0.97, 1), grid: SIMD4(0.8, 0.82, 0.86, 1),
                gridMinor: SIMD4(0.89, 0.9, 0.92, 1), sketchAxisU: SIMD4(0.55, 0.56, 0.6, 1), sketchAxisV: SIMD4(0.5, 0.86, 0.5, 1),
                axes: (SIMD4(0.85, 0.25, 0.25, 1), SIMD4(0.25, 0.7, 0.3, 1), SIMD4(0.3, 0.45, 0.9, 1)),
                face: SIMD4(0.64, 0.67, 0.72, 1), faceHover: SIMD4(0.55, 0.72, 0.95, 1), faceSelected: SIMD4(0.3, 0.56, 1, 1),
                edge: SIMD4(0.12, 0.13, 0.16, 1), hover: SIMD4(0.1, 0.55, 1, 1), selection: SIMD4(0, 0.4, 1, 1),
                sketchSelected: SIMD4(0.85, 0.08, 0.55, 1),
                wireEdge: SIMD4(0.12, 0.13, 0.16, 1),
                sketch: SIMD4(0.1, 0.3, 0.85, 1), sketchConstrained: SIMD4(0.1, 0.62, 0.25, 1),
                construction: SIMD4(0.9, 0.55, 0.15, 1), preview: SIMD4(0.45, 0.45, 0.5, 1), point: SIMD4(0.15, 0.2, 0.35, 1),
                inactiveSketch: SIMD4(0.35, 0.45, 0.7, 1), handle: SIMD4(0.95, 0.5, 0.05, 1), invalid: SIMD4(0.9, 0.12, 0.12, 1),
                region: SIMD4(0.25, 0.5, 0.95, 0.16), plane: SIMD4(0.353, 0.502, 0.941, 0.2), lineScale: 1)  // the app's accent (DS.brand, #5A80F0)
            // Light like the view: a black bed showed through the side panels as a dark smudge behind their text.
            p.bedNear = SIMD4(0.78, 0.78, 0.78, 0.9)
            p.bedFar = SIMD4(0.87, 0.87, 0.87, 0.9)
        }
        if increaseContrast {
            p.lineScale = 1.6
            p.grid = dark ? SIMD4(0.4, 0.42, 0.46, 1) : SIMD4(0.6, 0.62, 0.66, 1)
            p.gridMinor = dark ? SIMD4(0.28, 0.29, 0.32, 1) : SIMD4(0.75, 0.77, 0.8, 1)
            p.edge = dark ? SIMD4(0, 0, 0, 1) : SIMD4(0, 0, 0, 1)
            p.wireEdge = dark ? SIMD4(0.96, 0.96, 0.98, 1) : SIMD4(0, 0, 0, 1)
            p.region.w = 0.3
            p.plane.w = 0.35
        }
        if let paper {
            // Tinted drafting paper: the grid is the paper itself, a little darker (lighter in a dark window).
            func line(_ strength: Float) -> SIMD4<Float> {
                let ink: SIMD3<Float> = dark ? SIMD3(1, 1, 1) : SIMD3(0.1, 0.2, 0.4)
                let s = increaseContrast ? strength * 1.8 : strength
                return SIMD4(simd_mix(paper, ink, SIMD3(repeating: s)), 1)
            }
            p.background = SIMD4(paper, 1)
            p.gridMinor = line(dark ? 0.07 : 0.12)
            p.grid = line(dark ? 0.15 : 0.25)
        }
        return p
    }
}

struct FaceVertex {
    var px, py, pz: Float
    var nx, ny, nz: Float
    var id: UInt32
}

/// A corner of a triangle drawn for the print preview, which needs to know how far a point is from the edge of its
/// face (the layout of PrintVertex in the shader).
struct PrintVertex {
    var px, py, pz: Float
    var nx, ny, nz: Float
    var id: UInt32
    /// The mesh vertices of the triangle's corners.
    var c0, c1, c2: UInt32
    /// Bit j: corner j is on the boundary of the face.
    var mask: UInt32
}

/// A mesh vertex, and the vertices next to it along the boundary of its face (w = 0: there is none).
struct PrintCorner {
    var p: SIMD4<Float>
    var a: SIMD4<Float>
    var b: SIMD4<Float>
}

struct SegmentInstance {
    var ax, ay, az: Float
    var bx, by, bz: Float
    var id: UInt32
}

struct DrawParams {
    var color: SIMD4<Float>
    var hoverColor: SIMD4<Float>
    var selectColor: SIMD4<Float>
    var thickness: Float
    var depthBias: Float
    var pickable: UInt32
    /// A selected body edge's, sketch curve's or point's width, in pixels; 0 = it keeps its width.
    var selectedThickness: Float = 0
    /// How to draw (DrawStyle bits).
    var style: UInt32 = 0
    /// An arrowhead's outline layer reaches this far past its edge, in pixels.
    var grow: Float = 0
    /// The rounding of an arrowhead's corners, in pixels.
    var radius: Float = 0
    /// A segment shorter than this on screen is drawn this long, in pixels; 0 = as it is.
    var minLength: Float = 0
    /// An arrowhead's outline reaches this far past its slanted sides, in pixels (`grow` is the rest).
    var growSide: Float = 0
    /// A dashed line's dashes start this far apart, and are this long, in pixels; `radius` is half a
    /// dash's width and `grow` the reach of its outline.
    var dashPitch: Float = 0
    var dashLength: Float = 0
    /// The Render view's material: 0 plain, 1 metal, 2 glass, 3 wood (see shadeFace).
    var material: UInt32 = 0
    /// How rough a plastic or metal body is, 0 to 1; -1 = the shader's own for the material.
    var roughness: Float = -1
}

/// Ways of drawing, as DrawParams.style bits.
enum DrawStyle {
    /// A line shows only while hovered or selected.
    static let highlightedOnly: UInt32 = 1
    static let dashed: UInt32 = 2
    /// A face in its plain colour, without lighting.
    static let flat: UInt32 = 4
    /// A segment drawn as an arrowhead: a triangle whose tip is the segment's end.
    static let arrowHead: UInt32 = 8
    /// A line drawn as rounded dashes, from its start (see DrawParams.dashPitch).
    static let dashedRound: UInt32 = 32
    /// A zero-length segment drawn as a round dot, as wide as `thickness`.
    static let roundDot: UInt32 = 64
    /// A body edge, cut by the section analysis's plane (see Renderer.sectionPlane).
    static let clipped: UInt32 = 128
    /// A face drawn only where the section analysis shows the cut face (see sectionFace in the shader), not elsewhere.
    static let capsOnly: UInt32 = 256
    /// A line whose opacity runs from the start's to the end's along each segment: the segment's id holds both, as
    /// 16-bit fractions (start in the low half, end in the high half). Its ends are cut square so neighbours don't overlap.
    static let fade: UInt32 = 512
    /// Glass: only the faces turned away from the viewer (the far wall), or only those turned toward it.
    static let glassBack: UInt32 = 2048
    static let glassFront: UInt32 = 4096
    /// An unseen band to click a line by: where a line has no id (a text's outline) there is no band.
    static let namedOnly: UInt32 = 8192
}

/// How bodies are drawn (View ▸ Visual Style), as in Fusion.
enum VisualStyle: String, CaseIterable, Identifiable, Sendable {
    case shadedWithEdgesPointedAt, shaded, shadedWithHiddenEdges, shadedWithVisibleEdges, wireframe, wireframeWithHiddenEdges, wireframeWithVisibleEdges

    var id: String { rawValue }
    static let standard = VisualStyle.shadedWithEdgesPointedAt

    var title: String {
        switch self {
        case .shadedWithEdgesPointedAt: return "Shaded, Edges When Pointed At"
        case .shaded: return "Shaded"
        case .shadedWithHiddenEdges: return "Shaded with Hidden Edges"
        case .shadedWithVisibleEdges: return "Shaded with Visible Edges Only"
        case .wireframe: return "Wireframe"
        case .wireframeWithHiddenEdges: return "Wireframe with Hidden Edges"
        case .wireframeWithVisibleEdges: return "Wireframe with Visible Edges Only"
        }
    }

    /// Faces are shaded (otherwise the edges are what show).
    var isShaded: Bool { self == .shadedWithEdgesPointedAt || self == .shaded || self == .shadedWithHiddenEdges || self == .shadedWithVisibleEdges }
    /// Edges behind faces show too, dashed.
    var showsHiddenEdges: Bool { self == .shadedWithHiddenEdges || self == .wireframeWithHiddenEdges }
}

@MainActor
final class Renderer {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let facePipeline: MTLRenderPipelineState
    /// `facePipeline` for solid bodies that nothing cuts: the GPU lights only what is seen of them (see wholeFaceFragment).
    private let wholeFacePipeline: MTLRenderPipelineState
    /// Glass: the faces blended over what is behind them, after the floor.
    private let glassPipeline: MTLRenderPipelineState
    /// The supports in Print: lit like a body, without an ID, so a click goes to what is behind them. The second one can be cut open.
    private let supportPipeline: MTLRenderPipelineState
    private let cutSupportPipeline: MTLRenderPipelineState
    private let printFacePipeline: MTLRenderPipelineState
    /// The beads of a real slice (see BeadMesh): solid over the body's smooth face, which they give way to where they lie too near
    /// together to draw (see beadCoverage in the shader); solid without that face under them; and, for a translucent filament,
    /// blended like glass.
    private let beadPipeline: MTLRenderPipelineState
    private let beadPlainPipeline: MTLRenderPipelineState
    private let beadGlassPipeline: MTLRenderPipelineState
    /// The solid beads' depth alone, drawn before they are lit (see `drawBeadDepth`).
    private let beadDepthPipeline: MTLRenderPipelineState
    /// The faces again with the section analysis's cut face (and its own depth), plain and as a print preview.
    private let sectionFacePipeline: MTLRenderPipelineState
    private let sectionPrintPipeline: MTLRenderPipelineState
    /// Faces in the ID buffer and depth only (the Wireframe style: faces can be picked but don't show).
    private let faceIDPipeline: MTLRenderPipelineState
    private let segmentPipeline: MTLRenderPipelineState
    /// Lines drawn only to be seen (grid, axes, previews, the snap marker): they write colour but
    /// leave the ID buffer alone, so they never hide what's picked beneath them.
    private let decorationPipeline: MTLRenderPipelineState
    /// For shapes the fragment shader cuts out (rounded arrowheads, dashes): their edges are antialiased
    /// by alpha-to-coverage, which needs multisampling (without it they have hard edges).
    private let shapePipeline: MTLRenderPipelineState
    private let shapeDecorationPipeline: MTLRenderPipelineState
    /// For lines that fade out (the taper dial's arc): blended, so a translucent line shows what is behind it.
    private let fadePipeline: MTLRenderPipelineState
    /// The same for an arrow's shaft, which can also be picked (`Shape`: its dashes are antialiased by the blending).
    private let fadeShapePipeline: MTLRenderPipelineState
    private let fadeShapeDecorationPipeline: MTLRenderPipelineState
    /// Reads a pixel of the multisampled ID buffer.
    private var pickSamplePipeline: MTLComputePipelineState?
    /// Samples per pixel (View ▸ Settings ▸ Viewport ▸ Antialiasing), fixed at launch.
    let sampleCount: Int
    /// Lines written to the ID buffer only: an unseen band around each body edge, so a click
    /// just beside an edge still picks it.
    private let pickBandPipeline: MTLRenderPipelineState
    private let hiddenPlanePipeline: MTLRenderPipelineState
    private let bedPipeline: MTLRenderPipelineState
    private let regionPipeline: MTLRenderPipelineState
    /// The same fills, but a click or hover goes through them to the body under them.
    private let regionLookThroughPipeline: MTLRenderPipelineState
    /// ⇧ or ⌘ is held: the fills can be clicked to add or take away profiles, whatever they are otherwise.
    var regionsPickableNow = false
    /// False where only faces can be used (a strength test): a click on a body's edge goes to the face beside it.
    var edgesPickable = true
    /// How far (in points) from a body edge the pointer still picks it.
    var edgeReach = Renderer.sharedEdgeReach
    /// Edges the pointer passes over, sorted: the ones the running tool can't use (a smooth seam has no corner to round).
    var skippedEdges: [UInt32] = []
    /// How wide (in points) a finished sketch's line is for clicking and hovering; 0: only as wide as it is drawn.
    var curvePickWidth = Renderer.sharedCurvePickWidth
    /// Where a click may also be meant for the profile beside the line, and where only a line will do (Rib, Pipe).
    static let sharedCurvePickWidth: Float = 6, onlyCurvePickWidth: Float = 12
    private let planePipeline: MTLRenderPipelineState
    private let imagePipeline: MTLRenderPipelineState
    /// The Render view's floor: colour only, so it never hides what is picked.
    private let floorPipeline: MTLRenderPipelineState
    /// The everyday view's studio look: its soft shadow on the ground and its background.
    private let groundShadowPipeline: MTLRenderPipelineState
    private let groundShadowBakePipeline: MTLRenderPipelineState
    private let groundShadowBlurPipeline: MTLRenderPipelineState
    private var groundShadowHalfBlurred: MTLTexture?
    /// The shadow as last made, and what it was made of: the light stands still, so turning the part needs no new one.
    private var groundShadow: (picture: MTLTexture, floor: SIMD4<Float>, of: [ShadowCaster])?
    /// How often the ground's shadow was made: for the tests.
    private(set) var groundShadowsMade = 0
    /// A piece as the shadow sees it. Holds the buffers, so that a new one never takes the place of an old one unnoticed.
    private struct ShadowCaster: Equatable {
        var vertices: MTLBuffer, indices: MTLBuffer, start: Int, count: Int, opacity: Float, material: UInt32
        static func == (a: Self, b: Self) -> Bool {
            a.vertices === b.vertices && a.indices === b.indices && a.start == b.start && a.count == b.count && a.opacity == b.opacity
                && a.material == b.material
        }
    }
    private let backdropPipeline: MTLRenderPipelineState
    /// The shadow map: the bodies' depth from the main light.
    private let shadowPipeline: MTLRenderPipelineState
    /// The same for see-through bodies: dithered by the body's opacity, so a faint body casts a faint shadow.
    private let shadowGhostPipeline: MTLRenderPipelineState
    /// The reflection in the floor: its depth first, so each pixel is blended once, then its colour.
    private let reflectDepthPipeline: MTLRenderPipelineState
    private let reflectPipeline: MTLRenderPipelineState
    /// A blurred reflection: many tilted mirror views added up in a texture (depth first, then colour, per view), then
    /// laid over the floor.
    private let blurDepthPipeline: MTLRenderPipelineState
    private let blurAccumulatePipeline: MTLRenderPipelineState
    private let blurCompositePipeline: MTLRenderPipelineState
    /// The Render view's grain: added to what is there, and taken away from it.
    private let noiseAddPipeline: MTLRenderPipelineState
    private let noiseTakePipeline: MTLRenderPipelineState
    private var reflectionTexture: MTLTexture?
    private var reflectionDepth: MTLTexture?
    /// The bodies' depth as the camera sees it (what occlusion, contact shadows and depth of field read), and the glass bodies'
    /// farthest surface (their thickness).
    private let viewDepthPipeline: MTLRenderPipelineState
    private let idPipeline: MTLRenderPipelineState
    private let farthestDepthState: MTLDepthStencilState
    private var viewDepth: MTLTexture?
    private var glassBackDepth: MTLTexture?
    /// Every body's depth, the glass too, for depth of field (the glass is blurred as far away as it is, not as the floor behind it).
    private var blurDepth: MTLTexture?
    /// Ambient occlusion, made apart: depth and normals of the bodies and the floor, the occlusion from them, and it blurred
    /// (`occlusionMap`, what the shaders read; `emptyOcclusion` where there is none).
    private let occlusionNormalPipeline: MTLRenderPipelineState
    private let occlusionFloorPipeline: MTLRenderPipelineState
    private let occlusionPipeline: MTLRenderPipelineState
    private let occlusionBlurPipeline: MTLRenderPipelineState
    private let emptyOcclusion: MTLTexture
    private var occlusionDepth: MTLTexture?
    private var occlusionNormals: MTLTexture?
    private var occlusionRaw: MTLTexture?
    private var occlusionMap: MTLTexture?
    /// The render view's finishing touches: the picture is drawn apart (`sceneMSAA` resolved into `sceneColor`), the glow made from
    /// it in small textures, and all of it laid into the view by `compositePipeline`.
    private let compositePipeline: MTLRenderPipelineState
    /// Lays the bodies' edges over a picture with depth blur, blurred alike, from the layer they are drawn on (`edgeLayer`).
    private let edgeBlurPipeline: MTLRenderPipelineState
    private var edgeLayer: MTLTexture?
    private let brightPipeline: MTLRenderPipelineState
    private let downPipeline: MTLRenderPipelineState
    private let blurPipeline: MTLRenderPipelineState
    private var sceneMSAA: MTLTexture?
    private var sceneDepth: MTLTexture?
    private var sceneColor: MTLTexture?
    private var glow: [MTLTexture] = []
    /// A picture is made from several, each a little to one side (the exported render): how far to shift this one, in clip units,
    /// and the number of the picture (it turns the soft effects' sample patterns).
    var jitter: SIMD2<Float> = .zero
    /// A transparent export is made from two pictures, one over black and one over white: this is the backdrop of the one being
    /// drawn (set only around that one draw, into a view nobody sees, so the view on screen never draws it). While it is set the floor and its reflection, the ground grid and axes, grain, glow and the darker corners are left out,
    /// so what is left of the backdrop is only what the bodies and their edges cover.
    var matte: SIMD3<Float>?
    var frameNumber: Float = 0
    /// Asks the next frame to hand over its pixels as they are (BGRA, with the size), or nil if they could not be read.
    var rawCaptureHandler: (@MainActor @Sendable (([UInt8], Int, Int)?) -> Void)?
    /// How many mirror views make up a blurred reflection.
    static let reflectionViews = 16
    private var shadowMap: MTLTexture?
    /// Bound where no shadow map is wanted, as the shaders always take one.
    private let emptyShadowMap: MTLTexture
    static let shadowMapSize = 2048
    /// How far (in depth steps) the far-side faces of glass are pushed back, so that faces lying on another body don't fight with it.
    static let glassContactBias: Float = 150
    private let depthState: MTLDepthStencilState
    /// Body edges while the section analysis cuts: not where its cut face shows (stencil 1, set by `capState`).
    private let depthCutState: MTLDepthStencilState
    private let noWriteCutState: MTLDepthStencilState
    private let hiddenCutState: MTLDepthStencilState
    /// The cut face's own draw: like `depthState`, and marks the pixels it wins with stencil 1.
    private let capState: MTLDepthStencilState
    private let onTopDepthState: MTLDepthStencilState
    /// Depth-tested but not depth-writing: translucent planes hide nothing drawn after them.
    private let noWriteDepthState: MTLDepthStencilState
    /// Only where something nearer is already drawn (the hidden part of a plane), without writing depth.
    private let hiddenDepthState: MTLDepthStencilState
    /// Over everything, without writing depth.
    private let overEverythingDepthState: MTLDepthStencilState

    private struct GPUBody {
        var faces: MTLBuffer?
        var indices: MTLBuffer?
        var indexCount = 0
        /// The face (its index in the mesh) of each triangle, for drawing faces that have a look of their own apart.
        var triangleFace: [UInt32] = []
        /// The looks and colours the groups below were made for. With none, the body is drawn in one go.
        var groupKey = GroupKey()
        /// The triangles again, those of faces with a look of their own gathered by look (the rest first).
        var groupIndices: MTLBuffer?
        /// The corners those point into, where a colour that changes on the way up cuts triangles; nil = the body's own.
        var groupVertices: MTLBuffer?
        var groups: [FaceGroup] = []
        var segments: MTLBuffer?
        var segmentCount = 0
        /// The triangles apart, with their distances to the face's edge: made when the print preview first needs them.
        var printFaces: MTLBuffer?
        var printCorners: MTLBuffer?
        var printVertexCount = 0
        /// The body as the pick buffer knows it, and how far the exploded view shifts it (the beads are shifted with it).
        var pickBody = 0
        var shift = SIMD3<Float>.zero
        /// What the buffers were made from, to tell what a new scene leaves as it is (see setScene).
        var mesh = Mesh.empty
        /// The beads of its real slice, when the renderer has been given some: which ones (`printedBeads`) and where, and their buffers.
        /// (The beads themselves are kept, not their address: another body's could come to lie there.)
        var beadSource: PrintedBeads?
        var beadShift = SIMD3<Float>.zero
        var beadVertices: MTLBuffer?
        var beadBeside: MTLBuffer?
        var beadIndices: MTLBuffer?
        var beadOuterCount = 0
        var beadInnerCount = 0
        /// The outside beads again, gathered by the colour they print in, and what that was made for.
        var beadGroupKey = GroupKey()
        var beadGroupIndices: MTLBuffer?
        var beadGroups: [FaceGroup] = []
    }
    /// What a body's triangles, or its beads, are gathered by.
    private struct GroupKey: Equatable {
        var looks: [Int: FaceLook] = [:]
        var bands: ColorBands?
        /// The body's own colour: a face painted in it is not painted at all.
        var body: SIMD4<Float>?
        var isEmpty: Bool { looks.isEmpty && bands == nil }

        /// The look of a triangle, given its face's look and the colour its height has: a painted face keeps its paint.
        func look(face: FaceLook?, band: SIMD4<Float>?) -> FaceGroup.Kind {
            guard let band else { return FaceGroup.Kind(look: face, color: nil) }
            if let color = face?.color, color != body { return FaceGroup.Kind(look: face, color: nil) }
            var own = face
            own?.color = band
            return FaceGroup.Kind(look: own, color: band)
        }
    }
    private var bodies: [GPUBody] = []
    /// Each drawn body's index among the meshes (BodyMesh.index), in the same order as `bodies`.
    private var bodyIndices: [Int] = []
    /// The stress test's colours, drawn in place of the tested body (see setStress).
    private var stressBuffer: MTLBuffer?
    private var stressCount = 0
    private var stressRunShown = -1
    private(set) var stressBodies: Set<Int> = []
    private(set) var stressBendScale: Float = 0
    private let stressPipeline: MTLRenderPipelineState
    /// How long the last upload of beads took (seconds), and how much GPU memory the beads take now (bytes): for timing tests.
    private(set) var lastBeadUploadSeconds: Double = 0
    var beadBytes: Int {
        bodies.reduce(0) { $0 + ($1.beadVertices?.length ?? 0) + ($1.beadBeside?.length ?? 0) + ($1.beadIndices?.length ?? 0) }
    }

    /// How bodies look FDM printed (see printLook in the shader): layer height and line width in mm, the top surface's lines,
    /// the seam and the number of walls.
    struct PrintLook: Equatable {
        /// The shader's top surface patterns: lines crossing on every other layer (the design view's print preview), lines all
        /// one way, concentric lines, a Hilbert curve.
        enum Top: Float { case crossing = 0, oneWay = 1, concentric = 2, hilbert = 3 }
        enum Seam { case none, aligned, back, random }
        var layer: Float = 0.2
        var lineWidth: Float = 0.4
        var top = Top.crossing
        var seam = Seam.none
        var walls = 2

        /// The Render view's printed look: the print settings picked in Bambu Studio, or without them the print preview's
        /// layer height and nozzle with Bambu Studio's own defaults (a monotonic top, an aligned seam, two walls).
        static func render(process: BambuStudioProcess?, layer: Double, nozzle: Double) -> PrintLook {
            guard let process else { return PrintLook(layer: Float(layer), lineWidth: Float(nozzle), top: .oneWay, seam: .aligned) }
            let top: Top
            switch process.topPattern {
            case .concentric: top = .concentric
            case .hilbert: top = .hilbert
            // Monotonic and rectilinear tops differ in the order the lines are laid, not in how the last layer looks. The
            // spirals and chords have no look of their own here yet.
            case .monotonic, .monotonicLine, .rectilinear, .alignedRectilinear, .archimedeanChords, .octagramSpiral: top = .oneWay
            }
            let seam: Seam
            switch process.seam {
            case .aligned, .nearest: seam = .aligned  // "nearest" picks a corner per layer, which mostly lines up too
            case .back: seam = .back
            case .random: seam = .random
            }
            return PrintLook(layer: Float(process.layerHeight), lineWidth: Float(process.lineWidth), top: top, seam: seam,
                             walls: process.wallLoops)
        }
    }

    /// How one face is drawn when it differs from its body: colour (nil = the palette's), material and roughness, settled
    /// from the face's own look and the body's (see DocumentModel.faceLooks).
    struct FaceLook: Hashable {
        var color: SIMD4<Float>?
        var material: UInt32
        var roughness: Float
    }
    /// A run of a body's triangles in `groupIndices`, or of its beads in `beadGroupIndices`, drawn with one look.
    private struct FaceGroup {
        /// The look of its face (nil = the body's own) and, where the colour changed on the way up, the colour it changed to.
        struct Kind: Hashable {
            var look: FaceLook?
            var color: SIMD4<Float>?
        }
        var start: Int
        var count: Int
        var kind: Kind
        var look: FaceLook? { kind.look }

        /// Gathers runs of indices by kind, those of the body's own look first.
        static func gather(_ byKind: [Kind: [UInt32]], order: [Kind]) -> (indices: [UInt32], groups: [FaceGroup]) {
            var all: [UInt32] = [], groups: [FaceGroup] = []
            let plain = Kind()
            for kind in [plain] + order.filter({ $0 != plain }) {
                guard let part = byKind[kind], !part.isEmpty else { continue }
                groups.append(FaceGroup(start: all.count, count: part.count, kind: kind))
                all += part
            }
            return (all, groups)
        }
    }
    /// A run of triangles with everything needed to draw it: what the passes loop over instead of whole bodies.
    private struct FacePiece {
        /// The vertices the indices point into: the body's faces, or its beads.
        var vertices: MTLBuffer
        /// What lies beside each corner of the beads (see BeadMesh.beside): set only for beads, which are drawn with their own pipelines.
        var beside: MTLBuffer?
        var buffer: MTLBuffer
        var start: Int
        var count: Int
        var tint: BodyTint
        var material: UInt32
        var roughness: Float
        /// The body's opacity (1 solid): below that the piece is drawn through the glass passes, and casts a thinner shadow.
        var opacity: Float = 1
        var seeThrough: Bool { opacity < 0.999 }
    }
    /// The shader's code for a material (0 plain, 1 metal, 2 glass, 3 wood, 4 plastic).
    static func materialCode(_ material: BodyMaterial?) -> UInt32 {
        switch material {
        case nil: 0
        case .metal: 1
        case .glass: 2
        case .wood: 3
        case .plastic: 4
        }
    }
    /// Faces with a look of their own, per body in the order of setScene's meshes: face index to look. Set apart from the meshes.
    var faceLooks: [[Int: FaceLook]] = []
    /// Each body's own colour, in the order of setScene's meshes; nil = the palette's face colour.
    /// Set apart from the meshes, so a colour change doesn't upload them again.
    var bodyColors: [SIMD4<Float>?] = []
    /// Each body's material (0 plain, 1 metal, 2 glass, 3 wood, 4 plastic), in the same order. Only the Render view shows them.
    var bodyMaterials: [UInt32] = []
    /// Each body's roughness (plastic and metal), in the same order; -1 = the material's own.
    var bodyRoughness: [Float] = []
    /// Each body's opacity in the normal view (1 solid), in the same order. Less than 1 draws it blended over what is behind it.
    var bodyOpacity: [Float] = []
    /// Which bodies are there for reference only, in the same order: the print looks draw them plain, without layer lines.
    var notPrinted: [Bool] = []
    /// Each body's beads from a real slice (PrintedModel), in the same order; nil = none yet. The Render view's printed look
    /// draws them in place of the body's faces, and the drawn print look where there are none.
    var printedBeads: [PrintedBeads?] = []
    /// The supports Bambu Studio puts under the bodies (Print); nil: none, or not shown.
    var supports: SupportMesh? {
        didSet {
            guard supports != oldValue else { return }
            guard let shell = supports?.shell else { supportBuffers = nil; return }
            var corners: [FaceVertex] = []
            corners.reserveCapacity(shell.positions.count / 3)
            for i in stride(from: 0, to: shell.positions.count - 2, by: 3) {
                corners.append(FaceVertex(px: shell.positions[i], py: shell.positions[i + 1], pz: shell.positions[i + 2],
                                          nx: shell.normals[i], ny: shell.normals[i + 1], nz: shell.normals[i + 2], id: 0))
            }
            supportBuffers = makeBuffer(corners).flatMap { v in makeBuffer(shell.indices).map { (v, $0, shell.indices.count) } }
        }
    }
    private var supportBuffers: (vertices: MTLBuffer, indices: MTLBuffer, count: Int)?
    /// The green Bambu Studio's preview has for them too.
    static let supportColor = SIMD4<Float>(0.33, 0.74, 0.42, 1)
    /// The colours each body changes to on the way up, in the same order: only while the printed look shows.
    var colorBands: [ColorBands?] = []
    /// Where depth of field is sharp, in the world; nil = the middle of the part.
    var focusPoint: SIMD3<Float>?

    // MARK: ray tracing state

    /// A picture traced to the end in one frame (an export, or a test), with its own sample patterns (`seed`).
    struct TraceExport {
        var samples: Int
        var seed: UInt32
        /// An export's own tracing, sent a little at a time between frames (see `TraceJob`); nil traces it all in the one frame.
        var job: TraceJob?
        /// The export dialog's small picture: few samples, so the denoiser cleans it.
        var preview = false
    }

    /// A picture being traced for an export, by a tracer of its own: the one on screen stays as it is meanwhile, and whatever
    /// changes in the view changes nothing here. The first frame drawn with it sets the scene; `run` traces it, a short pass at a
    /// time, so that the app and the view get their turn between them; the next frame drawn with it shows the finished picture.
    @MainActor final class TraceJob {
        let tracer: PathTracer
        nonisolated(unsafe) fileprivate(set) var frame: PathTracer.Frame?
        nonisolated(unsafe) fileprivate(set) var isDone = false
        /// How long a pass may take on the GPU, in seconds. The view on screen waits for no more than this.
        static let passSeconds = 0.04

        init(tracer: PathTracer) { self.tracer = tracer }

        /// The number of samples in the next pass, from what one cost in the last.
        static func passSamples(secondsPerSample: Double?, left: Int) -> Int {
            guard let secondsPerSample, secondsPerSample > 0 else { return 1 }
            return max(min(Int(passSeconds / secondsPerSample), 16, left), 1)
        }

        /// Traces the picture to its end. False when it was cancelled or could not be traced.
        func run(samples: Int, progress: (Double) -> Void) async -> Bool {
            guard let frame else { return false }
            var done = 0
            while done < samples {
                guard !Task.isCancelled else { return false }
                let cost = done > 0 && tracer.lastPassSamples > 0 ? tracer.lastPassSeconds / Double(tracer.lastPassSamples) : nil
                let count = Self.passSamples(secondsPerSample: cost, left: samples - done), fresh = done == 0
                let sent = await withCheckedContinuation { (next: CheckedContinuation<Bool, Never>) in
                    if tracer.trace(frame, samples: count, fresh: fresh, onDone: { next.resume(returning: true) }) == nil {
                        next.resume(returning: false)
                    }
                }
                guard sent else { return false }
                done += count
                progress(Double(done) / Double(samples))
            }
            isDone = true
            return true
        }
    }
    /// Set around a frame that must come out traced to the end rather than refined over many frames.
    var traceExport: TraceExport?
    /// Set around a frame drawn smaller than the picture it stands for: its width over that picture's (see `drawGlow`).
    var glowReach: Float = 1
    /// Samples per pixel of an exported picture at Ray Traced, and of the picture the view refines to while it stays still.
    static let exportTraceSamples = 1024
    static let viewTraceSamples = 512
    /// The samples of the small picture in the export dialog.
    static let previewTraceSamples = 32
    /// The samples of an export at the quality that averages `frames` pictures elsewhere: Standard is quick, Maximum the cleanest.
    static func exportTraceSamples(frames: Int) -> Int {
        frames <= 1 ? exportTraceSamples / 4 : frames <= 16 ? exportTraceSamples : exportTraceSamples * 2
    }
    /// The path tracer, made the first time the Ray Traced quality is drawn (nil before, or where the GPU cannot trace rays).
    private(set) var pathTracer: PathTracer?
    private var pathTracerFailed = false
    /// The most passes of an export that waited on the GPU at once, and the samples per pixel the last one was traced to.
    private(set) var mostExportPassesWaiting = 0
    private(set) var exportedSamples = 0
    /// The rooms the last export worked out itself, instead of taking the view's.
    private(set) var exportRoomsMade = 0
    /// While an export is traced the view adds nothing to its own picture, which would only slow both down.
    var holdsTracing = false

    /// A tracer for an export; nil where the GPU cannot trace rays.
    @MainActor func makeTraceJob(sharing tracer: PathTracer? = nil) -> TraceJob? {
        (tracer ?? PathTracer(device: device)).map { TraceJob(tracer: $0) }
    }

    @MainActor func noteExport(_ job: TraceJob) {
        mostExportPassesWaiting = job.tracer.mostPassesWaiting
        exportedSamples = job.tracer.sampleCount
        exportRoomsMade = job.tracer.roomsMade
    }

    /// The view's size in pixels when it is still: while it moves it may be drawn smaller.
    @MainActor func fullPixels(of view: MTKView) -> CGSize {
        guard view === shrunkView else { return view.drawableSize }
        let scale = CGFloat(view.screenScale)
        return CGSize(width: (view.bounds.width * scale).rounded(), height: (view.bounds.height * scale).rounded())
    }
    /// Whether the renderer has asked the view for another frame (to settle, or to add samples).
    private(set) var traceRedrawPending = false
    /// Everything a traced picture depends on: when it changes the picture starts over (and the raster one stands in meanwhile).
    struct TraceKey: Equatable {
        struct Piece: Equatable {
            var vertices: ObjectIdentifier
            var indices: ObjectIdentifier
            var start: Int
            var count: Int
            var look: PathTracer.Look
        }
        var viewProj: simd_float4x4
        var width: Int
        var height: Int
        var settings: RenderSettings
        var pieces: [Piece]
        var matte: SIMD3<Float>?
        var turn: Double
        var focus: SIMD3<Float>?
        var floorHeight: Float
        var print: PrintLook
        var seed: UInt32
    }
    private(set) var traceProgress = TraceProgress<TraceKey>()
    /// The clock the Ray Traced quality's wait for stillness is measured by (seconds; the tests turn their own).
    var traceClock: () -> Double = { ProcessInfo.processInfo.systemUptime }
    /// What the toolbar shows of the tracing (set by the view to its document's).
    var traceStatus: TraceStatus?
    private var traceStatusShownAt: Double = -.infinity
    /// How long from the view standing still to its first traced picture done on the GPU (seconds), for timing.
    nonisolated(unsafe) private(set) var firstTracedFrameSeconds: Double?
    /// How long the GPU took over the last frame, in seconds (for timing tests).
    nonisolated(unsafe) private(set) var lastGPUSeconds: Double = 0
    /// How many frames the GPU has finished (for timing tests).
    nonisolated(unsafe) private(set) var gpuFrames = 0
    /// How many samples per pixel the view refines a still picture to (the benchmark asks for fewer, to keep its run short).
    var viewTraceTarget = Renderer.viewTraceSamples
    /// The photographed room the Render view is lit by, baked when the room changes and kept while it stays (nil: a drawn room).
    private(set) var environmentLight: EnvironmentLight?
    private var environmentBaker: EnvironmentBaker?
    /// Bound where no photographed room is wanted, as the shaders always take one: a black cube and a blank BRDF table.
    private lazy var emptyCube: MTLTexture? = {
        let d = MTLTextureDescriptor.textureCubeDescriptor(pixelFormat: .rgba16Float, size: 1, mipmapped: false)
        d.usage = .shaderRead
        d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }()
    private lazy var emptyTable: MTLTexture? = {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: 1, height: 1, mipmapped: false)
        d.usage = .shaderRead
        d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }()
    /// The Render view's floor this frame: lit, in shadow, and the backdrop it fades into (RenderSettings works them out for a
    /// drawn room; a photographed one lights the floor itself, see `prepareEnvironment`).
    private var floorTones = (lit: SIMD3<Float>.zero, shadow: SIMD3<Float>.zero, backdrop: SIMD3<Float>.zero)
    /// The ground grid (the XY plane when not sketching): rebuilt as the view moves, to cover what's in view.
    private var worldGrid: (key: WorldGridKey, minor: MTLBuffer?, minorCount: Int, major: MTLBuffer?, majorCount: Int)?
    private var axes: [(MTLBuffer, SIMD4<Float>)] = []
    private var axesLength: Float = 0
    /// While sketching: the grid in the sketch's plane (replaces the world grid and axes).
    private(set) var sketchGrid: SketchGrid?
    private var sketchGridBuffers: (minor: MTLBuffer?, minorCount: Int, major: MTLBuffer?, majorCount: Int,
                                    axisU: MTLBuffer?, axisV: MTLBuffer?) = (nil, 0, nil, 0, nil, nil)

    private struct GPUOverlay {
        var regions: MTLBuffer?
        var regionIndices: MTLBuffer?
        var regionIndexCount = 0
        var regionsPickable = true
        var planes: MTLBuffer?
        var planeIndices: MTLBuffer?
        /// One centre per plane (6 indices each), to draw them back to front.
        var planeCenters: [SIMD3<Float>] = []
        var originPlaneCount = 0
        var planeOutline: MTLBuffer?, planeOutlineCount = 0
        var planeEdges: MTLBuffer?, planeEdgeCount = 0
        var planesSeeThrough = false
        /// Images with their textures, farthest first once drawn (see draw).
        var images: [(draw: ImageDraw, texture: MTLTexture)] = []
        var imageBorder: MTLBuffer?, imageBorderCount = 0
        var curves: MTLBuffer?, curveCount = 0
        var construction: MTLBuffer?, constructionCount = 0
        var axisSelected: MTLBuffer?, axisSelectedCount = 0
        var inactive: MTLBuffer?, inactiveCount = 0
        var inactiveFaded = false
        var preview: MTLBuffer?, previewCount = 0
        var points: MTLBuffer?, pointCount = 0
        var handle: MTLBuffer?, handleCount = 0
        var moveHandle: MTLBuffer?, moveHandleCount = 0
        var dialDot: MTLBuffer?, dialDotCount = 0
        var dialArc: MTLBuffer?, dialArcCount = 0
        var snap: MTLBuffer?, snapCount = 0
        var measure: MTLBuffer?, measureCount = 0
        var measurePoints: MTLBuffer?, measurePointCount = 0
        var section: MTLBuffer?, sectionCount = 0
        var bed: MTLBuffer?, bedCount = 0, bedTooBig = false
        var bedGrid: MTLBuffer?, bedGridCount = 0, bedGridStrong: MTLBuffer?, bedGridStrongCount = 0
        var bedPlate: MTLBuffer?, bedPlateCount = 0
        var bedTop: MTLBuffer?, bedTopCount = 0
        var handleInvalid = false
        var fullyConstrained = false
    }
    private var overlay = GPUOverlay()
    /// The textures made for reference images, kept while their picture stays the same.
    private var imageTextures: [FeatureID: (data: Data, texture: MTLTexture)] = [:]

    private var idTexture: MTLTexture?
    /// What the IDs of the last frame were drawn for, when that frame kept them (see `pickFromShownPicture`).
    private var keptIDs: (view: ObjectIdentifier, pose: CameraPose, edges: Bool, curves: Float)?

    var camera = Camera()
    var palette = ViewportPalette.make(dark: false, increaseContrast: false)
    var showGrid = true
    /// The red, green and blue X, Y and Z axes through the origin.
    var showAxes = true
    var visualStyle = VisualStyle.standard
    /// Bodies drawn as if FDM printed. Only for the shaded styles, and without edges, which would spoil it.
    var printPreview = false
    /// The print preview's layer height and nozzle width, in mm.
    var printLayer: Float = 0.2
    var printNozzle: Float = 0.4
    /// The Render view's printed look (RenderSettings.printedLook): what it draws, from Bambu Studio's print settings when it can.
    var renderPrint = PrintLook.render(process: nil, layer: 0.2, nozzle: 0.4)
    /// The Render view's floor and light; nil: not rendering. Only for the shaded styles, and not while sketching.
    var renderSettings: RenderSettings?
    /// The everyday view as in a studio: satin plastic that mirrors a soft room, darker corners, a soft shadow on the ground and a
    /// background that is lighter or darker toward the top. Off: one light beside the camera and a plain background.
    var studioLook = false
    /// What the bodies take up, for the size of the Render view's floor.
    var sceneBounds: (min: SIMD3<Float>, max: SIMD3<Float>)?
    /// Section analysis: the plane the bodies are cut by, as its unit normal and its distance from the origin along
    /// it; what lies on the side the normal points to is cut away. Nil: not cutting.
    var sectionPlane: SIMD4<Float>?
    /// Sketching with the slice on: the sketch plane, which everything between it and the camera is cut away at.
    var sketchSlice: (origin: SIMD3<Float>, normal: SIMD3<Float>)?
    var hovered: UInt32 = 0
    /// The bodies (as pick IDs number them) under the pointer or with something of theirs selected: in the standard style only
    /// these show their edge lines.
    var bodiesPointedAt: Set<Int> {
        Set(([hovered] + selected).map(PickID.init(raw:)).filter { $0.kind == .face || $0.kind == .edge }.map(\.body))
    }
    /// Other profiles that light up with the hovered one: the rest of a text whose letter is under the cursor.
    var hoverGroup: [UInt32] = []
    /// A tool is picking bodies: hovering and selecting a face lights up its whole body.
    var wholeBodies = false
    var selected: [UInt32] = []
    /// Pixel (in drawable coordinates, origin top-left) to read from the ID buffer on the next frame.
    var pickRequest: SIMD2<Int>?
    /// Asks the next frame to hand over its picture, as PNG data (nil if it could not be made): the Render view's
    /// Export render. The view must allow reading its drawable (framebufferOnly off) for that frame.
    var captureHandler: (@MainActor @Sendable (Data?) -> Void)?
    /// Called with the ID under a requested pixel, and that pixel (a result can arrive after the pointer moved on).
    var onPick: (@MainActor @Sendable (UInt32, SIMD2<Int>) -> Void)?
    /// Where the camera was in the frame that result was read from; set for the length of the call.
    private(set) var pickedPose: CameraPose?

    static let colorFormat = MTLPixelFormat.bgra8Unorm
    /// How wide (in points) a construction plane's side is for clicking and hovering.
    static let edgePickWidth: Float = 5
    /// How wide (in points) the line of a body edge is in the ID buffer: enough that it has no holes. How far off it may be
    /// clicked is `edgeReach`.
    static let bodyEdgePickWidth: Float = 1.5
    /// How far (in points) the pointer may be from a body edge and still pick it: enough to hit it without aiming, and farther
    /// for a tool that is after edges (Fillet, Chamfer). A narrow face keeps its middle (see pickNear).
    static let sharedEdgeReach: Float = 6, wantedEdgeReach: Float = 10
    /// A selected body edge, in the body's highlight colour (blue unless the body has a colour of its own).
    static let selectedEdgeWidth: Float = 4
    /// Depth, and a stencil that marks where the section analysis's cut face shows, so the edges behind it stay hidden.
    static let depthFormat = MTLPixelFormat.depth32Float_stencil8

    /// The antialiasing setting as it was at launch (changing it takes effect on the next launch), cut down to
    /// what the GPU supports.
    private static let launchSetting = Preferences.antialiasingSamples
    static func sampleCount(for device: MTLDevice) -> Int {
        [8, 4, 2].first { $0 <= launchSetting && device.supportsTextureSampleCount($0) } ?? 1
    }

    init?() {
        let emptyDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: 1, height: 1, mipmapped: false)
        emptyDescriptor.usage = .shaderRead
        emptyDescriptor.storageMode = .private
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let empty = device.makeTexture(descriptor: emptyDescriptor) else { return nil }
        self.emptyShadowMap = empty
        let emptyOcclusionDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: 1, height: 1, mipmapped: false)
        emptyOcclusionDescriptor.usage = .shaderRead
        #if os(macOS)
        emptyOcclusionDescriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        #else
        emptyOcclusionDescriptor.storageMode = .shared  // every iPad has unified memory
        #endif
        guard let emptyOcclusion = device.makeTexture(descriptor: emptyOcclusionDescriptor) else { return nil }
        var open: UInt8 = 255
        emptyOcclusion.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &open, bytesPerRow: 1)
        self.emptyOcclusion = emptyOcclusion
        let samples = Self.sampleCount(for: device)
        self.sampleCount = samples
        self.device = device
        self.queue = queue
        do {
            let library = try device.makeLibrary(source: Shaders.source, options: nil)
            func pipeline(_ vertex: String, _ fragment: String, blend: Bool = false, premultiplied: Bool = false,
                          writesID: Bool = true, writesColor: Bool = true,
                          alphaToCoverage: Bool = false) throws -> MTLRenderPipelineState {
                let d = MTLRenderPipelineDescriptor()
                d.rasterSampleCount = samples
                d.isAlphaToCoverageEnabled = alphaToCoverage && samples > 1
                d.vertexFunction = library.makeFunction(name: vertex)
                d.fragmentFunction = library.makeFunction(name: fragment)
                d.colorAttachments[0].pixelFormat = Renderer.colorFormat
                if blend {  // colour only; the integer ID attachment can't blend
                    d.colorAttachments[0].isBlendingEnabled = true
                    d.colorAttachments[0].sourceRGBBlendFactor = premultiplied ? .one : .sourceAlpha
                    d.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
                    d.colorAttachments[0].sourceAlphaBlendFactor = .one
                    d.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
                }
                if !writesColor { d.colorAttachments[0].writeMask = [] }
                d.colorAttachments[1].pixelFormat = .rgba8Uint
                if !writesID { d.colorAttachments[1].writeMask = [] }
                d.depthAttachmentPixelFormat = Renderer.depthFormat
                d.stencilAttachmentPixelFormat = Renderer.depthFormat
                return try device.makeRenderPipelineState(descriptor: d)
            }
            facePipeline = try pipeline("faceVertex", "faceFragment")
            wholeFacePipeline = try pipeline("faceVertex", "wholeFaceFragment")
            glassPipeline = try pipeline("faceVertex", "faceFragment", blend: true, writesID: false)
            supportPipeline = try pipeline("faceVertex", "wholeFaceFragment", writesID: false)
            cutSupportPipeline = try pipeline("faceVertex", "faceFragment", writesID: false)
            printFacePipeline = try pipeline("printFaceVertex", "printFaceFragment")
            beadPipeline = try pipeline("beadVertex", "beadFragment")
            beadPlainPipeline = try pipeline("beadVertex", "beadPlainFragment")
            beadGlassPipeline = try pipeline("beadVertex", "beadPlainFragment", blend: true, writesID: false)
            beadDepthPipeline = try pipeline("beadVertex", "", writesID: false, writesColor: false)  // no fragment function: depth only
            sectionFacePipeline = try pipeline("faceVertex", "sectionFaceFragment")
            sectionPrintPipeline = try pipeline("printFaceVertex", "sectionPrintFragment")
            faceIDPipeline = try pipeline("faceVertex", "faceFragment", writesColor: false)
            edgeBlurPipeline = try pipeline("noiseVertex", "edgeBlurFragment", blend: true, premultiplied: true, writesID: false)
            segmentPipeline = try pipeline("segmentVertex", "segmentFragment")
            decorationPipeline = try pipeline("segmentVertex", "segmentFragment", writesID: false)
            shapePipeline = try pipeline("segmentVertex", "segmentFragment", alphaToCoverage: true)
            shapeDecorationPipeline = try pipeline("segmentVertex", "segmentFragment", writesID: false, alphaToCoverage: true)
            fadePipeline = try pipeline("segmentVertex", "segmentFragment", blend: true, writesID: false)
            fadeShapePipeline = try pipeline("segmentVertex", "segmentFragment", blend: true)
            fadeShapeDecorationPipeline = try pipeline("segmentVertex", "segmentFragment", blend: true, writesID: false)
            if let kernel = library.makeFunction(name: samples > 1 ? "pickSample" : "pickSingle") {
                pickSamplePipeline = try device.makeComputePipelineState(function: kernel)
            }
            pickBandPipeline = try pipeline("segmentVertex", "segmentFragment", writesColor: false)
            regionPipeline = try pipeline("regionVertex", "regionFragment", blend: true)
            regionLookThroughPipeline = try pipeline("regionVertex", "regionFragment", blend: true, writesID: false)
            planePipeline = try pipeline("regionVertex", "planeFragment", blend: true)
            hiddenPlanePipeline = try pipeline("regionVertex", "planeFragment", blend: true, writesID: false)
            bedPipeline = try pipeline("regionVertex", "bedFragment", blend: true, writesID: false)
            stressPipeline = try pipeline("stressVertex", "stressFragment")
            imagePipeline = try pipeline("imageVertex", "imageFragment", blend: true, premultiplied: true, writesID: false)
            floorPipeline = try pipeline("floorVertex", "floorFragment", writesID: false)
            groundShadowPipeline = try pipeline("floorVertex", "groundShadowFragment", blend: true, writesID: false)
            backdropPipeline = try pipeline("noiseVertex", "backdropFragment", writesID: false)
            reflectDepthPipeline = try pipeline("faceVertex", "faceFragment", writesID: false, writesColor: false)
            reflectPipeline = try pipeline("faceVertex", "faceFragment", blend: true, writesID: false)
            func offscreen(accumulate: Bool) throws -> MTLRenderPipelineState {
                let d = MTLRenderPipelineDescriptor()
                d.vertexFunction = library.makeFunction(name: "faceVertex")
                d.fragmentFunction = library.makeFunction(name: "reflectionFragment")
                d.colorAttachments[0].pixelFormat = .rgba16Float
                if accumulate {
                    d.colorAttachments[0].isBlendingEnabled = true
                    d.colorAttachments[0].sourceRGBBlendFactor = .one
                    d.colorAttachments[0].destinationRGBBlendFactor = .one
                    d.colorAttachments[0].sourceAlphaBlendFactor = .one
                    d.colorAttachments[0].destinationAlphaBlendFactor = .one
                } else {
                    d.colorAttachments[0].writeMask = []
                }
                d.depthAttachmentPixelFormat = .depth32Float
                return try device.makeRenderPipelineState(descriptor: d)
            }
            blurDepthPipeline = try offscreen(accumulate: false)
            blurAccumulatePipeline = try offscreen(accumulate: true)
            blurCompositePipeline = try pipeline("floorVertex", "reflectionCompositeFragment", blend: true, writesID: false)
            func grain(_ operation: MTLBlendOperation) throws -> MTLRenderPipelineState {
                let d = MTLRenderPipelineDescriptor()
                d.rasterSampleCount = samples
                d.vertexFunction = library.makeFunction(name: "noiseVertex")
                d.fragmentFunction = library.makeFunction(name: "noiseFragment")
                d.colorAttachments[0].pixelFormat = Renderer.colorFormat
                d.colorAttachments[0].isBlendingEnabled = true
                d.colorAttachments[0].rgbBlendOperation = operation
                d.colorAttachments[0].sourceRGBBlendFactor = .one
                d.colorAttachments[0].destinationRGBBlendFactor = .one
                d.colorAttachments[1].pixelFormat = .rgba8Uint
                d.colorAttachments[1].writeMask = []
                d.depthAttachmentPixelFormat = Renderer.depthFormat
                d.stencilAttachmentPixelFormat = Renderer.depthFormat
                return try device.makeRenderPipelineState(descriptor: d)
            }
            noiseAddPipeline = try grain(.add)
            noiseTakePipeline = try grain(.reverseSubtract)
            let shadow = MTLRenderPipelineDescriptor()
            shadow.vertexFunction = library.makeFunction(name: "shadowVertex")
            shadow.depthAttachmentPixelFormat = .depth32Float
            shadowPipeline = try device.makeRenderPipelineState(descriptor: shadow)
            let shadowGhost = MTLRenderPipelineDescriptor()
            shadowGhost.vertexFunction = library.makeFunction(name: "shadowVertex")
            shadowGhost.fragmentFunction = library.makeFunction(name: "shadowGhostFragment")
            shadowGhost.depthAttachmentPixelFormat = .depth32Float
            shadowGhostPipeline = try device.makeRenderPipelineState(descriptor: shadowGhost)
            let seen = MTLRenderPipelineDescriptor()
            seen.vertexFunction = library.makeFunction(name: "viewDepthVertex")
            seen.depthAttachmentPixelFormat = .depth32Float
            viewDepthPipeline = try device.makeRenderPipelineState(descriptor: seen)
            idPipeline = try pipeline("faceVertex", "idFragment", writesColor: false)
            func occlusionPass(_ vertex: String, _ fragment: String, _ format: MTLPixelFormat, depth: Bool) throws -> MTLRenderPipelineState {
                let d = MTLRenderPipelineDescriptor()
                d.vertexFunction = library.makeFunction(name: vertex)
                d.fragmentFunction = library.makeFunction(name: fragment)
                d.colorAttachments[0].pixelFormat = format
                if depth { d.depthAttachmentPixelFormat = .depth32Float }
                return try device.makeRenderPipelineState(descriptor: d)
            }
            occlusionNormalPipeline = try occlusionPass("faceVertex", "aoNormalFragment", .rgba8Unorm, depth: true)
            occlusionFloorPipeline = try occlusionPass("floorVertex", "aoFloorFragment", .rgba8Unorm, depth: true)
            occlusionPipeline = try occlusionPass("noiseVertex", "aoFragment", .rg8Unorm, depth: false)
            groundShadowBakePipeline = try occlusionPass("noiseVertex", "groundShadowBake", .r8Unorm, depth: false)
            groundShadowBlurPipeline = try occlusionPass("noiseVertex", "groundShadowBlur", .r8Unorm, depth: false)
            occlusionBlurPipeline = try occlusionPass("noiseVertex", "aoBlurFragment", .rg8Unorm, depth: false)
            // The finished picture goes into the view like the grain does: over everything, no ID.
            let composite = MTLRenderPipelineDescriptor()
            composite.rasterSampleCount = samples
            composite.vertexFunction = library.makeFunction(name: "noiseVertex")
            composite.fragmentFunction = library.makeFunction(name: "compositeFragment")
            composite.colorAttachments[0].pixelFormat = Renderer.colorFormat
            composite.colorAttachments[1].pixelFormat = .rgba8Uint
            composite.colorAttachments[1].writeMask = []
            composite.depthAttachmentPixelFormat = Renderer.depthFormat
            composite.stencilAttachmentPixelFormat = Renderer.depthFormat
            compositePipeline = try device.makeRenderPipelineState(descriptor: composite)
            func smallPass(_ fragment: String) throws -> MTLRenderPipelineState {
                let d = MTLRenderPipelineDescriptor()
                d.vertexFunction = library.makeFunction(name: "noiseVertex")
                d.fragmentFunction = library.makeFunction(name: fragment)
                d.colorAttachments[0].pixelFormat = .rgba16Float
                return try device.makeRenderPipelineState(descriptor: d)
            }
            brightPipeline = try smallPass("brightFragment")
            downPipeline = try smallPass("downFragment")
            blurPipeline = try smallPass("blurFragment")
        } catch {
            print("Dimensions: Metal setup failed: \(error)")
            return nil
        }
        let ds = MTLDepthStencilDescriptor()
        ds.depthCompareFunction = .lessEqual
        ds.isDepthWriteEnabled = true
        let top = MTLDepthStencilDescriptor()
        top.depthCompareFunction = .always
        top.isDepthWriteEnabled = true
        let noWrite = MTLDepthStencilDescriptor()
        noWrite.depthCompareFunction = .lessEqual
        noWrite.isDepthWriteEnabled = false
        let behind = MTLDepthStencilDescriptor()
        behind.depthCompareFunction = .greater
        behind.isDepthWriteEnabled = false
        let over = MTLDepthStencilDescriptor()
        over.depthCompareFunction = .always
        over.isDepthWriteEnabled = false
        let farthest = MTLDepthStencilDescriptor()
        farthest.depthCompareFunction = .greater
        farthest.isDepthWriteEnabled = true
        // Section analysis: mark where the cut face shows, and keep edges off those pixels.
        func stencil(_ d: MTLDepthStencilDescriptor, compare: MTLCompareFunction, replace: Bool) -> MTLDepthStencilDescriptor {
            let copy = MTLDepthStencilDescriptor()
            copy.depthCompareFunction = d.depthCompareFunction
            copy.isDepthWriteEnabled = d.isDepthWriteEnabled
            let s = MTLStencilDescriptor()
            s.stencilCompareFunction = compare
            s.depthStencilPassOperation = replace ? .replace : .keep
            s.readMask = 1
            s.writeMask = replace ? 1 : 0
            copy.frontFaceStencil = s
            copy.backFaceStencil = s
            return copy
        }
        guard let depthState = device.makeDepthStencilState(descriptor: ds),
              let depthCut = device.makeDepthStencilState(descriptor: stencil(ds, compare: .notEqual, replace: false)),
              let noWriteCut = device.makeDepthStencilState(descriptor: stencil(noWrite, compare: .notEqual, replace: false)),
              let hiddenCut = device.makeDepthStencilState(descriptor: stencil(behind, compare: .notEqual, replace: false)),
              let cap = device.makeDepthStencilState(descriptor: stencil(ds, compare: .always, replace: true)),
              let onTop = device.makeDepthStencilState(descriptor: top),
              let noWriteState = device.makeDepthStencilState(descriptor: noWrite),
              let behindState = device.makeDepthStencilState(descriptor: behind),
              let overState = device.makeDepthStencilState(descriptor: over),
              let farthestState = device.makeDepthStencilState(descriptor: farthest) else { return nil }
        self.farthestDepthState = farthestState
        self.depthState = depthState
        self.depthCutState = depthCut
        self.noWriteCutState = noWriteCut
        self.hiddenCutState = hiddenCut
        self.capState = cap
        self.onTopDepthState = onTop
        self.noWriteDepthState = noWriteState
        self.hiddenDepthState = behindState
        self.overEverythingDepthState = overState
        buildAxes(length: 200)
    }

    // MARK: scene

    /// Returns once everything drawn so far has finished on the GPU, so a frame can be read back (the AI interface's snapshots).
    func waitForGPU() {
        guard let cmd = queue.makeCommandBuffer() else { return }
        cmd.commit()
        cmd.waitUntilCompleted()
    }

    /// What the last setScene had to do: bodies kept as they were, only moved or bent, and built from nothing.
    private(set) var sceneWork = (kept: 0, moved: 0, built: 0)

    /// `offsets` shifts each body (same order) as the exploded view asks; empty: every body in place.
    /// The Exploded View and Motion ask for this on every frame, so what a body has on the GPU is kept as far as it still holds.
    func setScene(_ meshes: [BodyMesh], offsets: [SIMD3<Float>] = []) {
        sceneWork = (0, 0, 0)
        let before = Dictionary(bodies.map { ($0.pickBody, $0) }, uniquingKeysWith: { a, _ in a })
        bodies = meshes.enumerated().map { i, m in
            let shift = offsets[safe: i] ?? .zero
            // The same triangles and edges, whatever the places of their corners.
            guard let was = before[m.index], was.mesh.indices == m.mesh.indices, was.mesh.triangleFace == m.mesh.triangleFace,
                  was.mesh.segmentEdge == m.mesh.segmentEdge, was.mesh.positions.count == m.mesh.positions.count else {
                sceneWork.built += 1
                return upload(m, shift: shift)
            }
            if was.shift == shift, was.mesh.positions == m.mesh.positions, was.mesh.normals == m.mesh.normals, was.mesh.segments == m.mesh.segments {
                sceneWork.kept += 1
                return was
            }
            sceneWork.moved += 1
            return moved(was, to: m.mesh, shift: shift)
        }
        bodyIndices = meshes.map(\.index)
    }

    /// The stress test's colours in place of the tested body, or (nil) the body as it is. A run's vertices go to the GPU once.
    func setStress(_ s: StressOverlay?) {
        guard let s, !s.vertices.isEmpty else {
            stressBuffer = nil; stressCount = 0; stressRunShown = -1; stressBodies = []; stressBendScale = 0
            return
        }
        if s.run != stressRunShown || stressBuffer == nil {
            stressBuffer = makeBuffer(s.vertices)
            stressCount = s.vertices.count
            stressRunShown = s.run
        }
        stressBodies = s.bodyIndices
        stressBendScale = s.bendScale
    }

    /// The body at `i` in `bodies` is a stress-tested one, drawn by its colours instead.
    private func isStressed(_ i: Int) -> Bool { bodyIndices[safe: i].map(stressBodies.contains) ?? false }

    /// The build volume's top: a mid grey, so the top shows against the light background as well as the dark one.
    static let bedTopFill = SIMD4<Float>(0.5, 0.5, 0.5, 0.18)

    func setOverlay(_ o: SketchOverlay) {
        var g = GPUOverlay()
        g.regions = makeBuffer(o.regionVertices)
        g.regionsPickable = o.regionsPickable
        g.regionIndices = makeBuffer(o.regionIndices)
        g.regionIndexCount = o.regionIndices.count
        g.planes = makeBuffer(o.planeVertices)
        g.planeIndices = makeBuffer(o.planeIndices)
        g.planeCenters = (0..<(o.planeIndices.count / 6)).map { i in
            var c = SIMD3<Float>.zero
            for v in o.planeVertices[(i * 4)..<min(i * 4 + 4, o.planeVertices.count)] { c += SIMD3(v.px, v.py, v.pz) }
            return c / 4
        }
        g.originPlaneCount = o.originPlaneCount
        g.planeOutline = makeBuffer(o.planeOutline); g.planeOutlineCount = o.planeOutline.count
        g.planeEdges = makeBuffer(o.planeEdges); g.planeEdgeCount = o.planeEdges.count
        g.planesSeeThrough = o.planesSeeThrough
        g.images = o.images.compactMap { d in texture(for: d).map { (d, $0) } }
        imageTextures = imageTextures.filter { key, _ in o.images.contains { $0.id == key } }
        g.imageBorder = makeBuffer(o.imageBorder); g.imageBorderCount = o.imageBorder.count
        g.curves = makeBuffer(o.curves); g.curveCount = o.curves.count
        g.construction = makeBuffer(o.construction); g.constructionCount = o.construction.count
        g.axisSelected = makeBuffer(o.axisSelected); g.axisSelectedCount = o.axisSelected.count
        g.inactive = makeBuffer(o.inactive); g.inactiveCount = o.inactive.count; g.inactiveFaded = o.inactiveFaded
        g.preview = makeBuffer(o.preview); g.previewCount = o.preview.count
        g.points = makeBuffer(o.points); g.pointCount = o.points.count
        g.handle = makeBuffer(o.handle); g.handleCount = o.handle.count
        g.moveHandle = makeBuffer(o.moveHandle); g.moveHandleCount = o.moveHandle.count
        g.dialDot = makeBuffer(o.dialDot); g.dialDotCount = o.dialDot.count
        g.dialArc = makeBuffer(o.dialArc); g.dialArcCount = o.dialArc.count
        g.snap = makeBuffer(o.snap); g.snapCount = o.snap.count
        g.section = makeBuffer(o.section); g.sectionCount = o.section.count
        g.bed = makeBuffer(o.bed); g.bedCount = o.bed.count; g.bedTooBig = o.bedTooBig
        g.bedGrid = makeBuffer(o.bedGrid); g.bedGridCount = o.bedGrid.count
        g.bedGridStrong = makeBuffer(o.bedGridStrong); g.bedGridStrongCount = o.bedGridStrong.count
        g.bedPlate = makeBuffer(o.bedPlate); g.bedPlateCount = o.bedPlate.count
        g.bedTop = makeBuffer(o.bedTop); g.bedTopCount = o.bedTop.count
        g.measure = makeBuffer(o.measure); g.measureCount = o.measure.count
        g.measurePoints = makeBuffer(o.measurePoints); g.measurePointCount = o.measurePoints.count
        g.handleInvalid = o.handleInvalid
        g.fullyConstrained = o.fullyConstrained
        overlay = g
    }

    /// The texture for a reference image, made when it is new or its picture changed.
    private func texture(for d: ImageDraw) -> MTLTexture? {
        if let kept = imageTextures[d.id], kept.data == d.data { return kept.texture }
        guard let image = ReferenceImage.decode(d.data), let pixels = ReferenceImage.premultipliedPixels(image) else { return nil }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: pixels.width, height: pixels.height,
                                                            mipmapped: true)
        desc.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: desc) else { return nil }
        pixels.bytes.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, pixels.width, pixels.height), mipmapLevel: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: pixels.width * 4)
        }
        // Mip levels, so a big picture seen small doesn't shimmer.
        if let cmd = queue.makeCommandBuffer(), let blit = cmd.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
            cmd.commit()
        }
        imageTextures[d.id] = (d.data, texture)
        return texture
    }

    private func upload(_ m: BodyMesh, shift: SIMD3<Float> = .zero) -> GPUBody {
        let mesh = m.mesh
        var vertexFace = [UInt32](repeating: 0, count: mesh.positions.count / 3)
        for t in 0..<mesh.triangleFace.count {
            for k in 0..<3 { vertexFace[Int(mesh.indices[t * 3 + k])] = mesh.triangleFace[t] }
        }
        var verts: [FaceVertex] = []
        verts.reserveCapacity(vertexFace.count)
        for v in 0..<vertexFace.count {
            let p = v * 3
            verts.append(FaceVertex(px: mesh.positions[p] + shift.x, py: mesh.positions[p + 1] + shift.y, pz: mesh.positions[p + 2] + shift.z,
                                    nx: mesh.normals[p], ny: mesh.normals[p + 1], nz: mesh.normals[p + 2],
                                    id: PickID(body: m.index, face: Int(vertexFace[v])).raw))
        }
        var segs: [SegmentInstance] = []
        segs.reserveCapacity(mesh.segmentEdge.count)
        for s in 0..<mesh.segmentEdge.count {
            let q = s * 6
            segs.append(SegmentInstance(ax: mesh.segments[q] + shift.x, ay: mesh.segments[q + 1] + shift.y, az: mesh.segments[q + 2] + shift.z,
                                        bx: mesh.segments[q + 3] + shift.x, by: mesh.segments[q + 4] + shift.y, bz: mesh.segments[q + 5] + shift.z,
                                        id: PickID(body: m.index, edge: Int(mesh.segmentEdge[s])).raw))
        }
        var g = GPUBody()
        g.faces = makeBuffer(verts)
        g.indices = makeBuffer(mesh.indices)
        g.indexCount = mesh.indices.count
        g.triangleFace = mesh.triangleFace.map { UInt32($0) }
        g.segments = makeBuffer(segs)
        g.segmentCount = segs.count
        g.pickBody = m.index
        g.shift = shift
        g.mesh = mesh
        return g
    }

    /// A body whose corners are elsewhere now, but still make the same triangles and edges. The places go into new buffers, never
    /// into the ones there are: the GPU may be drawing those, and the ray tracer tells by the buffer that something moved.
    private func moved(_ was: GPUBody, to mesh: Mesh, shift: SIMD3<Float>) -> GPUBody {
        var g = was
        g.mesh = mesh
        g.shift = shift
        if g.groupVertices != nil { (g.groupKey, g.groupIndices, g.groupVertices, g.groups) = (GroupKey(), nil, nil, []) }  // cut again
        g.printFaces = nil  // made again when the print preview draws it
        g.printCorners = nil
        g.printVertexCount = 0
        if let old = was.faces {
            g.faces = device.makeBuffer(length: old.length, options: .storageModeShared)
            if let new = g.faces {
                let n = old.length / MemoryLayout<FaceVertex>.stride
                let from = old.contents().bindMemory(to: FaceVertex.self, capacity: n), to = new.contents().bindMemory(to: FaceVertex.self, capacity: n)
                mesh.positions.withUnsafeBufferPointer { p in
                    mesh.normals.withUnsafeBufferPointer { q in
                        for v in 0..<n {
                            let k = v * 3
                            to[v] = FaceVertex(px: p[k] + shift.x, py: p[k + 1] + shift.y, pz: p[k + 2] + shift.z,
                                               nx: q[k], ny: q[k + 1], nz: q[k + 2], id: from[v].id)
                        }
                    }
                }
            }
        }
        if let old = was.segments {
            g.segments = device.makeBuffer(length: old.length, options: .storageModeShared)
            if let new = g.segments {
                let n = was.segmentCount
                let from = old.contents().bindMemory(to: SegmentInstance.self, capacity: n), to = new.contents().bindMemory(to: SegmentInstance.self, capacity: n)
                mesh.segments.withUnsafeBufferPointer { s in
                    for i in 0..<n {
                        let k = i * 6
                        to[i] = SegmentInstance(ax: s[k] + shift.x, ay: s[k + 1] + shift.y, az: s[k + 2] + shift.z,
                                                bx: s[k + 3] + shift.x, by: s[k + 4] + shift.y, bz: s[k + 5] + shift.z, id: from[i].id)
                    }
                }
            }
        }
        return g
    }

    /// Uploads the beads each body has been given (`printedBeads`) when they are not the ones already uploaded. A bead picks
    /// as its whole body: it is no face of the model.
    private func refreshBeads() {
        let start = Date()
        var uploaded = false
        for i in bodies.indices {
            let beads = printedBeads[safe: i] ?? nil
            guard beads !== bodies[i].beadSource || beads != nil && bodies[i].beadShift != bodies[i].shift else { continue }
            let same = beads === bodies[i].beadSource  // only moved: which triangles they are is as it was
            let (beside, indices) = same ? (bodies[i].beadBeside, bodies[i].beadIndices) : (nil, nil)
            bodies[i].beadSource = beads
            bodies[i].beadShift = bodies[i].shift
            bodies[i].beadVertices = nil
            bodies[i].beadBeside = nil
            bodies[i].beadIndices = nil
            bodies[i].beadOuterCount = 0
            bodies[i].beadInnerCount = 0
            if !same { (bodies[i].beadGroupKey, bodies[i].beadGroupIndices, bodies[i].beadGroups) = (GroupKey(), nil, []) }
            guard let mesh = beads?.mesh, !mesh.vertices.isEmpty, !mesh.indices.isEmpty,
                  let vertices = makeBuffer(mesh.vertices) else { continue }
            let id = PickID(wholeBody: bodies[i].pickBody).raw
            let shift = bodies[i].shift
            let v = vertices.contents().bindMemory(to: FaceVertex.self, capacity: mesh.vertices.count)
            for k in 0..<mesh.vertices.count {
                v[k].id = id
                if shift != .zero { v[k].px += shift.x; v[k].py += shift.y; v[k].pz += shift.z }
            }
            bodies[i].beadVertices = vertices
            bodies[i].beadBeside = beside ?? makeBuffer(mesh.beside)
            bodies[i].beadIndices = indices ?? makeBuffer(mesh.indices)
            bodies[i].beadOuterCount = mesh.outerIndexCount
            bodies[i].beadInnerCount = mesh.indices.count - mesh.outerIndexCount
            uploaded = true
        }
        if uploaded { lastBeadUploadSeconds = Date().timeIntervalSince(start) }
    }

    /// Gathers the triangles of faces that have a look of their own, by look, in a second index buffer, when those looks
    /// changed since last time.
    private func refreshFaceGroups() {
        for i in bodies.indices {
            let key = groupKey(of: i)
            guard key != bodies[i].groupKey else { continue }
            bodies[i].groupKey = key
            bodies[i].groupIndices = nil
            bodies[i].groupVertices = nil
            bodies[i].groups = []
            bodies[i].printFaces = nil  // they lie in the order of the groups
            bodies[i].printCorners = nil
            bodies[i].printVertexCount = 0
            guard !key.isEmpty, let indexBuffer = bodies[i].indices, bodies[i].indexCount > 0,
                  bodies[i].triangleFace.count * 3 == bodies[i].indexCount else { continue }
            let own = UnsafeBufferPointer(start: indexBuffer.contents().bindMemory(to: UInt32.self, capacity: bodies[i].indexCount),
                                          count: bodies[i].indexCount)
            var cut: ColorBands.Cut?
            if let bands = key.bands, let faces = bodies[i].faces {
                let n = faces.length / MemoryLayout<FaceVertex>.stride
                cut = bands.cut(UnsafeBufferPointer(start: faces.contents().bindMemory(to: FaceVertex.self, capacity: n), count: n), own,
                                shift: bodies[i].shift)
            }
            var byKind: [FaceGroup.Kind: [UInt32]] = [:]
            var order: [FaceGroup.Kind] = []
            for t in 0..<(cut?.source.count ?? bodies[i].triangleFace.count) {
                let kind = key.look(face: key.looks[Int(bodies[i].triangleFace[cut?.source[t] ?? t])], band: cut?.colors[t])
                if byKind[kind] == nil { order.append(kind) }
                for k in 0..<3 { byKind[kind, default: []].append(cut?.indices[3 * t + k] ?? own[3 * t + k]) }
            }
            let gathered = FaceGroup.gather(byKind, order: order)
            bodies[i].groupIndices = makeBuffer(gathered.indices)
            bodies[i].groupVertices = cut.flatMap { makeBuffer($0.vertices) }
            bodies[i].groups = gathered.groups
        }
    }

    private func groupKey(of i: Int) -> GroupKey {
        var key = GroupKey(looks: faceLooks[safe: i] ?? [:], bands: colorBands[safe: i] ?? nil)
        if key.bands != nil { key.body = bodyColors[safe: i] ?? nil }
        return key
    }

    /// Gathers a body's outside beads by the colour they print in: that of the painted face they lie on, or the one their height has.
    private func refreshBeadGroups() {
        for i in bodies.indices where bodies[i].beadOuterCount > 0 {
            var key = groupKey(of: i)
            guard let beads = bodies[i].beadSource else { continue }
            if beads.faces == nil { key.looks = [:] }
            guard key != bodies[i].beadGroupKey else { continue }
            bodies[i].beadGroupKey = key
            bodies[i].beadGroupIndices = nil
            bodies[i].beadGroups = []
            guard !key.isEmpty else { continue }
            let size = BeadMesh.bandSize, mesh = beads.mesh
            var byKind: [FaceGroup.Kind: [UInt32]] = [:]
            var order: [FaceGroup.Kind] = []
            for b in 0..<mesh.outerBands {
                let face = beads.faces.flatMap { $0[safe: b] }.flatMap { $0 == .max ? nil : key.looks[Int($0)] }
                let band = key.bands.flatMap { $0.color(at: $0.height(of: mesh.middle(ofBand: b))) }
                let kind = key.look(face: face, band: band)
                if byKind[kind] == nil { order.append(kind) }
                byKind[kind, default: []].append(contentsOf: mesh.indices[(b * size)..<((b + 1) * size)])
            }
            let gathered = FaceGroup.gather(byKind, order: order)
            bodies[i].beadGroupIndices = makeBuffer(gathered.indices)
            bodies[i].beadGroups = gathered.groups
        }
    }

    /// The colours of a run of a body's triangles or beads.
    private func tint(of g: FaceGroup, body: BodyTint) -> BodyTint {
        if let look = g.look { return Self.tint(look.color, palette: palette) }
        return g.kind.color.map { Self.tint($0, palette: palette) } ?? body
    }

    /// What to draw of a body: the whole of it, or a run of triangles for each look it has. A look's material shows only
    /// when `materialsShown` (the Render view).
    private func pieces(of i: Int, tint: BodyTint, material: UInt32, roughness: Float, opacity: Float, materialsShown: Bool) -> [FacePiece] {
        let b = bodies[i]
        guard let indices = b.indices, let faces = b.faces else { return [] }
        guard let grouped = b.groupIndices, !b.groups.isEmpty else {
            return [FacePiece(vertices: faces, buffer: indices, start: 0, count: b.indexCount, tint: tint, material: material,
                              roughness: roughness, opacity: opacity)]
        }
        return b.groups.map { g in
            FacePiece(vertices: b.groupVertices ?? faces, buffer: grouped, start: g.start, count: g.count, tint: self.tint(of: g, body: tint),
                      material: g.look.map { materialsShown ? $0.material : 0 } ?? material, roughness: g.look?.roughness ?? roughness,
                      opacity: opacity)
        }
    }

    /// A body's beads in place of its faces: the walls and surfaces in the colours they print in and the body's material, and, for a
    /// translucent filament (glass), the infill inside them, solid, to show through the walls as it does on a real print. Of a
    /// painted face only the colour counts: a print is all of one kind of plastic.
    private func beadPieces(of i: Int, tint: BodyTint, material: UInt32, roughness: Float) -> [FacePiece]? {
        let b = bodies[i]
        guard let vertices = b.beadVertices, let beside = b.beadBeside, let indices = b.beadIndices, b.beadOuterCount > 0 else { return nil }
        var out: [FacePiece]
        if let grouped = b.beadGroupIndices, !b.beadGroups.isEmpty {
            out = b.beadGroups.map { g in
                FacePiece(vertices: vertices, beside: beside, buffer: grouped, start: g.start, count: g.count, tint: self.tint(of: g, body: tint),
                          material: material, roughness: roughness)
            }
        } else {
            out = [FacePiece(vertices: vertices, beside: beside, buffer: indices, start: 0, count: b.beadOuterCount, tint: tint,
                             material: material, roughness: roughness)]
        }
        if material == 2, b.beadInnerCount > 0 {
            out.append(FacePiece(vertices: vertices, beside: beside, buffer: indices, start: b.beadOuterCount, count: b.beadInnerCount,
                                 tint: tint, material: 4, roughness: roughness))
        }
        return out
    }

    /// Makes a body's triangles for the print preview, each apart from the others, and for each vertex on the edge of
    /// its face the vertices next to it along the edge. A side that only one triangle of the face has is on the
    /// boundary. (The mesh shares vertices within a face, never between faces.)
    private func makePrintFaces(of body: Int) {
        // In the order of the face groups, so each can be drawn in its own colour.
        let grouped = bodies[body].groupIndices
        guard let faceBuffer = bodies[body].groupVertices ?? bodies[body].faces, let indexBuffer = grouped ?? bodies[body].indices else { return }
        let indexCount = grouped == nil ? bodies[body].indexCount : bodies[body].groups.reduce(0) { $0 + $1.count }
        let vertexCount = faceBuffer.length / MemoryLayout<FaceVertex>.stride
        let verts = faceBuffer.contents().bindMemory(to: FaceVertex.self, capacity: vertexCount)
        let idx = indexBuffer.contents().bindMemory(to: UInt32.self, capacity: indexCount)
        struct Side: Hashable { var a: UInt32, b: UInt32 }
        func side(_ p: UInt32, _ q: UInt32) -> Side { Side(a: min(p, q), b: max(p, q)) }
        var uses: [Side: Int] = [:]
        uses.reserveCapacity(indexCount)
        for t in 0..<(indexCount / 3) {
            let i0 = idx[t * 3], i1 = idx[t * 3 + 1], i2 = idx[t * 3 + 2]
            uses[side(i0, i1), default: 0] += 1
            uses[side(i1, i2), default: 0] += 1
            uses[side(i2, i0), default: 0] += 1
        }
        func position(_ i: UInt32) -> SIMD4<Float> { SIMD4(verts[Int(i)].px, verts[Int(i)].py, verts[Int(i)].pz, 1) }
        var corners = (0..<vertexCount).map { PrintCorner(p: position(UInt32($0)), a: .zero, b: .zero) }
        var onBoundary = [Bool](repeating: false, count: vertexCount)
        func link(_ v: UInt32, to w: UInt32) {
            onBoundary[Int(v)] = true
            if corners[Int(v)].a.w == 0 { corners[Int(v)].a = position(w) } else if corners[Int(v)].b.w == 0 { corners[Int(v)].b = position(w) }
        }
        for (side, count) in uses where count == 1 { link(side.a, to: side.b); link(side.b, to: side.a) }
        var out: [PrintVertex] = []
        out.reserveCapacity(indexCount)
        for t in 0..<(indexCount / 3) {
            let c = [idx[t * 3], idx[t * 3 + 1], idx[t * 3 + 2]]
            var mask: UInt32 = 0
            for j in 0..<3 where onBoundary[Int(c[j])] { mask |= 1 << UInt32(j) }
            for j in 0..<3 {
                let v = verts[Int(c[j])]
                out.append(PrintVertex(px: v.px, py: v.py, pz: v.pz, nx: v.nx, ny: v.ny, nz: v.nz, id: v.id,
                                       c0: c[0], c1: c[1], c2: c[2], mask: mask))
            }
        }
        bodies[body].printFaces = makeBuffer(out)
        bodies[body].printCorners = makeBuffer(corners)
        bodies[body].printVertexCount = out.count
    }

    private func makeBuffer<T>(_ array: [T]) -> MTLBuffer? {
        guard !array.isEmpty else { return nil }
        return array.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
    }

    /// Sets (or, with nil, removes) the sketch-plane grid; lines are rebuilt only when it changes.
    func setSketchGrid(_ g: SketchGrid?) {
        guard g != sketchGrid else { return }
        sketchGrid = g
        guard let g else { sketchGridBuffers = (nil, 0, nil, 0, nil, nil); return }
        func w(_ u: Double, _ v: Double) -> SIMD3<Float> { let p = g.frame.point(u, v); return SIMD3(Float(p.x), Float(p.y), Float(p.z)) }
        func seg(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SegmentInstance {
            SegmentInstance(ax: a.x, ay: a.y, az: a.z, bx: b.x, by: b.y, bz: b.z, id: 0)
        }
        var minor: [SegmentInstance] = [], major: [SegmentInstance] = []
        if g.lines {
            // Lines at multiples of the minor step; every fifth (a multiple of the major) is darker.
            let ratio = max(Int((g.major / g.minor).rounded()), 1)
            let i0 = Int((g.u.lowerBound / g.minor).rounded()), i1 = Int((g.u.upperBound / g.minor).rounded())
            let j0 = Int((g.v.lowerBound / g.minor).rounded()), j1 = Int((g.v.upperBound / g.minor).rounded())
            for i in i0...max(i0, i1) where i != 0 {
                let s = seg(w(Double(i) * g.minor, g.v.lowerBound), w(Double(i) * g.minor, g.v.upperBound))
                if i % ratio == 0 { major.append(s) } else { minor.append(s) }
            }
            for j in j0...max(j0, j1) where j != 0 {
                let s = seg(w(g.u.lowerBound, Double(j) * g.minor), w(g.u.upperBound, Double(j) * g.minor))
                if j % ratio == 0 { major.append(s) } else { minor.append(s) }
            }
        }
        sketchGridBuffers = (makeBuffer(minor), minor.count, makeBuffer(major), major.count,
                             makeBuffer([seg(w(g.u.lowerBound, 0), w(g.u.upperBound, 0))]),
                             makeBuffer([seg(w(0, g.v.lowerBound), w(0, g.v.upperBound))]))
    }

    /// What the ground grid covers: lines at multiples of `minor` (every `major` one darker), from
    /// index i0 to i1 across and j0 to j1 along.
    struct WorldGridKey: Equatable {
        var minor: Double, major: Double
        var i0: Int, i1: Int, j0: Int, j1: Int
        /// The ground the lines cover, in mm: x range, y range.
        var x: ClosedRange<Double> { Double(i0) * minor...Double(i1) * minor }
        var y: ClosedRange<Double> { Double(j0) * minor...Double(j1) * minor }
    }

    /// Where the ground grid has to reach to fill the view: the part of the XY plane in view, a little
    /// beyond it, and no more than 60 major steps from the middle (a plane seen edge-on runs to the horizon).
    func worldGridKey(viewSize: CGSize) -> WorldGridKey {
        let mmPerPoint = Double(2 * camera.halfHeight) / Double(max(viewSize.height, 1))
        let steps = GridSteps.steps(mmPerPixel: mmPerPoint)
        let reach = 60 * steps.major
        func onGround(_ p: CGPoint) -> SIMD2<Double>? {
            let r = camera.ray(at: p, viewSize: viewSize)
            guard abs(r.direction.z) > 1e-3 else { return nil }
            let t = -r.origin.z / r.direction.z
            guard t > 0 else { return nil }
            let h = r.origin + t * r.direction
            return SIMD2(Double(h.x), Double(h.y))
        }
        let w = viewSize.width, h = viewSize.height
        let points = [CGPoint(x: 0, y: 0), CGPoint(x: w, y: 0), CGPoint(x: 0, y: h), CGPoint(x: w, y: h)]
        let hits = points.compactMap(onGround)
        let centre = onGround(CGPoint(x: w / 2, y: h / 2)) ?? SIMD2(Double(camera.target.x), Double(camera.target.y))
        var lo = centre - reach, hi = centre + reach
        if hits.count == points.count {  // everything in view meets the ground: only what's seen
            lo = simd_max(lo, hits.reduce(hits[0], simd_min) - steps.major)
            hi = simd_min(hi, hits.reduce(hits[0], simd_max) + steps.major)
        }
        // Whole major steps, so the grid is rebuilt only when the view has moved a good way.
        func index(_ v: Double, up: Bool) -> Int {
            let m = (v / steps.major)
            return Int((up ? m.rounded(.up) : m.rounded(.down))) * max(Int((steps.major / steps.minor).rounded()), 1)
        }
        return WorldGridKey(minor: steps.minor, major: steps.major, i0: index(lo.x, up: false), i1: index(hi.x, up: true),
                            j0: index(lo.y, up: false), j1: index(hi.y, up: true))
    }

    /// Makes the ground grid and the axes cover the view, when they don't already.
    private func updateWorldGrid(viewSize: CGSize) {
        let key = worldGridKey(viewSize: viewSize)
        if worldGrid?.key != key {
            let x0 = Float(Double(key.i0) * key.minor), x1 = Float(Double(key.i1) * key.minor)
            let y0 = Float(Double(key.j0) * key.minor), y1 = Float(Double(key.j1) * key.minor)
            let ratio = max(Int((key.major / key.minor).rounded()), 1)
            var minor: [SegmentInstance] = [], major: [SegmentInstance] = []
            // The lines through the origin too: the axes cover only their positive halves, and are hidden while sketching.
            for i in key.i0...max(key.i0, key.i1) {
                let t = Float(Double(i) * key.minor)
                let s = SegmentInstance(ax: t, ay: y0, az: 0, bx: t, by: y1, bz: 0, id: 0)
                if i % ratio == 0 { major.append(s) } else { minor.append(s) }
            }
            for j in key.j0...max(key.j0, key.j1) {
                let t = Float(Double(j) * key.minor)
                let s = SegmentInstance(ax: x0, ay: t, az: 0, bx: x1, by: t, bz: 0, id: 0)
                if j % ratio == 0 { major.append(s) } else { minor.append(s) }
            }
            worldGrid = (key, makeBuffer(minor), minor.count, makeBuffer(major), major.count)
        }
        // The axes run out to the edge of the grid, and the vertical one stands a few major steps high.
        let length = Float(max(200, Double(key.i1) * key.minor, Double(key.j1) * key.minor, 5 * key.major))
        if length != axesLength { buildAxes(length: length) }
    }

    func buildAxes(length size: Float) {
        axesLength = size
        axes = [
            (makeBuffer([SegmentInstance(ax: 0, ay: 0, az: 0, bx: size, by: 0, bz: 0, id: 0)])!, SIMD4(0.85, 0.25, 0.25, 1)),
            (makeBuffer([SegmentInstance(ax: 0, ay: 0, az: 0, bx: 0, by: size, bz: 0, id: 0)])!, SIMD4(0.25, 0.7, 0.3, 1)),
            (makeBuffer([SegmentInstance(ax: 0, ay: 0, az: 0, bx: 0, by: 0, bz: size / 2, id: 0)])!, SIMD4(0.3, 0.45, 0.9, 1)),
        ]
    }

    // MARK: drawing

    /// The colours a body is drawn in, and its hover and selection highlights.
    struct BodyTint: Equatable {
        var face, faceHover, faceSelected, edgeHover, edgeSelected: SIMD4<Float>
    }

    /// The main light's view of the bodies: a square (orthographic) view along the light that takes in every body,
    /// its size in mm, and the depth it covers. (The matrix maps the part to Metal's clip space, depth 0 to 1.)
    static func lightProjection(toward light: SIMD3<Float>, lo: SIMD3<Float>, hi: SIMD3<Float>)
        -> (matrix: simd_float4x4, extent: SIMD2<Float>, depth: Float) {
        let f = -simd_normalize(light)
        let s = simd_normalize(simd_cross(f, abs(f.z) > 0.99 ? SIMD3<Float>(0, 1, 0) : SIMD3<Float>(0, 0, 1)))
        let u = simd_cross(s, f)
        let c = (lo + hi) / 2
        var mn = SIMD3<Float>(repeating: .infinity), mx = SIMD3<Float>(repeating: -.infinity)
        func seen(_ p: SIMD3<Float>) -> SIMD3<Float> {
            let d = p - c
            return SIMD3(simd_dot(s, d), simd_dot(u, d), -simd_dot(f, d))  // as the light sees it: it looks down -Z
        }
        for i in 0..<8 {
            let q = seen(SIMD3(i & 1 == 0 ? lo.x : hi.x, i & 2 == 0 ? lo.y : hi.y, i & 4 == 0 ? lo.z : hi.z))
            mn = simd_min(mn, q)
            mx = simd_max(mx, q)
        }
        // The floor under it is in the depth range too, as far as the map's width reaches along the light.
        var deepest = mn.z, nearest = mx.z
        for i in 0..<4 {
            let x = i & 1 == 0 ? lo.x : hi.x, y = i & 2 == 0 ? lo.y : hi.y
            for z in [Float(0), lo.z, hi.z] {
                let q = seen(SIMD3(x, y, z))
                deepest = min(deepest, q.z)
                nearest = max(nearest, q.z)
            }
        }
        mn.z = deepest
        mx.z = nearest
        let pad = max(simd_length(hi - lo) * 0.05, 2)
        mn -= pad
        mx += pad
        let near = -mx.z, far = -mn.z
        let w = mx.x - mn.x, h = mx.y - mn.y
        let view = simd_float4x4(columns: (SIMD4(s.x, u.x, -f.x, 0), SIMD4(s.y, u.y, -f.y, 0), SIMD4(s.z, u.z, -f.z, 0),
                                           SIMD4(-simd_dot(s, c), -simd_dot(u, c), simd_dot(f, c), 1)))
        let projection = simd_float4x4(columns: (SIMD4(2 / w, 0, 0, 0), SIMD4(0, 2 / h, 0, 0), SIMD4(0, 0, 1 / (near - far), 0),
                                                 SIMD4(-(mx.x + mn.x) / w, -(mx.y + mn.y) / h, near / (near - far), 1)))
        return (projection * view, SIMD2(w, h), far - near)
    }

    /// The reflection with blur: the bodies drawn upside down, many times with the mirror tilted a little differently
    /// each time, added up in a texture of half the view's size (see reflectionFragment). A tilt moves a point sideways
    /// by its height, so what touches the floor stays sharp and the blur grows with height.
    private func drawBlurredReflection(_ cmd: MTLCommandBuffer, _ uniforms: Uniforms, strength: Float, blur: Float, size: CGSize,
                                       pieces: [[FacePiece]], shadowing: Bool) {
        let w = max(Int(size.width) / 2, 1), h = max(Int(size.height) / 2, 1)
        if reflectionTexture?.width != w || reflectionTexture?.height != h {
            let c = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
            c.usage = [.renderTarget, .shaderRead]
            c.storageMode = .private
            reflectionTexture = device.makeTexture(descriptor: c)
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: w, height: h, mipmapped: false)
            d.usage = .renderTarget
            d.storageMode = .private
            reflectionDepth = device.makeTexture(descriptor: d)
        }
        let views = Self.reflectionViews
        for view in 0..<views {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = reflectionTexture
            pass.colorAttachments[0].loadAction = view == 0 ? .clear : .load
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            pass.colorAttachments[0].storeAction = .store
            pass.depthAttachment.texture = reflectionDepth
            pass.depthAttachment.loadAction = .clear
            pass.depthAttachment.clearDepth = 1
            pass.depthAttachment.storeAction = .dontCare
            guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
            // This view's tilt: a point of the disc of tilts, which together make the blur.
            let r = sqrt((Float(view) + 0.5) / Float(views)), a = Float(view) * 2.39996323
            let shear = SIMD2(cos(a), sin(a)) * (r * blur * 0.5)
            var m = uniforms
            m.viewProj = uniforms.viewProj * mirrorMatrix(tilt: shear)
            m.eye.z = 2 * floorHeight - m.eye.z
            m.viewDir.z = -m.viewDir.z
            m.clipPlane = SIMD4(0, 0, -1, -floorHeight)  // what stands below the floor is not reflected
            m.clipOn = 1
            m.hovered = 0
            m.selectedCount = 0
            m.hoverGroupCount = 0
            m.renderParams.w = strength / Float(views)
            var none: [UInt32] = [0]
            enc.setCullMode(.none)
            enc.setVertexBytes(&m, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.setFragmentBytes(&m, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.setFragmentBytes(&none, length: MemoryLayout<UInt32>.stride, index: 2)
            enc.setFragmentTexture(shadowing ? shadowMap : emptyShadowMap, index: 1)
            bindEnvironment(enc)
            for (pipeline, depth) in [(blurDepthPipeline, depthState), (blurAccumulatePipeline, noWriteDepthState)] {
                enc.setRenderPipelineState(pipeline)
                enc.setDepthStencilState(depth)
                for bodyPieces in pieces {
                    for piece in bodyPieces {
                        enc.setVertexBuffer(piece.vertices, offset: 0, index: 0)
                        var params = DrawParams(color: piece.tint.face, hoverColor: piece.tint.faceHover, selectColor: piece.tint.faceSelected,
                                                thickness: 0, depthBias: 0, pickable: 0, material: piece.material,
                                                roughness: piece.roughness)
                        if piece.seeThrough { params.color.w = 1 - (1 - piece.opacity).squareRoot() }  // see DrawParams use in drawFaces
                        enc.setFragmentBytes(&params, length: MemoryLayout<DrawParams>.stride, index: 3)
                        enc.drawIndexedPrimitives(type: .triangle, indexCount: piece.count, indexType: .uint32,
                                                  indexBuffer: piece.buffer, indexBufferOffset: piece.start * 4)
                    }
                }
            }
            enc.endEncoding()
        }
    }

    /// Draws the bodies' depth as the main light sees it, into the shadow map.
    private func drawShadowMap(_ cmd: MTLCommandBuffer, _ uniforms: inout Uniforms, pieces: [[FacePiece]]) {
        if shadowMap == nil {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: Self.shadowMapSize,
                                                             height: Self.shadowMapSize, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            shadowMap = device.makeTexture(descriptor: d)
        }
        let pass = MTLRenderPassDescriptor()
        pass.depthAttachment.texture = shadowMap
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .store
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        enc.setRenderPipelineState(shadowPipeline)
        enc.setDepthStencilState(depthState)
        enc.setCullMode(.none)
        enc.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        for bodyPieces in pieces {
            for piece in bodyPieces where piece.material != 2 {  // glass casts no shadow
                enc.setVertexBuffer(piece.vertices, offset: 0, index: 0)
                enc.setRenderPipelineState(piece.seeThrough ? shadowGhostPipeline : shadowPipeline)
                if piece.seeThrough {
                    var opacity = piece.opacity
                    enc.setFragmentBytes(&opacity, length: MemoryLayout<Float>.stride, index: 3)
                }
                enc.drawIndexedPrimitives(type: .triangle, indexCount: piece.count, indexType: .uint32,
                                          indexBuffer: piece.buffer, indexBufferOffset: piece.start * 4)
            }
        }
        enc.endEncoding()
    }

    /// Where the studio look's shadow light stands: nearly overhead, so the shadow stays round the part's foot.
    static let studioLight = simd_normalize(SIMD3<Float>(-0.28, -0.22, 1))

    /// Makes the studio look's shadow on the ground, unless the one there is still that of these bodies.
    private func refreshGroundShadow(_ cmd: MTLCommandBuffer, _ uniforms: Uniforms, pieces: [[FacePiece]], bounds b: (min: SIMD3<Float>, max: SIMD3<Float>)) {
        // As far as the shadow can reach: the light leans about a third of the height, and the blur grows with the height too.
        let wide = max(b.max.x - b.min.x, b.max.y - b.min.y), high = b.max.z - floorHeight
        let half = min(wide / 2 + high * 0.9, max(wide, high) * 2.4) * 1.18 + 1
        let floor = SIMD4((b.min.x + b.max.x) / 2, (b.min.y + b.max.y) / 2, floorHeight, half)
        let casters = pieces.flatMap { $0.map { ShadowCaster(vertices: $0.vertices, indices: $0.buffer, start: $0.start, count: $0.count,
                                                             opacity: $0.opacity, material: $0.material) } }
        if let had = groundShadow, had.floor == floor, had.of == casters { return }
        var side: Float = 1024
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: Int(side), height: Int(side), mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        guard let picture = groundShadow?.picture ?? device.makeTexture(descriptor: d),
              let half1 = groundShadowHalfBlurred ?? device.makeTexture(descriptor: d) else { return }
        groundShadowHalfBlurred = half1
        var u = uniforms
        let light = Self.lightProjection(toward: Self.studioLight, lo: b.min, hi: b.max)
        u.lightDir = SIMD4(Self.studioLight, 1)
        u.lightViewProj = light.matrix
        u.shadowParams = SIMD4(1, 0.45, 0, light.depth)
        u.shadowExtent = SIMD4(light.extent.x, light.extent.y, max(light.extent.x, light.extent.y) / Float(Self.shadowMapSize), 0)
        drawShadowMap(cmd, &u, pieces: pieces)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = picture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        var params = FloorParams(centerHalf: floor, lit: .zero, backdrop: .zero, shadowed: .zero)
        enc.setRenderPipelineState(groundShadowBakePipeline)
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        enc.setFragmentBytes(&params, length: MemoryLayout<FloorParams>.stride, index: 3)
        enc.setFragmentBytes(&side, length: MemoryLayout<Float>.stride, index: 4)
        enc.setFragmentTexture(shadowMap, index: 1)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        for (from, to, way) in [(picture, half1, SIMD2<Float>(1, 0)), (half1, picture, SIMD2<Float>(0, 1))] {
            pass.colorAttachments[0].texture = to
            guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
            var way = way
            enc.setRenderPipelineState(groundShadowBlurPipeline)
            enc.setFragmentBytes(&way, length: MemoryLayout<SIMD2<Float>>.stride, index: 4)
            enc.setFragmentTexture(from, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        groundShadow = (picture, floor, casters)
        groundShadowsMade += 1
    }

    /// How high the Render view's floor lies: at the ground (z = 0), or at the lowest point of the part when some of it is below
    /// the ground, so a part that sinks under z = 0 stands on the floor and does not have the floor drawn over its sunken part.
    private var floorHeight: Float { min(0, sceneBounds?.min.z ?? 0) }

    /// Turns the scene upside down about the floor (the reflection), with a sideways tilt per height above it for a blurred one.
    private func mirrorMatrix(tilt: SIMD2<Float> = .zero) -> simd_float4x4 {
        let h = floorHeight
        func lift(_ z: Float) -> simd_float4x4 { simd_float4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0, 0, z, 1))) }
        let flip = simd_float4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(tilt.x, tilt.y, -1, 0), SIMD4(0, 0, 0, 1)))
        return lift(h) * flip * lift(-h)
    }

    /// The Render view's floor, as the shader reads it: a square on the XY plane around the part that fades into the backdrop.
    private func floorParams(_ look: RenderSettings) -> FloorParams {
        let lo = sceneBounds?.min ?? SIMD3(-50, -50, 0), hi = sceneBounds?.max ?? SIMD3(50, 50, 0)
        let size = max(hi.x - lo.x, hi.y - lo.y, hi.z - lo.z, 20)
        let fadeStart = size * 1.2, fadeEnd = size * 3.2
        return FloorParams(centerHalf: SIMD4((lo.x + hi.x) / 2, (lo.y + hi.y) / 2, floorHeight, fadeEnd * 1.1),
                           lit: SIMD4(floorTones.lit, fadeStart),
                           backdrop: SIMD4(floorTones.backdrop, fadeEnd),
                           shadowed: SIMD4(floorTones.shadow, Float(look.reflectionBlur)))
    }

    // MARK: photographed rooms

    /// The file of a photographed room that could not be read or baked, so it is not tried again every frame.
    private var failedEnvironment: String?

    /// The baked photographed room for these settings: the one kept if the room is the same, else baked now (tens of
    /// milliseconds, once per change of room). Nil when the settings draw the room, or when the photograph cannot be read or
    /// baked (the drawn room nearest to it stands in, see RenderSettings.Environment.colors).
    func prepareEnvironment(_ look: RenderSettings) -> EnvironmentLight? {
        guard look.usesHDRI, let asset = look.environment.hdri, failedEnvironment != asset.file else { return nil }
        if let light = environmentLight, light.file == asset.file { return light }
        if environmentBaker == nil { environmentBaker = EnvironmentBaker(device: device) }
        guard let baker = environmentBaker, let image = HDRILibrary.image(asset.file),
              let light = baker.bake(image, file: asset.file) else {
            failedEnvironment = asset.file
            return nil
        }
        environmentLight = light
        return light
    }

    /// The photographed room's cube and the BRDF table, for the faces' shaders (textures 6 and 7). The shaders read them only
    /// when the uniforms say a photographed room lights the view (envParams.x), so the last one baked can stay bound.
    private func bindEnvironment(_ enc: MTLRenderCommandEncoder) {
        enc.setFragmentTexture(environmentLight?.cube ?? emptyCube, index: 6)
        enc.setFragmentTexture((environmentLight != nil ? environmentBaker?.brdfTable : nil) ?? emptyTable, index: 7)
    }

    /// What a photographed room puts into the uniforms, and the floor it lights: its own light on the floor's colour, with the
    /// key (from `key`, the way to it in the world) taken away in the shadow. `turn` is how far the room is turned about Z, in
    /// degrees. The Lighting panel's brightness and ambient still work, relative to their defaults: they scale the key and the
    /// rest of the room's diffuse light.
    private func applyEnvironment(_ light: EnvironmentLight, _ look: RenderSettings, turn degrees: Double, key: SIMD3<Float>,
                                  to u: inout Uniforms) {
        let defaults = RenderSettings()
        let gain = light.normalisation * Float(look.environmentIntensity)
        // With Ray Traced the raster key stands for the traced key light (while the view moves), so its Strength scales it too.
        let keyGain = gain * Float(look.brightness / defaults.brightness) * (look.tracesKeyLight ? Float(max(look.keyLightStrength, 0)) : 1)
        let ambientGain = gain * Float(look.ambient / defaults.ambient)
        let turn = Float(degrees * .pi / 180)
        u.envParams = SIMD4(gain, Float(EnvironmentBaker.levels - 1), cos(turn), sin(turn))
        let keyLight = light.keyLight * keyGain
        u.envKey = SIMD4(keyLight, 0)
        let sh = light.sh.map { SIMD4($0 * ambientGain, 0) }
        u.envSH = (sh[0], sh[1], sh[2], sh[3], sh[4], sh[5], sh[6], sh[7], sh[8])
        let floor = RenderSettings.decode(look.floorRGB)
        let sky = light.ambient(SIMD3(0, 0, 1)) * ambientGain  // a turn about Z leaves straight up where it is
        let litLinear = floor * (sky + keyLight * max(key.z, 0))
        // The light the floor throws up onto the bodies is that of the floor in their shadow (see hdriDiffuse).
        let luminance = SIMD3<Float>(0.2126, 0.7152, 0.0722)
        let shadowShare = simd_dot(sky, luminance) / max(simd_dot(sky + keyLight * max(key.z, 0), luminance), 1e-6)
        u.envFloor = SIMD4(litLinear, shadowShare)
        let one = SIMD3<Float>(repeating: 1)
        let lit = simd_clamp(look.display(litLinear), .zero, one)
        let shadow = look.shadows ? simd_clamp(look.display(floor * sky), .zero, one) : lit
        floorTones = (lit, shadow, lit * 0.86)
    }

    /// The Render view's floor, drawn behind nothing and in front of everything below it (it writes no depth and no ID,
    /// so picking goes through).
    private func drawFloor(_ enc: MTLRenderCommandEncoder, _ look: RenderSettings) {
        var params = floorParams(look)
        enc.setRenderPipelineState(floorPipeline)
        enc.setDepthStencilState(noWriteDepthState)
        enc.setVertexBytes(&params, length: MemoryLayout<FloorParams>.stride, index: 3)
        enc.setFragmentBytes(&params, length: MemoryLayout<FloorParams>.stride, index: 3)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    private func depthTarget(_ w: Int, _ h: Int) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }

    /// The bodies' depth as the camera sees them (the glass left out, and then, apart, the farthest surface of the glass,
    /// whose distance from the nearest is its thickness). Ambient occlusion, contact shadows, depth of field and refraction read them.
    private func drawCameraDepth(_ cmd: MTLCommandBuffer, _ uniforms: Uniforms, size: CGSize, pieces: [[FacePiece]], glass: Bool, blurred: Bool) {
        let w = Int(size.width), h = Int(size.height)
        if viewDepth?.width != w || viewDepth?.height != h {
            viewDepth = depthTarget(w, h)
            glassBackDepth = depthTarget(w, h)
            blurDepth = depthTarget(w, h)
        }
        var u = uniforms
        func pass(_ texture: MTLTexture?, clear: Double, state: MTLDepthStencilState, piecesWhere include: (FacePiece) -> Bool) {
            let d = MTLRenderPassDescriptor()
            d.depthAttachment.texture = texture
            d.depthAttachment.loadAction = .clear
            d.depthAttachment.clearDepth = clear
            d.depthAttachment.storeAction = .store
            guard let enc = cmd.makeRenderCommandEncoder(descriptor: d) else { return }
            enc.setRenderPipelineState(viewDepthPipeline)
            enc.setDepthStencilState(state)
            enc.setCullMode(.none)
            enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            for bodyPieces in pieces {
                for piece in bodyPieces where include(piece) {
                    enc.setVertexBuffer(piece.vertices, offset: 0, index: 0)
                    enc.drawIndexedPrimitives(type: .triangle, indexCount: piece.count, indexType: .uint32,
                                              indexBuffer: piece.buffer, indexBufferOffset: piece.start * 4)
                }
            }
            enc.endEncoding()
        }
        // What the occlusion and contact shadows read leaves out glass and see-through bodies, which shade nothing round them.
        pass(viewDepth, clear: 1, state: depthState) { $0.material != 2 && !$0.seeThrough }
        if blurred { pass(blurDepth, clear: 1, state: depthState) { _ in true } }
        pass(glassBackDepth, clear: 0, state: farthestDepthState) { $0.material == 2 }
    }

    /// Ambient occlusion for the picture: depth and normals of the bodies and the floor, the occlusion of every pixel from them,
    /// and two blurs along the surface (see aoFragment). Leaves `occlusionMap` for the shaders.
    private func drawOcclusion(_ cmd: MTLCommandBuffer, _ uniforms: Uniforms, size: CGSize, pieces: [[FacePiece]], floor: RenderSettings?) {
        let w = Int(size.width), h = Int(size.height)
        func target(_ format: MTLPixelFormat, depth: Bool = false) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            return device.makeTexture(descriptor: d)
        }
        if occlusionDepth?.width != w || occlusionDepth?.height != h {
            occlusionDepth = target(.depth32Float)
            occlusionNormals = target(.rgba8Unorm)
            occlusionRaw = target(.rg8Unorm)
            occlusionMap = target(.rg8Unorm)
        }
        guard let occlusionDepth, let occlusionNormals, let occlusionRaw, let occlusionMap else { return }
        var u = uniforms
        let first = MTLRenderPassDescriptor()
        first.colorAttachments[0].texture = occlusionNormals
        first.colorAttachments[0].loadAction = .clear
        first.colorAttachments[0].clearColor = MTLClearColor(red: 0.5, green: 0.5, blue: 1, alpha: 1)
        first.colorAttachments[0].storeAction = .store
        first.depthAttachment.texture = occlusionDepth
        first.depthAttachment.loadAction = .clear
        first.depthAttachment.clearDepth = 1
        first.depthAttachment.storeAction = .store
        if let enc = cmd.makeRenderCommandEncoder(descriptor: first) {
            enc.setDepthStencilState(depthState)
            enc.setCullMode(.none)
            enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.setRenderPipelineState(occlusionNormalPipeline)
            for bodyPieces in pieces {
                for piece in bodyPieces where piece.material != 2 && !piece.seeThrough {
                    enc.setVertexBuffer(piece.vertices, offset: 0, index: 0)
                    enc.drawIndexedPrimitives(type: .triangle, indexCount: piece.count, indexType: .uint32,
                                              indexBuffer: piece.buffer, indexBufferOffset: piece.start * 4)
                }
            }
            // Without them here they would be shaded for what lies behind them.
            if let s = supportBuffers {
                enc.setVertexBuffer(s.vertices, offset: 0, index: 0)
                enc.drawIndexedPrimitives(type: .triangle, indexCount: s.count, indexType: .uint32, indexBuffer: s.indices, indexBufferOffset: 0)
            }
            if let floor, !camera.isBelowGround {
                var params = floorParams(floor)
                enc.setRenderPipelineState(occlusionFloorPipeline)
                enc.setVertexBytes(&params, length: MemoryLayout<FloorParams>.stride, index: 3)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
            enc.endEncoding()
        }
        func fullScreen(_ pipeline: MTLRenderPipelineState, into target: MTLTexture, reading: [(MTLTexture, Int)], step: SIMD2<Float> = .zero) {
            let d = MTLRenderPassDescriptor()
            d.colorAttachments[0].texture = target
            d.colorAttachments[0].loadAction = .dontCare
            d.colorAttachments[0].storeAction = .store
            guard let enc = cmd.makeRenderCommandEncoder(descriptor: d) else { return }
            var pp = PostParams()
            pp.step = SIMD4(step.x, step.y, 0, 0)
            pp.scene.x = u.look2.y  // how far the occlusion reaches: what the blur keeps apart
            enc.setRenderPipelineState(pipeline)
            enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.setFragmentBytes(&pp, length: MemoryLayout<PostParams>.stride, index: 3)
            for (texture, index) in reading { enc.setFragmentTexture(texture, index: index) }
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        fullScreen(occlusionPipeline, into: occlusionRaw, reading: [(occlusionDepth, 0), (occlusionNormals, 1)])
        fullScreen(occlusionBlurPipeline, into: occlusionMap, reading: [(occlusionRaw, 0), (occlusionDepth, 1)], step: SIMD2(1, 0))
        fullScreen(occlusionBlurPipeline, into: occlusionRaw, reading: [(occlusionMap, 0), (occlusionDepth, 1)], step: SIMD2(0, 1))
        swap(&self.occlusionMap, &self.occlusionRaw)  // the second blur's result is `occlusionRaw` now: that is the map
    }

    /// The textures as large as the view, or a part of it, and the shadow map. Each is made again by the first frame that wants it.
    private var viewSizedTextures: [MTLTexture] {
        [shadowMap, reflectionTexture, reflectionDepth, viewDepth, glassBackDepth, blurDepth, occlusionDepth, occlusionNormals, occlusionRaw, occlusionMap,
         edgeLayer, sceneMSAA, sceneDepth, sceneColor, ownColor, ownDepth, idTexture].compactMap { $0 } + glow
    }
    /// The memory they take, in bytes.
    var viewSizedMemory: Int { viewSizedTextures.reduce(0) { $0 + $1.allocatedSize } }

    /// Lets go of them, for a view out of sight: every open tab kept its own, some hundreds of megabytes each.
    func releaseViewSizedTextures() {
        (reflectionTexture, reflectionDepth, viewDepth, glassBackDepth, blurDepth) = (nil, nil, nil, nil, nil)
        (occlusionDepth, occlusionNormals, occlusionRaw, occlusionMap) = (nil, nil, nil, nil)
        (edgeLayer, sceneMSAA, sceneDepth, sceneColor, ownColor, ownDepth, idTexture) = (nil, nil, nil, nil, nil, nil, nil)
        glow = []
        // Of one size whatever the view's, but 16 MB of it.
        (shadowMap, groundShadow, groundShadowHalfBlurred) = (nil, nil, nil)
        keptIDs = nil  // they were in `idTexture`
    }

    /// The textures the picture is made in apart from the view (for the finishing touches), for a view of this size.
    private func prepareSceneTargets(_ w: Int, _ h: Int) -> Bool {
        if sceneColor?.width == w, sceneColor?.height == h { return true }
        func make(_ format: MTLPixelFormat, _ w: Int, _ h: Int, samples: Int = 1, shaderRead: Bool) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: max(w, 1), height: max(h, 1), mipmapped: false)
            if samples > 1 {
                d.textureType = .type2DMultisample
                d.sampleCount = samples
            }
            // The path tracer writes its picture into the same texture the raster one is drawn in (see PathTracer.resolve).
            d.usage = shaderRead ? [.renderTarget, .shaderRead, .shaderWrite] : .renderTarget
            d.storageMode = .private
            return device.makeTexture(descriptor: d)
        }
        sceneColor = make(Renderer.colorFormat, w, h, shaderRead: true)
        sceneMSAA = sampleCount > 1 ? make(Renderer.colorFormat, w, h, samples: sampleCount, shaderRead: false) : nil
        sceneDepth = make(Renderer.depthFormat, w, h, samples: sampleCount, shaderRead: false)
        glow = [make(.rgba16Float, w / 4, h / 4, shaderRead: true), make(.rgba16Float, w / 4, h / 4, shaderRead: true),
                make(.rgba16Float, w / 8, h / 8, shaderRead: true), make(.rgba16Float, w / 8, h / 8, shaderRead: true)].compactMap { $0 }
        return sceneColor != nil && sceneDepth != nil && glow.count == 4 && (sampleCount == 1 || sceneMSAA != nil)
    }

    /// The pass that draws the picture into `sceneColor` (resolved from the multisampled colour) instead of the view.
    private func sceneRenderPass(clear c: SIMD3<Float>) -> MTLRenderPassDescriptor {
        let d = MTLRenderPassDescriptor()
        d.colorAttachments[0].texture = sceneMSAA ?? sceneColor
        d.colorAttachments[0].loadAction = .clear
        d.colorAttachments[0].clearColor = MTLClearColor(red: Double(c.x), green: Double(c.y), blue: Double(c.z), alpha: 1)
        if sceneMSAA != nil {
            d.colorAttachments[0].resolveTexture = sceneColor
            d.colorAttachments[0].storeAction = .multisampleResolve
        } else {
            d.colorAttachments[0].storeAction = .store
        }
        // The bodies' IDs are written by the pipelines but not wanted here: the view gets them in its own pass.
        d.colorAttachments[1].texture = idTexture
        d.colorAttachments[1].loadAction = .dontCare
        d.colorAttachments[1].storeAction = .dontCare
        d.depthAttachment.texture = sceneDepth
        d.depthAttachment.loadAction = .clear
        d.depthAttachment.clearDepth = 1
        d.depthAttachment.storeAction = .dontCare
        d.stencilAttachment.texture = sceneDepth
        d.stencilAttachment.loadAction = .clear
        d.stencilAttachment.clearStencil = 0
        d.stencilAttachment.storeAction = .dontCare
        return d
    }

    /// The pass that draws the bodies' edges on nothing, into `edgeLayer`, with the picture's own multisampled targets.
    private func edgeLayerPass() -> MTLRenderPassDescriptor? {
        guard let sceneColor else { return nil }
        if edgeLayer?.width != sceneColor.width || edgeLayer?.height != sceneColor.height {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.colorFormat, width: sceneColor.width, height: sceneColor.height, mipmapped: true)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            edgeLayer = device.makeTexture(descriptor: d)
        }
        guard let edgeLayer else { return nil }
        let d = sceneRenderPass(clear: .zero)
        d.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        if sceneMSAA != nil { d.colorAttachments[0].resolveTexture = edgeLayer } else { d.colorAttachments[0].texture = edgeLayer }
        return d
    }

    /// The glow: what is brighter than `threshold` in the picture, blurred wide at a quarter and an eighth of its size. The blur is
    /// counted in pixels, so a picture made smaller takes shorter steps (`glowReach`) to glow as wide as the large one.
    private func drawGlow(_ cmd: MTLCommandBuffer, threshold: Float) {
        guard glow.count == 4, let sceneColor else { return }
        func run(_ pipeline: MTLRenderPipelineState, from: MTLTexture, to: MTLTexture, direction: SIMD2<Float> = .zero) {
            let d = MTLRenderPassDescriptor()
            d.colorAttachments[0].texture = to
            d.colorAttachments[0].loadAction = .dontCare
            d.colorAttachments[0].storeAction = .store
            guard let enc = cmd.makeRenderCommandEncoder(descriptor: d) else { return }
            var pp = PostParams()
            pp.scene.z = threshold
            pp.step = SIMD4(direction.x * glowReach, direction.y * glowReach, 1 / Float(to.width), 1 / Float(to.height))
            enc.setRenderPipelineState(pipeline)
            enc.setFragmentTexture(from, index: 0)
            enc.setFragmentBytes(&pp, length: MemoryLayout<PostParams>.stride, index: 3)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        run(brightPipeline, from: sceneColor, to: glow[0])
        run(blurPipeline, from: glow[0], to: glow[1], direction: SIMD2(1.6, 0))
        run(blurPipeline, from: glow[1], to: glow[0], direction: SIMD2(0, 1.6))
        run(downPipeline, from: glow[0], to: glow[2])
        run(blurPipeline, from: glow[2], to: glow[3], direction: SIMD2(1.6, 0))
        run(blurPipeline, from: glow[3], to: glow[2], direction: SIMD2(0, 1.6))
    }

    /// How far the view has flattened toward the floor, 1 (looking down at 25° of elevation or more) to 0 (5° or
    /// less). `forward` is the unit direction the camera looks in, so its Z is minus the sine of the elevation
    /// (the same in perspective and orthographic).
    static func groundGridSteepness(forward: SIMD3<Float>) -> Float {
        let t = min(max((abs(forward.z) - 0.087) / (0.423 - 0.087), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// How much of the ground grid to draw: solid from above, fading as the view flattens, but never gone, so the
    /// floor still reads when the camera is low. A faint grid, since lines seen at a grazing angle pile up into moiré.
    static func groundGridOpacity(forward: SIMD3<Float>) -> Float {
        let faintest: Float = 0.15
        return faintest + (1 - faintest) * groundGridSteepness(forward: forward)
    }

    /// How much of the floor's outline to draw: none from above, a full line when the view is edge-on (left, right,
    /// back, front), where the grid itself collapses into that line.
    static func groundOutlineOpacity(forward: SIMD3<Float>) -> Float {
        1 - groundGridSteepness(forward: forward)
    }

    /// Highlights made from the body's own colour, as Fusion does: a red body lights up in lighter
    /// red, with red borders, rather than turning blue. A very light colour (white, aluminium)
    /// darkens instead, since lightening it would show nothing. Without a colour of its own, a body
    /// uses the palette: grey, highlighted in blue.
    static func tint(_ own: SIMD4<Float>?, palette p: ViewportPalette) -> BodyTint {
        guard let c = own else {
            return BodyTint(face: p.face, faceHover: p.faceHover, faceSelected: p.faceSelected,
                            edgeHover: p.hover, edgeSelected: p.selection)
        }
        let white = SIMD4<Float>(1, 1, 1, 1), black = SIMD4<Float>(0, 0, 0, 1)
        func mix(_ a: SIMD4<Float>, _ b: SIMD4<Float>, _ t: Float) -> SIMD4<Float> { a + (b - a) * t }
        let luminance = 0.3 * c.x + 0.59 * c.y + 0.11 * c.z
        if luminance > 0.75 {
            return BodyTint(face: c, faceHover: mix(c, black, 0.1), faceSelected: mix(c, black, 0.2),
                            edgeHover: mix(c, black, 0.35), edgeSelected: mix(c, black, 0.5))
        }
        return BodyTint(face: c, faceHover: mix(c, white, 0.25), faceSelected: mix(c, white, 0.45),
                        edgeHover: c, edgeSelected: c)
    }

    /// A line colour that stays readable over `base`: near-white over dark colours, near-black over light ones,
    /// pulled slightly toward `base` so it still reads as secondary to the visible edges.
    static func hiddenEdgeColor(over base: SIMD4<Float>) -> SIMD4<Float> {
        let luminance = 0.3 * base.x + 0.59 * base.y + 0.11 * base.z
        let target: Float = luminance < 0.5 ? 1 : 0
        let line = SIMD4<Float>(target, target, target, 1)
        return simd_mix(line, SIMD4(base.x, base.y, base.z, 1), SIMD4(repeating: 0.15))
    }

    /// Studio and Ray Traced draw fewer pixels while the camera moves, and every pixel once it is still (see `MotionResolution`).
    var motionResolution = MotionResolution()
    /// The multisampled colour buffer and the depth buffer a frame is drawn in, always the renderer's own and of the picture's size. The
    /// ones the system's view makes keep the full size while a smaller picture is drawn (MotionResolution), which left most of the
    /// window unpainted while orbiting; and it never lets go of its colour buffer, 150 MB for each open tab on a 4K screen.
    private var ownColor: MTLTexture?, ownDepth: MTLTexture?

    private func fitPass(_ pass: MTLRenderPassDescriptor, to size: CGSize) {
        let w = Int(size.width), h = Int(size.height)
        func fitting(_ kept: MTLTexture?, _ format: MTLPixelFormat) -> MTLTexture? {
            if let kept, kept.width == w, kept.height == h { return kept }
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
            if sampleCount > 1 {
                d.textureType = .type2DMultisample
                d.sampleCount = sampleCount
            }
            d.usage = .renderTarget
            d.storageMode = .private
            return device.makeTexture(descriptor: d)
        }
        // The window's picture is what the multisampled buffer resolves into.
        if sampleCount > 1, let color = pass.colorAttachments[0], let picture = color.resolveTexture ?? color.texture {
            ownColor = fitting(ownColor, Renderer.colorFormat)
            color.texture = ownColor
            color.resolveTexture = picture
            color.storeAction = .multisampleResolve
        }
        ownDepth = fitting(ownDepth, Renderer.depthFormat)
        pass.depthAttachment.texture = ownDepth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        pass.stencilAttachment.texture = ownDepth
        pass.stencilAttachment.loadAction = .clear
        pass.stencilAttachment.clearStencil = 0
        pass.stencilAttachment.storeAction = .dontCare
    }

    /// Told the size of each frame's buffers and of the picture it draws, as it starts: for the tests.
    var onFrame: (((pass: CGSize, drawable: CGSize)) -> Void)?
    /// The view this renderer drew smaller; only it is sized here (a picture drawn for an export uses a view of its own).
    private weak var shrunkView: MTKView?

    private func fitDrawable(_ view: MTKView) {
        #if os(macOS)
        guard view.autoResizeDrawable || view === shrunkView else { return }
        let scale = CGFloat(view.screenScale)
        let full = CGSize(width: (view.bounds.width * scale).rounded(), height: (view.bounds.height * scale).rounded())
        guard full.width >= 1, full.height >= 1 else { return }
        let heavy = renderSettings.map { $0.physicalLight || $0.rayTraced || $0.printedLook } == true && sketchGrid == nil
            && jitter == .zero && captureHandler == nil && rawCaptureHandler == nil
        let now = traceClock()
        let sees = camera.projectionMatrix(aspect: Float(full.width / full.height)) * camera.viewMatrix()
        let want = motionResolution.size(full: full, camera: sees, heavy: heavy, now: now)
        if want == full {
            if !view.autoResizeDrawable {
                view.autoResizeDrawable = true
                view.drawableSize = full
                shrunkView = nil
            }
        } else if view.drawableSize != want {
            view.autoResizeDrawable = false
            view.drawableSize = want
            shrunkView = view
        }
        if let wait = motionResolution.restoreIn(full: full, drawn: want, now: now) { requestFrame(view, after: wait) }
        #endif
    }

    func draw(in view: MTKView) {
        fitDrawable(view)
        let size = view.drawableSize
        guard size.width >= 1, size.height >= 1,
              // (A copy: the view keeps its own until the next frame, and with it whatever buffers it was given.)
              let pass = view.currentRenderPassDescriptor?.copy() as? MTLRenderPassDescriptor, let drawable = view.currentDrawable,
              let cmd = queue.makeCommandBuffer() else { return }
        // The picture the window shows must be this size; when it is not yet (just resized), the next frame draws instead.
        guard drawable.texture.width == Int(size.width), drawable.texture.height == Int(size.height) else {
            requestFrame(view)
            return
        }
        fitPass(pass, to: size)
        if let onFrame, let t = pass.colorAttachments[0].texture {
            onFrame((pass: CGSize(width: t.width, height: t.height), drawable: size))
        }

        if idTexture == nil || idTexture!.width != Int(size.width) || idTexture!.height != Int(size.height) {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Uint, width: Int(size.width),
                                                             height: Int(size.height), mipmapped: false)
            if sampleCount > 1 {
                d.textureType = .type2DMultisample
                d.sampleCount = sampleCount
            }
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            idTexture = device.makeTexture(descriptor: d)
        }
        pass.colorAttachments[1].texture = idTexture
        pass.colorAttachments[1].loadAction = .clear
        // The IDs are only read back for a pick, and a multisampled buffer is costly to keep.
        pass.colorAttachments[1].storeAction = pickRequest == nil && sampleCount > 1 ? .dontCare : .store
        pass.colorAttachments[1].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        let aspect = Float(size.width / size.height)
        if (showGrid || showAxes) && sketchGrid == nil && renderSettings == nil { updateWorldGrid(viewSize: view.bounds.size) }
        // The print preview of the design view draws its own way, without the Render view; the Render view's printed look
        // draws the same print look inside the Render view, with its floor, light and effects.
        let renderPrinting = renderSettings?.printedLook == true && sketchGrid == nil && visualStyle.isShaded
        let printing = (printPreview || renderPrinting) && visualStyle.isShaded
        var look = visualStyle.isShaded && sketchGrid == nil && (!printing || renderPrinting) ? renderSettings : nil
        if matte != nil { look?.noise = 0; look?.bloom = 0; look?.vignette = 0 }
        // A photographed room puts the main light where its brightest part is, so the shadows agree with what shiny faces show.
        let environment = look.flatMap { prepareEnvironment($0) }
        let environmentTurn = look.flatMap { l in environment?.turn(puttingKeyAt: l.keyAzimuth) } ?? 0
        let mainLight = look.map { l in environment?.keyDirection(turned: environmentTurn) ?? l.lightDirection } ?? SIMD3(0, 0, 1)
        if let look { floorTones = (look.floorColor, look.floorShadowColor, look.backdropColor) }
        var uniforms = Uniforms(viewProj: camera.projectionMatrix(aspect: aspect) * camera.viewMatrix(),
                                eye: SIMD4(camera.eye, 1), viewport: SIMD2(Float(size.width), Float(size.height)),
                                hovered: hovered, selectedCount: UInt32(min(selected.count, 256)),
                                faceColor: palette.face, faceHoverColor: palette.faceHover,
                                faceSelectedColor: palette.faceSelected, regionColor: palette.region,
                                wholeBodies: wholeBodies ? 1 : 0,
                                printLayer: printLayer, printNozzle: printNozzle)
        uniforms.evenLight = sketchGrid != nil ? 1 : 0
        if renderPrinting {
            let style = renderPrint
            uniforms.printLayer = style.layer
            uniforms.printNozzle = style.lineWidth
            uniforms.printStyle = SIMD4(style.top.rawValue, style.seam == .none ? 0 : style.seam == .random ? 2 : 1, Float(style.walls), 0)
            // The seam's ray runs from the middle of the part: to its back left corner (aligned), or straight back (+Y).
            if let b = sceneBounds {
                let middle = SIMD2((b.min.x + b.max.x) / 2, (b.min.y + b.max.y) / 2)
                let toward = style.seam == .back ? SIMD2(middle.x, b.max.y) : SIMD2(b.min.x, b.max.y)
                let d = simd_length(toward - middle) > 1e-3 ? simd_normalize(toward - middle) : SIMD2<Float>(0, 1)
                uniforms.printSeam = SIMD4(middle.x, middle.y, d.x, d.y)
            } else if style.seam != .random {
                uniforms.printStyle.y = 0
            }
        }
        if let look, let environment { applyEnvironment(environment, look, turn: environmentTurn, key: mainLight, to: &uniforms) }
        if let c = matte ?? (look != nil ? floorTones.backdrop : nil) {
            pass.colorAttachments[0].clearColor = MTLClearColor(red: Double(c.x), green: Double(c.y), blue: Double(c.z), alpha: 1)
        }
        var shadowing = false
        if let look {
            uniforms.lightDir = SIMD4(mainLight, Float(look.brightness))
            uniforms.renderParams = SIMD4(1, Float(look.ambient), 0, look.reflectionStrength)
            if let b = sceneBounds {
                uniforms.sceneCenter = SIMD4((b.min + b.max) * 0.5, max(simd_length(b.max - b.min), 20) * 1.2)
            }
            if look.shadows, let b = sceneBounds, !bodies.isEmpty {
                let light = Self.lightProjection(toward: mainLight, lo: b.min, hi: b.max)
                uniforms.lightViewProj = light.matrix
                uniforms.shadowParams = SIMD4(1, look.lightWidth, 0, light.depth)
                uniforms.shadowExtent = SIMD4(light.extent.x, light.extent.y, max(light.extent.x, light.extent.y) / Float(Self.shadowMapSize),
                                              max(b.max.z - b.min.z, 10) * 0.8)
                shadowing = true
            } else {
                uniforms.shadowExtent.w = max((sceneBounds.map { $0.max.z - $0.min.z } ?? 0), 10) * 0.8
            }
        }
        // The everyday view's studio look. Its shadow and dark corners are left out where the part is cut open.
        let studio = studioLook && look == nil && renderSettings == nil && !printing && visualStyle.isShaded && sketchGrid == nil && matte == nil
        var studioOcclusion = false, studioShadow = false
        if studio {
            uniforms.satin = 1
            if let b = sceneBounds, !bodies.isEmpty {
                let part = max(simd_length(b.max - b.min), 20)
                uniforms.sceneCenter = SIMD4((b.min + b.max) * 0.5, part)
                if sectionPlane == nil, sketchSlice == nil, size.width >= 16, size.height >= 16 {
                    studioOcclusion = true
                    uniforms.look2 = SIMD4(0.6, part * 0.06, 16, 0)
                    studioShadow = !camera.isBelowGround && overlay.bedPlateCount == 0
                }
            }
        }
        let forward = camera.forward
        uniforms.viewDir = SIMD4(forward.x, forward.y, forward.z, camera.orthographic ? 1 : 0)
        uniforms.cameraRight = SIMD4(camera.right, 0)
        uniforms.cameraUp = SIMD4(camera.up, 0)
        if jitter != .zero {  // an exported render is made of several pictures, each shifted by a part of a pixel
            let shift = simd_float4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(jitter.x, jitter.y, 0, 1)))
            uniforms.viewProj = shift * uniforms.viewProj
        }
        uniforms.invViewProj = uniforms.viewProj.inverse
        uniforms.look3.y = frameNumber
        var cutPlane = sectionPlane
        if cutPlane == nil, let s = sketchSlice {
            // The side of the sketch plane the camera is on goes; a hair of room keeps a face lying in the plane.
            let n = simd_dot(camera.eye - s.origin, s.normal) < 0 ? -s.normal : s.normal
            cutPlane = SIMD4(n.x, n.y, n.z, simd_dot(n, s.origin) + 0.01)
        }
        let sectioning = cutPlane != nil
        let cuttingShaded = sectioning && (printing || visualStyle.isShaded)
        if let plane = cutPlane {
            uniforms.clipPlane = plane
            uniforms.clipOn = 1
        }
        let clipStyle: UInt32 = sectioning ? DrawStyle.clipped : 0
        let tints = bodies.indices.map { Self.tint(bodyColors[safe: $0].flatMap { $0 }, palette: palette) }
        // Materials show in the Render view only, and not in the section analysis or the design view's print preview, which
        // draw their own way. A printed body is solid: glass (a translucent filament) is drawn as plastic there.
        let materialsShown = look != nil && !sectioning
        // The printed look draws a body's real beads once its slice is ready (not in the section analysis, which cuts solids).
        refreshBeads()
        refreshBeadGroups()
        let beaded: [Bool] = bodies.indices.map { renderPrinting && !sectioning && bodies[$0].beadVertices != nil }
        // A translucent filament stays glass when its beads are drawn: their walls show the infill through them.
        let materials: [UInt32] = bodies.indices.map { i -> UInt32 in
            guard materialsShown else { return 0 }
            let m = bodyMaterials[safe: i] ?? 0
            return printing && m == 2 && !beaded[i] ? 4 : m
        }
        // See-through bodies (the Appearance panel's Opacity): in the plain shaded view and the Render view, not in the section
        // analysis or the print preview, which draw their own way.
        let seeThrough = !sectioning && !printing && (look != nil || visualStyle.isShaded)
        let opacities: [Float] = bodies.indices.map { seeThrough ? min(max(bodyOpacity[safe: $0] ?? 1, 0.05), 1) : 1 }
        refreshFaceGroups()
        // The bodies' own faces: what the reflection in the floor shows (blurred, the beads would cost many passes and add nothing).
        let facePieces: [[FacePiece]] = bodies.indices.map {
            self.pieces(of: $0, tint: tints[$0], material: materials[$0], roughness: bodyRoughness[safe: $0] ?? -1,
                        opacity: opacities[$0], materialsShown: materialsShown)
        }
        // And what everything else draws: the beads in place of the faces of a body that has them, so its shadow, depth,
        // occlusion and picking are the beads' too.
        let pieces: [[FacePiece]] = bodies.indices.map { i in
            guard beaded[i] else { return facePieces[i] }
            return beadPieces(of: i, tint: tints[i], material: materials[i], roughness: bodyRoughness[safe: i] ?? -1) ?? facePieces[i]
        }
        // A body printed in a solid filament has its own smooth faces drawn under its beads (see `drawBeadDepth`).
        let smoothUnderBeads: [Bool] = bodies.indices.map {
            beaded[$0] && materials[$0] != 2 && opacities[$0] >= 0.999 && pieces[$0].first?.beside != nil
        }
        let anyGlass = pieces.contains { $0.contains { $0.material == 2 } }
        let ghosting = opacities.contains { $0 < 0.999 }
        // The Render view's finer lighting and effects: the room, the occlusion and contact shadows (which read the depth the
        // camera sees), the glass, and whether the picture is made apart to be touched up.
        var cameraDepth = false, refractingGlass = false, postPath = false
        if let look {
            let room = look.environment.colors
            uniforms.envZenith = SIMD4(room.zenith, room.strips)
            uniforms.envSky = SIMD4(room.skyHorizon, room.key)
            uniforms.envGroundA = SIMD4(room.groundHorizon, 0)
            uniforms.envGroundB = SIMD4(room.groundDown, 0)
            uniforms.envTint = SIMD4(room.tint, 0)
            uniforms.look1 = SIMD4(look.physicalLight ? 1 : 0, look.exposureScale, look.physicalLight ? Float(look.softbox) : 0, Float(look.finish))
            let floor = floorParams(look)
            uniforms.floorLit = floor.lit
            uniforms.floorShadow = SIMD4(floor.shadowed.x, floor.shadowed.y, floor.shadowed.z, floor.backdrop.w)
            uniforms.floorBack = SIMD4(floor.backdrop.x, floor.backdrop.y, floor.backdrop.z, 0)
            uniforms.floorCenter = SIMD4(floor.centerHalf.x, floor.centerHalf.y, floorHeight, 0)
            let part = max(sceneBounds.map { simd_length($0.max - $0.min) } ?? 100, 20)
            refractingGlass = look.refraction && look.physicalLight && anyGlass && !sectioning
            cameraDepth = !sectioning && !bodies.isEmpty && size.width >= 16 && size.height >= 16
                && (look.occlusion > 0.005 || look.contactShadows > 0.005 || look.depthOfField > 0.005 || refractingGlass)
            if cameraDepth {
                uniforms.look2 = SIMD4(Float(look.occlusion), part * Float(look.occlusionRadius) * 0.25, look.occlusion > 0.7 ? 24 : 16,
                                       Float(look.contactShadows))
                uniforms.look3.x = part * 0.05
                uniforms.look3.z = refractingGlass ? 1 : 0
            }
            postPath = look.usesPostEffects && !sectioning && size.width >= 16 && size.height >= 16
                && prepareSceneTargets(Int(size.width), Int(size.height))
        }
        // The Ray Traced quality: path traced once the view has been still a moment, the raster (Studio) picture while it moves.
        // A traced frame needs none of the raster's shadow map, occlusion or reflection passes.
        var traced: (tracer: PathTracer, frame: PathTracer.Frame, pass: MTLCommandBuffer?)?
        if let look, look.rayTraced, !sectioning, !bodies.isEmpty, size.width >= 16, size.height >= 16,
           prepareSceneTargets(Int(size.width), Int(size.height)), let tracer = makePathTracer() {
            traced = traceFrame(tracer, look: look, environment: environment, turn: environmentTurn, uniforms: uniforms, size: size,
                                pieces: pieces, beaded: beaded, printing: renderPrinting, view: view)
        }
        let tracing = traced != nil
        if tracing {
            shadowing = false
            cameraDepth = false
        } else if traceStatus != nil, traceExport?.job == nil {
            let active = look?.rayTraced == true
            MainActor.assumeIsolated {
                if traceStatus?.active != active || traceStatus?.samples != 0 { traceStatus?.active = active; traceStatus?.samples = 0 }
            }
        }
        var sel = Array(selected.prefix(256))
        let group = Array(hoverGroup.prefix(256))
        sel += group  // after the selected ids, which are the first `selectedCount`
        uniforms.hoverGroupCount = UInt32(group.count)
        if sel.isEmpty { sel = [0] }
        let scale = view.pixelScale * palette.lineScale

        // The shadow map, the depth the camera sees and the occlusion take the bodies' faces even where beads are drawn: they
        // are as big as the part, not as a bead, and a million bead triangles in every one of them would cost more than the
        // frame has (the beads lie on the faces to within a fraction of a layer).
        if shadowing { drawShadowMap(cmd, &uniforms, pieces: facePieces) }
        if studioShadow, let b = sceneBounds { refreshGroundShadow(cmd, uniforms, pieces: facePieces, bounds: (b.min, b.max)) }
        if cameraDepth { drawCameraDepth(cmd, uniforms, size: size, pieces: facePieces, glass: refractingGlass, blurred: (look?.depthOfField ?? 0) > 0.005) }
        // How the depth blur of the picture softens the edges over it (see edgeBlurFragment): as compositeFragment does, or as the lens of the
        // traced picture (see traceSettings). Nil without a blur or without edges: they are then drawn straight onto the picture.
        var edgeBlur: PostParams?
        if let look, look.showEdges, look.depthOfField > 0.005, !printing, visualStyle != .shaded, tracing || (postPath && cameraDepth) {
            let middle = focusPoint ?? sceneBounds.map { ($0.min + $0.max) * 0.5 } ?? .zero
            let focus = max(simd_dot(middle - camera.eye, camera.forward), 1), strength = Float(look.depthOfField)
            if tracing {
                let height = Float(size.height), zoom = camera.projectionMatrix(aspect: Float(size.width / size.height))[1][1]
                edgeBlur = PostParams(effects: SIMD4(strength * 0.012 * zoom * height / 2, height / 8, camera.orthographic ? 0 : 1, focus))
                drawCameraDepth(cmd, uniforms, size: size, pieces: facePieces, glass: false, blurred: true)
            } else {
                let part = max(sceneBounds.map { simd_length($0.max - $0.min) } ?? 100, 20), most = strength * 7 * view.pixelScale
                edgeBlur = PostParams(effects: SIMD4(most / max(part * 0.8, 1), most, 0, focus))
            }
        }
        let occluding = studioOcclusion || cameraDepth && (look?.occlusion ?? 0) > 0.005
        if occluding {
            // Half the size each way for the studio look: a quarter of the work, and the shading puts it back together (renderShading).
            let small = CGSize(width: (size.width / 2).rounded(.up), height: (size.height / 2).rounded(.up))
            var u = uniforms
            if studioOcclusion { u.viewport = SIMD2(Float(small.width), Float(small.height)) }
            drawOcclusion(cmd, u, size: studioOcclusion ? small : size, pieces: facePieces, floor: matte == nil ? look : nil)
        }
        // A reflection with blur is made in its own passes first; without, it is drawn straight into the view.
        let blurredReflection = look.map { $0.reflectionStrength > 0 && $0.reflectionBlur > 0.02 && !sectioning && !bodies.isEmpty
                                          && !camera.isBelowGround && matte == nil && !tracing } ?? false
        if blurredReflection, let look {
            drawBlurredReflection(cmd, uniforms, strength: look.reflectionStrength, blur: Float(look.reflectionBlur), size: size,
                                  pieces: facePieces, shadowing: shadowing)
        }
        // With the finishing touches the picture (floor, bodies, glass) is drawn apart first, then laid into the view.
        var enc: MTLRenderCommandEncoder
        // A traced picture is the path tracer's accumulation turned into `sceneColor`, then given the same glow as the raster one.
        let floorLuma = floorTones.lit.x * 0.3 + floorTones.lit.y * 0.59 + floorTones.lit.z * 0.11
        let glowThreshold = min(max(floorLuma + 0.03, 0.7), 0.98)  // only what is brighter than the floor glows
        if let traced, let look, let sceneColor {
            traced.tracer.resolve(traced.frame, into: sceneColor, on: cmd, denoise: look.denoise && traceExport?.preview != false)
            if look.bloom > 0.005 { drawGlow(cmd, threshold: glowThreshold) }
            let edges = edgeBlur == nil ? nil : edgeLayerPass()
            if edges == nil { edgeBlur = nil }
            guard let main = cmd.makeRenderCommandEncoder(descriptor: edges ?? pass) else { return }
            enc = main
        } else if postPath, look != nil, let scene = cmd.makeRenderCommandEncoder(descriptor: sceneRenderPass(clear: matte ?? floorTones.backdrop)) {
            enc = scene
        } else {
            postPath = false
            guard let main = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
            enc = main
        }
        func bindState() {
            enc.setFragmentTexture(shadowing ? shadowMap : emptyShadowMap, index: 1)
            enc.setFragmentTexture(cameraDepth ? viewDepth : studioOcclusion ? occlusionDepth : emptyShadowMap, index: 3)
            enc.setFragmentTexture(refractingGlass ? glassBackDepth : emptyShadowMap, index: 4)
            enc.setFragmentTexture(occluding ? occlusionMap : emptyOcclusion, index: 5)
            enc.setFragmentTexture(studioOcclusion ? occlusionNormals : emptyOcclusion, index: 9)
            bindEnvironment(enc)
            enc.setDepthStencilState(depthState)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.setVertexBytes(&sel, length: MemoryLayout<UInt32>.stride * sel.count, index: 2)  // selected edges draw thicker
            enc.setFragmentBytes(&sel, length: MemoryLayout<UInt32>.stride * sel.count, index: 2)
            enc.setCullMode(.none)
            enc.setStencilReferenceValue(1)
        }
        bindState()
        if studio, palette.lineScale <= 1 {  // with Increase Contrast the background stays plain
            var colors = (palette.background, palette.backgroundTop)
            enc.setRenderPipelineState(backdropPipeline)
            enc.setDepthStencilState(overEverythingDepthState)
            enc.setFragmentBytes(&colors, length: MemoryLayout<(SIMD4<Float>, SIMD4<Float>)>.stride, index: 3)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.setDepthStencilState(depthState)
        }
        let style = printing || (look != nil && look?.showEdges == false) ? VisualStyle.shaded : visualStyle
        /// Faces: shaded, or in the wireframe styles flat in the background colour (hiding what's
        /// behind them) with hover and selection as a light wash. Wireframe draws them later, unseen.
        /// Glass is left to its own pass after the floor (`glassOnly`), unless `withGlass` (the reflection draws it too).
        /// Beads are closed tubes, so the far half of each never shows and is not drawn (BeadMesh turns every outward triangle
        /// counter-clockwise).
        func cullBeads(_ on: Bool) {
            enc.setFrontFacing(.counterClockwise)
            enc.setCullMode(on ? .back : .none)
        }
        /// The solid beads' depth, before they are lit. The bead shader can discard (it is the faces' shader), which keeps the
        /// GPU from dropping hidden pixels by itself; layers of beads lie behind one another, and lighting each would cost several
        /// times the frame. With their depth in place first, only the bead seen at each pixel is lit (see `drawFaces`).
        func drawBeadDepth() {
            guard beaded.contains(true) else { return }
            // Under solid beads, the body's own smooth faces: what shows where the beads lie too near together to draw (far off,
            // or seen at a low angle), and through the gaps between them. The beads are drawn a little nearer than they lie
            // (beadVertex), so the faces never hide one.
            enc.setRenderPipelineState(facePipeline)
            enc.setDepthStencilState(depthState)
            for i in bodies.indices where smoothUnderBeads[i] {
                for piece in facePieces[i] {
                    // In the colours its beads have, and the body's filament.
                    var params = DrawParams(color: piece.tint.face, hoverColor: piece.tint.faceHover, selectColor: piece.tint.faceSelected,
                                            thickness: 0, depthBias: 0, pickable: 1, style: 0, material: materials[i],
                                            roughness: bodyRoughness[safe: i] ?? -1)
                    enc.setVertexBuffer(piece.vertices, offset: 0, index: 0)
                    enc.setFragmentBytes(&params, length: MemoryLayout<DrawParams>.stride, index: 3)
                    enc.drawIndexedPrimitives(type: .triangle, indexCount: piece.count, indexType: .uint32,
                                              indexBuffer: piece.buffer, indexBufferOffset: piece.start * 4)
                }
            }
            enc.setRenderPipelineState(beadDepthPipeline)
            enc.setDepthStencilState(depthState)
            cullBeads(true)
            for bodyPieces in pieces {
                for piece in bodyPieces where piece.beside != nil && piece.material != 2 {
                    enc.setVertexBuffer(piece.vertices, offset: 0, index: 0)
                    enc.setVertexBuffer(piece.beside, offset: 0, index: 5)
                    enc.drawIndexedPrimitives(type: .triangle, indexCount: piece.count, indexType: .uint32,
                                              indexBuffer: piece.buffer, indexBufferOffset: piece.start * 4)
                }
            }
            cullBeads(false)
        }
        /// `faces`: the bodies' own faces even where beads are drawn (the reflection).
        func drawFaces(_ pipeline: MTLRenderPipelineState, wireframe: Bool, capsOnly: Bool = false,
                       glassOnly: Bool = false, withGlass: Bool = false, glassSide: UInt32 = 0, faces: Bool = false) {
            enc.setRenderPipelineState(pipeline)
            let bg = palette.background
            // Beads are lit by their own shaders, which read what lies beside them; passes that only want depth or ids keep theirs.
            let beadPipeline: MTLRenderPipelineState? = pipeline === facePipeline || pipeline === wholeFacePipeline
                || pipeline === printFacePipeline ? self.beadPipeline
                : pipeline === glassPipeline ? beadGlassPipeline : nil
            for (i, b) in bodies.enumerated() {
                guard b.faces != nil, b.indices != nil, !isStressed(i) else { continue }
                // The print look's own triangles go only to its own pipelines; the other passes (shadow, reflection, the ids under
                // the finished picture) take the plain faces. A body with beads draws them instead.
                let plain = printing && notPrinted[safe: i] == true
                if printing && !plain && !wireframe && !(beaded[i] && !faces) && (pipeline === printFacePipeline || pipeline === sectionPrintPipeline) {
                    if glassOnly { continue }
                    if b.printFaces == nil, b.printVertexCount == 0 { makePrintFaces(of: i) }
                    guard let printFaces = bodies[i].printFaces else { continue }
                    enc.setVertexBuffer(printFaces, offset: 0, index: 0)
                    enc.setFragmentBuffer(bodies[i].printCorners, offset: 0, index: 4)
                    // Each colour it prints in on its own; the filament is one kind, so the material stays the body's.
                    let runs = b.groupIndices == nil ? [FaceGroup(start: 0, count: bodies[i].printVertexCount, kind: .init())] : b.groups
                    for run in runs {
                        let t = tint(of: run, body: tints[i])
                        var params = DrawParams(color: t.face, hoverColor: t.faceHover, selectColor: t.faceSelected,
                                                thickness: 0, depthBias: 0, pickable: 1, style: capsOnly ? DrawStyle.capsOnly : 0,
                                                radius: capsOnly ? Float(i) : 0,  // which part: how its cut face is hatched
                                                material: materials[i], roughness: materialsShown ? bodyRoughness[safe: i] ?? -1 : -1)
                        enc.setFragmentBytes(&params, length: MemoryLayout<DrawParams>.stride, index: 3)
                        enc.drawPrimitives(type: .triangle, vertexStart: run.start, vertexCount: run.count)
                    }
                    continue
                }
                for piece in (faces ? facePieces : pieces)[i] {
                    let glass = piece.material == 2 || opacities[i] < 0.999  // see-through bodies take the glass passes
                    if glass ? !(glassOnly || withGlass) : glassOnly { continue }
                    enc.setVertexBuffer(piece.vertices, offset: 0, index: 0)
                    var own = piece.beside != nil && !wireframe ? beadPipeline : nil
                    // Only beads with the smooth face under them give way to it.
                    if own === self.beadPipeline, !smoothUnderBeads[i] { own = beadPlainPipeline }
                    // Solid beads are lit only where their depth, drawn first (`drawBeadDepth`), says they show: the depth is
                    // tested but not written again, so the GPU drops the hidden ones before lighting them.
                    let solidBead = own === self.beadPipeline || own === beadPlainPipeline
                    // The print pipelines take triangles of their own, which a body that isn't printed has none of.
                    if own == nil, plain, pipeline === printFacePipeline || pipeline === sectionPrintPipeline {
                        own = pipeline === sectionPrintPipeline ? sectionFacePipeline : wholeFacePipeline
                    }
                    if let own {
                        enc.setRenderPipelineState(own)
                        enc.setVertexBuffer(piece.beside, offset: 0, index: 5)
                        if solidBead { cullBeads(true); enc.setDepthStencilState(noWriteDepthState) }
                    }
                    defer {
                        if own != nil { enc.setRenderPipelineState(pipeline) }
                        if solidBead { cullBeads(false); enc.setDepthStencilState(depthState) }
                    }
                    let t = piece.tint
                    var params = wireframe
                        ? DrawParams(color: bg, hoverColor: simd_mix(bg, t.faceHover, SIMD4(repeating: 0.3)),
                                     selectColor: simd_mix(bg, t.faceSelected, SIMD4(repeating: 0.45)),
                                     thickness: 0, depthBias: 0, pickable: 1, style: DrawStyle.flat)
                        : DrawParams(color: t.face, hoverColor: t.faceHover, selectColor: t.faceSelected,
                                     thickness: 0, depthBias: 0, pickable: 1, style: (capsOnly ? DrawStyle.capsOnly : 0) | glassSide,
                                     radius: capsOnly ? Float(i) : 0,
                                     material: piece.material, roughness: piece.roughness)
                    // The shader reads a see-through body's opacity from here. A solid is drawn in two layers (its far wall, then its near wall),
                    // each blended with this alpha, so each takes 1 - sqrt(1 - opacity): what lies behind then shows through by exactly
                    // 1 - opacity (a body at 97 % lets 3 % of the grid through, not 0.1 %).
                    if opacities[i] < 0.999 { params.color.w = 1 - (1 - opacities[i]).squareRoot() }
                    enc.setFragmentBytes(&params, length: MemoryLayout<DrawParams>.stride, index: 3)
                    enc.drawIndexedPrimitives(type: .triangle, indexCount: piece.count, indexType: .uint32,
                                              indexBuffer: piece.buffer, indexBufferOffset: piece.start * 4)
                }
            }
        }
        /// The floor, its reflection and the glass: what the Render view draws over the bodies (see `drawFaces`).
        func drawRenderScene(_ look: RenderSettings) {
            if !camera.isBelowGround && matte == nil {
                drawFloor(enc, look)
                if blurredReflection {
                    enc.setRenderPipelineState(blurCompositePipeline)
                    enc.setFragmentTexture(reflectionTexture, index: 2)
                    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                } else if look.reflectionStrength > 0, !sectioning, !bodies.isEmpty {
                    // The bodies again, upside down under the floor, over it where nothing stands in their way.
                    var mirrored = uniforms
                    mirrored.viewProj = uniforms.viewProj * mirrorMatrix()
                    mirrored.eye.z = 2 * floorHeight - mirrored.eye.z
                    mirrored.viewDir.z = -mirrored.viewDir.z
                    mirrored.clipPlane = SIMD4(0, 0, -1, -floorHeight)  // what stands below the floor is not reflected
                    mirrored.clipOn = 1
                    mirrored.renderParams.z = 1
                    enc.setVertexBytes(&mirrored, length: MemoryLayout<Uniforms>.stride, index: 1)
                    enc.setFragmentBytes(&mirrored, length: MemoryLayout<Uniforms>.stride, index: 1)
                    enc.setDepthStencilState(depthState)
                    drawFaces(reflectDepthPipeline, wireframe: false, withGlass: true, faces: true)
                    enc.setDepthStencilState(noWriteDepthState)
                    drawFaces(reflectPipeline, wireframe: false, withGlass: true, faces: true)
                    enc.setDepthStencilState(depthState)
                    enc.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
                    enc.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
                }
            }
            // Glass, over the floor and what stands behind it: the far wall, then a depth pass, so only the nearest surface is blended over it.
            if anyGlass || ghosting {
                enc.setDepthStencilState(noWriteDepthState)
                // Where glass touches another body (a peg on a face, a lid on a base) the glass's far-side face lies exactly on that
                // body's surface; both then claim the pixels at random (z-fighting) and shimmer through as bright crescents. A little bias
                // pushes the far-side faces behind whatever they touch.
                enc.setDepthBias(Self.glassContactBias, slopeScale: 2, clamp: 0)
                drawFaces(glassPipeline, wireframe: false, glassOnly: true, glassSide: DrawStyle.glassBack)
                enc.setDepthBias(0, slopeScale: 0, clamp: 0)
                enc.setDepthStencilState(depthState)
                drawFaces(faceIDPipeline, wireframe: false, glassOnly: true)
                enc.setDepthStencilState(noWriteDepthState)
                drawFaces(glassPipeline, wireframe: false, glassOnly: true, glassSide: DrawStyle.glassFront)
                enc.setDepthStencilState(depthState)
            }
        }
        /// See-through bodies, after the solid ones: the far side first, then (still without writing depth, so what is
        /// behind stays visible to the edges drawn later) their ids for picking, then the near side.
        func drawGhosts() {
            enc.setDepthStencilState(noWriteDepthState)
            enc.setDepthBias(Self.glassContactBias, slopeScale: 2, clamp: 0)
            drawFaces(glassPipeline, wireframe: false, glassOnly: true, glassSide: DrawStyle.glassBack)
            enc.setDepthBias(0, slopeScale: 0, clamp: 0)
            drawFaces(faceIDPipeline, wireframe: false, glassOnly: true)
            drawFaces(glassPipeline, wireframe: false, glassOnly: true, glassSide: DrawStyle.glassFront)
            enc.setDepthStencilState(depthState)
        }
        // The ground grid is drawn first when bodies are see-through, so they blend over it (it does not write depth, so drawn
        // after them it would show through at full strength).
        let gridBeforeGhosts = ghosting && !sectioning && !printing && visualStyle.isShaded && look == nil && sketchGrid == nil
            && showGrid && matte == nil && worldGrid != nil
        /// The edges on a layer of their own, in the pass now open, and smaller copies of it for the blur to read.
        func drawEdgeLayer() {
            let p = palette, bias = camera.depthBiasScale * 2.5
            enc.setDepthStencilState(depthState)
            drawFaces(idPipeline, wireframe: false, withGlass: true, faces: true)  // what hides them
            func lines(_ i: Int, _ color: SIMD4<Float>, _ thickness: Float, _ style: UInt32) {
                guard let buffer = bodies[i].segments, bodies[i].segmentCount > 0 else { return }
                var line = DrawParams(color: color, hoverColor: color, selectColor: color, thickness: thickness * scale, depthBias: 0.0004 * bias,
                                      pickable: 0, style: style)
                enc.setRenderPipelineState(decorationPipeline)
                enc.setVertexBuffer(buffer, offset: 0, index: 0)
                enc.setVertexBytes(&line, length: MemoryLayout<DrawParams>.stride, index: 3)
                enc.setFragmentBytes(&line, length: MemoryLayout<DrawParams>.stride, index: 3)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: bodies[i].segmentCount)
            }
            if style.showsHiddenEdges {
                enc.setDepthStencilState(hiddenDepthState)
                for i in bodies.indices where !isStressed(i) { lines(i, Self.hiddenEdgeColor(over: style.isShaded ? tints[i].face : p.background), 1.2, DrawStyle.dashed) }
            }
            enc.setDepthStencilState(style == .wireframe ? overEverythingDepthState : depthState)
            for i in bodies.indices where !isStressed(i) { lines(i, style.isShaded ? p.edge : p.wireEdge, 0.8, 0) }
            enc.endEncoding()
            if let edgeLayer, let blit = cmd.makeBlitCommandEncoder() {
                blit.generateMipmaps(for: edgeLayer)
                blit.endEncoding()
            }
        }
        if tracing, edgeBlur != nil {
            drawEdgeLayer()
            guard let main = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
            enc = main
            bindState()
        }
        if tracing, let look {
            // The traced picture laid into the view with the glow and darker corners (its depth of field is the lens's own), and
            // the bodies' depth and IDs (no colour) for the edges, picking and everything drawn over.
            let part = max(sceneBounds.map { simd_length($0.max - $0.min) } ?? 100, 20)
            var post = PostParams(effects: SIMD4(Float(look.bloom), Float(look.vignette), 0, 1),
                                  scene: SIMD4(part, view.pixelScale, glowThreshold, 0), step: .zero)
            enc.setRenderPipelineState(compositePipeline)
            enc.setDepthStencilState(overEverythingDepthState)
            enc.setFragmentBytes(&post, length: MemoryLayout<PostParams>.stride, index: 3)
            enc.setFragmentTexture(sceneColor, index: 0)
            enc.setFragmentTexture(glow[0], index: 1)
            enc.setFragmentTexture(glow[2], index: 2)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.setDepthStencilState(depthState)
            drawFaces(idPipeline, wireframe: false, withGlass: true, faces: true)
        } else if postPath, let look {
            // The picture apart: bodies, floor, reflection, glass. Then the glow made from it, and a new pass into the view
            // that lays it in, with blur, glow and darker corners, and draws the bodies' depth and IDs (no colour) for the
            // edges, picking and everything drawn over.
            drawBeadDepth()
            drawFaces(printing ? printFacePipeline : sectioning ? facePipeline : wholeFacePipeline, wireframe: false)
            drawRenderScene(look)
            enc.endEncoding()
            let part = max(sceneBounds.map { simd_length($0.max - $0.min) } ?? 100, 20)
            let threshold = glowThreshold
            if look.bloom > 0.005 { drawGlow(cmd, threshold: threshold) }
            if edgeBlur != nil {
                if let layer = edgeLayerPass().flatMap({ cmd.makeRenderCommandEncoder(descriptor: $0) }) {
                    enc = layer
                    bindState()
                    drawEdgeLayer()
                } else {
                    edgeBlur = nil
                }
            }
            guard let main = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
            enc = main
            bindState()
            let middle = focusPoint ?? sceneBounds.map { ($0.min + $0.max) * 0.5 } ?? .zero
            var post = PostParams(effects: SIMD4(Float(look.bloom), Float(look.vignette), cameraDepth ? Float(look.depthOfField) : 0,
                                                 max(simd_dot(middle - camera.eye, camera.forward), 1)),
                                  scene: SIMD4(part, view.pixelScale, threshold, 0), step: .zero)
            enc.setRenderPipelineState(compositePipeline)
            enc.setDepthStencilState(overEverythingDepthState)
            enc.setFragmentBytes(&post, length: MemoryLayout<PostParams>.stride, index: 3)
            enc.setFragmentTexture(sceneColor, index: 0)
            enc.setFragmentTexture(glow[0], index: 1)
            enc.setFragmentTexture(glow[2], index: 2)
            if cameraDepth, look.depthOfField > 0.005 { enc.setFragmentTexture(blurDepth, index: 3) }
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.setDepthStencilState(depthState)
            drawFaces(idPipeline, wireframe: false, withGlass: true, faces: true)  // the ids and depth for picking and the edges
        } else if style != .wireframe {
            let cutting = sectioning && style.isShaded
            let pipeline = printing ? (cutting ? sectionPrintPipeline : printFacePipeline) : (cutting ? sectionFacePipeline : sectioning ? facePipeline : wholeFacePipeline)
            if style.isShaded { drawBeadDepth() }
            drawFaces(pipeline, wireframe: !style.isShaded)
            if style.isShaded, let s = supportBuffers {
                let c = Self.supportColor
                var params = DrawParams(color: c, hoverColor: c, selectColor: c, thickness: 0, depthBias: 0, pickable: 0)
                enc.setRenderPipelineState(sectioning ? cutSupportPipeline : supportPipeline)
                enc.setVertexBuffer(s.vertices, offset: 0, index: 0)
                enc.setFragmentBytes(&params, length: MemoryLayout<DrawParams>.stride, index: 3)
                enc.drawIndexedPrimitives(type: .triangle, indexCount: s.count, indexType: .uint32, indexBuffer: s.indices, indexBufferOffset: 0)
            }
            if studioShadow, let made = groundShadow {
                var params = FloorParams(centerHalf: made.floor, lit: .zero, backdrop: .zero, shadowed: SIMD4(0, 0, 0, palette.groundShadow))
                enc.setRenderPipelineState(groundShadowPipeline)
                enc.setFragmentTexture(made.picture, index: 8)
                enc.setDepthStencilState(noWriteDepthState)
                enc.setVertexBytes(&params, length: MemoryLayout<FloorParams>.stride, index: 3)
                enc.setFragmentBytes(&params, length: MemoryLayout<FloorParams>.stride, index: 3)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                enc.setDepthStencilState(depthState)
            }
            if ghosting && look == nil && !cutting && !printing && style.isShaded && !gridBeforeGhosts { drawGhosts() }
            if cutting {
                // The cut faces, after every body's other faces, so only those nothing nearer hides are marked.
                // Looking into a body that touches another, the far wall the cut face sits on is also the neighbour's
                // face. Pulled a little toward the camera, the cut face wins that tie instead of fighting it pixel by pixel.
                enc.setDepthStencilState(capState)
                enc.setDepthBias(-8, slopeScale: 0, clamp: 0)
                drawFaces(pipeline, wireframe: false, capsOnly: true)
                enc.setDepthBias(0, slopeScale: 0, clamp: 0)
                enc.setDepthStencilState(depthState)
            }
        }

        // The stress test: the tested body's surface coloured by how hard it is worked, bent when asked. It takes clicks
        // as the body's faces would.
        if let stress = stressBuffer, stressCount > 0, style != .wireframe {
            var bend = stressBendScale
            enc.setRenderPipelineState(stressPipeline)
            enc.setVertexBuffer(stress, offset: 0, index: 0)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.setFragmentBytes(&sel, length: MemoryLayout<UInt32>.stride * sel.count, index: 2)  // picked faces show paler
            enc.setVertexBytes(&bend, length: MemoryLayout<Float>.stride, index: 3)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: stressCount)
        }

        // Depth bias per layer, as a fraction of the view depth (0.001 ≈ 0.2 mm at the default zoom).
        let biasScale = camera.depthBiasScale * 2.5

        // Reference images, over the faces they lie on but under the grid and everything drawn in the
        // sketch. They don't write depth or the ID buffer, so picking and sketching see right through them.
        if !overlay.images.isEmpty {
            enc.setRenderPipelineState(imagePipeline)
            enc.setDepthStencilState(noWriteDepthState)
            let forward = camera.forward
            func depth(_ d: ImageDraw) -> Float { d.corners.reduce(0) { $0 + simd_dot($1, forward) } }
            for (draw, texture) in overlay.images.sorted(by: { depth($0.draw) > depth($1.draw) }) {  // farthest first
                func corner(_ i: Int) -> SIMD4<Float> { SIMD4(draw.corners[i], 1) }
                var params = ImageParams(corners: (corner(0), corner(1), corner(2), corner(3)), opacity: draw.opacity,
                                         depthBias: 0.00003 * biasScale)
                enc.setVertexBytes(&params, length: MemoryLayout<ImageParams>.stride, index: 3)
                enc.setFragmentBytes(&params, length: MemoryLayout<ImageParams>.stride, index: 3)
                enc.setFragmentTexture(texture, index: 0)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
            enc.setDepthStencilState(depthState)
        }
        func segments(_ buffer: MTLBuffer?, _ count: Int, _ params: DrawParams, pipeline: MTLRenderPipelineState? = nil) {
            guard let buffer, count > 0 else { return }
            var p = params
            p.depthBias *= biasScale
            enc.setRenderPipelineState(pipeline ?? (p.pickable != 0 ? segmentPipeline : decorationPipeline))
            enc.setVertexBuffer(buffer, offset: 0, index: 0)
            enc.setVertexBytes(&p, length: MemoryLayout<DrawParams>.stride, index: 3)
            enc.setFragmentBytes(&p, length: MemoryLayout<DrawParams>.stride, index: 3)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
        }
        let p = palette
        segments(overlay.imageBorder, overlay.imageBorderCount,
                 DrawParams(color: p.selection, hoverColor: p.selection, selectColor: p.selection,
                            thickness: 2 * scale, depthBias: 0.0001, pickable: 0))
        // The grid goes under the translucent profile fills, so it shows through them.
        if sketchGrid != nil {
            // Just in front of a face being sketched on, behind everything drawn in the sketch.
            let b = sketchGridBuffers
            func line(_ buffer: MTLBuffer?, _ count: Int, _ color: SIMD4<Float>, _ width: Float) {
                segments(buffer, count, DrawParams(color: color, hoverColor: color, selectColor: color,
                                                   thickness: width * scale, depthBias: 0.00005, pickable: 0))
            }
            line(b.minor, b.minorCount, p.gridMinor, 1)
            line(b.major, b.majorCount, p.grid, 1)
            line(b.axisU, 1, p.sketchAxisU, 1.2)
            line(b.axisV, 1, p.sketchAxisV, 1.2)
        } else if let look {
            if !postPath && !tracing { drawRenderScene(look) }
            // Grain over all of it: the backdrop, the floor, the bodies and the reflection (not what is drawn after, like edges).
            // Not over a traced picture: grain on one still gathering its samples reads as noise that never clears.
            if look.noise > 0 && !tracing {
                enc.setDepthStencilState(overEverythingDepthState)
                for (pipeline, sign) in [(noiseAddPipeline, Float(1)), (noiseTakePipeline, Float(-1))] {
                    var grain = SIMD4<Float>(Float(look.noise) * 0.1, view.pixelScale, sign, 0)
                    enc.setRenderPipelineState(pipeline)
                    enc.setFragmentBytes(&grain, length: MemoryLayout<SIMD4<Float>>.stride, index: 3)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                }
                enc.setDepthStencilState(depthState)
            }
        } else if showGrid, matte == nil, let g = worldGrid {
            // Seen almost edge-on the lines pile up into moiré, so the grid fades to a faint one as the view flattens, and a line for the floor takes over. Blended
            // (fadePipeline) so the opacity shows; at full opacity it is the same as drawing it solid.
            let opacity = Self.groundGridOpacity(forward: camera.forward)
            // The grid writes no depth. The bottom wall of a see-through body lies in its plane and would lose to it, and a shape
            // sketched below the floor would be cut out along every line: a click on such a line then picks nothing.
            enc.setDepthStencilState(noWriteDepthState)
            defer { enc.setDepthStencilState(depthState) }
            // Over the studio look's background and shadow the lines darken (or lighten) what is under them by as much as they differ from
            // the plain background, so they are as faint at the top as at the bottom.
            func faded(_ c: SIMD4<Float>) -> SIMD4<Float> {
                guard studio, p.lineScale <= 1 else { return SIMD4(c.x, c.y, c.z, c.w * opacity) }
                let tone = (c.x + c.y + c.z) / 3, under = (p.background.x + p.background.y + p.background.z) / 3
                let darker = tone < under, ink: Float = darker ? 0 : 1
                let share = darker ? 1 - tone / max(under, 0.01) : (tone - under) / max(1 - under, 0.01)
                return SIMD4(ink, ink, ink, min(max(share, 0), 1) * c.w * opacity)
            }
            // The floor's line: through the point looked at, across the view, in the floor's plane. Seen edge-on, that is
            // where the floor is. One line at the depth of the target, so it is never clipped by the near or far plane.
            let outline = Self.groundOutlineOpacity(forward: camera.forward)
            let across = SIMD3<Float>(camera.right.x, camera.right.y, 0)
            if outline > 0, simd_length(across) > 1e-4 {
                let d = simd_normalize(across)
                let aspect = Float(view.bounds.width / max(view.bounds.height, 1))
                let reach = camera.halfHeight * max(aspect, 1) * 3
                let a = SIMD3<Float>(camera.target.x, camera.target.y, 0)
                let line = SIMD4(p.grid.x, p.grid.y, p.grid.z, outline)
                let one = makeBuffer([SegmentInstance(ax: a.x - d.x * reach, ay: a.y - d.y * reach, az: 0,
                                                      bx: a.x + d.x * reach, by: a.y + d.y * reach, bz: 0, id: 0)])
                segments(one, 1, DrawParams(color: line, hoverColor: line, selectColor: line,
                                            thickness: 1.5 * scale, depthBias: 0, pickable: 0), pipeline: fadePipeline)
            }
            if opacity > 0 {
                segments(g.minor, g.minorCount, DrawParams(color: faded(p.gridMinor), hoverColor: faded(p.gridMinor), selectColor: faded(p.gridMinor),
                                                           thickness: 1 * scale, depthBias: 0, pickable: 0), pipeline: fadePipeline)
                segments(g.major, g.majorCount, DrawParams(color: faded(p.grid), hoverColor: faded(p.grid), selectColor: faded(p.grid),
                                                           thickness: 1 * scale, depthBias: 0, pickable: 0), pipeline: fadePipeline)
            }
            if gridBeforeGhosts { drawGhosts() }
        }
        // Fills sit just in front of the faces they lie on, but behind every edge and sketch line.
        let fillBias = 0.0002 * biasScale
        if let regions = overlay.regions, let indices = overlay.regionIndices {
            var regionParams = DrawParams(color: .zero, hoverColor: .zero, selectColor: .zero,
                                          thickness: 0, depthBias: fillBias, pickable: 1)
            enc.setRenderPipelineState(overlay.regionsPickable || regionsPickableNow ? regionPipeline : regionLookThroughPipeline)
            // Tested against the bodies but not written to the depth buffer: fills of layered sketches lie in the
            // same plane, and with depth writes the first one drawn would knock out stripes of the next (z-fighting)
            // instead of every fill blending over the one below.
            enc.setDepthStencilState(noWriteDepthState)
            enc.setVertexBuffer(regions, offset: 0, index: 0)
            enc.setVertexBytes(&regionParams, length: MemoryLayout<DrawParams>.stride, index: 3)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: overlay.regionIndexCount, indexType: .uint32,
                                      indexBuffer: indices, indexBufferOffset: 0)
            enc.setDepthStencilState(depthState)
        }

        // Show Printer Bed: the plate, a grey that stands out from the grid. Over the grid but tested against the bodies, so the
        // part stands in front of it; it takes no clicks.
        if let plate = overlay.bedPlate, overlay.bedPlateCount > 0 {
            var plateParams = DrawParams(color: p.bedNear, hoverColor: p.bedFar, selectColor: p.bedNear,
                                         thickness: 0, depthBias: fillBias, pickable: 0)
            enc.setRenderPipelineState(bedPipeline)
            enc.setDepthStencilState(noWriteDepthState)
            enc.setVertexBuffer(plate, offset: 0, index: 0)
            enc.setVertexBytes(&plateParams, length: MemoryLayout<DrawParams>.stride, index: 3)
            enc.setFragmentBytes(&plateParams, length: MemoryLayout<DrawParams>.stride, index: 3)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: overlay.bedPlateCount)
            // Its grid, just over it. Seen almost edge-on the lines would pile up, so it fades as the floor's grid does.
            let opacity = Self.groundGridOpacity(forward: camera.forward)
            func grid(_ buffer: MTLBuffer?, _ count: Int, _ color: SIMD4<Float>) {
                let c = SIMD4(color.x, color.y, color.z, color.w * opacity)
                segments(buffer, count, DrawParams(color: c, hoverColor: c, selectColor: c, thickness: 1 * scale, depthBias: 0.0003, pickable: 0),
                         pipeline: fadePipeline)
            }
            grid(overlay.bedGrid, overlay.bedGridCount, p.bedGrid)
            grid(overlay.bedGridStrong, overlay.bedGridStrongCount, p.bedGridStrong)
            enc.setDepthStencilState(depthState)
        }
        // And the build volume's top: a faint grey layer, as high as the printer prints (View ▸ Build Volume Top).
        if let top = overlay.bedTop, overlay.bedTopCount > 0 {
            var topParams = DrawParams(color: Self.bedTopFill, hoverColor: Self.bedTopFill, selectColor: Self.bedTopFill,
                                       thickness: 0, depthBias: fillBias, pickable: 0)
            enc.setRenderPipelineState(hiddenPlanePipeline)
            enc.setDepthStencilState(noWriteDepthState)
            enc.setVertexBuffer(top, offset: 0, index: 0)
            enc.setVertexBytes(&topParams, length: MemoryLayout<DrawParams>.stride, index: 3)
            enc.setFragmentBytes(&topParams, length: MemoryLayout<DrawParams>.stride, index: 3)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: overlay.bedTopCount)
            enc.setDepthStencilState(depthState)
        }

        // Origin planes: translucent, back to front so the nearest one is what the cursor picks.
        if let planes = overlay.planes, let indices = overlay.planeIndices, !overlay.planeCenters.isEmpty {
            let fill = palette.plane, hoverFill = SIMD4(fill.x, fill.y, fill.z, min(fill.w * 2.2, 0.75))
            var planeParams = DrawParams(color: fill, hoverColor: hoverFill, selectColor: fill,
                                         thickness: 0, depthBias: fillBias, pickable: 1)
            enc.setRenderPipelineState(planePipeline)
            enc.setDepthStencilState(noWriteDepthState)
            enc.setVertexBuffer(planes, offset: 0, index: 0)
            enc.setVertexBytes(&planeParams, length: MemoryLayout<DrawParams>.stride, index: 3)
            enc.setFragmentBytes(&planeParams, length: MemoryLayout<DrawParams>.stride, index: 3)
            // The origin planes first, farthest along the view direction first; then the construction planes the same way.
            let forward = camera.forward, centers = overlay.planeCenters, origin = overlay.originPlaneCount
            let order = centers.indices.sorted { a, b in
                let ga = a < origin ? 0 : 1, gb = b < origin ? 0 : 1
                return ga != gb ? ga < gb : simd_dot(centers[a], forward) > simd_dot(centers[b], forward)
            }
            for i in order {
                enc.drawIndexedPrimitives(type: .triangle, indexCount: 6, indexType: .uint32,
                                          indexBuffer: indices, indexBufferOffset: i * 6 * MemoryLayout<UInt32>.stride)
            }
            // While a plane is being asked for, the parts hidden by a body show faintly through it
            // (colour only: the body stays what's picked there; the border band below picks the plane).
            if overlay.planesSeeThrough {
                var hidden = planeParams
                hidden.color.w *= 0.6
                hidden.hoverColor.w *= 0.6
                enc.setRenderPipelineState(hiddenPlanePipeline)
                enc.setDepthStencilState(hiddenDepthState)
                enc.setVertexBytes(&hidden, length: MemoryLayout<DrawParams>.stride, index: 3)
                enc.setFragmentBytes(&hidden, length: MemoryLayout<DrawParams>.stride, index: 3)
                for i in order {
                    enc.drawIndexedPrimitives(type: .triangle, indexCount: 6, indexType: .uint32,
                                              indexBuffer: indices, indexBufferOffset: i * 6 * MemoryLayout<UInt32>.stride)
                }
            }
            enc.setDepthStencilState(depthState)
        }

        for (i, (buffer, _)) in axes.enumerated() where showAxes && look == nil && matte == nil {
            let color = i == 0 ? p.axes.x : i == 1 ? p.axes.y : p.axes.z
            segments(buffer, 1, DrawParams(color: color, hoverColor: color, selectColor: color,
                                           thickness: 1.5 * scale, depthBias: 0.0001, pickable: 0))
        }
        // Wireframe: the faces now, in the ID buffer and depth only, so they can still be picked
        // without hiding the grid or the planes drawn above. The edges then draw over everything.
        if style == .wireframe { drawFaces(faceIDPipeline, wireframe: true) }
        // First each edge's unseen line, in the ID buffer only (no depth either, so it hides nothing), also where the
        // style draws none: a click or hover a few points off an edge looks for it (pickNear).
        enc.setDepthStencilState(cuttingShaded ? noWriteCutState : noWriteDepthState)
        for b in bodies where edgesPickable {
            segments(b.segments, b.segmentCount,
                     DrawParams(color: p.edge, hoverColor: p.hover, selectColor: p.selection, thickness: Self.bodyEdgePickWidth * scale,
                                depthBias: 0.0004, pickable: 1, style: clipStyle), pipeline: pickBandPipeline)
        }
        let edgeColor = style.isShaded ? p.edge : p.wireEdge
        if var blur = edgeBlur {
            enc.setRenderPipelineState(edgeBlurPipeline)
            enc.setDepthStencilState(overEverythingDepthState)
            enc.setFragmentBytes(&blur, length: MemoryLayout<PostParams>.stride, index: 3)
            enc.setFragmentTexture(edgeLayer, index: 0)
            enc.setFragmentTexture(blurDepth, index: 3)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        // Edges behind faces, dashed and softened toward what they're seen through.
        if style.showsHiddenEdges, edgeBlur == nil {
            enc.setDepthStencilState(cuttingShaded ? hiddenCutState : hiddenDepthState)
            // The colour is picked against what the line is seen through: the body's own colour when shaded,
            // so a dark blue body gets light lines and a pale one dark lines, whatever the theme's edge colour is.
            for (i, b) in bodies.enumerated() where !isStressed(i) {
                let hidden = Self.hiddenEdgeColor(over: style.isShaded ? tints[i].face : p.background)
                segments(b.segments, b.segmentCount,
                         DrawParams(color: hidden, hoverColor: hidden, selectColor: hidden, thickness: 1.2 * scale,
                                    depthBias: 0.0004, pickable: 0, style: DrawStyle.dashed | clipStyle))
            }
        }
        enc.setDepthStencilState(style == .wireframe ? overEverythingDepthState : cuttingShaded ? depthCutState : depthState)
        // In the Render view without edges, a hovered or selected body shows no outline either: it would hide the very
        // material being judged. (The invisible band above still lets edges be picked.)
        let outlinesHidden = look?.showEdges == false
        // (While sketching the edges stay: they are what a sketch is lined up with.)
        let pointedAt = style == .shadedWithEdgesPointedAt && sketchGrid == nil && look == nil ? bodiesPointedAt : nil
        for (i, b) in bodies.enumerated() where !outlinesHidden && !isStressed(i) {
            // (With a depth blur the lines are there already, softened; one pointed at or picked is drawn sharp over them.)
            let quiet = edgeBlur != nil || style == .shaded || pointedAt.map { !$0.contains(b.pickBody) } ?? false
            segments(b.segments, b.segmentCount,
                     DrawParams(color: edgeColor, hoverColor: tints[i].edgeHover, selectColor: tints[i].edgeSelected,
                                thickness: 0.8 * scale, depthBias: 0.0004, pickable: edgesPickable ? 1 : 0,
                                selectedThickness: Self.selectedEdgeWidth * scale,
                                style: (quiet ? DrawStyle.highlightedOnly : 0) | clipStyle))
        }
        enc.setDepthStencilState(depthState)
        // Sketch overlay, drawn last with increasing depth bias so it sits on top of faces it lies on.
        let hover = p.hover, select = p.sketchSelected
        let planeLine = SIMD4(p.plane.x, p.plane.y, p.plane.z, 1)
        segments(overlay.planeOutline, overlay.planeOutlineCount,
                 DrawParams(color: planeLine, hoverColor: planeLine, selectColor: planeLine,
                            thickness: 1.2 * scale, depthBias: 0.0005, pickable: 1))
        segments(overlay.section, overlay.sectionCount,
                 DrawParams(color: planeLine, hoverColor: planeLine, selectColor: planeLine,
                            thickness: 1.4 * scale, depthBias: 0.0005, pickable: 0))
        let bedLine = overlay.bedTooBig ? p.invalid : planeLine
        segments(overlay.bed, overlay.bedCount,
                 DrawParams(color: bedLine, hoverColor: bedLine, selectColor: bedLine,
                            thickness: 1.2 * scale, depthBias: 0.0005, pickable: 0))
        // A construction plane's sides, to grab and drag: a band wide enough to hit, and the side itself
        // lighting up under the pointer.
        enc.setDepthStencilState(noWriteDepthState)
        segments(overlay.planeEdges, overlay.planeEdgeCount,
                 DrawParams(color: planeLine, hoverColor: hover, selectColor: planeLine,
                            thickness: Self.edgePickWidth * scale, depthBias: 0.0005, pickable: 1), pipeline: pickBandPipeline)
        enc.setDepthStencilState(depthState)
        segments(overlay.planeEdges, overlay.planeEdgeCount,
                 DrawParams(color: planeLine, hoverColor: hover, selectColor: planeLine,
                            thickness: 1.6 * scale, depthBias: 0.0005, pickable: 1))
        
        if overlay.planesSeeThrough {
            // An unseen band along each plane's border, in the ID buffer over everything: a plane
            // covered by a body (the floor under a part) is still picked by clicking its border.
            enc.setDepthStencilState(overEverythingDepthState)
            segments(overlay.planeOutline, overlay.planeOutlineCount,
                     DrawParams(color: planeLine, hoverColor: planeLine, selectColor: planeLine,
                                thickness: Self.edgePickWidth * scale, depthBias: 0, pickable: 1), pipeline: pickBandPipeline)
            enc.setDepthStencilState(depthState)
        }
        let curveColor = overlay.fullyConstrained ? p.sketchConstrained : p.sketch
        let inactiveColor = overlay.inactiveFaded ? simd_mix(p.inactiveSketch, p.background, SIMD4(repeating: 0.5)) : p.inactiveSketch
        // With hidden edges on, the part of a sketch that lies inside or behind a body shows too, dashed and softened like the edges.
        if style.showsHiddenEdges {
            enc.setDepthStencilState(cuttingShaded ? hiddenCutState : hiddenDepthState)
            let seenThrough = style.isShaded ? p.face : p.background
            for (buffer, count, color) in [(overlay.inactive, overlay.inactiveCount, inactiveColor),
                                           (overlay.curves, overlay.curveCount, curveColor),
                                           (overlay.construction, overlay.constructionCount, p.construction)] {
                let hidden = simd_mix(color, seenThrough, SIMD4(repeating: 0.3))
                segments(buffer, count, DrawParams(color: hidden, hoverColor: hidden, selectColor: hidden, thickness: 1.6 * scale,
                                                   depthBias: 0.0006, pickable: 0, style: DrawStyle.dashed | clipStyle))
            }
            enc.setDepthStencilState(depthState)
        }
        // As the body edges: an unseen, wider band in the ID buffer only, so a click a few pixels off the line still finds it.
        if curvePickWidth > 0 {
            enc.setDepthStencilState(noWriteDepthState)
            segments(overlay.inactive, overlay.inactiveCount,
                     DrawParams(color: inactiveColor, hoverColor: hover, selectColor: select, thickness: curvePickWidth * scale,
                                depthBias: 0.0005, pickable: 1, style: DrawStyle.namedOnly), pipeline: pickBandPipeline)
            enc.setDepthStencilState(depthState)
        }
        segments(overlay.inactive, overlay.inactiveCount,
                 DrawParams(color: inactiveColor, hoverColor: hover, selectColor: select,
                            thickness: 1.6 * scale, depthBias: 0.0006, pickable: 1, selectedThickness: 3.6 * scale))
        segments(overlay.curves, overlay.curveCount,
                 DrawParams(color: curveColor, hoverColor: hover, selectColor: select,
                            thickness: 2 * scale, depthBias: 0.0008, pickable: 1, selectedThickness: 4.5 * scale))
        // Construction lines are dotted. The gaps between dots would be unpickable, so an unseen band
        // along each line (just behind the real curves) keeps the whole line clickable.
        segments(overlay.construction, overlay.constructionCount,
                 DrawParams(color: p.construction, hoverColor: p.construction, selectColor: p.construction,
                            thickness: 6 * scale, depthBias: 0.0007, pickable: 1), pipeline: pickBandPipeline)
        segments(overlay.construction, overlay.constructionCount,
                 DrawParams(color: p.construction, hoverColor: hover, selectColor: select,
                            thickness: 3 * scale, depthBias: 0.0008, pickable: 1,
                            style: DrawStyle.dashedRound, radius: 0.9 * scale, dashPitch: 5 * scale, dashLength: 1.8 * scale),
                 pipeline: shapePipeline)
        segments(overlay.axisSelected, overlay.axisSelectedCount,
                 DrawParams(color: select, hoverColor: select, selectColor: select, thickness: 3.6 * scale, depthBias: 0.0009, pickable: 0))
        segments(overlay.preview, overlay.previewCount,
                 DrawParams(color: p.preview, hoverColor: hover, selectColor: select,
                            thickness: 1.5 * scale, depthBias: 0.0009, pickable: 0))
        segments(overlay.points, overlay.pointCount,
                 DrawParams(color: p.point, hoverColor: hover, selectColor: select,
                            thickness: 7 * scale, depthBias: 0.0012, pickable: 1, selectedThickness: 11 * scale))
        segments(overlay.snap, overlay.snapCount,
                 DrawParams(color: p.handle, hoverColor: p.handle, selectColor: p.handle,
                            thickness: 9 * scale, depthBias: 0.0014, pickable: 0))
        // The extrude handle is drawn on top of everything so it can always be grabbed.
        enc.setDepthStencilState(onTopDepthState)
        let handleColor = overlay.handleInvalid ? p.invalid : ViewportPalette.dragger()
        let handleHover = overlay.handleInvalid ? p.invalid : ViewportPalette.dragger(hovered: true)
        segments(overlay.measure, overlay.measureCount,
                 DrawParams(color: p.handle, hoverColor: p.handle, selectColor: p.handle, thickness: 2 * scale, depthBias: 0, pickable: 0))
        segments(overlay.dialArc, overlay.dialArcCount,
                 DrawParams(color: handleColor, hoverColor: handleColor, selectColor: handleColor, thickness: 3 * scale,
                            depthBias: 0, pickable: 0, style: DrawStyle.fade),
                 pipeline: fadePipeline)
        segments(overlay.measurePoints, overlay.measurePointCount,
                 DrawParams(color: p.handle, hoverColor: p.handle, selectColor: p.handle, thickness: 9 * scale, depthBias: 0, pickable: 0))
        // The arrows (a solid shaft and a rounded head, in the accent colour) are drawn in two layers, so their thin white rim is
        // one shape: it sets them off from a part in the accent's own blue.
        let rim = SIMD4<Float>(1, 1, 1, 1)
        let ring: Float = 1.5 * scale
        let headWidth = 17 * scale
        // The slanted sides of the head look thinner than the shaft's at the same width; its back edge keeps the plain width.
        let headOutlineBoost: Float = 1.3
        // However short the arrow is (a fillet not yet dragged out), a little of its shaft shows behind its head.
        let tailLength = 0.416 * headWidth + 14 * scale
        for (layer, color) in [(1, rim), (0, handleColor)] {
            let grow = Float(layer) * ring, solid = layer == 0
            let hoverTint = solid ? handleHover : color
            let selectTint = solid ? handleHover : color
            if let handle = overlay.handle, overlay.handleCount > 0 {
                // Each arrow's first segment is drawn here (blended, so once only); its second is the same line again, kept for
                // the head. One dash longer than any screen is a solid line with a rounded start.
                var shaft = DrawParams(color: color, hoverColor: hoverTint, selectColor: selectTint,
                                       thickness: 3.5 * scale + 2 * grow, depthBias: 0, pickable: solid ? 1 : 0,
                                       style: DrawStyle.dashedRound, grow: grow, radius: 1.75 * scale,
                                       minLength: tailLength, dashPitch: 100_000, dashLength: 20_000)
                enc.setRenderPipelineState(solid ? fadeShapePipeline : fadeShapeDecorationPipeline)
                enc.setVertexBytes(&shaft, length: MemoryLayout<DrawParams>.stride, index: 3)
                enc.setFragmentBytes(&shaft, length: MemoryLayout<DrawParams>.stride, index: 3)
                for first in stride(from: 0, to: overlay.handleCount, by: 2) {
                    enc.setVertexBuffer(handle, offset: MemoryLayout<SegmentInstance>.stride * first, index: 0)
                    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 1)
                }
            }
            if let handle = overlay.handle, overlay.handleCount > 1 {
                var tip = DrawParams(color: color, hoverColor: hoverTint, selectColor: selectTint,
                                     thickness: headWidth, depthBias: 0, pickable: solid ? 1 : 0,
                                     style: DrawStyle.arrowHead, grow: grow, radius: 2.5 * scale, minLength: tailLength,
                                     growSide: grow * headOutlineBoost)
                enc.setRenderPipelineState(solid ? shapePipeline : shapeDecorationPipeline)
                enc.setVertexBytes(&tip, length: MemoryLayout<DrawParams>.stride, index: 3)
                enc.setFragmentBytes(&tip, length: MemoryLayout<DrawParams>.stride, index: 3)
                for head in stride(from: 1, to: overlay.handleCount, by: 2) {  // every arrow's second segment
                    enc.setVertexBuffer(handle, offset: MemoryLayout<SegmentInstance>.stride * head, index: 0)
                    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 1)
                }
            }
        }
        // The taper dial's dot and a hole's move dot: round, with the arrows' colour and rim.
        for (dot, count) in [(overlay.dialDot, overlay.dialDotCount), (overlay.moveHandle, overlay.moveHandleCount)] {
            for (layer, color) in [(1, rim), (0, handleColor)] {
                let grow = Float(layer) * ring, solid = layer == 0
                segments(dot, count,
                         DrawParams(color: color, hoverColor: solid ? handleHover : color,
                                    selectColor: solid ? handleHover : color, thickness: 12 * scale + 2 * grow, depthBias: 0,
                                    pickable: solid ? 1 : 0, style: DrawStyle.roundDot),
                         pipeline: solid ? shapePipeline : shapeDecorationPipeline)
            }
        }
        enc.endEncoding()

        keptIDs = pass.colorAttachments[1].storeAction == .store ? (ObjectIdentifier(view), camera.pose, edgesPickable, curvePickWidth) : nil
        if let pick = pickRequest, let idTexture,
           pick.x >= 0, pick.y >= 0, pick.x < idTexture.width, pick.y < idTexture.height {
            readPick(pick, from: idTexture, in: cmd, scale: view.pixelScale)
            pickRequest = nil
        }
        if captureHandler != nil || rawCaptureHandler != nil {
            let handler = captureHandler, raw = rawCaptureHandler
            captureHandler = nil
            rawCaptureHandler = nil
            let texture = drawable.texture
            let (w, h) = (texture.width, texture.height)
            if let buffer = device.makeBuffer(length: w * h * 4, options: .storageModeShared), let blit = cmd.makeBlitCommandEncoder() {
                blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                          sourceSize: MTLSize(width: w, height: h, depth: 1), to: buffer, destinationOffset: 0,
                          destinationBytesPerRow: w * 4, destinationBytesPerImage: w * h * 4)
                blit.endEncoding()
                nonisolated(unsafe) let pixels = buffer
                cmd.addCompletedHandler { _ in
                    let bytes = [UInt8](UnsafeBufferPointer(start: pixels.contents().assumingMemoryBound(to: UInt8.self), count: w * h * 4))
                    if let handler {
                        let png = PictureEncoder.png(bgra: bytes, width: w, height: h)
                        Task { @MainActor in handler(png) }
                    }
                    if let raw { Task { @MainActor in raw((bytes, w, h)) } }
                }
            } else {
                Task { @MainActor in
                    handler?(nil)
                    raw?(nil)
                }
            }
        }
        cmd.addCompletedHandler { [weak self] c in
            self?.lastGPUSeconds = c.gpuEndTime - c.gpuStartTime
            self?.gpuFrames += 1
        }
        cmd.present(drawable)
        cmd.commit()
    }
}

// MARK: - picking

extension Renderer {
    /// As in the shaders.
    private struct PickParams {
        var pixel: SIMD2<UInt32>
        var reach: UInt32
        var skipCount: UInt32
    }

    /// Reads what a pixel picks from the picture's IDs (what is under it, or a body edge near it) and hands it to `onPick`.
    /// `scale`: the picture's pixels to a point.
    fileprivate func readPick(_ pick: SIMD2<Int>, from ids: MTLTexture, in cmd: MTLCommandBuffer, scale: Float) {
        // Its own buffer: several can be on their way at once.
        guard let into = device.makeBuffer(length: 16, options: .storageModeShared) else { return }
        let skip = skippedEdges.isEmpty ? [0] : skippedEdges
        if let kernel = pickSamplePipeline, let skipBuffer = device.makeBuffer(bytes: skip, length: skip.count * MemoryLayout<UInt32>.stride),
           let compute = cmd.makeComputeCommandEncoder() {
            var params = PickParams(pixel: SIMD2(UInt32(pick.x), UInt32(pick.y)),
                                    reach: edgesPickable ? UInt32((edgeReach * scale).rounded()) : 0, skipCount: UInt32(skippedEdges.count))
            compute.setComputePipelineState(kernel)
            compute.setTexture(ids, index: 0)
            compute.setBytes(&params, length: MemoryLayout<PickParams>.stride, index: 0)
            compute.setBuffer(into, offset: 0, index: 1)
            compute.setBuffer(skipBuffer, offset: 0, index: 2)
            compute.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
            compute.endEncoding()
        } else if let blit = cmd.makeBlitCommandEncoder() {
            blit.copy(from: ids, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: pick.x, y: pick.y, z: 0),
                      sourceSize: MTLSize(width: 1, height: 1, depth: 1), to: into, destinationOffset: 0,
                      destinationBytesPerRow: 4, destinationBytesPerImage: 4)
            blit.endEncoding()
        }
        nonisolated(unsafe) let buffer = into
        let callback = onPick, pose = camera.pose
        cmd.addCompletedHandler { [weak self] _ in
            let id = buffer.contents().load(as: UInt32.self)
            Task { @MainActor in
                self?.pickedPose = pose
                callback?(id, pick)
                self?.pickedPose = nil
            }
        }
    }

    /// Reads a pick from the picture the view already shows, so that a pointer moving over a still view draws nothing. False when that
    /// picture's IDs weren't kept or something has changed since: the pick then goes with the next frame. (The caller sees to it that
    /// no frame is waiting to be drawn.)
    func pickFromShownPicture(_ pick: SIMD2<Int>, in view: MTKView) -> Bool {
        guard let kept = keptIDs, kept.view == ObjectIdentifier(view), kept.pose == camera.pose, kept.edges == edgesPickable,
              kept.curves == curvePickWidth, pickRequest == nil,
              let idTexture, idTexture.width == Int(view.drawableSize.width), idTexture.height == Int(view.drawableSize.height),
              pick.x >= 0, pick.y >= 0, pick.x < idTexture.width, pick.y < idTexture.height, let cmd = queue.makeCommandBuffer() else { return false }
        readPick(pick, from: idTexture, in: cmd, scale: view.pixelScale)
        cmd.commit()
        return true
    }
}

// MARK: - ray tracing

extension Renderer {
    /// The path tracer, made the first time it is wanted; nil where the GPU cannot trace rays (the raster picture stays then).
    fileprivate func makePathTracer() -> PathTracer? {
        if let pathTracer { return pathTracer }
        guard !pathTracerFailed else { return nil }
        pathTracer = PathTracer(device: device, queue: queue)
        pathTracerFailed = pathTracer == nil
        return pathTracer
    }

    /// Whether an export of the view now is path traced (and so made from one picture traced to the end, not many averaged).
    var tracesExports: Bool {
        renderSettings?.rayTraced == true && sectionPlane == nil && sketchSlice == nil && !bodies.isEmpty && makePathTracer() != nil
    }

    /// This frame of the Ray Traced quality: what the controller says (raster while the view changes, else tracing more samples or
    /// showing the finished picture), the pass of samples sent, and the next frame asked for. Nil: draw the raster picture.
    private func traceFrame(_ tracer: PathTracer, look: RenderSettings, environment: EnvironmentLight?, turn: Double,
                                uniforms: Uniforms, size: CGSize, pieces: [[FacePiece]], beaded: [Bool], printing: Bool,
                                view: MTKView) -> (tracer: PathTracer, frame: PathTracer.Frame, pass: MTLCommandBuffer?)? {
        let scene = tracedPieces(pieces, printing: printing, look: look)
        guard !scene.isEmpty else { return nil }
        let w = Int(size.width), h = Int(size.height)
        let frame = traceSettings(look, environment: environment, turn: turn, uniforms: uniforms, width: w, height: h)
        let key = TraceKey(viewProj: uniforms.viewProj, width: w, height: h, settings: look.traced,
                           pieces: scene.map { TraceKey.Piece(vertices: ObjectIdentifier($0.vertices), indices: ObjectIdentifier($0.indices),
                                                              start: $0.start, count: $0.count, look: $0.look) },
                           matte: matte, turn: turn, focus: focusPoint, floorHeight: floorHeight, print: renderPrint, seed: frame.seed)
        let now = traceClock()
        if let job = traceExport?.job {
            if job.frame == nil {
                prepareTraceRoom(job.tracer, look: look, environment: environment)
                job.tracer.setScene(scene)
                job.frame = frame
            }
            // Before it is traced this frame only sets the scene, and what it draws is not used.
            guard job.isDone, let traced = job.frame else { return nil }
            return (job.tracer, traced, nil)
        }
        if holdsTracing {
            traceRedrawPending = false
            return traceProgress.key == key && traceProgress.samples > 0 && tracer.sampleCount > 0 ? (tracer, frame, nil) : nil
        }
        if let export = traceExport {
            // Traced to the end now, in passes of a few samples (each its own command buffer, so none runs long on the GPU).
            if traceProgress.key != key || tracer.sampleCount < export.samples {
                prepareTraceRoom(tracer, look: look, environment: environment)
                tracer.setScene(scene)
                var done = 0
                while done < export.samples {
                    let n = min(8, export.samples - done)
                    tracer.trace(frame, samples: n, fresh: done == 0)
                    done += n
                }
                traceProgress.adopt(key, samples: done, now: now)
            }
            traceRedrawPending = false
            return tracer.sampleCount > 0 ? (tracer, frame, nil) : nil
        }
        traceProgress.target = viewTraceTarget
        switch traceProgress.step(key, now: now) {
        case .raster(let again):
            showTraceStatus(samples: 0)
            requestFrame(view, after: again)
            return nil
        case .trace(let fresh):
            prepareTraceRoom(tracer, look: look, environment: environment)
            tracer.setScene(scene)
            let restart = fresh || tracer.sampleCount == 0
            let perSample = tracer.lastPassSamples > 0 ? tracer.lastPassSeconds / Double(tracer.lastPassSamples) : nil
            let n = restart ? 1 : traceProgress.samplesForNextFrame(secondsPerSample: perSample)
            var after = traceProgress
            after.added(n)
            let more = !after.isFinished
            // What follows the pass on the GPU, handed to the tracer before it commits the pass: the time from the moment the view
            // stopped to the first traced picture, and the next frame (so frames of samples follow one another as fast as the GPU
            // makes them, never piling up).
            let stoppedAt = traceProgress.changedAt
            nonisolated(unsafe) let me = self
            nonisolated(unsafe) let target = view
            guard let pass = tracer.trace(frame, samples: n, fresh: restart, onDone: {
                if restart { me.firstTracedFrameSeconds = ProcessInfo.processInfo.systemUptime - stoppedAt }
                if more { Task { @MainActor in target.needsDisplay = true } }
            }) else { return nil }
            traceProgress = after
            traceRedrawPending = more
            showTraceStatus(samples: tracer.sampleCount)
            return (tracer, frame, pass)
        case .done:
            traceRedrawPending = false
            guard tracer.sampleCount > 0 else {
                // The picture was lost (the tracer started over for another view): trace it again.
                traceProgress = TraceProgress()
                requestFrame(view, after: 0)
                return nil
            }
            showTraceStatus(samples: tracer.sampleCount, finished: true)
            return (tracer, frame, nil)
        }
    }

    /// Asks the view for another frame after `seconds`.
    private func requestFrame(_ view: MTKView, after seconds: Double = 0) {
        traceRedrawPending = true
        nonisolated(unsafe) let target = view
        let wait = Int(max(seconds, 0) * 1000) + 1
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(wait))
            target.needsDisplay = true
        }
    }

    /// Tells the toolbar how far the picture is, a few times a second at most (and at once when it starts over or is finished).
    /// `finished`: the picture is done even short of its target (its time ran out), so the toolbar shows it finished.
    private func showTraceStatus(samples: Int, finished: Bool = false) {
        guard let traceStatus else { return }
        let now = traceClock()
        // A picture finished early is shown as having all it will get: its own count is then the target.
        let target = finished && samples > 0 ? min(samples, traceProgress.target) : traceProgress.target
        let due = samples == 0 || samples >= target || now - traceStatusShownAt >= 0.25
        let shown = MainActor.assumeIsolated { () -> Bool in
            guard !traceStatus.active || traceStatus.target != target || (due && traceStatus.samples != samples) else { return false }
            traceStatus.active = true
            traceStatus.target = target
            traceStatus.samples = samples
            return true
        }
        // The wait is counted from the last time the count was shown, not from the last frame: frames of samples come far
        // oftener than the wait, so counting from each frame the count would never be due and would stand still until the end.
        if shown { traceStatusShownAt = now }
    }

    /// The pieces as the tracer sees them: each with its material, roughness and colour settled as physicalShade settles them, so
    /// the traced picture shows the same plastic, metal, wood and glass as the raster one.
    private func tracedPieces(_ pieces: [[FacePiece]], printing: Bool, look: RenderSettings) -> [PathTracer.Piece] {
        let room = max(sceneBounds.map { simd_length($0.max - $0.min) } ?? 100, 20) * 1.2
        var out: [PathTracer.Piece] = []
        for (body, bodyPieces) in pieces.enumerated() {
            for piece in bodyPieces where piece.count >= 3 {
                let shown = SIMD3(piece.tint.face.x, piece.tint.face.y, piece.tint.face.z)
                let bead = piece.beside != nil
                let own: Float? = piece.roughness >= 0 ? 0.05 + 0.9 * piece.roughness : nil
                var traced: PathTracer.Look
                switch piece.material {
                case 1:
                    traced = PathTracer.Look(kind: .metal, color: RenderSettings.decode(shown), roughness: own ?? 0.2)
                case 2 where bead:
                    // A translucent filament's beads scatter the light they let through, as a print in it looks milky; each bead
                    // wall it crosses deepens the colour.
                    traced = PathTracer.Look(kind: .translucent, color: RenderSettings.decode(shown), roughness: own ?? 0.3)
                case 2:
                    // Glass takes on its colour as light goes through it, more the thicker it is: as thick as the raster glass's
                    // reference for a solid body.
                    traced = PathTracer.Look(kind: .glass, color: shown, roughness: own ?? 0, absorption: 0.45 * room)
                case 3:
                    traced = PathTracer.Look(kind: .wood, color: RenderSettings.decode(shown), roughness: own ?? 0.5)
                default:
                    traced = PathTracer.Look(kind: .plastic, color: RenderSettings.decode(shown),
                                             roughness: own ?? 0.85 + (0.12 - 0.85) * Float(look.finish))
                }
                traced.opacity = piece.opacity
                traced.printed = printing && !bead && notPrinted[safe: body] != true
                out.append(PathTracer.Piece(vertices: piece.vertices, indices: piece.buffer, start: piece.start, count: piece.count, look: traced))
            }
        }
        return out
    }

    /// The camera, floor, room and tone of this frame, for the tracer.
    private func traceSettings(_ look: RenderSettings, environment: EnvironmentLight?, turn: Double, uniforms: Uniforms,
                               width: Int, height: Int) -> PathTracer.Frame {
        let forward = camera.forward
        var lens = PathTracer.Camera(invViewProj: uniforms.invViewProj, eye: camera.eye, forward: forward, right: camera.right,
                                     up: camera.up, orthographic: camera.orthographic)
        if look.depthOfField > 0.005 {
            let middle = focusPoint ?? sceneBounds.map { ($0.min + $0.max) * 0.5 } ?? .zero
            // As strong as from the camera's own distance, so the blur is alike in both projections.
            let distance = max(simd_dot(middle - camera.eye, forward), 1)
            lens.focusDistance = distance
            lens.lensRadius = Float(look.depthOfField) * distance * 0.012
            // Orthographic rays start on the near plane, which can lie far behind the eye: the focus is counted from there, and
            // the lens grows with it, which keeps the blur the same.
            if camera.orthographic {
                let near = uniforms.invViewProj * SIMD4(0, 0, 0, 1)
                let start = SIMD3(near.x, near.y, near.z) / near.w
                lens.focusDistance = max(simd_dot(middle - start, forward), 1)
                lens.lensRadius *= lens.focusDistance / distance
            }
        }
        var floor: PathTracer.Floor?
        if !camera.isBelowGround {
            let f = floorParams(look)
            // The floor's coat: as glossy as the raster floor's reflection is strong, as blurred as it is blurred.
            floor = PathTracer.Floor(color: RenderSettings.decode(look.floorRGB), height: floorHeight,
                                     coat: 0.04 + 0.12 * Float(look.reflection), roughness: 0.08 + 0.5 * Float(look.reflectionBlur),
                                     center: SIMD2(f.centerHalf.x, f.centerHalf.y), fadeStart: f.lit.w, fadeEnd: f.backdrop.w)
        }
        var frame = PathTracer.Frame(camera: lens, width: width, height: height, floor: floor)
        if let environment {
            // As applyEnvironment scales the raster's light: the room by its intensity, the key and the rest by the Lighting panel's
            // brightness and ambient (relative to their defaults).
            let defaults = RenderSettings()
            let gain = environment.normalisation * Float(look.environmentIntensity)
            frame.keyGain = gain * Float(look.brightness / defaults.brightness)
            frame.roomGain = gain * Float(look.ambient / defaults.ambient)
            frame.turn = Float(turn)
            if let key = traceKeyLight(look, environment: environment, turn: turn, keyGain: frame.keyGain) {
                // The photograph's own key moves into the softbox: left in the room too, it would light the part twice.
                frame.keyLight = key
                frame.keyGain = 0
            }
        }
        frame.exposure = look.exposureScale
        frame.backdrop = matte ?? floorTones.backdrop
        frame.matte = matte != nil
        frame.printLayer = renderPrint.layer
        frame.printLine = renderPrint.lineWidth
        frame.seed = traceExport?.seed ?? 0
        return frame
    }

    /// The traced picture's key light: a square softbox where the raster key shines from (the photograph's brightest part, turned
    /// with the room and kept between 15° and 75° up, see EnvironmentLight.keyDirection), ten part-sizes away, as wide as Softness
    /// asks. It gives a face turned to it what the raster key gives (`keyLight` times the key's gain, as irradiance / π), times
    /// Strength: the same light, with real soft shadows. Nil when it is off or the room has no key to speak of (an overcast sky).
    private func traceKeyLight(_ look: RenderSettings, environment: EnvironmentLight, turn: Double, keyGain: Float) -> PathTracer.AreaLight? {
        guard look.tracesKeyLight, simd_reduce_max(environment.keyLight) > 0 else { return nil }
        let part = max(sceneBounds.map { simd_length($0.max - $0.min) } ?? 100, 20)
        let middle = sceneBounds.map { ($0.min + $0.max) * 0.5 } ?? SIMD3(0, 0, floorHeight)
        // Far enough that its light falls off hardly at all across the floor in view, as the raster key's (which comes from no
        // distance at all) does not, so the floor meets the backdrop as in Studio. How soft the shadows are is its angular size alone.
        let distance = part * 10
        // Softness 0 is a box seen 11° wide from the part, 1 one seen 62° wide.
        let half = distance * (0.1 + 0.5 * Float(min(max(look.keyLightSoftness, 0), 1)))
        let irradiance = environment.keyLight * (.pi * keyGain * Float(max(look.keyLightStrength, 0)))
        return PathTracer.AreaLight.softbox(toward: environment.keyDirection(turned: turn), from: middle, distance: distance, half: half,
                                            irradiance: irradiance)
    }

    /// Hands the tracer the room: the photograph (its key marked, as the bake finds it), or the drawn room made into one. An export's
    /// tracer takes the view's when that has the same: working it out holds the main thread.
    private func prepareTraceRoom(_ tracer: PathTracer, look: RenderSettings, environment: EnvironmentLight?) {
        if let environment, let image = HDRILibrary.image(environment.file) {
            let id = "hdri:" + environment.file
            guard tracer.environmentID != id, !tracer.takeRoom(id, from: pathTracer) else { return }
            let guess = EnvironmentBaker.guessKey(image)
            var key: [Bool]?
            if guess.found {
                let cone = cos(Float(30) * .pi / 180)
                var mask = [Bool](repeating: false, count: image.width * image.height)
                for y in 0..<image.height {
                    for x in 0..<image.width {
                        let d = EnvironmentLight.direction(u: (Float(x) + 0.5) / Float(image.width), v: (Float(y) + 0.5) / Float(image.height))
                        let lum = simd_dot(image.pixel(x, y), SIMD3(0.2126, 0.7152, 0.0722))
                        mask[y * image.width + x] = simd_dot(d, guess.direction) > cone && lum > guess.threshold
                    }
                }
                key = mask
            }
            tracer.setEnvironment(id: id, width: image.width, height: image.height, pixels: image.pixels, key: key, upperOnly: true)
        } else {
            let id = "drawn:\(look.environment.rawValue):\(look.brightness):\(look.direction):\(look.height):\(look.softbox):\(look.ambient)"
            guard tracer.environmentID != id, !tracer.takeRoom(id, from: pathTracer) else { return }
            let (w, h) = (512, 256)
            tracer.setEnvironment(id: id, width: w, height: h, pixels: Self.drawnRoom(look, width: w, height: h), upperOnly: true)
        }
    }

    /// A drawn room (RenderSettings.Environment.colors) as a picture to trace by: the raster's studioEnv seen sharp, dimmed to about
    /// the ambient light the raster gives, with the main light as a small bright disc that lights a face turned to it as the
    /// raster's key does.
    static func drawnRoom(_ look: RenderSettings, width: Int, height: Int) -> [Float] {
        func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
            let t = min(max((x - a) / (b - a), 0), 1)
            return t * t * (3 - 2 * t)
        }
        func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> { a + (b - a) * t }
        let e = look.environment.colors
        let light = look.lightDirection
        let keyCone = cos(Float(8) * .pi / 180)
        let keyRadiance = e.tint * (RenderSettings.keyScale * Float(look.brightness) * .pi / (2 * .pi * (1 - keyCone)))
        let roomScale = 0.35 * Float(look.ambient / RenderSettings().ambient)
        var out = [Float](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let d = EnvironmentLight.direction(u: (Float(x) + 0.5) / Float(width), v: (Float(y) + 0.5) / Float(height))
                let up = d.z, az = atan2(d.y, d.x)
                let sky = mix(e.skyHorizon, e.zenith, smooth(0.15, 0.95, up))
                let ground = mix(e.groundHorizon, e.groundDown, smooth(-0.1, -0.85, up))
                var c = mix(ground, sky, smooth(-0.12, 0.12, up))
                let strips = smooth(0.86, 0.96, cos(az * 2.5 + 0.7))
                c += SIMD3(repeating: e.strips * strips * smooth(-0.3, 0.1, up) * smooth(0.85, 0.5, up))
                c += SIMD3(repeating: Float(look.softbox) * 1.6 * smooth(0.78, 0.93, up))
                c *= roomScale
                if simd_dot(d, light) > keyCone { c += keyRadiance }
                let i = (y * width + x) * 3
                out[i] = c.x
                out[i + 1] = c.y
                out[i + 2] = c.z
            }
        }
        return out
    }
}
