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

fragment float4 stampFragment(StampOut in [[stage_in]], constant BrushUniforms &u [[buffer(1)]]) {
    if (u.pixel > 0.5) { return float4(1.0); }
    float d = length(float2(in.local.x, in.local.y / max(u.roundness, 0.05)));
    float r = max(in.radius, 0.3);
    // At least one pixel of falloff keeps hard brushes smooth.
    float inner = min(r * u.hardness, r - 0.5);
    float a = 1 - smoothstep(inner, max(r + 0.5, inner + 0.5), d);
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
