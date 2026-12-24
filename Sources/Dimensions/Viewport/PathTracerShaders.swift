// The path tracer's Metal kernels (compiled at runtime, as the other shaders are): tracing samples, and turning them into the picture.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later

enum PathTracerShaders {
    static let source = """
    #include <metal_stdlib>
    #include <metal_raytracing>
    using namespace metal;
    using namespace metal::raytracing;

    constant float PI = 3.14159265358979;
    // traceSamples records the denoiser's guides (what the camera's rays meet first) only in the pipeline made with this on: the
    // first samples of a picture. Without, the compiler drops that work altogether, so later samples cost what they did before.
    constant bool withGuides [[function_constant(0)]];

    struct TraceVertex { packed_float3 position; packed_float3 normal; uint id; };

    // What a piece is made of (PathTracer.Look), and where its triangles are.
    struct TraceMaterial {
        float4 color;          // rgb = linear albedo or reflectance; glass: its tint as shown. a = opacity (1 solid)
        uint kind;             // 0 plastic, 1 metal, 2 glass, 3 wood, 5 pure lambert (the tests' white furnace)
        float roughness;       // perceptual, 0 polished to 1 matte
        uint flags;            // 1 = the drawn print look tilts the normal
        float absorption;      // glass: mm over which light takes on the tint once
        device const TraceVertex* vertices;
        device const uint* indices;   // already at the piece's first index
    };

    struct TraceParams {
        float4x4 invViewProj;
        float4 eye;            // xyz = the camera; w = 1 orthographic
        float4 forward;        // xyz; w = the focus distance along it (0: everything sharp)
        float4 right;          // xyz; w = the lens's radius in mm
        float4 up;
        float4 floorColor;     // rgb = the floor's albedo (linear), w = its height
        float4 floorCoat;      // x = its coat's reflectance head-on, y = the coat's roughness, z = 1 when there is a floor
        float4 fade;           // xy = the middle of the floor, z = where it starts to fade into the backdrop, w = where that ends
        float4 env;            // x = the room's gain, y = its key's gain, zw = cos and sin of its turn about Z
        float4 print;          // x = layer height, y = line width (the drawn print look)
        float4 keyCenter;      // the key light (PathTracer.AreaLight): xyz = its middle, w = 1 when there is one
        float4 keyU;           // xyz = half of one side; keyU x keyV points the way it shines
        float4 keyV;           // xyz = half of the other side
        float4 keyRadiance;    // rgb = the light it gives off
        float4 boundsMin;      // the box around everything traced (not the floor): a ray that misses it needs no search
        float4 boundsMax;
        uint2 size;
        uint sampleStart;      // samples already in the accumulation
        uint samples;          // samples per pixel this pass
        uint seed;
        uint maxBounces;
        uint envWidth;
        uint envHeight;
        float clampLimit;
        uint matte;
        uint hasScene;
        uint seeThrough;       // 1 when some piece lets light through (glass, or less than solid): shadow rays must then look
    };

    struct ResolveParams {
        float4 backdrop;       // rgb = the backdrop as shown, w = exposure
        uint width;
        uint height;
        uint count;
        uint pad;
    };

    // MARK: numbers

    static uint pcgHash(uint v) {
        uint state = v * 747796405u + 2891336453u;
        uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
        return (word >> 22u) ^ word;
    }

    struct Rng {
        uint state;
        float next() { state = pcgHash(state); return float(state >> 8) * 5.9604645e-8; }
    };

    // The R2 sequence, shifted per pixel (Cranley-Patterson): the first dimensions (where in the pixel, where on the lens) are
    // spread evenly over the samples of a pixel, so edges and the blur of depth of field clean up fast.
    static float2 r2(uint i, float2 shift) {
        return fract(shift + float2(0.75487766624669276, 0.56984029099805327) * float(i));
    }

    static float luminance(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }

    // An orthonormal frame round n (Duff et al. 2017).
    static void frameOf(float3 n, thread float3& t, thread float3& b) {
        float s = n.z >= 0.0 ? 1.0 : -1.0;
        float a = -1.0 / (s + n.z);
        float c = n.x * n.y * a;
        t = float3(1.0 + s * n.x * n.x * a, s * c, -s * n.x);
        b = float3(c, s + n.y * n.y * a, -n.y);
    }

    // A ray's start nudged off the surface along its geometric normal, by a few units in the last place (Wächter and Binder,
    // Ray Tracing Gems ch. 6): enough not to hit the surface again, small enough for beads a fifth of a millimetre high.
    static float3 offsetRay(float3 p, float3 n) {
        const float origin = 1.0 / 32.0, floatScale = 1.0 / 65536.0, intScale = 256.0;
        int3 o = int3(intScale * n);
        float3 q = float3(as_type<float>(as_type<int>(p.x) + (p.x < 0.0 ? -o.x : o.x)),
                          as_type<float>(as_type<int>(p.y) + (p.y < 0.0 ? -o.y : o.y)),
                          as_type<float>(as_type<int>(p.z) + (p.z < 0.0 ? -o.z : o.z)));
        return float3(fabs(p.x) < origin ? p.x + floatScale * n.x : q.x,
                      fabs(p.y) < origin ? p.y + floatScale * n.y : q.y,
                      fabs(p.z) < origin ? p.z + floatScale * n.z : q.z);
    }

    // MARK: the tone curve, as the raster shader's `display`

    static float3 filmicCurve(float3 x) { return clamp((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14), 0.0, 1.0); }
    static float3 display(float3 lin, float exposure) {
        float3 x = max(lin * exposure, float3(0.0));
        float peak = max(max(x.r, x.g), x.b);
        float3 kept = x * (filmicCurve(float3(peak)).r / max(peak, 1e-5));
        float3 t = mix(kept, filmicCurve(x), smoothstep(0.8, 3.0, peak));
        return pow(t, float3(1.0 / 2.2));
    }

    // MARK: wood and the drawn print look, as the raster shader has them (without its screen-space parts)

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
    static float woodGrain(float3 w) {
        float wave = valueNoise(float3(w.x * 0.012, w.y * 0.05, w.z * 0.05));
        float r = length(w.yz - float2(-40.0, -70.0)) + wave * 7.0;
        float ring = fract(r / 3.2);
        float rings = ring * ring * (1.0 - 0.6 * smoothstep(0.85, 1.0, ring));
        float fibre = valueNoise(float3(w.x * 0.04, w.y * 3.2, w.z * 3.2));
        float blotch = valueNoise(w * 0.12);
        return clamp(0.5 * rings + 0.32 * fibre + 0.18 * blotch, 0.0, 1.0);
    }

    static float beadTilt(float t) { return 0.3 * t * rsqrt(1.02 - 0.9 * t * t); }

    // A printed body without its real beads: the layer lines tilt the normal up and down a wall, and the top lines (one way, at
    // 45 degrees) across a flat top. The tracer averages many rays across a pixel, so the lines need none of the raster's care
    // against shimmering.
    static float3 printNormal(float3 n, float3 world, float layer, float line) {
        float flatness = smoothstep(0.985, 0.995, abs(n.z));
        float sloped = 1.0 - smoothstep(0.97, 0.985, abs(n.z));
        float wall = beadTilt(2.0 * fract(world.z / max(layer, 0.01)) - 1.0);
        float2 across = float2(1.0, 1.0) * 0.70710678;
        float skin = beadTilt(2.0 * fract(dot(world.xy, across) / max(line, 0.05)) - 1.0);
        float3 uphill = float3(0.0, 0.0, 1.0) - n * n.z;
        uphill = length(uphill) > 1e-4 ? normalize(uphill) : float3(0.0, 0.0, 1.0);
        return normalize(n + float3(across * (0.3 * skin * flatness), 0.0) + uphill * (wall * sloped));
    }

    // MARK: the room

    static float3 toRoom(float3 d, constant TraceParams& p) {
        float c = p.env.z, s = p.env.w;
        return float3(c * d.x + s * d.y, -s * d.x + c * d.y, d.z);
    }
    static float3 fromRoom(float3 d, constant TraceParams& p) {
        float c = p.env.z, s = p.env.w;
        return float3(c * d.x - s * d.y, s * d.x + c * d.y, d.z);
    }
    static float2 roomUV(float3 d) {
        return float2(0.5 - atan2(d.y, d.x) / (2.0 * PI), acos(clamp(d.z, -1.0, 1.0)) / PI);
    }
    static float3 roomDirection(float2 uv) {
        float phi = (0.5 - uv.x) * 2.0 * PI, theta = uv.y * PI;
        return float3(sin(theta) * cos(phi), sin(theta) * sin(phi), cos(theta));
    }

    // The room's light along a direction in the world. The key's pixels (alpha 1) take the key's gain, the rest the room's.
    static float3 roomLight(float3 d, constant TraceParams& p, texture2d<float> envMap) {
        constexpr sampler s(filter::linear, s_address::repeat, t_address::clamp_to_edge);
        float4 c = envMap.sample(s, roomUV(toRoom(d, p)));
        return c.rgb * mix(p.env.x, p.env.y, c.a);
    }

    // How likely sampleRoom is to pick a direction (per steradian): the table holds each pixel's share of the room's light per
    // unit of the picture's area, and a pixel near a pole covers less of the sphere.
    static float roomPdf(float3 d, constant TraceParams& p, device const float* density) {
        float3 r = toRoom(d, p);
        float sinTheta = sqrt(max(1.0 - r.z * r.z, 0.0));
        if (sinTheta < 1e-4) return 0.0;
        float2 uv = roomUV(r);
        uint x = min(uint(uv.x * float(p.envWidth)), p.envWidth - 1), y = min(uint(uv.y * float(p.envHeight)), p.envHeight - 1);
        return density[y * p.envWidth + x] / (2.0 * PI * PI * sinTheta);
    }

    // The first index i with cdf[i] <= u < cdf[i + 1] (cdf has n + 1 entries, 0 to 1).
    static uint findInterval(device const float* cdf, uint n, float u) {
        uint lo = 0, hi = n;
        while (lo + 1 < hi) {
            uint mid = (lo + hi) / 2;
            if (cdf[mid] <= u) lo = mid; else hi = mid;
        }
        return lo;
    }

    // A direction toward the room picked by its light (a row by the rows' totals, then a pixel in it), and its pdf.
    static float3 sampleRoom(float2 u, constant TraceParams& p, device const float* density, device const float* marginal,
                             device const float* conditional, thread float& pdf) {
        uint w = p.envWidth, h = p.envHeight;
        uint y = findInterval(marginal, h, u.y);
        float fy = (u.y - marginal[y]) / max(marginal[y + 1] - marginal[y], 1e-12);
        device const float* row = conditional + y * (w + 1);
        uint x = findInterval(row, w, u.x);
        float fx = (u.x - row[x]) / max(row[x + 1] - row[x], 1e-12);
        float2 uv = float2((float(x) + clamp(fx, 0.0, 1.0)) / float(w), (float(y) + clamp(fy, 0.0, 1.0)) / float(h));
        float3 r = roomDirection(uv);
        float sinTheta = sqrt(max(1.0 - r.z * r.z, 0.0));
        pdf = sinTheta < 1e-4 ? 0.0 : density[y * w + x] / (2.0 * PI * PI * sinTheta);
        return fromRoom(r, p);
    }

    // MARK: the key light, a softbox (PathTracer.AreaLight)

    static bool hasKey(constant TraceParams& p) { return p.keyCenter.w > 0.5; }
    // The way it shines (keyU x keyV), and its area.
    static float3 keyNormal(constant TraceParams& p) { return normalize(cross(p.keyU.xyz, p.keyV.xyz)); }
    static float keyArea(constant TraceParams& p) { return 4.0 * length(p.keyU.xyz) * length(p.keyV.xyz); }

    // How far along a ray it meets the key light's lit side, or infinity: from behind, a softbox is dark and seen past.
    static float keyHit(float3 o, float3 d, constant TraceParams& p) {
        if (!hasKey(p)) return INFINITY;
        float3 n = keyNormal(p);
        float dn = dot(d, n);
        if (dn > -1e-6) return INFINITY;
        float t = dot(p.keyCenter.xyz - o, n) / dn;
        if (t <= 0.0) return INFINITY;
        float3 q = o + d * t - p.keyCenter.xyz;
        float u = dot(q, p.keyU.xyz) / dot(p.keyU.xyz, p.keyU.xyz), v = dot(q, p.keyV.xyz) / dot(p.keyV.xyz, p.keyV.xyz);
        return abs(u) <= 1.0 && abs(v) <= 1.0 ? t : INFINITY;
    }

    // How likely `sampleKey` is to pick the direction d, which meets the light t away (per steradian): an even pick over its area,
    // seen at a slant.
    static float keyPdf(float3 d, float t, constant TraceParams& p) {
        float c = -dot(d, keyNormal(p));
        return c > 1e-6 ? t * t / (keyArea(p) * c) : 0.0;
    }

    // A point on the key light picked evenly over it: the direction to it from x, how far it is, and the pdf per steradian.
    static float3 sampleKey(float3 x, float2 u, constant TraceParams& p, thread float& pdf, thread float& dist) {
        float3 q = p.keyCenter.xyz + p.keyU.xyz * (2.0 * u.x - 1.0) + p.keyV.xyz * (2.0 * u.y - 1.0);
        float3 l = q - x;
        dist = length(l);
        l /= max(dist, 1e-6);
        pdf = keyPdf(l, dist, p);
        return l;
    }

    // MARK: surfaces

    struct Surface {
        float3 p;          // where
        float3 n;          // the shading normal, on the side the ray came from
        float3 ng;         // the geometric normal, on the same side
        float3 albedo;
        uint kind;
        float alpha;       // GGX alpha
        float f0;          // a dielectric coat's reflectance head-on
        float specScale;   // how much of the coat's reflection of the room is kept (see `opaqueSurface`)
        float opacity;
    };

    static float ggxD(float nh, float a2) {
        float d = nh * nh * (a2 - 1.0) + 1.0;
        return a2 / (PI * d * d);
    }
    static float smithG1(float nx, float a2) {
        nx = max(nx, 1e-4);
        return 2.0 * nx / (nx + sqrt(a2 + (1.0 - a2) * nx * nx));
    }
    // A GGX normal seen from v (the distribution of visible normals, Heitz 2018), in the frame where the normal is +z.
    static float3 sampleVNDF(float3 v, float a, float2 u) {
        float3 vh = normalize(float3(a * v.x, a * v.y, v.z));
        float lensq = vh.x * vh.x + vh.y * vh.y;
        float3 t1 = lensq > 0.0 ? float3(-vh.y, vh.x, 0.0) * rsqrt(lensq) : float3(1.0, 0.0, 0.0);
        float3 t2 = cross(vh, t1);
        float r = sqrt(u.x), phi = 2.0 * PI * u.y;
        float p1 = r * cos(phi), p2 = r * sin(phi);
        float s = 0.5 * (1.0 + vh.z);
        p2 = (1.0 - s) * sqrt(max(1.0 - p1 * p1, 0.0)) + s * p2;
        float3 nh = p1 * t1 + p2 * t2 + sqrt(max(0.0, 1.0 - p1 * p1 - p2 * p2)) * vh;
        return normalize(float3(a * nh.x, a * nh.y, max(1e-6, nh.z)));
    }

    static float schlick(float f0, float c) { return f0 + (1.0 - f0) * pow(1.0 - clamp(c, 0.0, 1.0), 5.0); }
    static float3 schlick3(float3 f0, float c) { return f0 + (1.0 - f0) * pow(1.0 - clamp(c, 0.0, 1.0), 5.0); }

    // A dielectric's reflectance (both polarisations averaged) for light arriving at cos `ci`, from a medium of index ratio `eta`
    // (outside over inside); 1 past the critical angle.
    static float fresnelDielectric(float ci, float eta) {
        float st2 = eta * eta * (1.0 - ci * ci);
        if (st2 >= 1.0) return 1.0;
        float ct = sqrt(1.0 - st2);
        float rs = (eta * ci - ct) / (eta * ci + ct);
        float rp = (ci - eta * ct) / (ci + eta * ct);
        return 0.5 * (rs * rs + rp * rp);
    }

    struct Lobe { float3 f; float pdf; };   // f includes the cosine

    // How much of a translucent bead's diffuse light goes through it rather than back.
    constant float translucentShare = 0.5;

    // How often the coat's reflection is sampled rather than the diffuse layer under it.
    static float specularChance(Surface s, float nv) {
        if (s.kind == 1u) return 1.0;
        if (s.kind == 5u) return 0.0;
        float f = schlick(s.f0, nv) * s.specScale;
        float d = (1.0 - f) * luminance(s.albedo);
        return clamp(f / max(f + d, 1e-4), 0.1, 0.9);
    }

    // Opaque surfaces: GGX reflection (conductor Fresnel on a metal's colour; a dielectric coat of reflectance f0 on plastic, wood
    // and the floor) over a Lambert layer that gets what the coat lets through. Returns f cos and the pdf `sampleOpaque` has.
    static Lobe evalOpaque(Surface s, float3 v, float3 l) {
        Lobe o;
        o.f = float3(0.0);
        o.pdf = 0.0;
        float nl = dot(s.n, l), nv = dot(s.n, v);
        if (s.kind == 6u && nv > 0.0 && nl < 0.0 && dot(s.ng, l) < 0.0) {
            // A translucent bead's diffuse transmission: its share of what the coat lets in comes out the far side.
            float coat = schlick(s.f0, nv) * s.specScale;
            o.f = s.albedo * (translucentShare * -nl / PI) * (1.0 - coat);
            o.pdf = (1.0 - specularChance(s, nv)) * translucentShare * -nl / PI;
            return o;
        }
        if (nl <= 0.0 || nv <= 0.0 || dot(s.ng, l) <= 0.0) return o;
        float ps = specularChance(s, nv);
        float3 h = normalize(v + l);
        float nh = max(dot(s.n, h), 0.0), vh = max(dot(v, h), 0.0);
        float a2 = s.alpha * s.alpha;
        float d = ggxD(nh, a2);
        float g1v = smithG1(nv, a2), g1l = smithG1(nl, a2);
        float specPdf = g1v * d / (4.0 * nv);
        float3 spec = float3(0.0);
        if (s.kind == 1u) spec = schlick3(s.albedo, vh) * (d * g1v * g1l / (4.0 * nv));
        else if (s.kind != 5u) spec = float3(schlick(s.f0, vh) * s.specScale * d * g1v * g1l / (4.0 * nv));
        float3 diffuse = float3(0.0);
        if (s.kind != 1u) {
            float coat = s.kind == 5u ? 0.0 : schlick(s.f0, nv) * s.specScale;
            diffuse = s.albedo * (nl / PI) * (1.0 - coat);
        }
        float back = s.kind == 6u ? 1.0 - translucentShare : 1.0;
        o.f = spec + diffuse * back;
        o.pdf = ps * specPdf + (1.0 - ps) * back * nl / PI;
        return o;
    }

    static float3 sampleOpaque(Surface s, float3 v, float3 u) {
        float3 t, b;
        frameOf(s.n, t, b);
        float ps = specularChance(s, dot(s.n, v));
        if (u.z < ps) {
            float3 vl = float3(dot(v, t), dot(v, b), dot(v, s.n));
            float3 h = sampleVNDF(vl, s.alpha, u.xy);
            float3 hw = normalize(t * h.x + b * h.y + s.n * h.z);
            return reflect(-v, hw);
        }
        // A translucent bead sends its share of the diffuse light out the far side; the same number picks the side.
        float side = s.kind == 6u && (u.z - ps) / max(1.0 - ps, 1e-4) < translucentShare ? -1.0 : 1.0;
        float r = sqrt(u.x), phi = 2.0 * PI * u.y;
        return normalize(t * (r * cos(phi)) + b * (r * sin(phi)) + s.n * (side * sqrt(max(0.0, 1.0 - u.x))));
    }

    static float misWeight(float a, float b) {
        float a2 = a * a, b2 = b * b;
        return a2 + b2 > 0.0 ? a2 / (a2 + b2) : 0.0;
    }

    // MARK: scene

    struct Hit {
        bool any;
        bool floor;
        float t;
        uint instance;
        uint primitive;
        float2 bary;
    };

    // Whether a ray comes near the bodies at all, within `reach`. Many rays of a picture do not (the floor around a part,
    // looking up at its lights), and a look at the box is far cheaper than a search of the scene.
    static bool meetsScene(float3 o, float3 d, float reach, constant TraceParams& p) {
        float3 inv = 1.0 / select(d, float3(1e-20), abs(d) < float3(1e-20));
        float3 t0 = (p.boundsMin.xyz - o) * inv, t1 = (p.boundsMax.xyz - o) * inv;
        float3 lo = min(t0, t1), hi = max(t0, t1);
        float near = max(max(lo.x, lo.y), max(lo.z, 0.0)), far = min(min(hi.x, hi.y), hi.z);
        return near <= far && near < reach;
    }

    static Hit closestHit(ray r, constant TraceParams& p, primitive_acceleration_structure accel) {
        Hit h;
        h.any = false;
        h.floor = false;
        h.t = r.max_distance;
        h.instance = 0;
        h.primitive = 0;
        h.bary = float2(0.0);
        if (p.hasScene != 0u && meetsScene(r.origin, r.direction, r.max_distance, p)) {
            intersector<triangle_data> isect;
            isect.assume_geometry_type(geometry_type::triangle);
            isect.force_opacity(forced_opacity::opaque);
            isect.accept_any_intersection(false);
            intersection_result<triangle_data> res = isect.intersect(r, accel);
            if (res.type == intersection_type::triangle) {
                h.any = true;
                h.t = res.distance;
                h.instance = res.geometry_id;
                h.primitive = res.primitive_id;
                h.bary = res.triangle_barycentric_coord;
            }
        }
        float zf = p.floorColor.w;
        if (p.floorCoat.z > 0.5 && r.direction.z < -1e-6 && r.origin.z > zf) {
            float t = (zf - r.origin.z) / r.direction.z;
            if (t > r.min_distance && t < h.t) {
                h.any = true;
                h.floor = true;
                h.t = t;
            }
        }
        return h;
    }

    // The triangle's corners, its outward normal at the hit (interpolated, CAD normals point out of the solid) and its geometric
    // normal turned to the same side.
    static void triangleAt(Hit h, device const TraceMaterial& m, thread float3& position, thread float3& normal, thread float3& geometric) {
        uint i0 = m.indices[3 * h.primitive], i1 = m.indices[3 * h.primitive + 1], i2 = m.indices[3 * h.primitive + 2];
        float3 p0 = float3(m.vertices[i0].position), p1 = float3(m.vertices[i1].position), p2 = float3(m.vertices[i2].position);
        float3 n0 = float3(m.vertices[i0].normal), n1 = float3(m.vertices[i1].normal), n2 = float3(m.vertices[i2].normal);
        float w = 1.0 - h.bary.x - h.bary.y;
        position = p0 * w + p1 * h.bary.x + p2 * h.bary.y;
        float3 n = n0 * w + n1 * h.bary.x + n2 * h.bary.y;
        float3 g = cross(p1 - p0, p2 - p0);
        g = length(g) > 0.0 ? normalize(g) : float3(0.0, 0.0, 1.0);
        normal = length(n) > 1e-6 ? normalize(n) : g;
        geometric = dot(g, normal) < 0.0 ? -g : g;
    }

    static float3 glassSigma(device const TraceMaterial& m) {
        return -log(clamp(m.color.rgb, float3(0.02), float3(1.0))) / max(m.absorption, 1e-3);
    }

    // How much of the room's light gets from a point along `d` to it: nothing past an opaque body or the floor; through glass,
    // what its faces let through and its inside does not absorb (the light is not bent: that would be a caustic, which this
    // leaves to the paths, see `caustic` in tracePath); through a see-through body, its transparency. Only what lies nearer than
    // `reach` counts (the key light is that far; the room is infinitely far).
    static float3 transmittance(float3 o, float3 d, float reach, constant TraceParams& p, primitive_acceleration_structure accel,
                                device const TraceMaterial* materials) {
        float3 t = float3(1.0);
        ray r;
        r.origin = o;
        r.direction = d;
        r.min_distance = 0.0;
        r.max_distance = reach;
        if (p.seeThrough == 0u) {
            // Nothing in the scene lets light through, so anything in the way hides the light, whichever it is: the floor (no
            // ray needed) or the first triangle found, which is far quicker to find than the nearest one. Most of a picture's
            // rays are these.
            float zf = p.floorColor.w;
            if (p.floorCoat.z > 0.5 && d.z < -1e-6 && o.z > zf && (zf - o.z) / d.z < reach) return float3(0.0);
            if (p.hasScene == 0u || !meetsScene(o, d, reach, p)) return t;
            intersector<triangle_data> shadow;
            shadow.assume_geometry_type(geometry_type::triangle);
            shadow.force_opacity(forced_opacity::opaque);
            shadow.accept_any_intersection(true);
            return shadow.intersect(r, accel).type == intersection_type::none ? t : float3(0.0);
        }
        for (int i = 0; i < 24; i++) {
            Hit h = closestHit(r, p, accel);
            if (!h.any) return t;
            r.max_distance -= h.t;
            if (h.floor) return float3(0.0);
            device const TraceMaterial& m = materials[h.instance];
            float3 pos, n, g;
            triangleAt(h, m, pos, n, g);
            if (m.kind == 2u) {
                bool leaving = dot(g, d) > 0.0;
                if (leaving) t *= exp(-glassSigma(m) * h.t);
                float c = abs(dot(n, d));
                t *= 1.0 - fresnelDielectric(c, leaving ? 1.5 : 1.0 / 1.5);
            } else if (m.color.a < 0.999) {
                t *= 1.0 - m.color.a;
            } else {
                return float3(0.0);
            }
            if (max(t.r, max(t.g, t.b)) < 1e-3) return float3(0.0);
            r.origin = offsetRay(pos, dot(g, d) > 0.0 ? g : -g);
        }
        return t;
    }

    // MARK: a path

    static float3 tracePath(ray r, thread Rng& rng, constant TraceParams& p, primitive_acceleration_structure accel,
                            device const TraceMaterial* materials, device const float* density, device const float* marginal,
                            device const float* conditional, texture2d<float> envMap, thread float& fade,
                            thread float4& guideN, thread float4& guideA) {
        // What the camera's ray meets first, for the denoiser: its normal and distance, and its colour (all 0: nothing, backdrop).
        guideN = float4(0.0);
        guideA = float4(0.0);
        float3 radiance = float3(0.0), beta = float3(1.0);
        bool lastDelta = true;       // the last bounce was a mirror or glass: the room met next counts in full
        float lastPdf = 0.0;
        bool opaqueSeen = false;     // some opaque surface has been met (its light from the room came by its shadow ray)
        bool caustic = false;        // light bent by glass since then, which the shadow rays counted already (see transmittance)
        bool mirrored = false;       // the ray is the floor coat's mirror image: it shows bodies, not the lights
        uint bounces = 0;
        fade = 0.0;
        for (uint event = 0; event < 48u; event++) {
            Hit h = closestHit(r, p, accel);
            // The key light met by the surface's own reflection, weighted against its shadow rays (the same pair as the room's).
            // The camera does not see it straight on: past the floor it sees the backdrop, as the raster picture does.
            float tk = event > 0u ? keyHit(r.origin, r.direction, p) : INFINITY;
            if (tk < h.t) {
                if (!caustic && !mirrored) {
                    float w = lastDelta ? 1.0 : misWeight(lastPdf, keyPdf(r.direction, tk, p));
                    float3 c = beta * p.keyRadiance.rgb * w;
                    if (bounces >= 2u && luminance(c) > p.clampLimit) c *= p.clampLimit / luminance(c);
                    radiance += c;
                }
                break;
            }
            if (!h.any) {
                if (event == 0u) { fade = 1.0; break; }
                if (caustic || mirrored) break;
                float3 le = roomLight(r.direction, p, envMap);
                float w = lastDelta ? 1.0 : misWeight(lastPdf, roomPdf(r.direction, p, density));
                float3 c = beta * le * w;
                if (bounces >= 2u && luminance(c) > p.clampLimit) c *= p.clampLimit / luminance(c);
                radiance += c;
                break;
            }
            float3 v = -r.direction;
            Surface s;
            s.opacity = 1.0;
            s.specScale = 1.0;
            float coatChance = 0.0;      // the floor: how often the ray that goes on is its coat's mirror image
            if (h.floor) {
                s.p = r.origin + r.direction * h.t;
                s.p.z = p.floorColor.w;
                s.n = float3(0.0, 0.0, 1.0);
                s.ng = s.n;
                s.albedo = p.floorColor.rgb;
                s.kind = 0u;
                s.alpha = max(p.floorCoat.y * p.floorCoat.y, 0.002);
                s.f0 = p.floorCoat.x;
                if (event == 0u) {
                    guideN = float4(s.n, h.t);
                    guideA = float4(s.albedo, 1.0);
                    fade = p.matte != 0u ? 1.0 : smoothstep(p.fade.z, p.fade.w, length(s.p.xy - p.fade.xy));
                    if (fade > 0.999) break;
                }
                // The floor's coat mirrors what stands on it, and nothing else: the softbox and the room's windows mirrored in a
                // glossy floor are blown-out patches across the picture, which a studio keeps out of the shot (and the raster
                // floor does not show either). So a path here is one or the other: the coat's, a mirror that the lights do not
                // show in (see `mirrored`), or the floor's own matt colour under it. The lights' shadow rays see the matt floor
                // every time; only the ray that goes on picks one of the two (below).
                float nv = max(dot(s.n, v), 1e-4);
                coatChance = specularChance(s, nv);
                s.kind = 5u;
                s.albedo *= 1.0 - schlick(s.f0, nv);
            } else {
                device const TraceMaterial& m = materials[h.instance];
                float3 n, g;
                triangleAt(h, m, s.p, n, g);
                if (event == 0u) {
                    guideN = float4(dot(n, v) < 0.0 ? -n : n, h.t);
                    guideA = float4(m.color.rgb, 1.0);
                }
                if (m.kind == 2u) {
                    // Glass: bends or reflects (Fresnel, about a GGX normal when rough), and inside it the light takes on its tint.
                    bool leaving = dot(g, r.direction) > 0.0;
                    if (leaving) beta *= exp(-glassSigma(m) * h.t);
                    float3 nf = leaving ? -n : n, gf = leaving ? -g : g;
                    float eta = leaving ? 1.5 : 1.0 / 1.5;
                    float a = m.roughness * m.roughness;
                    float3 mn = nf;
                    if (a > 1e-3) {
                        float3 t, b;
                        frameOf(nf, t, b);
                        float3 vl = float3(dot(v, t), dot(v, b), dot(v, nf));
                        if (vl.z > 1e-4) {
                            float3 hl = sampleVNDF(vl, a, float2(rng.next(), rng.next()));
                            mn = normalize(t * hl.x + b * hl.y + nf * hl.z);
                        }
                    }
                    float c = dot(v, mn);
                    if (c <= 0.0) { mn = nf; c = max(dot(v, nf), 1e-4); }
                    float f = fresnelDielectric(c, eta);
                    float3 l;
                    bool reflected = rng.next() < f;
                    if (!reflected) {
                        l = refract(r.direction, mn, eta);
                        if (dot(l, l) < 1e-6) reflected = true;
                    }
                    if (reflected) l = reflect(r.direction, mn);
                    l = normalize(l);
                    // A rough interface's sample is weighted by the masking of the way out (VNDF sampling); a way out on the
                    // wrong side of the surface is lost.
                    if (a > 1e-3) beta *= smithG1(abs(dot(l, nf)), a * a);
                    if (reflected ? dot(l, gf) <= 0.0 : dot(l, gf) >= 0.0) break;
                    if (!reflected && opaqueSeen) caustic = true;
                    lastDelta = true;
                    r.origin = offsetRay(s.p, reflected ? gf : -gf);
                    r.direction = l;
                    r.min_distance = 0.0;
                    r.max_distance = INFINITY;
                    continue;
                }
                // A see-through body lets some light straight through.
                if (m.color.a < 0.999 && rng.next() > m.color.a) {
                    r.origin = offsetRay(s.p, dot(g, r.direction) > 0.0 ? g : -g);
                    continue;
                }
                if (dot(n, v) < 0.0) { n = -n; }
                if (dot(g, v) < 0.0) { g = -g; }
                if ((m.flags & 1u) != 0u) n = printNormal(n, s.p, p.print.x, p.print.y);
                // A shading normal tilted past the view is brought back to just this side of it.
                if (dot(n, v) < 1e-3) n = normalize(n + v * (1e-3 - dot(n, v)));
                s.n = n;
                s.ng = g;
                s.kind = m.kind == 3u ? 0u : m.kind;
                s.albedo = m.color.rgb;
                if (m.kind == 3u) s.albedo *= mix(0.6, 1.12, woodGrain(s.p));
                // The denoiser keeps the print look's lines and the wood's grain: they are in the normal and colour it is guided by.
                if (event == 0u) guideN.xyz = n;
                if (event == 0u) guideA.rgb = s.albedo;
                float rough = clamp(m.roughness, 0.0, 1.0);
                s.alpha = max(rough * rough, 0.002);
                s.f0 = 0.04;
                // The raster Studio look damps a rough plastic's broad reflection of the studio's white walls (a product shot
                // flags them black, see hdriShade); the tracer keeps that, so the two show the same colour.
                s.specScale = s.kind == 0u ? mix(0.45, 1.0, (1.0 - rough) * (1.0 - rough)) : 1.0;
            }
            if (event == 0u && !h.floor) fade = 0.0;
            bounces++;
            if (bounces > p.maxBounces) break;
            opaqueSeen = true;
            caustic = false;
            mirrored = false;
            // Rays leave from just off the side they go out on (a translucent bead sends some out its far side).
            float3 above = offsetRay(s.p, s.ng), below = offsetRay(s.p, -s.ng);
            // The room's light by a shadow ray toward a direction picked by its light, weighted against the surface's own choice.
            {
                float pdfL;
                float3 l = sampleRoom(float2(rng.next(), rng.next()), p, density, marginal, conditional, pdfL);
                float3 from = dot(l, s.ng) > 0.0 ? above : below;
                // The key light hides the part of the room behind it.
                if (pdfL > 0.0 && keyHit(from, l, p) == INFINITY) {
                    Lobe b = evalOpaque(s, v, l);
                    if (b.pdf > 0.0 || any(b.f > 0.0)) {
                        float3 t = transmittance(from, l, INFINITY, p, accel, materials);
                        if (any(t > 0.0)) {
                            float3 c = beta * b.f * roomLight(l, p, envMap) * t * (misWeight(pdfL, b.pdf) / pdfL);
                            if (bounces >= 2u && luminance(c) > p.clampLimit) c *= p.clampLimit / luminance(c);
                            radiance += c;
                        }
                    }
                }
            }
            // The key light by a shadow ray toward a point picked on it: where the point is hidden, the soft shadow.
            if (hasKey(p)) {
                float pdfK, dist;
                float3 l = sampleKey(s.p, float2(rng.next(), rng.next()), p, pdfK, dist);
                if (pdfK > 0.0) {
                    Lobe b = evalOpaque(s, v, l);
                    if (any(b.f > 0.0)) {
                        float3 from = dot(l, s.ng) > 0.0 ? above : below;
                        float3 t = transmittance(from, l, dist, p, accel, materials);
                        if (any(t > 0.0)) {
                            float3 c = beta * b.f * p.keyRadiance.rgb * t * (misWeight(pdfK, b.pdf) / pdfK);
                            if (bounces >= 2u && luminance(c) > p.clampLimit) c *= p.clampLimit / luminance(c);
                            radiance += c;
                        }
                    }
                }
            }
            // The floor goes on as its coat's mirror or as its matt colour, by the coat's share of what it reflects.
            if (coatChance > 0.0) {
                if (rng.next() < coatChance) {
                    s.kind = 1u;
                    s.albedo = float3(s.f0);
                    beta /= coatChance;
                    mirrored = true;
                } else {
                    beta /= 1.0 - coatChance;
                }
            }
            // The next direction, from the surface's own reflection.
            float3 l = sampleOpaque(s, v, float3(rng.next(), rng.next(), rng.next()));
            Lobe b = evalOpaque(s, v, l);
            if (b.pdf <= 0.0 || !any(b.f > 0.0)) break;
            beta *= b.f / b.pdf;
            lastDelta = false;
            lastPdf = b.pdf;
            if (bounces >= 3u) {
                float q = clamp(max(beta.r, max(beta.g, beta.b)), 0.05, 0.95);
                if (rng.next() > q) break;
                beta /= q;
            }
            r.origin = dot(l, s.ng) > 0.0 ? above : below;
            r.direction = l;
            r.min_distance = 0.0;
            r.max_distance = INFINITY;
        }
        return radiance;
    }

    kernel void traceSamples(uint2 gid [[thread_position_in_grid]],
                             constant TraceParams& p [[buffer(0)]],
                             primitive_acceleration_structure accel [[buffer(1)]],
                             device const TraceMaterial* materials [[buffer(2)]],
                             device const float* density [[buffer(3)]],
                             device const float* marginal [[buffer(4)]],
                             device const float* conditional [[buffer(5)]],
                             device float4* accumulation [[buffer(6)]],
                             device half4* guideNormals [[buffer(7)]],
                             device half4* guideAlbedos [[buffer(8)]],
                             device float* moments [[buffer(9)]],
                             texture2d<float> envMap [[texture(0)]]) {
        if (gid.x >= p.size.x || gid.y >= p.size.y) return;
        float4 sumN = float4(0.0), sumA = float4(0.0);
        float hits = 0.0, sumL2 = 0.0;
        uint pixel = gid.y * p.size.x + gid.x;
        uint pixelHash = pcgHash(pixel ^ pcgHash(p.seed + 0x68bc21ebu));
        float2 shiftA = float2(float(pcgHash(pixelHash) >> 8), float(pcgHash(pixelHash + 1u) >> 8)) * 5.9604645e-8;
        float2 shiftB = float2(float(pcgHash(pixelHash + 2u) >> 8), float(pcgHash(pixelHash + 3u) >> 8)) * 5.9604645e-8;
        float3 sum = float3(0.0);
        float faded = 0.0;
        for (uint k = 0; k < p.samples; k++) {
            uint index = p.sampleStart + k;
            Rng rng;
            rng.state = pcgHash(pixelHash ^ pcgHash(index * 0x9E3779B9u + 0x85ebca6bu));
            float2 jitter = r2(index, shiftA);
            float2 uv = (float2(gid) + jitter) / float2(p.size);
            float2 ndc = float2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
            float4 a = p.invViewProj * float4(ndc, 0.0, 1.0);
            float4 b = p.invViewProj * float4(ndc, 1.0, 1.0);
            float3 nearP = a.xyz / a.w, farP = b.xyz / b.w;
            ray r;
            r.origin = nearP;
            r.direction = normalize(farP - nearP);
            r.min_distance = 0.0;
            r.max_distance = INFINITY;
            if (p.right.w > 0.0 && p.forward.w > 0.0) {
                // A thin lens: rays through its disc meet again on the plane in focus. In an orthographic view each pixel has a
                // lens of its own round its ray, so what lies off that plane blurs alike everywhere in the picture.
                float along = dot(r.direction, p.forward.xyz);
                float3 focus = r.origin + r.direction * (p.forward.w / max(along, 1e-4));
                float2 lens = r2(index, shiftB);
                float radius = sqrt(lens.x) * p.right.w, angle = 2.0 * PI * lens.y;
                r.origin += p.right.xyz * (radius * cos(angle)) + p.up.xyz * (radius * sin(angle));
                r.direction = normalize(focus - r.origin);
            }
            float fade;
            float4 gn, ga;
            float3 c = tracePath(r, rng, p, accel, materials, density, marginal, conditional, envMap, fade, gn, ga);
            if (all(isfinite(c))) {
                sum += c * (1.0 - fade);
                faded += fade;
                float l = luminance(c * (1.0 - fade));
                sumL2 += l * l;
            }
            if (withGuides && ga.w > 0.5) { sumN += gn; sumA += ga; hits += 1.0; }
        }
        float4 before = p.sampleStart == 0u ? float4(0.0) : accumulation[pixel];
        accumulation[pixel] = before + float4(sum, faded);
        moments[pixel] = (p.sampleStart == 0u ? 0.0 : moments[pixel]) + sumL2;
        // The guides as a running mean over the passes (a pass's share is its samples over all so far). After the first samples
        // they hardly change, and are left as they are.
        if (!withGuides) return;
        float4 passN = hits > 0.0 ? sumN / hits : float4(0.0), passA = hits > 0.0 ? sumA / hits : float4(0.0);
        float share = float(p.samples) / float(p.sampleStart + p.samples);
        guideNormals[pixel] = half4(p.sampleStart == 0u ? passN : mix(float4(guideNormals[pixel]), passN, share));
        guideAlbedos[pixel] = half4(p.sampleStart == 0u ? passA : mix(float4(guideAlbedos[pixel]), passA, share));
    }

    // MARK: the denoiser

    // An early picture's grain, smoothed where it is grain and not detail: an edge-avoiding à-trous wavelet filter (Dammertz et
    // al. 2010) guided by what each pixel's camera rays met first and by how noisy the pixel still is (SVGF, Schied et al. 2017).
    // The light is divided by the surface's colour first, so the colour's own detail (the wood's grain) is not blurred, and
    // multiplied back after. As the samples add up a pixel's noise falls and the filter lets go of it by itself.

    struct DenoiseParams {
        uint width;
        uint height;
        uint count;            // samples per pixel
        uint step;             // the filter's spacing this pass: 1, 2, 4, 8, 16
    };

    static bool isBackdrop(half4 n) { return dot(float3(n.xyz), float3(n.xyz)) < 0.25; }

    // The mean light divided by the surface's colour, and the noise of that mean (its variance), smoothed over 3 × 3 pixels.
    kernel void denoisePrepare(uint2 gid [[thread_position_in_grid]],
                               constant DenoiseParams& d [[buffer(0)]],
                               device const float4* accumulation [[buffer(1)]],
                               device const half4* guideAlbedos [[buffer(2)]],
                               device const float* moments [[buffer(3)]],
                               device half4* colorOut [[buffer(4)]],
                               device float* varianceOut [[buffer(5)]]) {
        if (gid.x >= d.width || gid.y >= d.height) return;
        uint pixel = gid.y * d.width + gid.x;
        float n = float(max(d.count, 1u));
        float4 c = accumulation[pixel] / n;
        float3 albedo = max(float3(guideAlbedos[pixel].rgb), float3(0.02));
        bool backdrop = guideAlbedos[pixel].w < 0.5;
        colorOut[pixel] = half4(float4(min(backdrop ? c.rgb : c.rgb / albedo, float3(60000.0)), c.a));
        float var = 0.0, weight = 0.0;
        if (d.count >= 4u) {
            for (int dy = -1; dy <= 1; dy++) {
                for (int dx = -1; dx <= 1; dx++) {
                    int2 q = clamp(int2(gid) + int2(dx, dy), int2(0), int2(d.width - 1, d.height - 1));
                    uint qi = uint(q.y) * d.width + uint(q.x);
                    float mean = luminance(accumulation[qi].rgb) / n;
                    float w = (dx == 0 ? 2.0 : 1.0) * (dy == 0 ? 2.0 : 1.0);
                    var += w * max(moments[qi] / n - mean * mean, 0.0) / n;
                    weight += w;
                }
            }
            var /= weight;
        } else {
            // Too few samples to tell the noise from them: the spread of the light round about stands in.
            float s1 = 0.0, s2 = 0.0;
            for (int dy = -2; dy <= 2; dy++) {
                for (int dx = -2; dx <= 2; dx++) {
                    int2 q = clamp(int2(gid) + int2(dx, dy), int2(0), int2(d.width - 1, d.height - 1));
                    float l = luminance(accumulation[uint(q.y) * d.width + uint(q.x)].rgb) / n;
                    s1 += l;
                    s2 += l * l;
                }
            }
            s1 /= 25.0;
            var = max(s2 / 25.0 - s1 * s1, 0.0);
        }
        float al = max(luminance(albedo), 0.02);
        varianceOut[pixel] = backdrop ? var : var / (al * al);
    }

    // One pass of the filter: a 5 × 5 B3 spline at `step` pixels apart, each tap weighed by how alike the two pixels' surfaces
    // are (normal, distance, colour) and their light (against the noise there).
    kernel void denoiseStep(uint2 gid [[thread_position_in_grid]],
                            constant DenoiseParams& d [[buffer(0)]],
                            device const half4* colorIn [[buffer(1)]],
                            device const float* varianceIn [[buffer(2)]],
                            device const half4* guideNormals [[buffer(3)]],
                            device const half4* guideAlbedos [[buffer(4)]],
                            device half4* colorOut [[buffer(5)]],
                            device float* varianceOut [[buffer(6)]]) {
        if (gid.x >= d.width || gid.y >= d.height) return;
        uint pixel = gid.y * d.width + gid.x;
        const float kernelWeights[3] = { 3.0 / 8.0, 1.0 / 4.0, 1.0 / 16.0 };
        half4 np = guideNormals[pixel];
        bool backP = isBackdrop(np);
        float3 nP = float3(np.xyz);
        nP = backP ? nP : normalize(nP);
        float zP = float(np.w);
        float3 aP = float3(guideAlbedos[pixel].rgb);
        float4 cP = float4(colorIn[pixel]);
        float lP = luminance(cP.rgb);
        float varP = varianceIn[pixel];
        float sigmaL = 4.0 * sqrt(max(varP, 0.0)) + 1e-6;
        // How the distance changes from pixel to pixel here (on a floor seen at a slant, a lot from row to row): a neighbour is
        // compared with the distance the surface would have there, not with this pixel's. Each way the smaller of the two
        // one-sided differences, so an edge next door does not count as a slope.
        float2 slope = float2(0.0);
        if (!backP) {
            for (int axis = 0; axis < 2; axis++) {
                int2 o = axis == 0 ? int2(1, 0) : int2(0, 1);
                int2 a = clamp(int2(gid) + o, int2(0), int2(d.width - 1, d.height - 1)), b = clamp(int2(gid) - o, int2(0), int2(d.width - 1, d.height - 1));
                half4 na = guideNormals[uint(a.y) * d.width + uint(a.x)], nb = guideNormals[uint(b.y) * d.width + uint(b.x)];
                float da = isBackdrop(na) ? INFINITY : float(na.w) - zP, db = isBackdrop(nb) ? INFINITY : zP - float(nb.w);
                float g = abs(da) < abs(db) ? da : db;
                slope[axis] = isfinite(g) ? g : 0.0;
            }
        }
        float4 sum = float4(0.0);
        float sumW = 0.0, sumVar = 0.0;
        for (int dy = -2; dy <= 2; dy++) {
            for (int dx = -2; dx <= 2; dx++) {
                int2 q = int2(gid) + int2(dx, dy) * int(d.step);
                if (q.x < 0 || q.y < 0 || q.x >= int(d.width) || q.y >= int(d.height)) continue;
                uint qi = uint(q.y) * d.width + uint(q.x);
                half4 nq = guideNormals[qi];
                bool backQ = isBackdrop(nq);
                if (backP != backQ) continue;
                float4 cQ = float4(colorIn[qi]);
                float w = kernelWeights[abs(dx)] * kernelWeights[abs(dy)];
                if (!backP) {
                    float wn = pow(max(dot(nP, normalize(float3(nq.xyz))), 0.0), 64.0);
                    float expected = zP + dot(slope, float2(dx, dy) * float(d.step));
                    float wz = exp(-abs(float(nq.w) - expected) / (0.002 * float(d.step) * max(zP, 1.0) + 1e-3));
                    float wa = exp(-length(aP - float3(guideAlbedos[qi].rgb)) / 0.08);
                    w *= wn * wz * wa;
                }
                if (dx != 0 || dy != 0) w *= exp(-abs(lP - luminance(cQ.rgb)) / sigmaL);
                sum += cQ * w;
                sumW += w;
                sumVar += w * w * varianceIn[qi];
            }
        }
        colorOut[pixel] = half4(sumW > 0.0 ? sum / sumW : cP);
        varianceOut[pixel] = sumW > 0.0 ? sumVar / (sumW * sumW) : varP;
    }

    // The filtered light times the surface's colour again, as linear light (rgb) and backdrop (a), as `accumulation / count` is.
    static float4 denoisedLight(half4 c, half4 albedo) {
        float4 f = float4(c);
        if (albedo.w > 0.5) f.rgb *= max(float3(albedo.rgb), float3(0.02));
        return f;
    }

    kernel void denoiseLinear(uint2 gid [[thread_position_in_grid]],
                              constant DenoiseParams& d [[buffer(0)]],
                              device const half4* colorIn [[buffer(1)]],
                              device const half4* guideAlbedos [[buffer(2)]],
                              device float4* out [[buffer(3)]]) {
        if (gid.x >= d.width || gid.y >= d.height) return;
        uint pixel = gid.y * d.width + gid.x;
        out[pixel] = denoisedLight(colorIn[pixel], guideAlbedos[pixel]);
    }

    // As traceResolve, from the filtered light.
    kernel void denoiseResolve(uint2 gid [[thread_position_in_grid]],
                               constant ResolveParams& r [[buffer(0)]],
                               device const half4* colorIn [[buffer(1)]],
                               device const half4* guideAlbedos [[buffer(2)]],
                               texture2d<float, access::write> target [[texture(0)]]) {
        if (gid.x >= r.width || gid.y >= r.height) return;
        uint pixel = gid.y * r.width + gid.x;
        float4 c = denoisedLight(colorIn[pixel], guideAlbedos[pixel]);
        float a = clamp(c.a, 0.0, 1.0);
        float3 seen = a < 0.999 ? c.rgb / (1.0 - a) : float3(0.0);
        float3 shown = mix(display(seen, r.backdrop.w), r.backdrop.rgb, a);
        target.write(float4(shown, 1.0), gid);
    }

    // The accumulation as the picture: the bodies and the floor through the tone curve, laid over the backdrop by how much of
    // each pixel saw past the floor.
    kernel void traceResolve(uint2 gid [[thread_position_in_grid]],
                             constant ResolveParams& r [[buffer(0)]],
                             device const float4* accumulation [[buffer(1)]],
                             texture2d<float, access::write> target [[texture(0)]]) {
        if (gid.x >= r.width || gid.y >= r.height) return;
        float4 c = accumulation[gid.y * r.width + gid.x] / float(max(r.count, 1u));
        float a = clamp(c.a, 0.0, 1.0);
        float3 seen = a < 0.999 ? c.rgb / (1.0 - a) : float3(0.0);
        float3 shown = mix(display(seen, r.backdrop.w), r.backdrop.rgb, a);
        target.write(float4(shown, 1.0), gid);
    }
    """
}
