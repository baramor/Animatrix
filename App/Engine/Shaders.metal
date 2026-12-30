#include <metal_stdlib>
using namespace metal;

// Layouts here must match the structs in Renderer.swift.

struct StampIn { float4 place; float4 paint; };           // x, y, size, angle | flow
struct BrushUniforms {
    float2 canvas;
    float hardness, roundness, grain, grainScale, pixel, pad;
};
struct StampOut {
    float4 position [[position]];
    float2 local;                                          // pixels from the centre, unrotated
    float radius [[flat]];
    float flow [[flat]];
};

static float2 quadCorner(uint v) { return float2((v & 1) ? 1.0 : -1.0, (v & 2) ? 1.0 : -1.0); }
static float4 canvasToClip(float2 p, float2 canvas) {
    return float4(p.x / canvas.x * 2 - 1, 1 - p.y / canvas.y * 2, 0, 1);
}

vertex StampOut stampVertex(uint v [[vertex_id]], uint i [[instance_id]],
                            const device StampIn *stamps [[buffer(0)]],
                            constant BrushUniforms &u [[buffer(1)]]) {
    StampIn s = stamps[i];
    float radius = s.place.z * 0.5;
    float2 local = quadCorner(v) * (radius + (u.pixel > 0.5 ? 0.0 : 1.0));
    float c = cos(s.place.w), n = sin(s.place.w);
    float2 p = s.place.xy + float2(local.x * c - local.y * n, local.x * n + local.y * c);
    StampOut o;
    o.position = canvasToClip(p, u.canvas);
    o.local = local;
    o.radius = radius;
    o.flow = s.paint.x;
    return o;
}

static float hash21(float2 p) {
    float3 q = fract(float3(p.xyx) * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}
static float valueNoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3 - 2 * f);
    return mix(mix(hash21(i), hash21(i + float2(1, 0)), f.x),
               mix(hash21(i + float2(0, 1)), hash21(i + float2(1, 1)), f.x), f.y);
}

/// Coverage of a round tip. At least one pixel of falloff keeps hard brushes smooth.
static float roundCover(float2 local, float radius, float hardness, float roundness) {
    float d = length(float2(local.x, local.y / max(roundness, 0.05)));
    float r = max(radius, 0.3), inner = min(r * hardness, r - 0.5);
    return 1 - smoothstep(inner, max(r + 0.5, inner + 0.5), d);
}
/// Coverage of a tip made from a picture.
static float tipCover(texture2d<float, access::sample> tip, float2 local, float radius, float roundness) {
    constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_zero);
    float2 uv = float2(local.x, local.y / max(roundness, 0.05)) / (2 * max(radius, 0.3)) + 0.5;
    if (any(uv < 0) || any(uv > 1)) { return 0; }
    return tip.sample(smooth, uv, level(max(0.0, log2(float(tip.get_width()) / max(2 * radius, 1.0))))).r;
}

fragment float4 stampFragment(StampOut in [[stage_in]], constant BrushUniforms &u [[buffer(1)]], texture2d<float, access::sample> tip [[texture(0)]]) {
    if (u.pixel > 0.5) { return float4(1.0); }
    float a = u.pad > 0.5 ? tipCover(tip, in.local, in.radius, u.roundness) : roundCover(in.local, in.radius, u.hardness, u.roundness);
    if (u.grain > 0) {
        // Paper tooth is fixed to the canvas, so it stays put as the brush moves.
        float2 p = in.position.xy / max(u.grainScale, 0.25);
        float n = valueNoise(p) * 0.6 + valueNoise(p * 2.17 + 19.7) * 0.4;
        a *= mix(1.0, smoothstep(0.32, 0.68, n), u.grain);
    }
    return float4(a * in.flow);
}

// MARK: Applying a finished or in-progress stroke

struct FullOut { float4 position [[position]]; };
vertex FullOut fullVertex(uint v [[vertex_id]]) {
    FullOut o;
    o.position = float4(quadCorner(v), 0, 1);
    return o;
}

struct PaintUniforms { float4 color; float opacity, wetEdge, pad0, pad1; };
fragment float4 paintFragment(FullOut in [[stage_in]], constant PaintUniforms &u [[buffer(0)]],
                              texture2d<float> mask [[texture(0)]]) {
    float a = saturate(mask.read(uint2(in.position.xy)).r);
    // Thin the middle of the wash and leave the rim dark.
    a *= 1 - u.wetEdge * 0.6 * smoothstep(0.35, 0.95, a);
    a *= u.opacity;
    return float4(u.color.rgb * a, a);
}

// MARK: Layer compositing

// Matrices run from the page to the layer's own pixels. origin.z is 1 when the
// layer has moved; origin.w is how many layer pixels one page pixel covers.
struct LayerUniforms {
    float4 tint;
    float4 axes, origin;
    float4 clipAxes, clipOrigin;
    float opacity; int blend; int clipped; int pad;
};

static float4 sampleLayer(texture2d<float, access::sample> t, uint2 at, float4 axes, float4 origin) {
    if (origin.z < 0.5) { return t.read(at); }
    constexpr sampler smooth(filter::linear, address::clamp_to_zero);
    float2 size = float2(t.get_width(), t.get_height());
    float2 p = float2(at) + 0.5;
    float2 q = axes.xy * p.x + axes.zw * p.y + origin.xy;
    if (origin.w < 1.3) { return t.sample(smooth, q / size, level(0)); }
    // Shrunk artwork: average a small grid so thin lines don't flicker.
    float4 sum = float4(0);
    for (int j = 0; j < 3; j++) {
        for (int i = 0; i < 3; i++) {
            float2 o = (float2(i, j) - 1) / 3;
            sum += t.sample(smooth, (q + axes.xy * o.x + axes.zw * o.y) / size, level(0));
        }
    }
    return sum / 9;
}

static float3 softLight(float3 b, float3 s) {
    float3 d = select(sqrt(b), ((16 * b - 12) * b + 4) * b, b <= 0.25);
    return select(b + (2 * s - 1) * (d - b), b - (1 - 2 * s) * b * (1 - b), s <= 0.5);
}
static float3 hardLight(float3 b, float3 s) {
    return select(1 - 2 * (1 - b) * (1 - s), 2 * b * s, s <= 0.5);
}
// Order matches BlendMode in Document.swift.
static float3 blendPixel(int mode, float3 b, float3 s) {
    switch (mode) {
        case 1: return b * s;
        case 2: return b + s - b * s;
        case 3: return hardLight(s, b);
        case 4: return min(b + s, float3(1));
        case 5: return min(b, s);
        case 6: return max(b, s);
        case 7: return softLight(b, s);
        case 8: return hardLight(b, s);
        case 9: return select(min(b / max(1 - s, float3(1e-4)), float3(1)), float3(0), b <= 0);
        case 10: return select(1 - min((1 - b) / max(s, float3(1e-4)), float3(1)), float3(1), b >= 1);
        case 11: return abs(b - s);
        default: return s;
    }
}

kernel void compositeLayer(texture2d<float, access::read> below [[texture(0)]],
                           texture2d<float, access::sample> layer [[texture(1)]],
                           texture2d<float, access::sample> clip [[texture(2)]],
                           texture2d<float, access::write> out [[texture(3)]],
                           constant LayerUniforms &u [[buffer(0)]],
                           uint2 at [[thread_position_in_grid]]) {
    if (at.x >= out.get_width() || at.y >= out.get_height()) { return; }
    float4 b = below.read(at);
    float4 s = sampleLayer(layer, at, u.axes, u.origin);
    s.rgb = mix(s.rgb, u.tint.rgb * s.a, u.tint.a);        // onion skins
    s *= u.opacity;
    if (u.clipped != 0) { s *= sampleLayer(clip, at, u.clipAxes, u.clipOrigin).a; }
    float3 result;
    if (u.blend == 0) {
        result = s.rgb + b.rgb * (1 - s.a);
    } else {
        float3 cb = b.a > 0 ? b.rgb / b.a : float3(0);
        float3 cs = s.a > 0 ? s.rgb / s.a : float3(0);
        result = s.rgb * (1 - b.a) + b.rgb * (1 - s.a) + s.a * b.a * blendPixel(u.blend, saturate(cb), saturate(cs));
    }
    out.write(float4(result, s.a + b.a * (1 - s.a)), at);
}

// MARK: Selection

kernel void liftSelection(texture2d<float, access::read> drawing [[texture(0)]],
                          texture2d<float, access::read> mask [[texture(1)]],
                          texture2d<float, access::write> lifted [[texture(2)]],
                          texture2d<float, access::write> rest [[texture(3)]],
                          uint2 at [[thread_position_in_grid]]) {
    if (at.x >= rest.get_width() || at.y >= rest.get_height()) { return; }
    float4 c = drawing.read(at);
    float m = mask.read(at).r;
    lifted.write(c * m, at);
    rest.write(c * (1 - m), at);
}

struct PlaceUniforms { float4 xAxis; float4 yAxis; float4 origin; float4 canvas; };
struct PlaceOut { float4 position [[position]]; float2 uv; };
vertex PlaceOut placeVertex(uint v [[vertex_id]], constant PlaceUniforms &u [[buffer(0)]]) {
    float2 uv = quadCorner(v) * 0.5 + 0.5;
    float2 p = uv * u.canvas.xy;
    PlaceOut o;
    o.position = canvasToClip(u.xAxis.xy * p.x + u.yAxis.xy * p.y + u.origin.xy, u.canvas.xy);
    o.uv = uv;
    return o;
}
fragment float4 placeFragment(PlaceOut in [[stage_in]], texture2d<float> t [[texture(0)]],
                              constant PlaceUniforms &u [[buffer(0)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_zero);
    constexpr sampler crisp(filter::nearest, address::clamp_to_zero);
    return u.canvas.z > 0.5 ? t.sample(crisp, in.uv) : t.sample(smooth, in.uv);
}

// MARK: Bending artwork with bones

vertex PlaceOut meshVertex(uint v [[vertex_id]], const device float4 *points [[buffer(0)]], constant float4 &canvas [[buffer(1)]]) {
    PlaceOut o;                                            // points hold: moved x, y, original x, y
    o.position = canvasToClip(points[v].xy, canvas.xy);
    o.uv = points[v].zw / canvas.xy;
    return o;
}
fragment float4 meshFragment(PlaceOut in [[stage_in]], texture2d<float> t [[texture(0)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_zero);
    return t.sample(smooth, in.uv);
}

// MARK: Camera

struct CameraUniforms { float4 axes; float4 origin; };     // picture pixels to page pixels
fragment float4 cameraFragment(FullOut in [[stage_in]], texture2d<float> page [[texture(0)]],
                               constant CameraUniforms &u [[buffer(0)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_zero);
    float2 size = float2(page.get_width(), page.get_height());
    float2 q = u.axes.xy * in.position.x + u.axes.zw * in.position.y + u.origin.xy;
    int n = clamp(int(ceil(u.origin.w)), 1, 4);
    float4 sum = float4(0);
    for (int j = 0; j < n; j++) {
        for (int i = 0; i < n; i++) {
            float2 o = (float2(i, j) + 0.5) / float(n) - 0.5;
            sum += page.sample(smooth, (q + u.axes.xy * o.x + u.axes.zw * o.y) / size);
        }
    }
    return sum / float(n * n);
}

// MARK: Putting the canvas on screen

struct DisplayUniforms {
    float4 xAxis, yAxis, origin;                           // screen pixels to canvas pixels
    float4 canvas;                                         // width, height, screen scale, grid spacing
    float4 flags;                                          // transparent, symmetry, unused, unused
    float4 surround;
};

fragment float4 displayFragment(FullOut in [[stage_in]], texture2d<float> t [[texture(0)]],
                                constant DisplayUniforms &u [[buffer(0)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    constexpr sampler crisp(filter::nearest, address::clamp_to_edge);
    float2 s = in.position.xy;
    float2 p = u.xAxis.xy * s.x + u.yAxis.xy * s.y + u.origin.xy;
    float2 size = u.canvas.xy;
    float scale = u.canvas.z;
    float2 outside = max(max(-p, p - size), float2(0));
    if (any(outside > 0)) {
        float shade = exp(-length(outside) * scale / 14.0) * 0.35;
        return float4(u.surround.rgb * (1 - shade), 1);
    }
    float4 c;
    if (scale >= 3) {
        c = t.sample(crisp, p / size);
    } else if (scale < 0.75) {
        float2 dx = u.xAxis.xy * 0.25, dy = u.yAxis.xy * 0.25;
        c = (t.sample(smooth, (p + dx + dy) / size) + t.sample(smooth, (p + dx - dy) / size)
           + t.sample(smooth, (p - dx + dy) / size) + t.sample(smooth, (p - dx - dy) / size)) * 0.25;
    } else {
        c = t.sample(smooth, p / size);
    }
    if (u.flags.x > 0.5) {
        float2 cell = floor(s / 16.0);
        float check = fmod(cell.x + cell.y, 2.0) < 0.5 ? 0.80 : 0.70;
        c.rgb += check * (1 - c.a);
    }
    float line = 0.75 / scale;                             // about 1.5 screen pixels wide
    if (u.canvas.w > 0) {
        float2 g = abs(fract(p / u.canvas.w + 0.5) - 0.5) * u.canvas.w;
        if (min(g.x, g.y) < line) { c.rgb = mix(c.rgb, float3(0.29, 0.56, 0.78), 0.4); }
    }
    int symmetry = int(u.flags.y);
    if (symmetry > 0) {
        float2 q = p - size * 0.5;
        float d = 1e6;
        if (symmetry != 2) { d = min(d, abs(q.x)); }
        if (symmetry != 1) { d = min(d, abs(q.y)); }
        if (symmetry == 4) { d = min(d, min(abs(q.x - q.y), abs(q.x + q.y)) * 0.7071); }
        if (d < line * 1.4) { c.rgb = mix(c.rgb, float3(0.86, 0.30, 0.26), 0.7); }
    }
    return float4(c.rgb, 1);
}

// MARK: Effects

constexpr sampler emptyEdge(filter::linear, address::clamp_to_zero);
constexpr sampler heldEdge(filter::linear, address::clamp_to_edge);

/// `heldEdges` is for finished pictures, whose borders should blur into themselves and not into nothing.
static float4 look(texture2d<float, access::sample> t, float2 uv, bool heldEdges) {
    return heldEdges ? t.sample(heldEdge, uv, level(0)) : t.sample(emptyEdge, uv, level(0));
}

kernel void placeLayer(texture2d<float, access::sample> layer [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                       constant LayerUniforms &u [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {
    if (at.x >= out.get_width() || at.y >= out.get_height()) { return; }
    out.write(sampleLayer(layer, at, u.axes, u.origin), at);
}

// x: how many times smaller, y: held edges, z: brightness to keep, w: whether to use z
kernel void shrinkPicture(texture2d<float, access::sample> t [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                          constant float4 &u [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {
    if (at.x >= out.get_width() || at.y >= out.get_height()) { return; }
    float2 size = float2(t.get_width(), t.get_height());
    int n = max(1, int(u.x) / 2);
    float4 sum = float4(0);
    for (int j = 0; j < n; j++) {
        for (int i = 0; i < n; i++) {
            float2 p = (float2(at) + (float2(i, j) + 0.5) / float(n)) * u.x;
            sum += look(t, p / size, u.y > 0.5);
        }
    }
    sum /= float(n * n);
    if (u.w > 0.5) {
        float bright = max(sum.r, max(sum.g, sum.b));
        sum *= smoothstep(u.z - 0.05, u.z + 0.2, bright);
    }
    out.write(sum, at);
}

// xy: direction, z: spread, w: held edges
kernel void blurLine(texture2d<float, access::sample> t [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                     constant float4 &u [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {
    if (at.x >= out.get_width() || at.y >= out.get_height()) { return; }
    float2 size = float2(t.get_width(), t.get_height()), p = float2(at) + 0.5;
    int reach = clamp(int(ceil(u.z * 3)), 1, 30);
    float4 sum = float4(0);
    float total = 0;
    for (int i = -reach; i <= reach; i++) {
        float w = exp(-float(i * i) / (2 * u.z * u.z));
        sum += look(t, (p + u.xy * float(i)) / size, u.w > 0.5) * w;
        total += w;
    }
    out.write(sum / total, at);
}

/// For outlines: how far each pixel is from paint along its own row.
kernel void rowDistance(texture2d<float, access::read> t [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                        constant float4 &u [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {
    if (at.x >= out.get_width() || at.y >= out.get_height()) { return; }
    int reach = int(ceil(u.x)) + 1, w = int(t.get_width());
    float best = 1000;
    for (int i = -reach; i <= reach; i++) {
        int x = int(at.x) + i;
        if (x < 0 || x >= w) { continue; }
        float a = t.read(uint2(uint(x), at.y)).a;
        // Half-covered edge pixels count as slightly further away, which keeps the outline smooth.
        if (a > 0.02) { best = min(best, abs(float(i)) + (1 - a)); }
    }
    out.write(float4(best), at);
}

struct EffectUniforms { float4 a, b, c0, c1, c2; int kind; float time; uint seed; float auxScale; };

static float3 straight(float4 c) { return c.a > 0 ? saturate(c.rgb / c.a) : float3(0); }
static float brightness(float3 c) { return dot(c, float3(0.299, 0.587, 0.114)); }
static float2 seedShift(uint seed) { return float2(float(seed % 97u) * 17.31, float(seed % 89u) * 23.77); }
static float4 behind(float4 front, float4 back) { return front + back * (1 - front.a); }

kernel void applyEffect(texture2d<float, access::sample> t [[texture(0)]], texture2d<float, access::sample> aux [[texture(1)]],
                        texture2d<float, access::write> out [[texture(2)]], constant EffectUniforms &u [[buffer(0)]],
                        constant float4 *table [[buffer(1)]], uint2 at [[thread_position_in_grid]]) {
    if (at.x >= out.get_width() || at.y >= out.get_height()) { return; }
    float2 size = float2(t.get_width(), t.get_height()), p = float2(at) + 0.5;
    float2 auxSize = float2(aux.get_width(), aux.get_height());
    bool held = u.b.w > 0.5;
    float4 s = t.read(at), r = s;
    float3 c = straight(s);
    switch (u.kind) {
        case 0: r = look(aux, p * u.auxScale / auxSize, held); break;
        case 1: {                                          // motion blur along a.xy
            int n = clamp(int(length(u.a.xy)) + 1, 2, 72);
            r = float4(0);
            for (int i = 0; i < n; i++) { r += look(t, (p + u.a.xy * (float(i) / float(n - 1) - 0.5)) / size, held); }
            r /= float(n);
            break;
        }
        case 2: {                                          // glow
            float g = saturate(look(aux, p * u.auxScale / auxSize, false).a * u.a.x);
            r = behind(s, float4(u.c0.rgb * g, g));
            r.rgb = min(r.rgb + u.c0.rgb * g * 0.3 * s.a, float3(r.a));
            break;
        }
        case 3: {                                          // bloom
            float3 g = saturate(look(aux, p * u.auxScale / auxSize, held).rgb * u.a.x);
            float a = max(s.a, max(g.r, max(g.g, g.b)));
            r = float4(min(s.rgb + g - s.rgb * g, float3(a)), a);
            break;
        }
        case 4: {                                          // drop shadow
            float a = look(aux, (p - u.a.xy) * u.auxScale / auxSize, false).a * u.a.z;
            r = behind(s, float4(u.c0.rgb * a, a));
            break;
        }
        case 5: {                                          // outline
            int reach = int(ceil(u.a.x)) + 1, h = int(t.get_height());
            float best = 1000;
            for (int i = -reach; i <= reach; i++) {
                int y = int(at.y) + i;
                if (y < 0 || y >= h) { continue; }
                best = min(best, length(float2(aux.read(uint2(at.x, uint(y))).r, float(i))));
            }
            float a = saturate(u.a.x - best + 0.5);
            r = behind(s, float4(u.c0.rgb * a, a));
            break;
        }
        case 6: {                                          // exposure, contrast, warmth, tint
            c = pow(pow(c, float3(2.2)) * exp2(u.a.x), float3(1 / 2.2));
            c = (c - 0.5) * (u.a.y >= 0 ? 1 + u.a.y * 2 : 1 + u.a.y) + 0.5;
            c *= float3(1 + 0.28 * u.a.z + 0.10 * u.a.w, 1 - 0.20 * u.a.w + 0.03 * u.a.z, 1 - 0.32 * u.a.z + 0.10 * u.a.w);
            r = float4(saturate(c) * s.a, s.a);
            break;
        }
        case 7: {                                          // hue, saturation, lightness
            float h = u.a.x * M_PI_F / 180, co = cos(h), si = sin(h);
            float3 k = float3(0.57735);
            c = c * co + cross(k, c) * si + k * dot(k, c) * (1 - co);
            c = mix(float3(brightness(c)), c, u.a.y);
            c = u.a.z >= 0 ? mix(c, float3(1), u.a.z) : c * (1 + u.a.z);
            r = float4(saturate(c) * s.a, s.a);
            break;
        }
        case 8: {                                          // levels and curves
            float3 q = saturate(c) * 255;
            int3 lo = int3(floor(q)), hi = min(lo + 1, int3(255));
            float3 f = q - float3(lo);
            c = float3(mix(table[lo.r].r, table[hi.r].r, f.r), mix(table[lo.g].g, table[hi.g].g, f.g), mix(table[lo.b].b, table[hi.b].b, f.b));
            r = float4(saturate(c) * s.a, s.a);
            break;
        }
        case 9: {                                          // gradient map
            float l = brightness(c);
            float3 g = l < 0.5 ? mix(u.c0.rgb, u.c1.rgb, l * 2) : mix(u.c1.rgb, u.c2.rgb, l * 2 - 1);
            r = float4(mix(c, g, u.a.x) * s.a, s.a);
            break;
        }
        case 10: {                                         // film grain: strongest in the midtones
            float2 q = p / u.a.y + seedShift(u.seed);
            float g = valueNoise(q) + valueNoise(q * 1.9 + 31.7) - 1;
            float l = brightness(c);
            c += g * u.a.x * (0.25 + 1.1 * l * (1 - l) * 2);
            r = float4(saturate(c) * s.a, s.a);
            break;
        }
        case 11: {                                         // noise
            float2 q = floor(p / u.a.y) + seedShift(u.seed);
            float3 g = float3(hash21(q), hash21(q + 71.3), hash21(q + 139.1)) - 0.5;
            c += mix(float3(g.r), g, u.a.z) * u.a.x * 1.4;
            r = float4(saturate(c) * s.a, s.a);
            break;
        }
        case 12: {                                         // vignette
            float2 q = (p / size - 0.5) * 2;
            float d = length(q) / 1.4142;
            r.rgb *= 1 - u.a.x * smoothstep(u.a.y * 0.8, u.a.y * 0.8 + 0.65, d);
            break;
        }
        case 13: {                                         // color fringing, growing toward the corners
            float2 q = (p / size - 0.5) * 2 * u.a.x;
            float4 x = look(t, (p + q) / size, held), y = look(t, (p - q) / size, held);
            if (held) { r = float4(x.r, s.g, y.b, 1); break; }
            // Where only some colors land on paint, the others show an imagined page behind it: light for dark art, dark for light art.
            float a = max(s.a, max(x.a, y.a));
            if (a <= 0) { r = float4(0); break; }
            float page = brightness((x.rgb + s.rgb + y.rgb) / max(x.a + s.a + y.a, 0.001)) < 0.5 ? 1 : 0;
            r = float4(min(float3(x.r + page * (a - x.a), s.g + page * (a - s.a), y.b + page * (a - y.a)), float3(a)), a);
            break;
        }
        case 14: {                                         // wave
            float2 along = float2(cos(u.a.z), sin(u.a.z)), across = float2(-along.y, along.x);
            float k = dot(p, along) / u.a.y - u.time * u.a.w;
            r = look(t, (p + across * sin(k * 2 * M_PI_F) * u.a.x) / size, held);
            break;
        }
        case 15: {                                         // wobble, for lines that boil
            float2 q = p / u.a.y + seedShift(u.seed);
            float2 d = float2(valueNoise(q) + 0.5 * valueNoise(q * 2.3 + 11.1), valueNoise(q + 57.3) + 0.5 * valueNoise(q * 2.3 + 83.9)) / 0.75 - 1;
            r = look(t, (p + d * u.a.x) / size, held);
            break;
        }
        case 16: {                                         // remove a color
            float away = distance(c, u.c0.rgb) / 1.7321;
            r = s * smoothstep(u.a.x, u.a.x + max(u.a.y, 0.002), away);
            break;
        }
        default: break;
    }
    out.write(r, at);
}

// MARK: Smudge and blur

struct SmearUniforms {
    float4 place;                                          // x, y, size, angle
    float4 move;                                           // dx, dy since the last stamp, strength, 1 to blur
    float4 shape;                                          // hardness, roundness, keep alpha, has a tip
    float4 region;                                         // top-left corner of the area worked on
};

kernel void smearStamp(texture2d<float, access::sample> before [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                       texture2d<float, access::sample> tip [[texture(2)]], constant SmearUniforms &u [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {
    if (at.x >= uint(u.region.z) || at.y >= uint(u.region.w)) { return; }
    constexpr sampler edge(filter::linear, address::clamp_to_edge);
    uint2 q = at + uint2(u.region.xy);
    float2 size = float2(before.get_width(), before.get_height()), p = float2(q) + 0.5, d = p - u.place.xy;
    float c = cos(u.place.w), s = sin(u.place.w), r = max(u.place.z * 0.5, 0.5);
    float2 local = float2(d.x * c + d.y * s, -d.x * s + d.y * c);
    float a = u.shape.w > 0.5 ? tipCover(tip, local, r, u.shape.y) : roundCover(local, r, u.shape.x, u.shape.y);
    float4 old = before.read(q);
    if (a <= 0) { return; }
    float4 new_ = float4(0);
    if (u.move.w < 0.5) {
        new_ = before.sample(edge, (p - u.move.xy) / size, level(0));
    } else {
        float step = clamp(u.place.z * 0.05, 1.0, 8.0), total = 0;
        for (int j = -2; j <= 2; j++) {
            for (int i = -2; i <= 2; i++) {
                float w = exp(-float(i * i + j * j) / 3.0);
                new_ += before.sample(edge, (p + float2(i, j) * step) / size, level(0)) * w;
                total += w;
            }
        }
        new_ /= total;
    }
    float4 made = mix(old, new_, a * u.move.z);
    if (u.shape.z > 0.5) { made = made.a > 0 ? float4(saturate(made.rgb / made.a) * old.a, old.a) : old; }
    out.write(made, q);
}

// MARK: Masks

/// Puts a layer in place on the page with the masked part taken out.
kernel void maskLayer(texture2d<float, access::sample> layer [[texture(0)]], texture2d<float, access::sample> mask [[texture(1)]],
                      texture2d<float, access::write> out [[texture(2)]], constant LayerUniforms &u [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {
    if (at.x >= out.get_width() || at.y >= out.get_height()) { return; }
    out.write(sampleLayer(layer, at, u.axes, u.origin) * (1 - sampleLayer(mask, at, u.clipAxes, u.clipOrigin).a), at);
}

kernel void swapMask(texture2d<float, access::read> mask [[texture(0)]], texture2d<float, access::write> out [[texture(1)]], uint2 at [[thread_position_in_grid]]) {
    if (at.x >= out.get_width() || at.y >= out.get_height()) { return; }
    out.write(float4(1 - mask.read(at).a), at);
}
