// Metal shaders, compiled at runtime (SwiftPM builds don't run the Metal compiler).
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later

enum Shaders {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float4x4 viewProj;
        float4 eye;
        float2 viewport;       // drawable size in pixels
        uint hovered;
        uint selectedCount;
        float4 faceColor;
        float4 faceHoverColor;
        float4 faceSelectedColor;
        float4 regionColor;     // rgb + base alpha
        uint wholeBodies;       // a tool is picking bodies: hover and selection cover the whole body
        uint evenLight;         // sketching: lit evenly from the camera's side, with no glare moving over the faces
        float printLayer;       // print preview: layer height in mm
        float printNozzle;      // print preview: nozzle width in mm
        float4 clipPlane;       // section analysis: xyz = unit normal, w = distance; the side where dot(p, n) > w is cut away
        float4 viewDir;         // xyz = the way the camera looks; w = 1 when rays run parallel (orthographic)
        uint clipOn;
        float satin;            // the everyday view with its studio light (see satinShade): 1 when on
        uint hoverGroupCount;   // ids after the selected ones in the selection buffer that light up like the hovered one
        uint padClip1;
        float4 lightDir;        // render view: xyz = the way to the main light, w = its strength
        float4 renderParams;    // render view: x = 1 when on, y = the ambient light, z = 1 while drawing the reflection, w = its strength
        float4x4 lightViewProj; // render view: the main light's view, for the shadow map
        float4 shadowParams;    // render view: x = 1 when shadows are on, y = how wide the light is (tan of its angle), w = depth range of the map in mm
        float4 shadowExtent;    // render view: xy = what the map covers in mm, z = a texel in mm, w = height a reflection fades out at
        float4 cameraRight;     // xyz = the camera's right
        float4 cameraUp;        // xyz = the camera's up
        float4 sceneCenter;     // render view: xyz = the middle of the part, w = how far a shiny face's reflection reaches (the room's size)
        float4x4 invViewProj;   // render view: from the screen back to the world, for the depth the occlusion and refraction read
        float4 look1;           // render view: x = 1 for physical light, y = exposure (a multiplier), z = softbox, w = finish (gloss of plain bodies)
        float4 look2;           // render view: x = occlusion strength, y = its reach in mm, z = its samples, w = contact shadow strength
        float4 look3;           // render view: x = contact shadow reach in mm, y = this frame's number (turns the sample patterns), z = glass refraction (0 off)
        float4 envZenith;       // the room: rgb = overhead, w = brightness of the soft boxes round it
        float4 envSky;          // rgb = the sky at the horizon, w = the main light's reflection
        float4 envGroundA;      // rgb = the ground at the horizon
        float4 envGroundB;      // rgb = the ground straight down
        float4 envTint;         // rgb = the main light's colour
        float4 floorLit;        // the floor as the shader draws it (see FloorParams), for what glass shows of it: rgb lit, w = where it starts to fade
        float4 floorShadow;     // rgb = in shadow, w = where the fade ends
        float4 floorBack;       // rgb = the backdrop
        float4 floorCenter;     // xy = the middle of the floor
        float4 printStyle;      // print look: x = top pattern (0 crossing per layer, 1 one direction, 2 concentric, 3 Hilbert curve), y = seam (0 none, 1 a line, 2 random), z = walls
        float4 printSeam;       // print look: xy = where the seam's ray starts, zw = its direction (see printLook)
        float4 envParams;       // a photographed room (EnvironmentLight): x = its brightness (0 = none), y = the cube's roughest mip, zw = cos and sin of its turn about Z
        float4 envKey;          // rgb = its key light (irradiance / pi on a face turned to it; the key's direction is lightDir)
        float4 envFloor;        // rgb = the floor's light, linear: what it throws up onto the bodies, and what shiny faces show of it
        float4 envSH[9];        // its diffuse light without the key, from the upper half, as irradiance / pi in SH coefficients
    };

    struct FloorParams {
        float4 centerHalf;     // xy = the middle of the part, z = the floor's height, w = half the floor's side
        float4 lit;            // rgb = the floor as lit, w = where it starts to fade into the backdrop
        float4 backdrop;       // rgb = the backdrop, w = where the fade ends
        float4 shadowed;       // rgb = the floor where the main light does not reach
    };

    struct FaceVertex { packed_float3 position; packed_float3 normal; uint id; };
    struct Segment { packed_float3 a; packed_float3 b; uint id; };
    struct DrawParams {
        float4 color;
        float4 hoverColor;
        float4 selectColor;
        float thickness;       // pixels
        float depthBias;
        uint pickable;
        float selectedThickness; // pixels; a selected body edge's or sketch curve's width when set (see segmentFragment)
        uint style;            // DrawStyle bits: 1 only when hovered or selected, 2 dashed, 4 flat (unlit), 8 arrowhead
        float grow;            // pixels; an arrowhead's outline layer reaches this far past its edge
        float radius;          // pixels; the rounding of an arrowhead's corners
        float minLength;       // pixels; a segment shorter than this on screen is drawn this long (0 = as it is)
        float growSide;        // pixels; like grow, along an arrowhead's slanted sides (it fades to grow at the back)
        float dashPitch;       // pixels; a dashed line's dashes start this far apart
        float dashLength;      // pixels; (radius is half a dash's width, grow its outline)
        uint material;         // render view: 0 plain, 1 metal, 2 glass, 3 wood, 4 plastic
        float roughness;       // render view: plastic and metal, 0 to 1; -1 = the material's own
    };

    struct FaceOut {
        float4 position [[position]];
        float3 normal;
        float3 world;
        uint id [[flat]];
    };
    struct LineOut {
        float4 position [[position]];
        float across;          // -1 to 1 from one side of the line to the other
        float2 dir [[flat]];   // the line's direction on screen, in framebuffer pixels (y down), for dashes
        float2 tip [[flat]];   // an arrowhead's tip, or a dashed line's start, in framebuffer pixels
        uint id [[flat]];
        float fade;            // opacity of a fading line (style 512), 1 otherwise
    };
    // The pick ID is kept as four 8-bit channels (RGBA8Uint, little-endian, so the four bytes are the UInt32): iPads cannot
    // multisample a 32-bit integer format, and the ID buffer is multisampled like the picture.
    struct FragOut {
        float4 color [[color(0)]];
        uint4 id [[color(1)]];
    };
    static uint4 packID(uint v) { return uint4(v & 255u, (v >> 8) & 255u, (v >> 16) & 255u, (v >> 24) & 255u); }

    static bool isSelected(uint id, constant uint* sel, uint n) {
        for (uint i = 0; i < n; i++) { if (sel[i] == id) return true; }
        return false;
    }

    // A body edge (top bit set) is lit when it is selected, or its whole body is (a border).
    static bool edgeSelected(uint id, constant uint* sel, uint n) {
        return (id & 0x80000000u) != 0
            && (isSelected(id, sel, n) || isSelected((id & 0x3FF00000u) | 0xFFFFFu, sel, n));
    }

    static FaceOut transformFace(FaceVertex v, constant Uniforms& u) {
        FaceOut o;
        o.world = float3(v.position);
        o.position = u.viewProj * float4(o.world, 1.0);
        o.normal = float3(v.normal);
        o.id = v.id;
        return o;
    }

    vertex FaceOut faceVertex(uint vid [[vertex_id]],
                              device const FaceVertex* verts [[buffer(0)]],
                              constant Uniforms& u [[buffer(1)]]) {
        return transformFace(verts[vid], u);
    }

    // A rounded bead's tilt across one printed line: t runs -1 to 1 over its width; the tilt is steep
    // at the edges and flat in the middle. The sudden change where one line meets the next is the groove.
    static float beadTilt(float t) { return 0.3 * t * rsqrt(1.02 - 0.9 * t * t); }

    // One set of printed lines along `coord` (one unit = one line), as the tilt of the surface and how dark
    // the groove between lines is. Zoomed out, lines closer than `minPx` pixels would shimmer, so they are
    // drawn at the next wider spacing (every second line, ...) with the two nearest spacings cross-faded.
    // That is a lie about the layer height, so it only goes so far (about 2.8 times) before the lines fade
    // out instead of growing. Their grooves are lines of the finer spacing too, so nothing slides while
    // zooming. A little stronger the further out, softer the further in.
    static float2 printLines(float coord, float minPx) {
        float w = fwidth(coord);                       // lines per pixel
        float level = log2(max(minPx * w, 1.0));       // 0 = every line fits; 1 = every second line, ...
        float tooFar = 1.0 - smoothstep(1.5, 2.5, level);
        level = min(level, 2.5);
        float k = floor(level);
        float blend = smoothstep(0.0, 1.0, level - k);
        float pitch = exp2(k);
        float tA = 2.0 * fract(coord / pitch) - 1.0;
        float tB = 2.0 * fract(coord / (2.0 * pitch)) - 1.0;
        float tilt = mix(beadTilt(tA), beadTilt(tB), blend);
        float groove = mix(smoothstep(0.7, 1.0, abs(tA)), smoothstep(0.7, 1.0, abs(tB)), blend);
        float closeUp = 1.0 - smoothstep(minPx, 4.0 * minPx, 1.0 / max(w, 1e-4));  // 0 once a line is wide
        float gain = mix(0.6, 1.0, closeUp) * (1.0 + 0.2 * min(level, 1.5)) * tooFar;
        return float2(tilt, groove) * gain;
    }

    // Where cell (x, y) of an n × n grid (n a power of two) comes along a Hilbert curve through the grid.
    static uint hilbertIndex(uint n, uint x, uint y) {
        uint d = 0;
        for (uint s = n / 2; s > 0; s /= 2) {
            uint rx = (x & s) != 0 ? 1u : 0u, ry = (y & s) != 0 ? 1u : 0u;
            d += s * s * ((3u * rx) ^ ry);
            if (ry == 0) {
                if (rx == 1) { x = n - 1 - x; y = n - 1 - y; }
                uint t = x; x = y; y = t;
            }
        }
        return d;
    }

    // Bambu Studio's Hilbert curve top surface: one line a nozzle wide that winds through a grid of cells a nozzle apart,
    // filling it. Each cell holds the line's bend or straight piece: from its middle toward the one or two cells next to it
    // that come just before and after it along the curve. `coord` is the point in cells. Returns the tilt of the surface
    // across the line (xy) and how dark the groove is (z). The grid repeats every 64 cells; where it repeats, the curve's
    // two ends meet, so no seam shows.
    static float3 hilbertLines(float2 coord) {
        const uint n = 64u;
        float2 cell = floor(coord);
        float2 f = coord - cell;
        uint2 c = uint2(int2(cell) & int(n - 1));
        uint d = hilbertIndex(n, c.x, c.y);
        float2 nearest = float2(0.5);
        float best = 1e9;
        const int2 steps[4] = { int2(1, 0), int2(-1, 0), int2(0, 1), int2(0, -1) };
        for (int i = 0; i < 4; i++) {
            uint2 m = uint2((int2(c) + steps[i]) & int(n - 1));
            uint e = hilbertIndex(n, m.x, m.y);
            uint gap = d > e ? d - e : e - d;
            if (gap != 1u && gap != n * n - 1u) continue;
            // The piece of line from the cell's middle to the edge it shares with that neighbour.
            float2 a = float2(0.5), b = float2(0.5) + float2(steps[i]) * 0.5;
            float2 ab = b - a;
            float2 q = a + ab * clamp(dot(f - a, ab) / dot(ab, ab), 0.0, 1.0);
            float dist = length(f - q);
            if (dist < best) { best = dist; nearest = q; }
        }
        float t = clamp(best * 2.0, 0.0, 1.0);  // 0 on the line's middle, 1 where it meets the next line
        float2 away = best > 1e-4 ? (f - nearest) / best : float2(0.0);
        return float3(away * beadTilt(t), smoothstep(0.7, 1.0, t));
    }

    // What an FDM print looks like at this point: horizontal layer lines on walls and slopes, and on flat
    // faces perimeter lines along the edges with the lines of the top skin inside them. Changes the normal
    // and returns how much light the grooves between lines let in. `ring` is how far the point is from the
    // face's edge (mm). Approximate: nothing is sliced.
    // `style` (see Uniforms.printStyle) picks the top skin: 0, lines at 45 degrees that cross on every other layer (the design
    // view's print preview); 1, lines in one direction on every top surface (Bambu Studio's monotonic and rectilinear tops look
    // like this, as the last layer is all that shows); 2, concentric lines following the face's outline, the perimeters
    // carried on inward; 3, a Hilbert curve. It also gives the number of perimeters and the seam.
    // The seam is an approximation: Bambu Studio puts it at a corner it picks per layer. Here it is a thin ridge on the walls
    // where they cross a ray from the part's middle (`seam`: xy where it starts, zw its direction), which for "aligned" points
    // at the part's back left corner and for "back" straight back. "Random" puts a short blob at a new spot on every layer.
    static float printLook(thread float3& n, float3 world, float layer, float nozzle, float ring, float4 style, float4 seam) {
        float zl = world.z / layer;
        // Where the top skin's lines show (flat tops and bottoms) and where the layer lines do (walls and slopes). They do not
        // overlap: on a nearly flat curve both at once drew a crosshatch, where a print shows its layer lines (each layer's
        // edge, the steps of a gentle slope). Between the two (a slope of about 6 to 10 degrees) the lines fade out.
        float flatness = smoothstep(0.985, 0.995, abs(n.z));
        float sloped = 1.0 - smoothstep(0.97, 0.985, abs(n.z));
        float2 wall = printLines(zl, 4.0);
        int pattern = int(style.x + 0.5);

        // Perimeters: lines one nozzle wide, counted from the edge in. Zoomed out they widen to stay about
        // four pixels each.
        float perimeters = max(style.z, 1.0);
        float scale = max(1.0, 4.0 * fwidth(ring) / nozzle);
        float rd = ring / (nozzle * scale);
        float aa = fwidth(rd);
        float inRing = 1.0 - smoothstep(perimeters - aa, perimeters + aa, rd);
        float ringLine = smoothstep(0.7, 1.0, abs(2.0 * fract(rd) - 1.0)) * inRing;
        float divider = 1.0 - smoothstep(0.0, 0.12 + aa, abs(rd - perimeters));

        // Top skin: lines a nozzle wide at 45 degrees inside the perimeters, crossing on every other layer or all one way.
        float side = pattern == 0 && (int(floor(zl - 0.002)) & 1) != 0 ? 1.0 : -1.0;
        float2 across = float2(-side, 1.0) * 0.70710678;
        float2 skin = printLines(dot(world.xy, across) / nozzle, 4.0);
        float2 skinTilt = across * (0.3 * skin.x);
        float skinGroove = skin.y;
        float skinArea = 1.0 - inRing;  // where the skin's lines show: inside the perimeters
        if (pattern == 2) {
            // Concentric: the lines run along the outline, so they tilt the way the distance to the edge grows. That way is
            // worked out from how the distance and the point change between neighbouring pixels. Triangles that know no
            // edge (ring is huge) keep the straight lines.
            float2 gx = dfdx(world.xy), gy = dfdy(world.xy);
            float rx = dfdx(ring), ry = dfdy(ring);
            float det = gx.x * gy.y - gx.y * gy.x;
            float2 grad = abs(det) > 1e-12 ? float2(rx * gy.y - gx.y * ry, gx.x * ry - rx * gy.x) / det : float2(0.0);
            float2 inward = length(grad) > 1e-4 ? normalize(grad) : float2(0.0);
            float2 rings = printLines(min(ring, 1e5) / nozzle, 4.0);
            float known = ring < 1e5 ? 1.0 : 0.0;
            skinTilt = mix(skinTilt, inward * (0.3 * rings.x), known);
            skinGroove = mix(skinGroove, rings.y, known);
            ringLine *= 1.0 - known;  // the perimeters are just the outermost rings
            divider *= 1.0 - known;
            skinArea = mix(skinArea, 1.0, known);
        } else if (pattern == 3) {
            float2 coord = world.xy / nozzle;
            float w = max(fwidth(coord.x), fwidth(coord.y));   // cells per pixel
            float shown = 1.0 - smoothstep(0.25, 0.5, w);      // below about two pixels a cell, the curve would shimmer
            float3 h = hilbertLines(coord);
            skinTilt = h.xy * (0.3 * shown);
            skinGroove = h.z * shown;
        }
        skinTilt *= skinArea;
        skinGroove *= skinArea;

        // The seam: on walls only, a small ridge a little wider than a line, rougher on some layers than others.
        float seamGroove = 0.0;
        float2 seamTilt = float2(0.0);
        if (style.y > 0.5) {
            float2 dir = seam.zw;
            if (style.y > 1.5) {
                float a = 6.2831853 * fract(sin(floor(zl) * 12.9898) * 43758.5453);
                dir = float2(cos(a), sin(a));
            }
            float2 rel = world.xy - seam.xy;
            float acrossSeam = (rel.x * dir.y - rel.y * dir.x) / nozzle;  // in line widths, signed
            float fade = 1.0 - smoothstep(0.5, 1.5, fwidth(acrossSeam));   // thinner than a pixel or two: left out
            float s = clamp(acrossSeam / 0.9, -1.0, 1.0);
            float jitter = 0.6 + 0.4 * fract(sin(floor(zl) * 78.233) * 43758.5453);
            float bump = (1.0 - s * s) * jitter * fade * sloped * step(0.0, dot(rel, dir));
            if (style.y > 1.5) bump *= 1.0 - smoothstep(0.3, 0.5, abs(fract(zl) - 0.5));  // a blob, not the whole layer
            // Along the wall, the way acrossSeam grows: the ridge's sides tilt away from its middle.
            float2 along = length(n.xy) > 1e-3 ? normalize(float2(-n.y, n.x)) : float2(0.0);
            along *= dot(along, float2(dir.y, -dir.x)) < 0.0 ? -1.0 : 1.0;
            seamTilt = along * (0.6 * s * bump);
            seamGroove = bump * smoothstep(0.4, 1.0, abs(s)) + 0.3 * bump;
        }

        // The layer lines tilt the surface up and down the slope: straight up on a wall, along the surface on a gentle slope
        // (where tilting toward +Z would hardly move a normal that already points up).
        float3 uphill = float3(0.0, 0.0, 1.0) - n * n.z;
        uphill = length(uphill) > 1e-4 ? normalize(uphill) : float3(0.0, 0.0, 1.0);
        n = normalize(n + float3(skinTilt * flatness + seamTilt, 0.0) + uphill * (wall.x * sloped));
        return 1.0 - 0.1 * wall.y * sloped
                   - 0.04 * skinGroove * flatness
                   - 0.07 * ringLine * flatness
                   - 0.1 * divider * flatness
                   - 0.12 * seamGroove;
    }

    // The render view's shadow map: depth seen from the main light. A pixel is lit when nothing nearer the light is
    // in its way. The edge of a shadow is as soft as the light is wide: sharp where the shadow starts at the thing
    // casting it, softer the farther away it falls (a search for what blocks the light, then a filter as wide as
    // its distance asks for). The samples are turned by a different amount at every spot, so no pattern shows.
    static float2 vogelDisc(int i, int count, float turn) {
        float r = sqrt((float(i) + 0.5) / float(count));
        float a = float(i) * 2.39996323 + turn;
        return r * float2(cos(a), sin(a));
    }

    static float shadowVisibility(float3 world, float3 n, constant Uniforms& u, depth2d<float> map) {
        if (u.shadowParams.x < 0.5) return 1.0;
        float3 L = normalize(u.lightDir.xyz);
        float nl = dot(n, L);
        if (nl <= 0.0) return 1.0;  // turned away from the light: unlit already
        float texel = u.shadowExtent.z;
        float slope = clamp(sqrt(max(1.0 - nl * nl, 0.0)) / max(nl, 0.05), 0.0, 6.0);
        float4 c = u.lightViewProj * float4(world + n * texel * (1.5 + slope), 1.0);
        float2 uv = c.xy * float2(0.5, -0.5) + 0.5;
        if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) return 1.0;
        float range = u.shadowParams.w;
        float bias = texel * 2.0 / range;
        float zr = min(c.z, 0.9999);  // beyond the map's far plane: still behind everything in it, and in front of nothing
        constexpr sampler nearest(coord::normalized, filter::nearest, address::clamp_to_edge);
        constexpr sampler compare(coord::normalized, filter::linear, address::clamp_to_edge, compare_func::less_equal);
        float width = u.shadowParams.y;
        float2 extent = u.shadowExtent.xy;
        float turn = 6.2831853 * fract(sin(dot(world, float3(12.9898, 78.233, 37.719))) * 43758.5453 + u.look3.y * 0.61803);
        float2 search = min(width * range, 0.25 * min(extent.x, extent.y)) / extent;
        float blocked = 0.0, count = 0.0;
        // The search is denser toward the middle: a thin thing near the surface (a cable on the floor) shadows only the spots
        // right by it, and a search spread evenly over the widest blur the light allows would find it at one pixel and miss it
        // at the next, leaving its shadow in speckles.
        for (int i = 0; i < 24; i++) {
            float2 at = vogelDisc(i, 24, turn);
            float z = map.sample(nearest, uv + at * length(at) * length(at) * search);
            if (z < zr - bias) { blocked += z; count += 1.0; }
        }
        if (count < 0.5) return 1.0;
        float penumbra = max((zr - blocked / count) * range * width, texel * 1.5);
        float2 radius = penumbra / extent;
        float lit = 0.0;
        for (int i = 0; i < 28; i++) lit += map.sample_compare(compare, uv + vogelDisc(i, 28, turn + 1.0) * radius, zr - bias);
        return lit / 28.0;
    }

    // The way from a point to the viewer. In an orthographic view every ray runs the same way: `eye` is a point near the
    // model there, not where the rays start, and a face seen at a shallow angle (a cylinder's top) can lie in front of it.
    static float3 toViewer(float3 world, constant Uniforms& u) {
        return u.viewDir.w > 0.5 ? -normalize(u.viewDir.xyz) : normalize(u.eye.xyz - world);
    }

    // The room shiny things reflect (see RenderSettings.Environment): a sky overhead, a band at the horizon, the floor
    // below, tall soft boxes round it, a big panel overhead (the softbox) and the main light as a soft box (as far as it
    // reaches the point, `lit`). `rough` blurs it: a rough surface sees the room as a smooth gradient.
    struct Env {
        float3 zenith; float3 skyHorizon; float3 groundHorizon; float3 groundDown;
        float strips; float key; float3 tint; float soft; float stripFrom; float stripTo;
    };

    static Env envOf(constant Uniforms& u) {
        Env e;
        e.zenith = u.envZenith.xyz; e.skyHorizon = u.envSky.xyz; e.groundHorizon = u.envGroundA.xyz; e.groundDown = u.envGroundB.xyz;
        e.strips = u.envZenith.w; e.key = u.envSky.w; e.tint = u.envTint.xyz; e.soft = u.look1.z;
        // Physical light shows the soft boxes lower, down to the horizon, which is where a standing body's sides look.
        e.stripFrom = u.look1.x > 0.5 ? -0.3 : -0.05;
        e.stripTo = u.look1.x > 0.5 ? 0.1 : 0.2;
        return e;
    }

    static float3 studioEnv(float3 r, float3 L, float key, float lit, float sharp, float rough, Env e) {
        float up = r.z;
        float az = atan2(r.y, r.x);
        // A dim room with bright things in it, which is what makes a metal read as one: sky overhead, a darker band at
        // the horizon, the floor below (mostly light in the render view, darker straight down).
        float3 sky = mix(e.skyHorizon, e.zenith, smoothstep(0.15, 0.95, up));
        float3 ground = mix(e.groundHorizon, e.groundDown, smoothstep(-0.1, -0.85, up));
        float edge = 0.12 + 0.55 * rough;
        float3 c = mix(ground, sky, smoothstep(-edge, edge, up));
        // Tall soft boxes round the room, so faces turned different ways pick up different light.
        float contrast = (1.0 - rough) * (1.0 - rough);
        float strips = mix(0.3, smoothstep(0.86, 0.96, cos(az * 2.5 + 0.7)), contrast);
        c += e.strips * strips * smoothstep(e.stripFrom, e.stripTo, up) * smoothstep(0.85, 0.5, up);
        c += e.soft * 1.6 * smoothstep(mix(0.78, 0.4, rough), mix(0.93, 0.9, rough), up);
        float lobe = mix(sharp, min(sharp, 4.0), rough);
        c += key * lit * e.key * e.tint * pow(max(dot(r, L), 0.0), lobe) * mix(1.0, 0.35, rough);
        return c;
    }

    static float hash31(float3 p) {
        p = fract(p * 0.1031);
        p += dot(p, p.zyx + 31.32);
        return fract((p.x + p.y) * p.z);
    }

    static float valueNoise(float3 p) {
        float3 i = floor(p), f = fract(p);
        f = f * f * (3.0 - 2.0 * f);
        float a = mix(hash31(i), hash31(i + float3(1, 0, 0)), f.x);
        float b = mix(hash31(i + float3(0, 1, 0)), hash31(i + float3(1, 1, 0)), f.x);
        float c = mix(hash31(i + float3(0, 0, 1)), hash31(i + float3(1, 0, 1)), f.x);
        float d = mix(hash31(i + float3(0, 1, 1)), hash31(i + float3(1, 1, 1)), f.x);
        return mix(mix(a, b, f.y), mix(c, d, f.y), f.z);
    }

    // Wood grain, 0 (dark) to 1 (light): growth rings round an axis along x that lies off to one side of the part, so a
    // cut through it shows arcs, bent by slow waves, with fine fibres along the grain. It is fixed in the world.
    static float woodGrain(float3 w) {
        float wave = valueNoise(float3(w.x * 0.012, w.y * 0.05, w.z * 0.05));
        float r = length(w.yz - float2(-40.0, -70.0)) + wave * 7.0;
        float ring = fract(r / 3.2);
        float rings = ring * ring * (1.0 - 0.6 * smoothstep(0.85, 1.0, ring));
        float fibre = valueNoise(float3(w.x * 0.04, w.y * 3.2, w.z * 3.2));
        float blotch = valueNoise(w * 0.12);
        return clamp(0.5 * rings + 0.32 * fibre + 0.18 * blotch, 0.0, 1.0);
    }

    // The side of a face that faces the viewer (the same turning shadeFace does).
    static float3 facing(float3 normal, float3 world, constant Uniforms& u) {
        float3 n = normalize(normal);
        return dot(n, toViewer(world, u)) < 0.0 ? -n : n;
    }

    // MARK: render view, physical light

    // Colours as light: the shader works in linear light and shows it through a filmic curve (the same as
    // RenderSettings.display), so highlights roll off instead of clipping.
    static float3 toLinear(float3 c) { return pow(max(c, float3(0.0)), float3(2.2)); }
    static float3 filmicCurve(float3 x) { return clamp((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14), 0.0, 1.0); }
    // The curve on each channel alone bends a saturated colour as it brightens (gold goes lemon, as the strong channel is squeezed
    // and the weak ones are not). Put through the curve as its brightest channel, with the others scaled alike, a colour keeps its
    // hue; only light well past the screen's white goes over to the per-channel curve and so to white, as on film.
    static float3 display(float3 lin, float exposure) {
        float3 x = max(lin * exposure, float3(0.0));
        float peak = max(max(x.r, x.g), x.b);
        float3 kept = x * (filmicCurve(float3(peak)).r / max(peak, 1e-5));
        float3 t = mix(kept, filmicCurve(x), smoothstep(0.8, 3.0, peak));
        return pow(t, float3(1.0 / 2.2));
    }

    // A different number for every pixel, evenly spread (so the sample patterns don't clump).
    static float ign(float2 p) { return fract(52.9829189 * fract(dot(p, float2(0.06711056, 0.00583715)))); }

    // The world point at a screen position (uv, 0 to 1 from the top left) and a depth.
    static float3 unproject(float2 uv, float depth, constant Uniforms& u) {
        float4 p = u.invViewProj * float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, depth, 1.0);
        return p.xyz / p.w;
    }

    // Ambient occlusion: how much of the sky a point sees. Points in a hemisphere over the surface are looked up in the
    // depth of the bodies as the camera sees them; one that lies behind what is seen there is in something, and the
    // more of them are, the darker the corner. Returns 1 (open) to 0.
    static float ambientOcclusion(float3 world, float3 n, float2 pixel, constant Uniforms& u, depth2d<float> depthMap) {
        float strength = u.look2.x;
        if (strength <= 0.0) return 1.0;
        float radius = u.look2.y;
        int count = int(u.look2.z);
        constexpr sampler nearest(coord::normalized, filter::nearest, address::clamp_to_edge);
        float3 helper = abs(n.z) < 0.99 ? float3(0.0, 0.0, 1.0) : float3(1.0, 0.0, 0.0);
        float3 t = normalize(cross(helper, n));
        float3 b = cross(n, t);
        float turn = 6.2831853 * ign(pixel + u.look3.y * 5.588238);
        float3 origin = world + n * radius * 0.02;
        float occluded = 0.0;
        for (int i = 0; i < count; i++) {
            float2 d = vogelDisc(i, count, turn);
            float3 dir = t * d.x + b * d.y + n * sqrt(max(1.0 - dot(d, d), 0.0));
            float k = (float(i) + 0.5) / float(count);
            float3 s = origin + dir * radius * (0.12 + 0.88 * k);
            float4 clip = u.viewProj * float4(s, 1.0);
            float3 ndc = clip.xyz / clip.w;
            float2 uv = ndc.xy * float2(0.5, -0.5) + 0.5;
            if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) continue;
            float seen = depthMap.sample(nearest, uv);
            if (seen >= 1.0) continue;
            float3 p = unproject(uv, seen, u);
            if (dot(p - s, toViewer(s, u)) > radius * 0.03) {  // what is seen there is nearer the camera than the point: the point is inside it
                occluded += 1.0 - smoothstep(radius * 0.5, radius * 1.4, length(p - world));
            }
        }
        float open = 1.0 - clamp(occluded / float(count) * 1.7, 0.0, 1.0);
        return mix(1.0, open * open, strength);
    }

    // The same for the everyday view, which has few samples and is looked at from very near. Instead of asking whether something is in
    // front of a point, which stains a face beside anything that merely stands in front of it on screen, it asks how high what is seen
    // round the point rises over the surface there, and counts it less the farther away it really is.
    static float cornerShade(float3 world, float3 n, float2 pixel, constant Uniforms& u, depth2d<float> depthMap) {
        float strength = u.look2.x, radius = u.look2.y;
        if (strength <= 0.0) return 1.0;
        int count = int(u.look2.z);
        constexpr sampler nearest(coord::normalized, filter::nearest, address::clamp_to_edge);
        float3 v = toViewer(world, u);
        float3 right = normalize(cross(abs(v.z) < 0.99 ? float3(0.0, 0.0, 1.0) : float3(1.0, 0.0, 0.0), v)), up = cross(v, right);
        float turn = 6.2831853 * ign(pixel);
        float shade = 0.0;
        for (int i = 0; i < count; i++) {
            float2 d = vogelDisc(i, count, turn);
            d *= length(d);  // denser toward the middle, where it matters most
            float4 clip = u.viewProj * float4(world + (right * d.x + up * d.y) * radius, 1.0);
            float2 uv = clip.xy / clip.w * float2(0.5, -0.5) + 0.5;
            if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) continue;
            float seen = depthMap.sample(nearest, uv);
            if (seen >= 1.0) continue;
            float3 way = unproject(uv, seen, u) - world;
            float far = length(way), near = saturate(1.0 - far * far / (radius * radius));
            shade += near * saturate((dot(way, n) - radius * 0.01) / max(far, radius * 0.01));
        }
        return 1.0 - strength * saturate(shade / float(count) * 3.2);
    }

    // Contact shadows: a short march from the point toward the main light through the same depth. Sharp where the
    // shadow map's soft shadow is not, right where bodies touch the floor and each other.
    static float contactShadow(float3 world, float3 n, float2 pixel, constant Uniforms& u, depth2d<float> depthMap) {
        float strength = u.look2.w;
        if (strength <= 0.0) return 1.0;
        float3 L = normalize(u.lightDir.xyz);
        if (dot(n, L) <= 0.0) return 1.0;
        float reach = u.look3.x;
        constexpr sampler nearest(coord::normalized, filter::nearest, address::clamp_to_edge);
        float jitter = ign(pixel + u.look3.y * 3.17);
        float3 origin = world + n * reach * 0.012;
        float hit = 0.0;
        for (int i = 0; i < 12; i++) {
            float3 s = origin + L * reach * (0.04 + 0.96 * ((float(i) + jitter) / 12.0));
            float4 clip = u.viewProj * float4(s, 1.0);
            float3 ndc = clip.xyz / clip.w;
            float2 uv = ndc.xy * float2(0.5, -0.5) + 0.5;
            if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) continue;
            float seen = depthMap.sample(nearest, uv);
            if (seen >= 1.0) continue;
            float3 p = unproject(uv, seen, u);
            float inFront = dot(p - s, toViewer(s, u));
            if (inFront > reach * 0.015 && inFront < reach * 0.3) hit += 1.0;
        }
        // Three steps in shadow make it whole: at a shadow's edge, where one pixel's march just catches the body and its
        // neighbour's just misses, the shadow fades in instead of showing as dots.
        return 1.0 - strength * saturate(hit / 3.0);
    }

    static float distributionGGX(float nh, float a) {
        float a2 = a * a;
        float d = nh * nh * (a2 - 1.0) + 1.0;
        return a2 / (3.14159265 * d * d + 1e-5);
    }

    // MARK: render view, a photographed room (an HDRI, baked by EnvironmentBaker)

    // From the world into the photograph's own frame: it is turned about Z by the angle whose cos and sin are envParams.zw.
    static float3 toEnvironment(float3 d, constant Uniforms& u) {
        float c = u.envParams.z, s = u.envParams.w;
        return float3(c * d.x + s * d.y, -s * d.x + c * d.y, d.z);
    }

    // The diffuse light a face turned toward n gets, as irradiance / pi, without the key: the photograph's upper half (its SH),
    // and below the horizon the Render view's own floor (an even floor of radiance F gives a face F (1 - n.z) / 2). The floor
    // right round a body lies mostly in its shadow, so it throws up the floor's light without the key (envFloor.w of it).
    static float3 hdriDiffuse(float3 n, constant Uniforms& u) {
        float3 d = toEnvironment(n, u);
        float b[9] = {0.282095, 0.488603 * d.y, 0.488603 * d.z, 0.488603 * d.x, 1.092548 * d.x * d.y, 1.092548 * d.y * d.z,
                      0.315392 * (3.0 * d.z * d.z - 1.0), 1.092548 * d.x * d.z, 0.546274 * (d.x * d.x - d.y * d.y)};
        float3 e = float3(0.0);
        for (int i = 0; i < 9; i++) e += u.envSH[i].rgb * b[i];
        return max(e, float3(0.0)) + u.envFloor.rgb * (u.envFloor.w * (0.5 - 0.5 * n.z));
    }

    // What a surface of this roughness reflects along r: the cube's mip for it. A ray that points down meets the Render view's
    // floor (its studio sweep), not the floor of the photographed room, so it shows the floor's own light; the change is as
    // soft as the reflection is blurred.
    static float3 hdriSpecular(float3 r, float rough, constant Uniforms& u, texturecube<float> envMap) {
        constexpr sampler s(filter::linear, mip_filter::linear);
        float3 c = envMap.sample(s, toEnvironment(r, u), level(rough * u.envParams.y)).rgb * u.envParams.x;
        float below = 1.0 - smoothstep(-0.06 - 0.35 * rough, 0.02 + 0.35 * rough, r.z);
        return mix(c, u.envFloor.rgb, below);
    }

    // Light on a body from a photographed room, image-based: the diffuse light (SH, plus the key, which is what shadows take away)
    // and the room reflected, split-sum (the cube's mip for the roughness times the BRDF table's scale and bias on F0). Energy
    // stays right: the diffuse layer gets only what the reflection leaves (1 - its directional albedo), and a metal has none.
    static float3 hdriShade(float3 n, float3 v, float3 albedo, bool metal, float rough, float lit, float ao, float g,
                            constant Uniforms& u, texturecube<float> envMap, texture2d<float> envLUT) {
        constexpr sampler table(filter::linear, address::clamp_to_edge);
        float3 L = normalize(u.lightDir.xyz);
        float nv = max(dot(n, v), 1e-3);
        float nl = max(dot(n, L), 0.0);
        float3 irradiance = hdriDiffuse(n, u) * ao + u.envKey.rgb * (nl * lit * mix(1.0, g, 0.5));
        float3 f0 = metal ? albedo : float3(0.04);
        float2 ab = envLUT.sample(table, float2(nv, rough)).rg;
        float3 directional = f0 * ab.x + ab.y;
        // The single-scattering table loses the light that bounces between microfacets more than once, which darkens rough
        // metals; this adds it back (Fdez-Agüera 2019).
        float3 multiple = 1.0 + f0 * (1.0 / max(ab.x + ab.y, 0.05) - 1.0);
        float3 r = reflect(-v, n);
        // The lobe of a rough surface leans toward the normal (its peak is off the mirror direction).
        float3 rd = normalize(mix(r, n, rough * rough));
        float3 room = hdriSpecular(rd, rough, u, envMap);
        // Where the reflection looks at the key and the key is shadowed here, the reflection of the key is shadowed too.
        float keyward = smoothstep(0.55, 0.95, dot(rd, L)) * (1.0 - rough * 0.5);
        room *= mix(1.0, lit, keyward);
        float3 reflected = room * directional * multiple * mix(1.0, ao, 0.85) * g;
        // A photo studio's walls are white and close (a real product shot flags them black), and a rough plastic reflects all of
        // them a little: a pale haze over its colour that a print does not show. The broad reflection of a rough dielectric is
        // damped; a glossy one keeps its crisp reflections of the lights, and a metal (all reflection) is left as it is.
        if (!metal) reflected *= mix(0.45, 1.0, (1.0 - rough) * (1.0 - rough));
        float3 diffuse = metal ? float3(0.0) : albedo * (1.0 - directional) * irradiance;
        return display(diffuse + reflected, u.look1.y);
    }

    // Light on a body, in linear light: the main light (with a GGX highlight), a fill, ambient light from the room and
    // the softbox (dimmed by occlusion), and the room reflected in it, more at grazing angles and blurrier the rougher
    // the finish. Returns what the screen shows. `groove` (1 = none) is how much light reaches the bottom of the grooves
    // between printed lines (see printLook): it shuts out mostly the light from the room (like occlusion), the main light
    // a little, and the room's reflection, which a groove's walls hide. A photographed room lights it its own way (hdriShade).
    static float3 physicalShade(float3 n, float3 v, float3 world, float3 base, uint material, float lit, float ao,
                                float roughness, constant Uniforms& u, texturecube<float> envMap, texture2d<float> envLUT,
                                float groove = 1.0) {
        float g = clamp(groove, 0.0, 1.0);
        ao *= g * g;
        Env e = envOf(u);
        float3 L = normalize(u.lightDir.xyz);
        float3 albedo = toLinear(base);
        bool metal = material == 1u;
        float rough = metal ? 0.2 : (material == 3u ? 0.5 : mix(0.85, 0.12, u.look1.w));
        if (roughness >= 0.0) rough = mix(0.05, 0.95, roughness);  // plastic and metal: 0 polished, 1 matte
        if (u.envParams.x > 0.0) return hdriShade(n, v, albedo, metal, rough, lit, ao, g, u, envMap, envLUT);
        float nl = max(dot(n, L), 0.0), nv = max(dot(n, v), 1e-3);
        float brightness = u.lightDir.w;
        float3 key = e.tint * (brightness * 1.5);
        float2 h = float2(L.x * -0.1736 - L.y * 0.9848, L.x * 0.9848 - L.y * 0.1736);
        float3 fillDir = normalize(float3(h / max(length(h), 1e-4), 0.35));
        float fill = max(dot(n, fillDir), 0.0) * 0.25 * brightness;
        float3 sky = e.zenith * 0.8 + e.skyHorizon * 0.2;
        float3 ambient = mix(e.groundHorizon * 0.5, sky, 0.5 + 0.5 * n.z) * (u.renderParams.y * 0.28);
        float soft = u.look1.z * 0.3 * max(n.z, 0.0);
        float3 irradiance = key * (nl * lit * mix(1.0, g, 0.5)) + float3(fill * g) + (ambient + float3(soft)) * ao;
        float3 f0 = metal ? albedo : float3(0.04);
        float3 diffuse = metal ? float3(0.0) : albedo * 0.96;
        float3 hv = normalize(L + v);
        float nh = max(dot(n, hv), 0.0), vh = max(dot(v, hv), 0.0);
        float a = max(rough * rough, 0.02);
        float k = (rough + 1.0) * (rough + 1.0) / 8.0;
        float visibility = 0.25 / ((nl * (1.0 - k) + k) * (nv * (1.0 - k) + k));
        float3 fresnel = f0 + (1.0 - f0) * pow(1.0 - vh, 5.0);
        float3 highlight = min(fresnel * (distributionGGX(nh, a) * visibility * nl) * key * lit, float3(6.0));
        // The room reflected, looked up from the middle of the room so a big flat face shows a gradient.
        float3 r = reflect(-v, n);
        float3 look = normalize((world - u.sceneCenter.xyz) + normalize(mix(r, n, 0.2)) * u.sceneCenter.w);
        float3 room = studioEnv(look, L, brightness, lit, mix(400.0, 6.0, rough), rough, e);
        if (metal) room = pow(max(room, float3(0.0)), float3(1.7)) * 1.25;
        else {
            // The lights in a room are far brighter than the walls: a glossy plastic shows them as clear streaks and dots, a rough
            // one only as a faint sheen (the room is blurred and flattened by the roughness, above, and the boost fades with it).
            // Only what is brighter than the sky is a light. Boosting the whole room (the sky overhead is about 1) laid a pale veil
            // over every face of a glossy coloured plastic, which washed silk gold out to cream; the sky stays as it is, so the
            // body keeps its colour and the lights show as streaks (across the printed lines, as bands).
            float gloss = 1.0 - rough;
            float3 lights = max(room - float3(1.1), float3(0.0));
            room += lights * (3.5 * gloss * gloss);
        }  // a polished metal is all contrast: dark where the room is dim, bright where it is lit
        float3 fEnv = f0 + (max(float3(1.0 - rough), f0) - f0) * pow(1.0 - nv, 5.0);
        float3 reflected = room * fEnv * mix(1.0, ao, 0.85) * g;
        // What the surface reflects does not also go into the plastic underneath: the colour beneath gets the rest.
        return display(diffuse * irradiance * (1.0 - fEnv) + highlight + reflected, u.look1.y);
    }

    // What a glass body shows of what lies behind it when the glass bends the light: the view ray is turned as it enters
    // (index 1.5), travels as far as the glass is thick (the farthest glass surface behind this one) and comes out
    // turned back about half way, to land on the floor (as lit and shadowed there) or on the room. Thicker glass is
    // darker. rgb = what is seen (as it shows on the screen), a = how much of the picture it replaces: 0 where a body
    // stands behind (that one is not bent, it is only seen through the glass).
    static float4 glassRefraction(float3 world, float3 n, float3 v, float2 uv, float3 tint, constant Uniforms& u,
                                  depth2d<float> shadowMap, depth2d<float> sceneDepth, depth2d<float> backDepth,
                                  texturecube<float> envMap) {
        constexpr sampler nearest(coord::normalized, filter::nearest, address::clamp_to_edge);
        if (sceneDepth.sample(nearest, uv) < 1.0) return float4(0.0);
        float room = u.sceneCenter.w;
        float thickness = room * 0.08;
        float back = backDepth.sample(nearest, uv);
        if (back > 0.0) thickness = max(length(unproject(uv, back, u) - world), room * 0.005);
        float3 d = refract(-v, n, 1.0 / 1.5);
        float3 leaving = normalize(mix(d, -v, 0.5));
        float3 exitPoint = world + d * thickness;
        float3 color;
        if (leaving.z < -0.01 && exitPoint.z > u.floorCenter.z) {
            float3 hit = exitPoint + leaving * ((exitPoint.z - u.floorCenter.z) / -leaving.z);
            float lit = shadowVisibility(hit, float3(0.0, 0.0, 1.0), u, shadowMap);
            float fade = smoothstep(u.floorLit.w, u.floorShadow.w, length(hit.xy - u.floorCenter.xy));
            color = mix(mix(u.floorShadow.rgb, u.floorLit.rgb, lit), u.floorBack.rgb, fade);
        } else if (u.envParams.x > 0.0) {
            color = display(hdriSpecular(leaving, 0.1, u, envMap), u.look1.y);
        } else {
            color = display(studioEnv(leaving, normalize(u.lightDir.xyz), u.lightDir.w, 1.0, 40.0, 0.2, envOf(u)) * 0.9, u.look1.y);
        }
        float3 absorb = pow(clamp(tint, float3(0.05), float3(1.0)), float3(thickness / (room * 0.45)));
        return float4(color * absorb, u.look3.z);
    }

    // MARK: the everyday view's studio light

    // The room a body mirrors while you design: a bright sky, a dim horizon, a darker ground, one big soft lamp and two weaker ones.
    // It stands still in the world, so turning the part makes the light glide over it, which is what shows its shape.
    // `lamps`: how strong the tall lamps' streaks are, from 0 to 1.
    static float3 satinRoom(float3 d, float lamps) {
        float3 horizon = float3(0.46, 0.48, 0.52);
        float3 c = mix(horizon, float3(0.98, 1.0, 1.04), smoothstep(-0.05, 0.8, d.z));
        c = mix(c, float3(0.42, 0.42, 0.44), smoothstep(-0.05, -0.8, d.z));
        c += 0.36 * smoothstep(0.55, 0.99, dot(d, float3(-0.451, -0.551, 0.702)));
        c += float3(0.34, 0.36, 0.40) * smoothstep(0.72, 0.99, dot(d, float3(0.892, -0.105, 0.440)));
        c += float3(0.26, 0.25, 0.23) * smoothstep(0.70, 0.99, dot(d, float3(0.103, 0.929, 0.356)));
        // Tall lamps standing round the part, down to below its level: seen from above, a wall mirrors what is low in the room, and
        // these are the streaks that run along a rod or round a hole.
        float low = smoothstep(-0.95, -0.55, d.z) * (1.0 - smoothstep(0.15, 0.6, d.z));
        float2 a = d.xy / max(length(d.xy), 1e-3);
        c += (1.0 - lamps) * low * 0.42;  // what the lamps no longer give in streaks comes evenly from all round
        c += lamps * low * (0.60 * smoothstep(0.55, 1.0, dot(a, float2(0.920, -0.391))) + 0.30 * smoothstep(0.65, 1.0, dot(a, float2(-0.309, -0.951)))
                    + 0.52 * smoothstep(0.55, 1.0, dot(a, float2(-0.940, 0.342))) + 0.30 * smoothstep(0.65, 1.0, dot(a, float2(0.391, 0.920))));
        return c;
    }

    // A body in that room: satin plastic with a soft sheen. A grey or white one mirrors the lamps only faintly: at full strength their
    // streaks made it look like polished metal. `plain`: a body without a colour of its own. `lighting` is the light from beside the
    // camera, which keeps two faces next to each other apart from every side.
    static float3 satinShade(float3 n, float3 v, float3 world, float3 base, float lighting, float spec, float occlusion, bool plain,
                             constant Uniforms& u) {
        // A brushed surface's reflection leans toward its normal, and where on the part it is seen from counts too: a big flat face
        // shows a gradient instead of one flat grey.
        float3 r = normalize(mix(reflect(-v, n), n, 0.3));
        // A pale colour gets less of the light and more of the room: in the full light a white top would be all white, with nothing
        // left to tell a slope by, and it is the room's light and dark that show one.
        float light = dot(base, float3(0.3, 0.59, 0.11)), pale = plain ? 0.0 : smoothstep(0.65, 0.9, light);
        // Pure white is drawn as white paper is, a little under it: otherwise its shine and its tops are all lost in the light background.
        if (!plain) base *= min(1.0, 0.96 / max(light, 1e-3));
        float3 room = satinRoom(normalize((world - u.sceneCenter.xyz) / max(u.sceneCenter.w, 1.0) * 0.9 + r), plain ? 0.25 : mix(1.0, 0.25, pale));
        float rim = pow(1.0 - max(dot(n, v), 0.0), 4.0);
        float3 c;
        if (plain) {
            c = base * (0.52 * lighting + 0.66 * room) + 0.08 * rim * room + spec * 0.25;
        } else {
            c = base * (0.20 * pale +mix(0.80, 0.32, pale) * lighting + mix(0.24, 0.38, pale) * room) + (0.05 + 0.20 * rim) * room * 0.6 + spec * 0.5;
        }
        c *= mix(occlusion, 1.0, pale);
        // Bright spots roll off instead of clipping to white.
        // A plain body stops short of it, so that a bright face still stands out from the light background.
        float knee = plain ? 0.60 : mix(0.8, 0.76, pale), most = plain ? 0.25 : 0.2;
        float3 over = max(c - knee, float3(0.0));
        c = min(c, float3(knee)) + most * (1.0 - exp(-over / most));
        // White stays white all round: light tops over mid grey sides looked like silver. Only what is dark is lifted, so the shine stays,
        // and not as far as the tops: with walls as light as those the shape is lost.
        c += 0.68 * pale * max(base * mix(0.878, 0.97, smoothstep(0.5, 0.95, n.z)) - c, float3(0.0));
        // On a pale part the shade of the corners comes after that, and a little stronger: a bright face would swallow it.
        c *= mix(1.0, pow(max(occlusion, 0.0), 1.1), pale);
        // And a weak light runs low over its tops, from the side the ground shadow falls away from: it leaves a flat top as it is, and
        // shows a shallow slope from wherever it is looked at.
        float slope = dot(n.xy, float2(-0.786, -0.618));
        return c + base * (pale * smoothstep(0.3, 0.8, n.z) * 0.84 * slope / (1.0 + 10.0 * abs(slope)));
    }

    // Lighting, hover and selection colours; `print` gives the surface the look of an FDM print. `lit` is how much of
    // the main light of the render view reaches the point (1 without shadows).
    static FragOut shadeFace(float3 normal, float3 world, uint id, bool print, float ring,
                             constant Uniforms& u, constant uint* sel, constant DrawParams& p,
                             texturecube<float> envMap, texture2d<float> envLUT, float lit = 1.0, float occlusion = 1.0,
                             float4 refraction = float4(0.0), bool whole = false) {
        float3 n = normalize(normal);
        float3 v = toViewer(world, u);
        if (u.evenLight != 0) v = -normalize(u.viewDir.xyz);  // the same for every pixel: a flat face is one shade
        // Glass is drawn in two passes: the faces turned away from the viewer first, then those turned toward it.
        bool turnedAway = dot(n, v) < 0.0;
        if (!whole && (p.style & 2048u) != 0u && !turnedAway) discard_fragment();
        if (!whole && (p.style & 4096u) != 0u && turnedAway) discard_fragment();
        if (turnedAway) n = -n;
        float groove = 1.0;
        if (print) groove = printLook(n, world, max(u.printLayer, 0.01), max(u.printNozzle, 0.05), ring, u.printStyle, u.printSeam);
        // The key light sits up and to the right of the camera. The offset is in the camera's own axes: a world-space
        // offset added to the view vector swings the light round the model as the camera orbits, so a face seen from
        // behind the offset lit and darkened from one angle to the next.
        float3 key = normalize(v + 0.25 * u.cameraRight.xyz + 0.6 * u.cameraUp.xyz);
        float diffuse = max(dot(n, key), 0.0);
        float spec = print ? pow(max(dot(reflect(-key, n), v), 0.0), 14.0) * 0.07
                           : pow(max(dot(reflect(-key, n), v), 0.0), 40.0) * 0.18;
        float lighting = 0.32 + 0.68 * diffuse;
        if (u.renderParams.x > 0.5 && u.evenLight == 0) {
            // The render view: a main light that stays where it is set in the world, a weaker fill from the side, and ambient light that is stronger on faces turned up. (RenderSettings.shade is this sum
            // for a face turned straight up.)
            float3 L = normalize(u.lightDir.xyz);
            // The fill stands 100° round from the main light and low, so it reaches the side the main light misses.
            float2 h = float2(L.x * -0.1736 - L.y * 0.9848, L.x * 0.9848 - L.y * 0.1736);
            float3 fillDir = normalize(float3(h / max(length(h), 1e-4), 0.35));
            float mainLight = max(dot(n, L), 0.0);
            float fill = max(dot(n, fillDir), 0.0);
            lighting = u.renderParams.y * (0.7 + 0.3 * n.z) * occlusion + u.lightDir.w * (0.7 * mainLight * lit + 0.3 * fill);
            spec = pow(max(dot(reflect(-L, n), v), 0.0), 40.0) * 0.2 * u.lightDir.w * step(0.001, mainLight) * lit;
        }
        if (u.evenLight != 0) spec = 0.0;
        if (p.material == 4u && u.renderParams.x > 0.5 && u.evenLight == 0) {
            // Plastic without physical light: the main light's highlight, tight and bright when it is glossy and broad and dull when it
            // is rough, and a little sheen at grazing angles.
            float r = p.roughness >= 0.0 ? p.roughness : 0.35;
            float3 Lp = normalize(u.lightDir.xyz);
            spec = pow(max(dot(reflect(-Lp, n), v), 0.0), mix(180.0, 7.0, r)) * mix(0.55, 0.08, r)
                 * u.lightDir.w * step(0.001, max(dot(n, Lp), 0.0)) * lit
                 + pow(1.0 - max(dot(n, v), 0.0), 4.0) * 0.12 * (1.0 - r);
        }
        // The body's colour (its own from the Appearance panel, or the palette's), with hover and
        // selection colours made from it (see Renderer.tint).
        float3 base = p.color.rgb;
        // Face and edge ids carry their body in bits 20-29; "(body) | 0xFFFFF" stands for the whole body.
        uint bodyBits = id & 0x3FF00000u;
        bool hoverBody = u.wholeBodies != 0 && u.hovered != 0 && (u.hovered & 0x40000000u) == 0
                         && (u.hovered & 0x3FF00000u) == bodyBits;
        if (id == u.hovered || hoverBody) base = p.hoverColor.rgb;
        if (isSelected(id, sel, u.selectedCount) || isSelected(bodyBits | 0xFFFFFu, sel, u.selectedCount))
            base = p.selectColor.rgb;
        FragOut o;
        o.color = (p.style & 4u) != 0 ? float4(base, 1.0) : float4(base * lighting * groove + spec, 1.0);
        if (u.satin > 0.5 && !print && (p.style & 4u) == 0) {
            bool plain = all(abs(p.color.rgb - u.faceColor.rgb) < float3(0.002));
            o.color.rgb = satinShade(n, v, world, base, lighting, spec, occlusion, plain, u);
        }
        float opacity = 1.0;
        // The print look takes part in the Render view's light too: its tilted normal breaks the highlights and the room's
        // reflection into bands, one per printed line, and its grooves shade like occlusion (see physicalShade).
        bool physical = u.look1.x > 0.5 && (p.style & 4u) == 0 && u.renderParams.x > 0.5 && u.evenLight == 0;
        if (physical && p.material != 2u) {
            // Physical light: plain, metal and wood bodies are all lit the same way, only the finish differs.
            float3 surface = p.material == 3u ? base * mix(0.6, 1.12, woodGrain(world)) : base;
            o.color = float4(physicalShade(n, v, world, surface, p.material, lit, occlusion, p.roughness, u, envMap, envLUT, groove), 1.0);
        } else if (p.material != 0u && p.material != 4u && (p.style & 4u) == 0 && u.renderParams.x > 0.5 && u.evenLight == 0) {
            // Materials (render view). The colour is the metal's colour, the glass's tint, the wood's base shade.
            float3 L = normalize(u.lightDir.xyz);
            float ndv = clamp(dot(n, v), 0.0, 1.0);
            float fresnel = pow(1.0 - ndv, 5.0);
            float3 r = reflect(-v, n);
            if (p.material == 1u) {
                // The studio is a room round the part, not at infinity, so a big flat face reflects a gradient (the lookup runs from the room's middle).
                float3 env = studioEnv(normalize((world - u.sceneCenter.xyz) + normalize(mix(r, n, 0.2)) * u.sceneCenter.w), L, u.lightDir.w, lit, 28.0, 0.0, envOf(u)) * mix(0.6, 1.0, lit);
                float3 F = base + (1.0 - base) * fresnel;
                o.color.rgb = (F * env * 0.9 + base * lighting * 0.1) * groove;
            } else if (p.material == 3u) {
                float3 wood = base * mix(0.6, 1.12, woodGrain(world));
                o.color.rgb = wood * lighting * groove + spec * 0.8;
            } else {
                // Glass: see-through and tinted, with the studio mirrored in it (a little head-on, a lot at grazing angles), a hard
                // highlight from the main light, and the inside of the far wall seen through the near one (drawn first, `glassBack`).
                float3 rr = normalize((world - u.sceneCenter.xyz) + r * u.sceneCenter.w);
                float3 room = studioEnv(rr, L, 0.0, 1.0, 1.0, 0.0, envOf(u)) * 1.35;
                // A photographed room is reflected as it is, from the side of the glass that faces it (no room-sized parallax).
                if (physical && u.envParams.x > 0.0) room = hdriSpecular(r, 0.03, u, envMap);
                if (physical) room = display(room, u.look1.y);
                float F = 0.11 + 0.89 * pow(1.0 - ndv, 3.5);
                float highlight = clamp(u.lightDir.w * lit * 2.5 * pow(max(dot(rr, L), 0.0), 220.0), 0.0, 0.9);
                float3 tint = base * (0.55 + 0.45 * lighting);
                if ((p.style & 2048u) != 0u) {
                    // The far wall: tinted light that has come through the glass, with a dimmer reflection of the room.
                    float a = clamp(0.2 + 0.45 * F, 0.0, 0.9);
                    o.color = float4((tint * 0.7 * 0.2 + room * F * 0.55 + highlight * 0.5) / max(a, 0.001), a);
                } else if (physical && refraction.a > 0.0) {
                    // Bent: the picture behind is replaced by what the glass shows (the transmitted part), plus the room reflected.
                    float Fr = 0.05 + 0.95 * pow(1.0 - ndv, 4.0);
                    float w = refraction.a;
                    float a = clamp(1.0 - (1.0 - Fr) * (1.0 - w) + highlight, 0.0, 0.995);
                    o.color = float4(((1.0 - Fr) * w * refraction.rgb + room * Fr + highlight) / max(a, 0.001), a);
                } else {
                    float absorbed = 0.14;
                    float a = clamp(absorbed + F + highlight, 0.0, 0.97);
                    o.color = float4((tint * absorbed + room * F + highlight) / a, a);
                }
                opacity = 0.35;
            }
        }
        // A see-through body shows as faintly in the floor's reflection (its colour's alpha is the share each of its two layers takes).
        if (p.material != 2u) opacity *= 1.0 - (1.0 - p.color.a) * (1.0 - p.color.a);
        // The reflection in the floor: opaque only where the body meets the floor, and fading out with the height.
        if (u.renderParams.z > 0.5) o.color.a = opacity * u.renderParams.w * (1.0 - smoothstep(0.0, max(u.shadowExtent.w, 1.0), world.z - u.floorCenter.z));
        // A see-through body (the Appearance panel's Opacity, drawn in the glass passes with its opacity in the colour's alpha).
        if (p.material != 2u && (p.style & 6144u) != 0u) o.color.a = p.color.a;
        o.id = packID(id);
        return o;
    }

    struct FloorOut {
        float4 position [[position]];
        float2 xy;
    };

    vertex FloorOut floorVertex(uint vid [[vertex_id]],
                                constant Uniforms& u [[buffer(1)]],
                                constant FloorParams& f [[buffer(3)]]) {
        float2 corner = float2((vid & 1) != 0 ? 1.0 : -1.0, (vid & 2) != 0 ? 1.0 : -1.0);
        float2 xy = f.centerHalf.xy + corner * f.centerHalf.w;
        FloorOut o;
        o.position = u.viewProj * float4(xy, f.centerHalf.z, 1.0);
        o.xy = xy;
        return o;
    }

    fragment FragOut floorFragment(FloorOut in [[stage_in]],
                                   constant Uniforms& u [[buffer(1)]],
                                   constant FloorParams& f [[buffer(3)]],
                                   depth2d<float> shadowMap [[texture(1)]],
                                   depth2d<float> viewDepth [[texture(3)]],
                                   texture2d<float> occlusionMap [[texture(5)]]) {
        float3 spot = float3(in.xy, f.centerHalf.z);
        float3 up = float3(0.0, 0.0, 1.0);
        float lit = shadowVisibility(spot, up, u, shadowMap);
        // Right at the foot of a body the floor is darker than its soft shadow says: contact shadow and occlusion.
        lit = min(lit, contactShadow(spot, up, in.position.xy, u, viewDepth));
        constexpr sampler nearestSampler(coord::normalized, filter::nearest, address::clamp_to_edge);
        float occlusion = u.look2.x > 0.0 ? occlusionMap.sample(nearestSampler, in.position.xy / u.viewport).r : 1.0;
        float t = smoothstep(f.lit.w, f.backdrop.w, length(in.xy - f.centerHalf.xy));
        FragOut o;
        o.color = float4(mix(mix(f.shadowed.rgb, f.lit.rgb, lit) * occlusion, f.backdrop.rgb, t), 1.0);
        o.id = packID(0);
        return o;
    }

    // The everyday view's soft shadow on the ground: only the darkness, laid over the background and under the grid.
    // It is made once into a picture of the ground (groundShadowBake), and again only when the bodies change: the light stands still.
    // `shadowed.w` is how dark it gets.
    fragment FragOut groundShadowFragment(FloorOut in [[stage_in]],
                                          constant FloorParams& f [[buffer(3)]],
                                          texture2d<float> shadow [[texture(8)]]) {
        constexpr sampler lin(coord::normalized, filter::linear, address::clamp_to_edge);
        float2 uv = (in.xy - f.centerHalf.xy) / f.centerHalf.w * 0.5 + 0.5;
        FragOut o;
        o.color = float4(f.shadowed.rgb, shadow.sample(lin, uv).r * f.shadowed.w);
        o.id = packID(0);
        return o;
    }

    fragment float4 groundShadowBake(float4 position [[position]],
                                     constant Uniforms& u [[buffer(1)]],
                                     constant FloorParams& f [[buffer(3)]],
                                     constant float& side [[buffer(4)]],
                                     depth2d<float> shadowMap [[texture(1)]]) {
        float2 q = position.xy / side * 2.0 - 1.0;
        // A few texels farther along the light: the ground is not in the map, so it needs none of the room shadowVisibility leaves a
        // face, which would leave a bright line between the part and its shadow.
        float3 at = float3(f.centerHalf.xy + q * f.centerHalf.w, f.centerHalf.z) - normalize(u.lightDir.xyz) * u.shadowExtent.z * 6.0;
        // Its sample pattern turns with the place, so a few places within the texel even out its grain.
        float dark = 0.0;
        for (int i = 0; i < 8; i++) {
            float2 o = vogelDisc(i, 8, 0.0) * f.centerHalf.w / side;
            dark += 1.0 - shadowVisibility(at + float3(o, 0.0), float3(0.0, 0.0, 1.0), u, shadowMap);
        }
        return float4(dark / 8.0 * (1.0 - smoothstep(0.85, 1.0, max(abs(q.x), abs(q.y)))));
    }

    // Evens out what grain the sampling left in that picture: a small blur, one way at a time (`way`, in texels).
    fragment float4 groundShadowBlur(float4 position [[position]],
                                     constant float2& way [[buffer(4)]],
                                     texture2d<float> made [[texture(0)]]) {
        constexpr sampler nearest(coord::pixel, filter::nearest, address::clamp_to_edge);
        float sum = 0.0, weights = 0.0;
        for (int i = -8; i <= 8; i++) {
            float w = exp(-float(i * i) / 20.0);
            sum += made.sample(nearest, position.xy + way * float(i)).r * w;
            weights += w;
        }
        return float4(sum / weights);
    }

    // A blurred reflection is made apart, from many mirror views tilted a little differently (each moves what is
    // reflected sideways by its height, so the foot of a body stays sharp and the top blurs the most), added up in a
    // texture: premultiplied colour and, in alpha, how much of the floor the reflection takes. This is one view.
    fragment float4 reflectionFragment(FaceOut in [[stage_in]],
                                       constant Uniforms& u [[buffer(1)]],
                                       constant uint* sel [[buffer(2)]],
                                       constant DrawParams& p [[buffer(3)]],
                                       depth2d<float> shadowMap [[texture(1)]],
                                       texturecube<float> envMap [[texture(6)]],
                                       texture2d<float> envLUT [[texture(7)]]) {
        if (u.clipOn != 0 && dot(in.world, u.clipPlane.xyz) - u.clipPlane.w > 1e-4) discard_fragment();
        float lit = shadowVisibility(in.world, facing(in.normal, in.world, u), u, shadowMap);
        float3 color = shadeFace(in.normal, in.world, in.id, false, 1e9, u, sel, p, envMap, envLUT, lit).color.rgb;
        float seen = p.material == 2u ? 0.35 : 1.0 - (1.0 - p.color.a) * (1.0 - p.color.a);
        float a = seen * u.renderParams.w * (1.0 - smoothstep(0.0, max(u.shadowExtent.w, 1.0), in.world.z - u.floorCenter.z));
        return float4(color * a, a);
    }

    // The floor again, over the floor, with the summed reflection (read a little blurred, to blend the steps between views).
    fragment FragOut reflectionCompositeFragment(FloorOut in [[stage_in]],
                                                 constant Uniforms& u [[buffer(1)]],
                                                 constant FloorParams& f [[buffer(3)]],
                                                 texture2d<float> reflection [[texture(2)]]) {
        constexpr sampler linearSampler(coord::normalized, filter::linear, address::clamp_to_edge);
        float2 uv = in.position.xy / u.viewport;
        float2 texel = 1.0 / float2(reflection.get_width(), reflection.get_height());
        float radius = 1.0 + 3.0 * f.shadowed.w;
        float4 sum = reflection.sample(linearSampler, uv);
        for (int i = 0; i < 8; i++) {
            float a = float(i) * 0.785398;
            sum += reflection.sample(linearSampler, uv + float2(cos(a), sin(a)) * radius * texel);
        }
        sum /= 9.0;
        FragOut o;
        o.color = float4(sum.rgb / max(sum.a, 1e-4), sum.a);
        o.id = packID(0);
        return o;
    }

    // Grain over the whole view, drawn twice, once adding the light grains and once taking away the dark ones, so it
    // is as strong on a white floor as on a dark one. It is fixed to the screen, one grain to a point.
    struct NoiseParams {
        float amount;
        float grain;       // pixels to a grain
        float sign;        // 1 adds, -1 takes away
        float pad;
    };

    struct NoiseOut {
        float4 position [[position]];
    };

    vertex NoiseOut noiseVertex(uint vid [[vertex_id]]) {
        NoiseOut o;
        o.position = float4(vid == 1 ? 3.0 : -1.0, vid == 2 ? 3.0 : -1.0, 0.0, 1.0);
        return o;
    }

    // The everyday view's background: its plain colour in the lower half, turning to `top` toward the upper edge. The hint of grain
    // (under one step of the screen's 256) keeps the slow change from showing as bands.
    fragment FragOut backdropFragment(NoiseOut in [[stage_in]], constant Uniforms& u [[buffer(1)]], constant float4* colors [[buffer(3)]]) {
        float t = 1.0 - smoothstep(0.0, 0.7, in.position.y / u.viewport.y);
        FragOut o;
        o.color = float4(mix(colors[0].rgb, colors[1].rgb, t) + (ign(in.position.xy) - 0.5) / 255.0, 1.0);
        o.id = packID(0);
        return o;
    }

    fragment FragOut noiseFragment(NoiseOut in [[stage_in]], constant NoiseParams& n [[buffer(3)]]) {
        uint2 cell = uint2(floor(in.position.xy / max(n.grain, 1.0)));
        uint h = cell.x * 1664525u + cell.y * 1013904223u + 12345u;
        h ^= h >> 16; h *= 2246822519u;
        h ^= h >> 13; h *= 3266489917u;
        h ^= h >> 16;
        float v = (float(h) / 4294967295.0 - 0.5) * 2.0 * n.sign;   // -1 to 1, mirrored for the taking-away pass
        FragOut o;
        o.color = float4(float3(max(v, 0.0) * n.amount), 1.0);
        o.id = packID(0);
        return o;
    }

    // The bodies seen from the main light, for the shadow map: depth only.
    struct ShadowOut {
        float4 position [[position]];
    };

    // The bodies as the camera sees them, depth only: what the occlusion and contact shadows read.
    vertex ShadowOut viewDepthVertex(uint vid [[vertex_id]],
                                     device const FaceVertex* verts [[buffer(0)]],
                                     constant Uniforms& u [[buffer(1)]]) {
        ShadowOut o;
        o.position = u.viewProj * float4(float3(verts[vid].position), 1.0);
        return o;
    }

    // A body's depth and ID with no colour: what the view draws of the bodies after the picture was made apart.
    fragment FragOut idFragment(FaceOut in [[stage_in]]) {
        FragOut o;
        o.color = float4(0.0);
        o.id = packID(in.id);
        return o;
    }


    struct PostParams {
        float4 effects;   // x = glow, y = darker corners, z = blur in depth, w = the distance (mm along the view) that is sharp
        float4 scene;     // x = the size of the part in mm, y = pixels to a point, z = where the glow starts, w = 0
        float4 step;      // xy = one step of a blur in texels of what is read, zw = 1 / the size drawn into
    };

    // Ambient occlusion is made apart for the whole picture: the bodies' (and the floor's) depth and normals, the occlusion of
    // each pixel from them, and a blur that keeps edges (the samples are few and turned differently at every pixel, so
    // the raw result is grainy). The shaders then read it.
    fragment float4 aoNormalFragment(FaceOut in [[stage_in]], constant Uniforms& u [[buffer(1)]]) {
        return float4(facing(in.normal, in.world, u) * 0.5 + 0.5, 1.0);
    }

    fragment float4 aoFloorFragment(FloorOut in [[stage_in]]) {
        return float4(0.5, 0.5, 1.0, 1.0);
    }

    // No edge of a real part is perfectly sharp: it is rounded a little, and the round catches the light. How much of an outer edge lies
    // within a few pixels (0 to 1); the blur after it makes that a wide soft glow, with no line in it. Inner corners get none.
    static float outerEdge(float3 world, float3 n, float2 uv, constant Uniforms& u, depth2d<float> depthMap, texture2d<float> normals) {
        constexpr sampler nearest(coord::normalized, filter::nearest, address::clamp_to_edge);
        float sum = 0.0;
        for (int i = 0; i < 8; i++) {
            float a = 0.785398 * float(i);
            float2 tap = uv + float2(cos(a), sin(a)) * 2.5 / u.viewport;
            float d = depthMap.sample(nearest, tap);
            if (d >= 1.0) continue;
            float3 there = normals.sample(nearest, tap).xyz * 2.0 - 1.0;
            float3 way = unproject(tap, d, u) - world;
            // Outer: the neighbour's face turns away in the direction it lies in. Something farther behind is no neighbour.
            if (dot(there - n, way) <= 0.0 || dot(way, n) < -0.01 * u.sceneCenter.w) continue;
            sum += saturate((1.0 - dot(there, n)) * 1.4 - 0.1);
        }
        return saturate(sum / 4.0);
    }

    // x = the occlusion, y = the glow of outer edges (the everyday view's only).
    fragment float4 aoFragment(NoiseOut in [[stage_in]], constant Uniforms& u [[buffer(1)]],
                               depth2d<float> depthMap [[texture(0)]], texture2d<float> normals [[texture(1)]]) {
        constexpr sampler nearest(coord::normalized, filter::nearest, address::clamp_to_edge);
        float2 uv = in.position.xy / u.viewport;
        float d = depthMap.sample(nearest, uv);
        if (d >= 1.0) return float4(1.0, 0.0, 0.0, 1.0);
        float3 n = normalize(normals.sample(nearest, uv).xyz * 2.0 - 1.0), world = unproject(uv, d, u);
        float glow = u.satin > 0.5 ? outerEdge(world, n, uv, u, depthMap, normals) : 0.0;
        float open = u.satin > 0.5 ? cornerShade(world, n, in.position.xy, u, depthMap) : ambientOcclusion(world, n, in.position.xy, u, depthMap);
        return float4(open, glow, 0.0, 1.0);
    }

    fragment float4 aoBlurFragment(NoiseOut in [[stage_in]], constant Uniforms& u [[buffer(1)]], constant PostParams& pp [[buffer(3)]],
                                   texture2d<float> occlusion [[texture(0)]], depth2d<float> depthMap [[texture(1)]]) {
        constexpr sampler nearest(coord::normalized, filter::nearest, address::clamp_to_edge);
        float2 uv = in.position.xy / u.viewport;
        float d0 = depthMap.sample(nearest, uv);
        if (d0 >= 1.0) return float4(1.0, 0.0, 0.0, 1.0);
        float3 p0 = unproject(uv, d0, u);
        float2 texel = pp.step.xy / u.viewport;
        float2 sum = occlusion.sample(nearest, uv).rg;
        float weights = 1.0;
        for (int i = -5; i <= 5; i++) {
            if (i == 0) continue;
            float2 tapUV = uv + texel * float(i);
            float d = depthMap.sample(nearest, tapUV);
            if (d >= 1.0) continue;
            float w = exp(-float(i * i) / 12.0) * (1.0 - smoothstep(0.0, pp.scene.x * 0.25, length(unproject(tapUV, d, u) - p0)));
            sum += occlusion.sample(nearest, tapUV).rg * w;
            weights += w;
        }
        return float4(sum / weights, 0.0, 1.0);
    }

    // MARK: the render view's finishing touches

    // The glow starts with what is bright: a quarter of the size, four taps that each average 2 x 2 texels.
    fragment float4 brightFragment(NoiseOut in [[stage_in]], constant PostParams& pp [[buffer(3)]], texture2d<float> source [[texture(0)]]) {
        constexpr sampler lin(coord::normalized, filter::linear, address::clamp_to_edge);
        float2 uv = in.position.xy * pp.step.zw;
        float2 texel = 1.0 / float2(source.get_width(), source.get_height());
        float3 sum = float3(0.0);
        for (int i = 0; i < 4; i++) {
            float2 o = float2(i & 1 ? 1.0 : -1.0, i & 2 ? 1.0 : -1.0) * texel * 1.0;
            float3 c = source.sample(lin, uv + o).rgb;
            sum += max(c - pp.scene.z, float3(0.0)) / max(1.0 - pp.scene.z, 0.05);
        }
        return float4(sum * 0.25, 1.0);
    }

    fragment float4 downFragment(NoiseOut in [[stage_in]], constant PostParams& pp [[buffer(3)]], texture2d<float> source [[texture(0)]]) {
        constexpr sampler lin(coord::normalized, filter::linear, address::clamp_to_edge);
        float2 uv = in.position.xy * pp.step.zw;
        float2 texel = 1.0 / float2(source.get_width(), source.get_height());
        float3 sum = float3(0.0);
        for (int i = 0; i < 4; i++) sum += source.sample(lin, uv + float2(i & 1 ? 1.0 : -1.0, i & 2 ? 1.0 : -1.0) * texel).rgb;
        return float4(sum * 0.25, 1.0);
    }

    // A Gaussian blur along `step.xy`, nine taps.
    fragment float4 blurFragment(NoiseOut in [[stage_in]], constant PostParams& pp [[buffer(3)]], texture2d<float> source [[texture(0)]]) {
        constexpr sampler lin(coord::normalized, filter::linear, address::clamp_to_edge);
        float2 uv = in.position.xy * pp.step.zw;
        float2 texel = pp.step.xy / float2(source.get_width(), source.get_height());
        float w[5] = {0.227027, 0.1945946, 0.1216216, 0.054054, 0.016216};
        float3 sum = source.sample(lin, uv).rgb * w[0];
        for (int i = 1; i < 5; i++) {
            sum += source.sample(lin, uv + texel * float(i)).rgb * w[i];
            sum += source.sample(lin, uv - texel * float(i)).rgb * w[i];
        }
        return float4(sum, 1.0);
    }

    // How far along the view a screen position is: the nearest body there, else the floor, else nothing (very far).
    static float viewDistance(float2 uv, constant Uniforms& u, depth2d<float> depthMap) {
        constexpr sampler nearest(coord::normalized, filter::nearest, address::clamp_to_edge);
        float d = depthMap.sample(nearest, uv);
        float3 p;
        if (d < 1.0) {
            p = unproject(uv, d, u);
        } else {
            float3 a = unproject(uv, 0.0, u), b = unproject(uv, 1.0, u);
            float3 dir = b - a;
            if (abs(dir.z) < 1e-6) return 1e6;
            float t = -(a.z - u.floorCenter.z) / dir.z;
            if (t < 0.0) return 1e6;
            p = a + dir * t;
        }
        return dot(p - u.eye.xyz, normalize(u.viewDir.xyz));
    }

    // The picture made apart, with the finishing touches: blur for what is nearer or farther than the part, the glow
    // laid over it (screen blend, so it never goes past white) and darker corners.
    fragment FragOut compositeFragment(NoiseOut in [[stage_in]],
                                       constant Uniforms& u [[buffer(1)]],
                                       constant PostParams& pp [[buffer(3)]],
                                       texture2d<float> picture [[texture(0)]],
                                       texture2d<float> glowNear [[texture(1)]],
                                       texture2d<float> glowFar [[texture(2)]],
                                       depth2d<float> viewDepth [[texture(3)]]) {
        constexpr sampler lin(coord::normalized, filter::linear, address::clamp_to_edge);
        float2 uv = in.position.xy / u.viewport;
        float3 color = picture.sample(lin, uv).rgb;
        if (pp.effects.z > 0.005) {
            float maxRadius = pp.effects.z * 7.0 * pp.scene.y;
            float focus = pp.effects.w, span = max(pp.scene.x * 0.8, 1.0);
            float centerDistance = viewDistance(uv, u, viewDepth);
            float centerRadius = clamp(abs(centerDistance - focus) / span, 0.0, 1.0) * maxRadius;
            if (centerRadius > 0.4) {
                float turn = 6.2831853 * ign(in.position.xy);
                float3 sum = color;
                float weights = 1.0;
                for (int i = 0; i < 24; i++) {
                    float2 offset = vogelDisc(i, 24, turn) * centerRadius;
                    float2 tapUV = uv + offset / u.viewport;
                    float tapDistance = viewDistance(tapUV, u, viewDepth);
                    float tapRadius = clamp(abs(tapDistance - focus) / span, 0.0, 1.0) * maxRadius;
                    // A sharp thing in front of the blurred one does not smear over it, and a blurred thing reaches only as far as its blur.
                    float weight = (tapDistance < centerDistance && tapRadius < length(offset)) ? 0.0 : 1.0;
                    sum += picture.sample(lin, tapUV).rgb * weight;
                    weights += weight;
                }
                color = sum / weights;
            }
        }
        if (pp.effects.x > 0.0) {
            float3 glow = glowNear.sample(lin, uv).rgb * 0.7 + glowFar.sample(lin, uv).rgb * 0.9;
            color = 1.0 - (1.0 - color) * (1.0 - clamp(glow * pp.effects.x * 1.2, 0.0, 1.0));
        }
        if (pp.effects.y > 0.0) {
            float2 q = (uv - 0.5) * float2(u.viewport.x / u.viewport.y, 1.0);
            color *= 1.0 - pp.effects.y * 0.6 * smoothstep(0.3, 1.0, length(q) * 1.15);
        }
        FragOut o;
        o.color = float4(color, 1.0);
        o.id = packID(0);
        return o;
    }

    // The bodies' edges, drawn apart on nothing, laid over the picture as soft as it is there. (Drawn straight onto it they would stay sharp
    // on a blurred part.) Few taps would miss most of a thin line, so each reads a smaller copy, as coarse as the taps lie apart.
    // effects: x = the blur in pixels for each mm from the sharp distance, y = the most it gets, z = 1 to divide it by the distance (a lens
    // in perspective), w = the sharp distance.
    fragment float4 edgeBlurFragment(NoiseOut in [[stage_in]],
                                     constant Uniforms& u [[buffer(1)]],
                                     constant PostParams& pp [[buffer(3)]],
                                     texture2d<float> lines [[texture(0)]],
                                     depth2d<float> viewDepth [[texture(3)]]) {
        constexpr sampler lin(coord::normalized, filter::linear, mip_filter::linear, address::clamp_to_edge);
        float2 uv = in.position.xy / u.viewport;
        float centre = viewDistance(uv, u, viewDepth);
        float radius = min(abs(centre - pp.effects.w) * pp.effects.x / (pp.effects.z > 0.0 ? max(centre, 1.0) : 1.0), pp.effects.y);
        if (radius <= 0.4) return lines.sample(lin, uv, level(0.0));
        const int taps = 48;
        float turn = 6.2831853 * ign(in.position.xy);
        float detail = max(log2(radius * 0.26), 0.0);
        float4 sum = 0.0;
        float weights = 0.0;
        for (int i = 0; i < taps; i++) {
            float2 offset = vogelDisc(i, taps, turn) * radius;
            float2 at = uv + offset / u.viewport;
            float d = viewDistance(at, u, viewDepth);
            float reach = min(abs(d - pp.effects.w) * pp.effects.x / (pp.effects.z > 0.0 ? max(d, 1.0) : 1.0), pp.effects.y);
            // As in the picture: a sharp thing in front does not smear over the blurred one behind it.
            float weight = (d < centre && reach < length(offset)) ? 0.0 : 1.0;
            sum += lines.sample(lin, at, level(detail)) * weight;
            weights += weight;
        }
        return weights > 0.0 ? sum / weights : lines.sample(lin, uv, level(0.0));
    }

    vertex ShadowOut shadowVertex(uint vid [[vertex_id]],
                                  device const FaceVertex* verts [[buffer(0)]],
                                  constant Uniforms& u [[buffer(1)]]) {
        ShadowOut o;
        o.position = u.lightViewProj * float4(float3(verts[vid].position), 1.0);
        return o;
    }

    // A see-through body's shadow: a share of the shadow map's texels (the body's opacity, ordered by a 4x4 pattern) take part, so
    // the soft shadow the lookups average over them is as dark as the body is opaque.
    fragment void shadowGhostFragment(ShadowOut in [[stage_in]],
                                      constant float& opacity [[buffer(3)]]) {
        const float bayer[16] = {0.0, 8.0, 2.0, 10.0, 12.0, 4.0, 14.0, 6.0, 3.0, 11.0, 1.0, 9.0, 15.0, 7.0, 13.0, 5.0};
        uint2 q = uint2(in.position.xy) & 3u;
        if ((bayer[q.y * 4u + q.x] + 0.5) / 16.0 >= opacity) discard_fragment();
    }

    // The Render view's shadow, contact shadow and occlusion at a point of a body: x = how much of the main light reaches it,
    // y = how open it is to the room. Occlusion and contact shadows read the depth the camera sees, so they are left out of
    // the mirrored view (the reflection), and glass and see-through bodies (drawn in the glass passes) are left out of them.
    // z = the glow of an outer edge, in the everyday view.
    static float3 renderShading(float3 normal, float3 world, float2 pixel, constant Uniforms& u, constant DrawParams& p,
                                depth2d<float> shadowMap, depth2d<float> viewDepth, texture2d<float> occlusionMap) {
        if (u.renderParams.x < 0.5) {
            if (u.satin < 0.5 || u.look2.x <= 0.0 || (p.style & 6144u) != 0u) return float3(1.0, 1.0, 0.0);
            // The occlusion is made at half the size, with the depth it was made from in `viewDepth`. Of the four texels round the pixel,
            // those of the same surface count: one of a surface in front or behind would leave a pale or dark rim along the edge.
            constexpr sampler corner(coord::normalized, filter::nearest, address::clamp_to_edge);
            float2 uv = pixel / u.viewport, size = float2(occlusionMap.get_width(), occlusionMap.get_height());
            float4 clip = u.viewProj * float4(world, 1.0);
            float here = clip.z / clip.w;
            // Each gather reads all four at once, from the corner they share: lower left, lower right, upper right, upper left.
            float2 at = uv * size - 0.5, f = fract(at), shared = (floor(at) + 1.0) / size;
            float4 near = float4((1.0 - f.x) * f.y, f.x * f.y, f.x * (1.0 - f.y), (1.0 - f.x) * (1.0 - f.y));
            float4 w = (near + 1e-3) / (1e-5 + abs(viewDepth.gather(corner, shared) - here));
            w /= dot(w, float4(1.0));
            return float3(1.0, dot(occlusionMap.gather(corner, shared), w), dot(occlusionMap.gather(corner, shared, int2(0), component::y), w));
        }
        float3 fn = facing(normal, world, u);
        float lit = shadowVisibility(world, fn, u, shadowMap);
        float occlusion = 1.0;
        if (u.renderParams.z < 0.5 && u.evenLight == 0 && p.material != 2u && (p.style & 6144u) == 0u) {
            constexpr sampler nearestSampler(coord::normalized, filter::nearest, address::clamp_to_edge);
            if (u.look2.x > 0.0) occlusion = occlusionMap.sample(nearestSampler, pixel / u.viewport).r;
            lit = min(lit, contactShadow(world, fn, pixel, u, viewDepth));
        }
        return float3(lit, occlusion, 0.0);
    }

    // Where a lid sits on a box, the flat pieces their round walls are drawn with do not quite line up, and slivers of the box's bright top
    // show along the seam as specks. A surface so thin that nothing round the pixel faces its way is lit like what is round it.
    static float3 withoutSlivers(float3 normal, float3 world, float2 pixel, constant Uniforms& u, depth2d<float> depthMap, texture2d<float> normals) {
        constexpr sampler corner(coord::normalized, filter::nearest, address::clamp_to_edge);
        float3 n = facing(normal, world, u);
        float2 size = float2(normals.get_width(), normals.get_height()), shared = (floor(pixel / u.viewport * size - 0.5) + 1.0) / size;
        float4 x = normals.gather(corner, shared) * 2.0 - 1.0, y = normals.gather(corner, shared, int2(0), component::y) * 2.0 - 1.0,
               z = normals.gather(corner, shared, int2(0), component::z) * 2.0 - 1.0;
        float4 alike = x * n.x + y * n.y + z * n.z;
        float4 other = 1.0 - step(0.7, alike);
        float others = dot(other, float4(1.0));
        if (others < 3.0) return normal;
        if (others < 4.0) {  // one of the four faces the same way: the tip of a face, or a sliver it chanced on, which ends right there
            for (int i = 0; i < 8; i++) {
                float a = 0.785398 * float(i);
                if (dot(normals.sample(corner, shared + float2(cos(a), sin(a)) * 3.0 / size).xyz * 2.0 - 1.0, n) > 0.7) return normal;
            }
        }
        float4 d = depthMap.gather(corner, shared);
        if (any(d >= 1.0)) return normal;
        // Only what lies right there: a thin wire in front of a wall keeps its own light.
        if (length(unproject(shared, d.x, u) - world) > 0.01 * u.sceneCenter.w) return normal;
        return normalize(float3(dot(x, other), dot(y, other), dot(z, other)));
    }

    // `whole`: a solid body that nothing cuts, so that no pixel of it is ever dropped. It is a constant where this is called.
    static FragOut litFace(FaceOut in, constant Uniforms& u, constant uint* sel, constant DrawParams& p, depth2d<float> shadowMap,
                           depth2d<float> viewDepth, depth2d<float> glassBack, texture2d<float> occlusionMap, texturecube<float> envMap,
                           texture2d<float> envLUT, texture2d<float> viewNormals, bool whole) {
        if (!whole && u.clipOn != 0 && dot(in.world, u.clipPlane.xyz) - u.clipPlane.w > 1e-4) discard_fragment();
        float3 shade = renderShading(in.normal, in.world, in.position.xy, u, p, shadowMap, viewDepth, occlusionMap);
        float4 refraction = float4(0.0);
        if (u.renderParams.x > 0.5 && u.renderParams.z < 0.5 && u.evenLight == 0
            && p.material == 2u && u.look1.x > 0.5 && u.look3.z > 0.0 && (p.style & 4096u) != 0u) {
            refraction = glassRefraction(in.world, facing(in.normal, in.world, u), toViewer(in.world, u), in.position.xy / u.viewport,
                                         p.color.rgb, u, shadowMap, viewDepth, glassBack, envMap);
        }
        float3 normal = in.normal;
        if (u.satin > 0.5 && u.look2.x > 0.0 && (p.style & 6148u) == 0u) {  // not flat or see-through faces
            normal = withoutSlivers(normal, in.world, in.position.xy, u, viewDepth, viewNormals);
        }
        FragOut o = shadeFace(normal, in.world, in.id, false, 1e9, u, sel, p, envMap, envLUT, shade.x, shade.y, refraction, whole);
        // Toward an outer edge a dark face gets lighter; a bright one hardly does, or its rim would be a white line.
        if ((p.style & 4u) == 0u) o.color.rgb += 0.5 * shade.z * o.color.rgb * saturate(0.85 - max(o.color.r, max(o.color.g, o.color.b)));
        return o;
    }

    fragment FragOut faceFragment(FaceOut in [[stage_in]],
                                  constant Uniforms& u [[buffer(1)]],
                                  constant uint* sel [[buffer(2)]],
                                  constant DrawParams& p [[buffer(3)]],
                                  depth2d<float> shadowMap [[texture(1)]],
                                  depth2d<float> viewDepth [[texture(3)]],
                                  depth2d<float> glassBack [[texture(4)]],
                                  texture2d<float> occlusionMap [[texture(5)]],
                                  texturecube<float> envMap [[texture(6)]],
                                  texture2d<float> envLUT [[texture(7)]],
                                  texture2d<float> viewNormals [[texture(9)]]) {
        return litFace(in, u, sel, p, shadowMap, viewDepth, glassBack, occlusionMap, envMap, envLUT, viewNormals, false);
    }

    // The same for solid bodies that nothing cuts. A shader that can drop a pixel makes the GPU light every surface behind the nearest one
    // too, as it cannot know beforehand which will stay; this one cannot, so only what is seen is lit.
    fragment FragOut wholeFaceFragment(FaceOut in [[stage_in]],
                                       constant Uniforms& u [[buffer(1)]],
                                       constant uint* sel [[buffer(2)]],
                                       constant DrawParams& p [[buffer(3)]],
                                       depth2d<float> shadowMap [[texture(1)]],
                                       depth2d<float> viewDepth [[texture(3)]],
                                       depth2d<float> glassBack [[texture(4)]],
                                       texture2d<float> occlusionMap [[texture(5)]],
                                       texturecube<float> envMap [[texture(6)]],
                                       texture2d<float> envLUT [[texture(7)]],
                                       texture2d<float> viewNormals [[texture(9)]]) {
        return litFace(in, u, sel, p, shadowMap, viewDepth, glassBack, occlusionMap, envMap, envLUT, viewNormals, true);
    }

    // The beads of a real slice (see BeadMesh): laid out like a body's faces, with what lies beside each corner's bead in a
    // buffer of its own.
    // A bead far off is thinner than a pixel, and so are the bands of triangles round it. What the lighting reads is taken at the
    // middle of the part of the pixel a band covers (centroid), not at the pixel's middle, which may lie several bands away: there
    // the normal would be one the band never has, and every pixel would be lit by one chance point of the bead (moiré). Taken where
    // the band is, the antialiasing's samples average the bead's bands as they cover the pixel.
    struct BeadOut {
        float4 position [[position]];
        float3 normal [[centroid_perspective]];
        float3 world [[centroid_perspective]];
        uint id [[flat]];
        float apart;     // pixels from this bead to the next one beside it
    };

    // How many pixels lie between a point and the one `step` mm from it.
    static float pixelsApart(float3 world, float3 step, constant Uniforms& u) {
        float4 a = u.viewProj * float4(world, 1.0), b = u.viewProj * float4(world + step, 1.0);
        if (a.w < 1e-4 || b.w < 1e-4) return 1e3;  // behind the camera: never seen
        return length((b.xy / b.w - a.xy / a.w) * u.viewport * 0.5);
    }

    // Beads are drawn a layer and a half nearer the viewer than they lie (along the line of sight, so they stay where they are in
    // the picture): the body's smooth face, drawn under them (beadBaseVertex), then lies behind every bead, and shows only where
    // the beads let it (see beadCoverage).
    vertex BeadOut beadVertex(uint vid [[vertex_id]],
                              device const FaceVertex* verts [[buffer(0)]],
                              constant Uniforms& u [[buffer(1)]],
                              device const char4* beside [[buffer(5)]]) {
        FaceOut f = transformFace(verts[vid], u);
        BeadOut o;
        float layer = max(u.printLayer, 0.04);
        o.position = u.viewProj * float4(f.world + toViewer(f.world, u) * (1.5 * layer), 1.0);
        o.normal = f.normal;
        o.world = f.world;
        o.id = f.id;
        // Walls lie stacked a layer apart, and seen from above side by side; the lines of a flat surface only side by side.
        float sideBySide = pixelsApart(f.world, float3(beside[vid].xyz) / 127.0 * max(u.printNozzle, 0.05), u);
        o.apart = beside[vid].w == 2 ? sideBySide : max(sideBySide, pixelsApart(f.world, float3(0.0, 0.0, layer), u));
        return o;
    }

    // How much of a pixel the beads take, as a mask of the antialiasing's samples; the body's smooth face under them shows in the
    // rest. Beads six pixels apart or more show in full, each ridge catching the light. Nearer together their ridges and grooves
    // no longer fit the pixels, and what a pixel shows is one chance strip of a bead: moiré. So they give way, sample by sample,
    // to the smooth face, and from three pixels apart the face is all that shows: plain plastic, as a print looks from across
    // the room. Which samples go turns from pixel to pixel, so the change is even to the eye.
    static uint beadCoverage(float apart, float2 pixel) {
        float shown = smoothstep(3.0, 6.0, apart);
        if (shown >= 0.999) return 0xFFFFFFFFu;
        uint n = get_num_samples();
        float turn = fract(52.9829189 * fract(dot(pixel, float2(0.06711056, 0.00583715))));
        uint k = uint(clamp(floor(shown * float(n) + turn), 0.0, float(n)));
        if (k >= n) return 0xFFFFFFFFu;
        uint first = uint(turn * 61.0) % n;
        uint run = (1u << k) - 1u;
        return ((run << first) | (run >> (n - first))) & ((1u << n) - 1u);
    }

    static FragOut beadShade(BeadOut in, constant Uniforms& u, constant uint* sel, constant DrawParams& p,
                             depth2d<float> shadowMap, depth2d<float> viewDepth, depth2d<float> glassBack,
                             texture2d<float> occlusionMap, texturecube<float> envMap, texture2d<float> envLUT) {
        if (u.clipOn != 0 && dot(in.world, u.clipPlane.xyz) - u.clipPlane.w > 1e-4) discard_fragment();
        float3 n = normalize(in.normal);
        float3 shade = renderShading(n, in.world, in.position.xy, u, p, shadowMap, viewDepth, occlusionMap);
        float4 refraction = float4(0.0);
        if (u.renderParams.x > 0.5 && u.renderParams.z < 0.5 && u.evenLight == 0
            && p.material == 2u && u.look1.x > 0.5 && u.look3.z > 0.0 && (p.style & 4096u) != 0u) {
            refraction = glassRefraction(in.world, facing(n, in.world, u), toViewer(in.world, u), in.position.xy / u.viewport,
                                         p.color.rgb, u, shadowMap, viewDepth, glassBack, envMap);
        }
        return shadeFace(n, in.world, in.id, false, 1e9, u, sel, p, envMap, envLUT, shade.x, shade.y, refraction);
    }

    struct BeadFragOut {
        float4 color [[color(0)]];
        uint4 id [[color(1)]];
        uint mask [[sample_mask]];
    };

    // Solid beads, over the body's smooth face: they give way to it where they lie too near together to draw.
    fragment BeadFragOut beadFragment(BeadOut in [[stage_in]],
                                      constant Uniforms& u [[buffer(1)]],
                                      constant uint* sel [[buffer(2)]],
                                      constant DrawParams& p [[buffer(3)]],
                                      depth2d<float> shadowMap [[texture(1)]],
                                      depth2d<float> viewDepth [[texture(3)]],
                                      depth2d<float> glassBack [[texture(4)]],
                                      texture2d<float> occlusionMap [[texture(5)]],
                                      texturecube<float> envMap [[texture(6)]],
                                      texture2d<float> envLUT [[texture(7)]]) {
        uint mask = beadCoverage(in.apart, in.position.xy);
        if (mask == 0u) discard_fragment();
        FragOut f = beadShade(in, u, sel, p, shadowMap, viewDepth, glassBack, occlusionMap, envMap, envLUT);
        BeadFragOut o;
        o.color = f.color;
        o.id = f.id;
        o.mask = mask;
        return o;
    }

    // Beads with no smooth face under them to give way to: a translucent filament's, and the infill seen through them.
    fragment FragOut beadPlainFragment(BeadOut in [[stage_in]],
                                       constant Uniforms& u [[buffer(1)]],
                                       constant uint* sel [[buffer(2)]],
                                       constant DrawParams& p [[buffer(3)]],
                                       depth2d<float> shadowMap [[texture(1)]],
                                       depth2d<float> viewDepth [[texture(3)]],
                                       depth2d<float> glassBack [[texture(4)]],
                                       texture2d<float> occlusionMap [[texture(5)]],
                                       texturecube<float> envMap [[texture(6)]],
                                       texture2d<float> envLUT [[texture(7)]]) {
        return beadShade(in, u, sel, p, shadowMap, viewDepth, glassBack, occlusionMap, envMap, envLUT);
    }

    // The print preview draws each triangle on its own, with what it takes to tell how far a point is from the
    // edge of its face: which of its corners lie on the face's boundary, and the mesh vertex of each corner, to
    // look up the boundary segments that run from it (see Renderer.makePrintFaces).
    struct PrintVertex {
        packed_float3 position; packed_float3 normal; uint id;
        uint c0, c1, c2;        // the mesh vertices of the triangle's corners
        uint mask;              // bit j: corner j is on the boundary of the face
    };
    struct PrintCorner {
        float4 p;               // the vertex
        float4 a, b;            // the vertices next to it along the boundary (w = 0: none)
    };
    struct PrintOut {
        float4 position [[position]];
        float3 normal;
        float3 world;
        uint id [[flat]];
        uint3 corner [[flat]];
        uint mask [[flat]];
    };

    vertex PrintOut printFaceVertex(uint vid [[vertex_id]],
                                    device const PrintVertex* verts [[buffer(0)]],
                                    constant Uniforms& u [[buffer(1)]]) {
        PrintVertex v = verts[vid];
        PrintOut o;
        o.world = float3(v.position);
        o.position = u.viewProj * float4(o.world, 1.0);
        o.normal = float3(v.normal);
        o.id = v.id;
        o.corner = uint3(v.c0, v.c1, v.c2);
        o.mask = v.mask;
        return o;
    }

    static float segmentDistance(float3 p, float3 a, float3 b) {
        float3 ab = b - a;
        float t = clamp(dot(p - a, ab) / max(dot(ab, ab), 1e-12), 0.0, 1.0);
        return length(p - (a + ab * t));
    }

    // How far this point is from the face's boundary: the distance to the boundary segments that start at
    // the triangle's corners on it. (Only flat faces get a ring, so the others skip the lookups.)
    static float printRing(PrintOut in, device const PrintCorner* corners) {
        float ring = 1e9;
        if (abs(in.normal.z) > 0.8) {
            for (uint j = 0; j < 3; j++) {
                if (((in.mask >> j) & 1u) == 0) continue;
                PrintCorner c = corners[in.corner[j]];
                ring = min(ring, length(in.world - c.p.xyz));
                if (c.a.w > 0.0) ring = min(ring, segmentDistance(in.world, c.p.xyz, c.a.xyz));
                if (c.b.w > 0.0) ring = min(ring, segmentDistance(in.world, c.p.xyz, c.b.xyz));
            }
        }
        return ring;
    }

    fragment FragOut printFaceFragment(PrintOut in [[stage_in]],
                                       constant Uniforms& u [[buffer(1)]],
                                       constant uint* sel [[buffer(2)]],
                                       constant DrawParams& p [[buffer(3)]],
                                       device const PrintCorner* corners [[buffer(4)]],
                                       depth2d<float> shadowMap [[texture(1)]],
                                       depth2d<float> viewDepth [[texture(3)]],
                                       texture2d<float> occlusionMap [[texture(5)]],
                                       texturecube<float> envMap [[texture(6)]],
                                       texture2d<float> envLUT [[texture(7)]]) {
        if (u.clipOn != 0 && dot(in.world, u.clipPlane.xyz) - u.clipPlane.w > 1e-4) discard_fragment();
        // In the Render view (its printed look) a printed body is lit like any other: shadows, contact shadows and occlusion.
        float3 shade = renderShading(in.normal, in.world, in.position.xy, u, p, shadowMap, viewDepth, occlusionMap);
        return shadeFace(in.normal, in.world, in.id, true, printRing(in, corners), u, sel, p, envMap, envLUT, shade.x, shade.y);
    }

    // Section analysis: the bodies are cut by a plane. Faces on the cut-away side are discarded. Where the camera
    // then looks into a closed body (it sees the inside of a face, one that turns away from it), the body is solid
    // there, and the plane's cut face is drawn in its place: filled and hatched. That is a second draw of the faces
    // (p.style & 256: only these cut faces); the first leaves them out. The cut face lies at the depth of the
    // face it is seen on, so what is nearer along the same line of sight (a face the line meets on the way
    // to it) still hides it. Surfaces right at the plane get a dark outline, which gives the cut its edge.
    static FragOut sectionFace(float3 normal, float3 world, uint id, bool print, float ring,
                               constant Uniforms& u, constant uint* sel, constant DrawParams& p,
                               texturecube<float> envMap, texture2d<float> envLUT) {
        float3 n = u.clipPlane.xyz;
        float3 dir = u.viewDir.w > 0.5 ? u.viewDir.xyz : normalize(world - u.eye.xyz);
        float nd = dot(n, dir);
        float height = dot(world, n) - u.clipPlane.w;        // above 0: on the side that is cut away
        // Where this pixel's ray crosses the plane. Every point along the ray gives the same one, so it varies
        // smoothly across the screen however the surfaces behind it jump about (its derivatives are used below).
        float3 hit = world - dir * (height / (abs(nd) > 1e-5 ? nd : -1e-5));
        float pixel = max(length(dfdx(hit)), length(dfdy(hit)));
        float heightStep = fwidth(height);
        // Hatching: lines at 45 degrees in the plane, about 7 pixels apart.
        float3 up = abs(n.z) < 0.9 ? float3(0.0, 0.0, 1.0) : float3(1.0, 0.0, 0.0);
        float3 ux = normalize(cross(up, n));
        float3 vx = cross(n, ux);
        // Each part has a tint of its own, and its lines lean the other way from the part before it, as on a drawing (p.radius: which
        // part it is). The first is pink.
        const uint part = uint(max(p.radius, 0.0) + 0.5);
        const float3 tints[6] = { float3(1.0, 0.78, 0.92), float3(0.72, 0.88, 1.0), float3(1.0, 0.88, 0.62),
                                  float3(0.74, 0.95, 0.76), float3(0.86, 0.79, 1.0), float3(1.0, 0.77, 0.68) };
        float k = (dot(hit, ux) + (part % 2 == 0 ? 1.0 : -1.0) * dot(hit, vx)) / (max(pixel, 1e-6) * 7.0 * 1.41421356);
        float hatch = 1.0 - smoothstep(0.35, 1.2, abs(k - round(k)) / max(fwidth(k), 1e-5));

        bool cut = dot(normal, dir) > 0.0 && nd < -1e-4;
        bool capsOnly = (p.style & 256u) != 0;
        FragOut o;
        o.color = float4(0.0);
        o.id = packID(0);
        if (height > 1e-4 || cut != capsOnly) {
            discard_fragment();
            return o;
        }
        if (cut) {
            float3 tint = tints[part % 6];
            float3 line = part % 6 == 0 ? float3(0.2, 0.06, 0.18) : tint * tint * tint * 0.22;
            o.color = float4(mix(mix(p.color.rgb, tint, 0.7), line, hatch * 0.75), 1.0);
            return o;
        }
        FragOut f = shadeFace(normal, world, id, print, ring, u, sel, p, envMap, envLUT);
        float3 color = f.color.rgb;
        if ((p.style & 4u) == 0 && heightStep > 1e-7) {
            float band = 1.0 - smoothstep(0.5, 1.6, -height / heightStep);
            color = mix(color, float3(0.06, 0.06, 0.08), band * 0.9);
        }
        o.color = float4(color, 1.0);
        o.id = f.id;
        return o;
    }

    fragment FragOut sectionFaceFragment(FaceOut in [[stage_in]],
                                            constant Uniforms& u [[buffer(1)]],
                                            constant uint* sel [[buffer(2)]],
                                            constant DrawParams& p [[buffer(3)]],
                                            texturecube<float> envMap [[texture(6)]],
                                            texture2d<float> envLUT [[texture(7)]]) {
        return sectionFace(in.normal, in.world, in.id, false, 1e9, u, sel, p, envMap, envLUT);
    }

    fragment FragOut sectionPrintFragment(PrintOut in [[stage_in]],
                                             constant Uniforms& u [[buffer(1)]],
                                             constant uint* sel [[buffer(2)]],
                                             constant DrawParams& p [[buffer(3)]],
                                             device const PrintCorner* corners [[buffer(4)]],
                                             texturecube<float> envMap [[texture(6)]],
                                             texture2d<float> envLUT [[texture(7)]]) {
        return sectionFace(in.normal, in.world, in.id, true, printRing(in, corners), u, sel, p, envMap, envLUT);
    }

    // Sketch profiles: translucent fills on the sketch plane, pulled slightly toward the camera
    // (less than the sketch lines, so a line with fill on both sides, like a hole's, still shows).
    vertex FaceOut regionVertex(uint vid [[vertex_id]],
                                device const FaceVertex* verts [[buffer(0)]],
                                constant Uniforms& u [[buffer(1)]],
                                constant DrawParams& p [[buffer(3)]]) {
        FaceOut o = transformFace(verts[vid], u);
        o.position.z -= p.depthBias;
        return o;
    }

    // The stress test (StressView.swift): a spot's colour from blue (barely worked) through cyan, green and yellow to red (at
    // the filament's strength), lit by the same key light as the faces; `bend` blows the displacement up so it can be seen.
    struct StressVertex {
        packed_float3 position;
        packed_float3 normal;
        packed_float3 displacement;
        float value;
        uint id;
    };
    struct StressOut {
        float4 position [[position]];
        float3 normal;
        float3 world;
        float value;
        uint id [[flat]];
    };

    vertex StressOut stressVertex(uint vid [[vertex_id]],
                                  device const StressVertex* verts [[buffer(0)]],
                                  constant Uniforms& u [[buffer(1)]],
                                  constant float& bend [[buffer(3)]]) {
        StressVertex v = verts[vid];
        StressOut o;
        o.world = float3(v.position) + bend * float3(v.displacement);
        o.position = u.viewProj * float4(o.world, 1.0);
        o.normal = float3(v.normal);
        o.value = v.value;
        o.id = v.id;
        return o;
    }

    fragment FragOut stressFragment(StressOut in [[stage_in]],
                                    constant Uniforms& u [[buffer(1)]],
                                    constant uint* sel [[buffer(2)]]) {
        float t = clamp(in.value, 0.0, 1.0) * 4.0;
        float3 ramp[5] = { \(StressView.ramp.map { "float3(\($0.x), \($0.y), \($0.z))" }.joined(separator: ", ")) };
        int k = min(int(t), 3);
        float3 color = mix(ramp[k], ramp[k + 1], t - float(k));
        // A picked face (or one whose panel row or mark is pointed at) and the hovered one show through the colours, paler.
        if (isSelected(in.id, sel, u.selectedCount)) color = mix(color, float3(1.0), 0.55);
        else if (in.id == u.hovered) color = mix(color, float3(1.0), 0.3);
        float3 n = normalize(in.normal);
        float3 v = toViewer(in.world, u);
        if (dot(n, v) < 0.0) n = -n;
        float3 key = normalize(v + 0.25 * u.cameraRight.xyz + 0.6 * u.cameraUp.xyz);
        FragOut o;
        o.color = float4(color * (0.32 + 0.68 * max(dot(n, key), 0.0)), 1.0);
        o.id = packID(in.id);
        return o;
    }

    fragment FragOut regionFragment(FaceOut in [[stage_in]],
                                    constant Uniforms& u [[buffer(1)]],
                                    constant uint* sel [[buffer(2)]]) {
        float alpha = u.regionColor.a;
        if (in.id == u.hovered || isSelected(in.id, sel + u.selectedCount, u.hoverGroupCount)) alpha *= 2.0;
        if (isSelected(in.id, sel, u.selectedCount)) alpha *= 3.0;
        FragOut o;
        o.color = float4(u.regionColor.rgb, min(alpha, 0.7));
        o.id = packID(in.id);
        return o;
    }

    // Origin planes offered when choosing where to sketch: a translucent fill that brightens under the cursor.
    fragment FragOut planeFragment(FaceOut in [[stage_in]],
                                   constant Uniforms& u [[buffer(1)]],
                                   constant DrawParams& p [[buffer(3)]]) {
        FragOut o;
        o.color = in.id == u.hovered ? p.hoverColor : p.color;
        o.id = packID(in.id);
        return o;
    }

    // Show Printer Bed: the plate, a dark grey (`color`) that catches the light toward a lighter grey (`hoverColor`) as a satin
    // build plate does, so it changes as the view turns: more at a low angle (the sheen of a surface seen edge on), and a soft
    // glint where it mirrors a light above and behind the plate.
    fragment FragOut bedFragment(FaceOut in [[stage_in]],
                                 constant Uniforms& u [[buffer(1)]],
                                 constant DrawParams& p [[buffer(3)]]) {
        float3 v = u.viewDir.w > 0.5 ? -normalize(u.viewDir.xyz) : normalize(u.eye.xyz - in.world);
        float facing = saturate(v.z);                       // 1 looking straight down, 0 edge on
        float sheen = pow(1.0 - facing, 3.0);
        float3 l = normalize(float3(-0.35, 0.8, 0.9));      // a light above, behind and to the left
        float glint = pow(saturate(normalize(l + v).z), 64.0) * 0.2;
        FragOut o;
        o.color = mix(p.color, p.hoverColor, saturate(0.05 + 0.95 * sheen + glint));
        o.id = 0;
        return o;
    }

    // Reference images: a textured quad on a plane, blended (premultiplied) at the image's opacity.
    // It writes colour only, so clicks pass through to whatever lies beneath.
    struct ImageParams {
        float4 corners[4];     // top left, top right, bottom right, bottom left
        float opacity;
        float depthBias;
        float2 pad;
    };
    struct ImageOut {
        float4 position [[position]];
        float2 uv;
    };

    // What the pointer picks: the thing under it, or a body's edge near it. The lines of the edges are in the ID buffer only as
    // wide as they are seen, so the search round the pointer reaches as far over a face that comes toward the eye as over one
    // that falls away, and into an inside corner.
    struct PickParams {
        uint2 pixel;
        uint reach;      // how far an edge may be, in pixels; 0: only what is under the pointer
        uint skipCount;  // edges passed over (sorted), because the tool that is running can't use them
    };
    // One sample of a multisampled buffer (a copy can't read it, and the integers can't be resolved).
    static uint idAt(texture2d_ms<uint, access::read> ids, uint2 p) {
        uint4 v = ids.read(p, 0);
        return v.x | (v.y << 8) | (v.z << 16) | (v.w << 24);
    }
    static uint idAt(texture2d<uint, access::read> ids, uint2 p) {
        uint4 v = ids.read(p);
        return v.x | (v.y << 8) | (v.z << 16) | (v.w << 24);
    }
    static bool isSkipped(uint id, constant uint* skip, uint n) {
        uint lo = 0, hi = n;
        while (lo < hi) {
            uint mid = (lo + hi) / 2;
            if (skip[mid] < id) lo = mid + 1; else hi = mid;
        }
        return lo < n && skip[lo] == id;
    }
    template <typename IDs>
    static uint pickNear(IDs ids, constant PickParams& p, constant uint* skip) {
        const uint edgeBit = 0x80000000u;
        const uint under = idAt(ids, p.pixel);
        const bool onEdge = (under & edgeBit) != 0, onFace = under != 0 && (under >> 30) == 0;
        const bool onPlane = (under >> 24) == 0x71u;  // the fill of an origin or construction plane
        // A sketch's line, point or profile, a handle or a plane's side is meant as it is.
        if (p.reach == 0 || !(under == 0 || onEdge || onFace || onPlane)) return under;
        const bool onSkipped = onEdge && isSkipped(under, skip, p.skipCount);
        if (onEdge && !onSkipped) return under;
        const int2 size = int2(ids.get_width(), ids.get_height()), at = int2(p.pixel);
        const int reach = int(p.reach);
        int bestEdge = reach * reach + 1, bestFace = reach * reach + 1;
        uint edge = 0, face = onSkipped ? 0u : under;
        int2 toEdge = 0;
        for (int y = -reach; y <= reach; y++) {
            for (int x = -reach; x <= reach; x++) {
                const int d = x * x + y * y;
                const int2 q = at + int2(x, y);
                if (d >= max(bestEdge, onSkipped ? bestFace : 0) || any(q < 0) || any(q >= size)) continue;
                const uint v = idAt(ids, uint2(q));
                if ((v & edgeBit) != 0) {
                    if (d < bestEdge && !isSkipped(v, skip, p.skipCount)) { bestEdge = d; edge = v; toEdge = int2(x, y); }
                } else if (onSkipped && d < bestFace && v != 0 && (v >> 30) == 0) {
                    bestFace = d;
                    face = v;
                }
            }
        }
        if (edge == 0) return face;
        // A narrow face keeps its middle third: there another edge is nearly as close on the opposite side.
        if (onFace || onSkipped) {
            const float d = sqrt(float(bestEdge));
            const float2 away = -float2(toEdge) / d;
            for (float s = 1.0; s < d * 2.0; s += 1.0) {
                const int2 q = at + int2(round(away * s));
                if (any(q < 0) || any(q >= size)) break;
                const uint v = idAt(ids, uint2(q));
                if ((v & edgeBit) != 0 && !isSkipped(v, skip, p.skipCount)) return face;
            }
        }
        return edge;
    }
    kernel void pickSample(texture2d_ms<uint, access::read> ids [[texture(0)]],
                           constant PickParams& p [[buffer(0)]],
                           device uint* result [[buffer(1)]],
                           constant uint* skip [[buffer(2)]]) {
        result[0] = pickNear(ids, p, skip);
    }
    kernel void pickSingle(texture2d<uint, access::read> ids [[texture(0)]],
                           constant PickParams& p [[buffer(0)]],
                           device uint* result [[buffer(1)]],
                           constant uint* skip [[buffer(2)]]) {
        result[0] = pickNear(ids, p, skip);
    }

    vertex ImageOut imageVertex(uint vid [[vertex_id]],
                                constant Uniforms& u [[buffer(1)]],
                                constant ImageParams& p [[buffer(3)]]) {
        // A triangle strip: top left, top right, bottom left, bottom right.
        const float2 uvs[4] = { float2(0, 0), float2(1, 0), float2(0, 1), float2(1, 1) };
        const int corner[4] = { 0, 1, 3, 2 };
        ImageOut o;
        o.position = u.viewProj * float4(p.corners[corner[vid]].xyz, 1.0);
        o.position.z -= p.depthBias;
        o.uv = uvs[vid];
        return o;
    }

    fragment FragOut imageFragment(ImageOut in [[stage_in]],
                                   texture2d<float> image [[texture(0)]],
                                   constant ImageParams& p [[buffer(3)]]) {
        constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_edge);
        FragOut o;
        o.color = image.sample(smooth, in.uv) * p.opacity;  // the texture holds premultiplied colour
        o.id = packID(0);
        return o;
    }

    // Each segment instance is a screen-space quad (triangle strip of 4 vertices).
    vertex LineOut segmentVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                 device const Segment* segs [[buffer(0)]],
                                 constant Uniforms& u [[buffer(1)]],
                                 constant uint* sel [[buffer(2)]],
                                 constant DrawParams& p [[buffer(3)]]) {
        Segment s = segs[iid];
        float3 segA = float3(s.a), segB = float3(s.b);
        // Section analysis: body edges (style 128) stop at the cutting plane, and vanish on the cut-away side.
        if ((p.style & 128u) != 0 && u.clipOn != 0) {
            float da = dot(segA, u.clipPlane.xyz) - u.clipPlane.w, db = dot(segB, u.clipPlane.xyz) - u.clipPlane.w;
            if (da > 1e-4 && db > 1e-4) {
                LineOut gone;
                gone.position = float4(2.0, 2.0, 2.0, 1.0);
                gone.across = 0.0;
                gone.dir = float2(0.0);
                gone.tip = float2(0.0);
                gone.id = 0;
                gone.fade = 1.0;
                return gone;
            }
            float t = da / (da - db);
            float3 cut = segA + (segB - segA) * t;
            if (da > 1e-4) segA = cut; else if (db > 1e-4) segB = cut;
        }
        // A selected body edge (top bit set) draws wider, and so does every edge of a selected body's
        // border. A selected sketch curve or point is wider too.
        float thickness = p.thickness;
        if (p.pickable != 0 && p.selectedThickness > 0.0
            && (edgeSelected(s.id, sel, u.selectedCount) || isSelected(s.id, sel, u.selectedCount)))
            thickness = p.selectedThickness;
        float4 ca = u.viewProj * float4(segA, 1.0);
        float4 cb = u.viewProj * float4(segB, 1.0);
        // Trim the line to the depth range (0 <= z <= w) before anything is worked out from its ends. A long line
        // (the ground grid) often runs past the near or far plane, or behind the camera; its end's screen position
        // and depth then mean nothing, and the quad built from them is wrong: huge, and at the wrong depth, so it
        // shows through bodies. Arrowheads sit at their end point, so they are left alone.
        if ((p.style & 8u) == 0) {
            float fa[2] = { ca.z, ca.w - ca.z }, fb[2] = { cb.z, cb.w - cb.z };
            float t0 = 0.0, t1 = 1.0;
            for (int k = 0; k < 2; k++) {
                if (fa[k] < 0.0 && fb[k] < 0.0) { t0 = 2.0; break; }
                if (fa[k] < 0.0) t0 = max(t0, fa[k] / (fa[k] - fb[k]));
                else if (fb[k] < 0.0) t1 = min(t1, fa[k] / (fa[k] - fb[k]));
            }
            if (t0 >= t1) {
                LineOut gone;
                gone.position = float4(2.0, 2.0, 2.0, 1.0);
                gone.across = 0.0;
                gone.dir = float2(0.0);
                gone.tip = float2(0.0);
                gone.id = 0;
                gone.fade = 1.0;
                return gone;
            }
            float4 ta = mix(ca, cb, t0), tb = mix(ca, cb, t1);
            ca = ta; cb = tb;
        }
        float2 halfSize = u.viewport * 0.5;
        float2 sa = ca.xy / max(ca.w, 1e-6) * halfSize;
        float2 sb = cb.xy / max(cb.w, 1e-6) * halfSize;
        float2 d = sb - sa;
        float screenLength = length(d);
        d = screenLength > 1e-6 ? d / screenLength : float2(1.0, 0.0);
        if (p.minLength > 0.0 && screenLength < p.minLength) {
            screenLength = p.minLength;
            sb = sa + d * screenLength;
            cb.xy = sb / halfSize * cb.w;
        }
        float2 nrm = float2(-d.y, d.x);
        bool atB = vid >= 2;
        float side = (vid % 2 == 0) ? -1.0 : 1.0;
        float4 c = atB ? cb : ca;
        bool fading = (p.style & 512u) != 0;
        float2 offset = (nrm * side + d * (fading ? 0.0 : (atB ? 1.0 : -1.0))) * thickness * 0.5;
        if ((p.style & 8u) != 0) {
            // An arrowhead: a triangle pointing along a to b. `thickness` is its width on screen, and it is a
            // little longer than wide. It stands mostly past b, so the tip is well beyond where the shaft
            // ends (and the shaft's square end stays hidden inside the head). The two back corners come
            // from vertices 0 and 1.
            c = cb;
            float g = max(p.grow, p.growSide) + 2.0;  // room for the outline layer and the soft edge
            offset = (atB ? d * (0.45 * p.thickness + g)
                          : nrm * side * (0.5 * p.thickness + g) - d * (0.416 * p.thickness + g));
        }
        c.xy += offset / halfSize * c.w;
        // The quad reaches half a width past each end of the line, but its corners there would keep the
        // end's own depth, which flattens the depth along the line: the line then reads too far away at one
        // end, and the faces beside it hide a wide line (a selected edge, the pick band) there. Carry the
        // depth on past the ends at the line's own slope, so it matches the faces all along.
        if ((p.style & 8u) == 0 && ca.w > 1e-4 && cb.w > 1e-4 && screenLength > 1.0) {
            float za = ca.z / ca.w, zb = cb.z / cb.w;
            float reach = thickness * 0.5 / screenLength;
            float ze = atB ? zb + (zb - za) * reach : za + (za - zb) * reach;
            c.z = clamp(ze, 0.0, 1.0) * c.w;
        }
        // Constant in clip space: a fixed fraction of the view depth (see Camera.depthBiasScale). A wider line (a selected
        // edge) reaches farther across the face it lies on, which slopes away in depth, so its bias grows with it.
        c.z -= p.depthBias * max(thickness / max(p.thickness, 1e-3), 1.0);
        LineOut o;
        o.position = c;
        o.across = side;
        o.dir = float2(d.x, -d.y);
        float2 tipClip = sb + d * (0.45 * p.thickness);
        float2 anchor = (p.style & 8u) != 0 ? tipClip : sa;
        o.tip = float2(anchor.x + halfSize.x, halfSize.y - anchor.y);
        o.id = s.id;
        o.fade = fading ? float(atB ? (s.id >> 16) : (s.id & 0xFFFFu)) / 65535.0 : 1.0;
        return o;
    }

    fragment FragOut segmentFragment(LineOut in [[stage_in]],
                                     constant Uniforms& u [[buffer(1)]],
                                     constant uint* sel [[buffer(2)]],
                                     constant DrawParams& p [[buffer(3)]]) {
        float coverage = 1.0;
        if ((p.style & 8192u) != 0 && in.id == 0u) discard_fragment();
        if ((p.style & 8u) != 0) {
            // An arrowhead: a triangle with rounded corners, laid out from its tip. The sharp triangle is
            // pulled in by the radius, and the radius added back to the distance, which rounds it.
            float L = 1 * p.thickness, H = 0.5 * p.thickness;
            float2 rel = in.position.xy - in.tip;
            float2 q = float2(-dot(rel, in.dir), dot(rel, float2(-in.dir.y, in.dir.x)));  // behind the tip, across
            float s = sqrt(L * L + H * H);
            float rho = L * H / (H + s);
            float k = (rho - p.radius) / rho;
            float cu = L - rho;
            float2 v0 = float2(cu - cu * k, 0.0);
            float2 v1 = float2(cu + (L - cu) * k, H * k);
            float2 v2 = float2(v1.x, -v1.y);
            // The distance to the triangle v0 v1 v2 (negative inside).
            float2 e0 = v1 - v0, e1 = v2 - v1, e2 = v0 - v2;
            float2 w0 = q - v0, w1 = q - v1, w2 = q - v2;
            float2 a0 = w0 - e0 * clamp(dot(w0, e0) / dot(e0, e0), 0.0, 1.0);
            float2 a1 = w1 - e1 * clamp(dot(w1, e1) / dot(e1, e1), 0.0, 1.0);
            float2 a2 = w2 - e2 * clamp(dot(w2, e2) / dot(e2, e2), 0.0, 1.0);
            float sgn = sign(e0.x * e2.y - e0.y * e2.x);
            float2 dd = min(min(float2(dot(a0, a0), sgn * (w0.x * e0.y - w0.y * e0.x)),
                                float2(dot(a1, a1), sgn * (w1.x * e1.y - w1.y * e1.x))),
                            float2(dot(a2, a2), sgn * (w2.x * e2.y - w2.y * e2.x)));
            float dist = -sqrt(dd.x) * sign(dd.y) - p.radius;
            // The slanted sides take growSide; it eases to grow toward the back edge, where the shaft joins.
            float sides = 1.0 - smoothstep(L - 0.35 * p.thickness, L, q.x);
            coverage = 1.0 - smoothstep(-0.5, 0.5, dist - mix(p.grow, p.growSide, sides));
            if (coverage <= 0.01) discard_fragment();
        }
        if ((p.style & 64u) != 0) {
            // A round dot at the segment's start (a zero-length segment), as wide as `thickness`.
            float dist = length(in.position.xy - in.tip) - p.thickness * 0.5;
            coverage = 1.0 - smoothstep(-0.5, 0.5, dist);
            if (coverage <= 0.01) discard_fragment();
        }
        if ((p.style & 32u) != 0) {
            // A dashed line: rounded dashes along it from its start, each with its outline (grow) around it.
            float2 rel = in.position.xy - in.tip;
            float s = dot(rel, in.dir) - p.dashLength * 0.5, across = dot(rel, float2(-in.dir.y, in.dir.x));
            float cell = round(s / p.dashPitch);
            if (cell < 0.0) discard_fragment();
            float corner = p.radius * 0.5;
            float2 q = abs(float2(s - cell * p.dashPitch, across)) - float2(p.dashLength * 0.5 - corner, p.radius - corner);
            float dist = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - corner;
            coverage = 1.0 - smoothstep(-0.5, 0.5, dist - p.grow);
            if (coverage <= 0.01) discard_fragment();
        }
        // Dashes, measured along the line on screen (so a curve made of short pieces still dashes evenly).
        if ((p.style & 2u) != 0) {
            float period = max(p.thickness, 1.0) * 5.0;
            float t = dot(in.position.xy, in.dir);
            if (t - period * floor(t / period) > period * 0.55) discard_fragment();
        }
        // Edges that show only while hovered or selected (the Shaded style), still there to pick.
        if ((p.style & 1u) != 0 && in.id != u.hovered && !isSelected(in.id, sel, u.selectedCount)
            && !edgeSelected(in.id, sel, u.selectedCount)) discard_fragment();
        float4 c = p.color;
        if (p.pickable != 0) {
            // Id 0 is "nothing" (and what hovered holds when nothing is under the cursor): never a hover.
            if (in.id != 0u && in.id == u.hovered) c = p.hoverColor;
            if (isSelected(in.id, sel, u.selectedCount) || edgeSelected(in.id, sel, u.selectedCount)) c = p.selectColor;
        }
        FragOut o;
        o.color = float4(c.rgb, c.a * coverage * in.fade);
        o.id = packID(p.pickable != 0 ? in.id : 0);
        return o;
    }
    """
}
