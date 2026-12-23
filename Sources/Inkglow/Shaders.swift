/// Compiled at runtime so the app builds with only the Command Line Tools.
///
/// Pass 1 (`analyzeTiles`) finds the dominant background colour around every
/// 16px tile. Pass 2 (`shadeFragment`) marks pixels that contrast with that
/// background *and* have background on two opposite sides, i.e. thin strokes.
/// Photo interiors fail the first test, and panel or photo edges the second.
let shaderSource = """
#include <metal_stdlib>
using namespace metal;

constant int TILE = 16;
constant int HALF_WINDOW = 32;
constant int BINS = 64;

struct Params {
    float shade;      // 0 = clear, 1 = black
    float textLevel;  // brightness of boosted text, 0...1
    float contrast;   // extra lift for dim text, 0...1
    float pad;
};

static float luma(float3 c) { return dot(c, float3(0.299, 0.587, 0.114)); }
static float max3(float3 c) { return max(c.r, max(c.g, c.b)); }

// rgb = dominant colour near the tile, a = fraction of pixels sharing it.
kernel void analyzeTiles(texture2d<float, access::read> src [[texture(0)]],
                         texture2d<float, access::write> dst [[texture(1)]],
                         uint2 tile [[thread_position_in_grid]]) {
    // Count first, then average colours for the winning bins only: a small
    // histogram stays in fast memory, a histogram of colours does not.
    ushort bins[BINS];
    for (int i = 0; i < BINS; i++) bins[i] = 0;
    int2 size = int2(src.get_width(), src.get_height());
    int2 center = int2(tile) * TILE + TILE / 2;
    half3 samples[256];
    int total = 0;
    // Odd rows are offset so vertical strokes can't line up with the grid.
    for (int y = -HALF_WINDOW; y < HALF_WINDOW; y += 4) {
        for (int x = -HALF_WINDOW; x < HALF_WINDOW; x += 4) {
            int2 q = center + int2(x + ((y / 4) & 1) * 2, y + ((x / 4) & 1));
            if (any(q < 0) || any(q >= size)) continue;
            half3 c = half3(src.read(uint2(q)).rgb);
            samples[total++] = c;
            bins[clamp(int(luma(float3(c)) * BINS), 0, BINS - 1)] += 1;
        }
    }
    // Adjacent bins are paired so a colour on a bin edge isn't split in two.
    int best = 0, bestCount = 0;
    for (int i = 0; i < BINS - 1; i++) {
        int n = bins[i] + bins[i + 1];
        if (n > bestCount) { bestCount = n; best = i; }
    }
    float3 sum = float3(0);
    for (int i = 0; i < total; i++) {
        int b = clamp(int(luma(float3(samples[i])) * BINS), 0, BINS - 1);
        if (b == best || b == best + 1) sum += float3(samples[i]);
    }
    dst.write(float4(sum / max(bestCount, 1), float(bestCount) / max(total, 1)), tile);
}

struct VOut { float4 position [[position]]; };

vertex VOut shadeVertex(uint id [[vertex_id]]) {
    VOut o;
    o.position = float4(id == 1 ? 3.0 : -1.0, id == 2 ? 3.0 : -1.0, 0, 1);
    return o;
}

static bool reachesBackground(texture2d<float, access::read> src, int2 p, int2 dir,
                              float3 bg, float tolerance) {
    const int steps[7] = {1, 2, 4, 7, 11, 17, 24};
    int2 size = int2(src.get_width(), src.get_height());
    for (int i = 0; i < 7; i++) {
        int2 q = p + dir * steps[i];
        if (any(q < 0) || any(q >= size)) return false;
        if (max3(abs(src.read(uint2(q)).rgb - bg)) < tolerance) return true;
    }
    return false;
}

// Output is premultiplied: result = out.rgb + screen * (1 - out.a)
fragment float4 shadeFragment(VOut in [[stage_in]],
                              texture2d<float, access::read> src [[texture(0)]],
                              texture2d<float, access::read> tiles [[texture(1)]],
                              constant Params &u [[buffer(0)]]) {
    float4 plain = float4(0, 0, 0, u.shade);
    int2 p = int2(in.position.xy);
    if (p.x >= int(src.get_width()) || p.y >= int(src.get_height())) return plain;
    float3 c = src.read(uint2(p)).rgb;

    // The closest of the four surrounding backgrounds wins, so a boundary
    // between two panels doesn't read as contrast.
    float2 f = in.position.xy / float(TILE) - 0.5;
    int2 base = int2(floor(f));
    float2 w = f - float2(base);
    int2 maxTile = int2(tiles.get_width(), tiles.get_height()) - 1;
    float3 bg = float3(0);
    float d = 10, flatness = 0;
    for (int j = 0; j < 2; j++) for (int i = 0; i < 2; i++) {
        float4 t = tiles.read(uint2(clamp(base + int2(i, j), int2(0), maxTile)));
        float dist = max3(abs(c - t.rgb));
        if (dist < d) { d = dist; bg = t.rgb; }
        flatness += t.a * (i ? w.x : 1 - w.x) * (j ? w.y : 1 - w.y);
    }
    float mask = smoothstep(0.06, 0.24, d) * smoothstep(0.40, 0.54, flatness);
    if (mask <= 0.001) return plain;

    float tol = max(0.04, d * 0.35);
    const int2 axes[4] = {int2(1, 0), int2(0, 1), int2(1, 1), int2(1, -1)};
    bool thin = false;
    for (int i = 0; i < 4 && !thin; i++)
        thin = reachesBackground(src, p, axes[i], bg, tol)
            && reachesBackground(src, p, -axes[i], bg, tol);
    if (!thin) return plain;

    float through = 1 - u.shade;
    if (luma(c) >= luma(bg)) {
        // Light text: open a hole in the shade, then lift dim text further.
        float open = mix(through, max(through, u.textLevel), mask);
        float gain = min(1 + u.contrast * 1.5 * d, 1 / max(max3(c), 0.01));
        return float4(c * open * (gain - 1) * mask, 1 - open);
    }
    // Dark text on a light page. Once the page is dark enough, redraw the text
    // as light. Before that, flipping would erase contrast, so deepen it.
    if (max3(bg) * through < u.textLevel * 0.35) {
        float m = max3(c);
        float3 hue = m > 0.15 ? mix(c / m, float3(1), 0.5) : float3(1);
        float ink = smoothstep(0.06, mix(0.75, 0.40, u.contrast), d) * mask;
        return float4(mix(c * through, hue * u.textLevel, ink), 1);
    }
    return float4(0, 0, 0, mix(u.shade, 1.0, mask));
}
"""
