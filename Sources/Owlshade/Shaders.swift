/// Compiled at runtime so the app builds with only the Command Line Tools.
///
/// Every pixel is one of three things, each with its own brightness:
///   background  one flat colour covering a large connected area: dimmed most
///   picture     anything else (photos, icons, wallpaper, buttons): dimmed evenly
///   text        thin strokes on a flat colour: kept bright
///   border      straight edges between flat areas: lit to a set level
/// `analyzeTiles` finds the flat colour around every tile, PageMap.swift joins
/// tiles into backgrounds, and `shadeFragment` draws the result.
let shaderSource = """
#include <metal_stdlib>
using namespace metal;

constant int TILE = 16;
constant int BINS = 64;
constant int CELL = 8;
constant int MARKS = 256, CODES = 16;

struct Params {
    float background;  // brightness of each kind of pixel, 0...1
    float picture;
    float text;
    float border;      // brightness of dividing lines, 0 leaves them alone
    float chalk;       // 1 = black and white
};

static float luma(float3 c) { return dot(c, float3(0.299, 0.587, 0.114)); }
static float max3(float3 c) { return max(c.r, max(c.g, c.b)); }
static float apart(float3 a, float3 b) { return max3(abs(a - b)); }
static int bin(half3 c) { return clamp(int(dot(c, half3(0.299h, 0.587h, 0.114h)) * BINS), 0, BINS - 1); }

// rgb = the most common exact colour around the tile, a = how much shares it.
kernel void analyzeTiles(texture2d<float, access::read> src [[texture(0)]],
                         device float4 *tiles [[buffer(0)]],
                         uint2 tile [[thread_position_in_grid]],
                         uint2 grid [[threads_per_grid]]) {
    ushort bins[BINS];
    for (int i = 0; i < BINS; i++) bins[i] = 0;
    int2 size = int2(src.get_width(), src.get_height());
    int2 center = int2(tile) * TILE + TILE / 2;
    half3 samples[128];
    int total = 0;
    // Offsets make the samples hit every row and column, so a tile that comes
    // out fully uniform can't be hiding a line.
    for (int y = -32; y < 32; y += 8) for (int x = -32; x < 32; x += 4) {
        int2 q = center + int2(x + ((y / 8) & 3), y + ((x / 4) & 7));
        if (any(q < 0) || any(q >= size)) continue;
        half3 c = half3(src.read(uint2(q)).rgb);
        samples[total++] = c;
        bins[bin(c)] += 1;
    }
    // Bins are paired so a colour on a bin edge isn't split in two.
    int best = 0, count = 0;
    for (int i = 0; i < BINS - 1; i++) {
        int n = bins[i] + bins[i + 1];
        if (n > count) { count = n; best = i; }
    }
    float3 whole = float3(0); // half precision would drift over 128 additions
    for (int i = 0; i < total; i++) {
        int k = bin(samples[i]);
        if (k == best || k == best + 1) whole += float3(samples[i]);
    }
    half3 mean = half3(whole / max(count, 1));
    half3 exact = mean;
    half nearest = 10;
    for (int i = 0; i < total; i++) {
        half3 e = abs(samples[i] - mean);
        half d = max(e.r, max(e.g, e.b));
        if (d < nearest) { nearest = d; exact = samples[i]; }
    }
    int same = 0;
    for (int i = 0; i < total; i++) {
        half3 e = abs(samples[i] - exact);
        same += max(e.r, max(e.g, e.b)) < 0.010h ? 1 : 0;
    }
    // Two pale shades can share the bins, with their average matching neither.
    // Then take the more common shade.
    if (same * 2 < count) {
        half middle = dot(mean, half3(0.299h, 0.587h, 0.114h));
        for (int side = 0; side < 2; side++) {
            float3 part = float3(0);
            int m = 0;
            for (int i = 0; i < total; i++) {
                int k = bin(samples[i]);
                if ((k == best || k == best + 1) && (dot(samples[i], half3(0.299h, 0.587h, 0.114h)) > middle) == (side == 1)) {
                    part += float3(samples[i]); m++;
                }
            }
            if (m <= same) continue;
            half3 sum = half3(part / m);
            half3 pick = sum;
            half close = 10;
            for (int i = 0; i < total; i++) {
                half3 e = abs(samples[i] - sum);
                half d = max(e.r, max(e.g, e.b));
                if (d < close) { close = d; pick = samples[i]; }
            }
            int n = 0;
            for (int i = 0; i < total; i++) {
                half3 e = abs(samples[i] - pick);
                n += max(e.r, max(e.g, e.b)) < 0.010h ? 1 : 0;
            }
            if (n > same) { same = n; exact = pick; }
        }
    }
    tiles[tile.y * grid.x + tile.x] = float4(float3(exact), float(same) / max(total, 1));
}

// The colour of every 8px cell and whether it is smooth, see Icons.swift.
kernel void sampleCells(texture2d<float, access::read> src [[texture(0)]], device uchar4 *out [[buffer(0)]],
                        uint2 cell [[thread_position_in_grid]], uint2 grid [[threads_per_grid]]) {
    uint2 last = uint2(src.get_width(), src.get_height()) - 1, p = cell * CELL;
    float3 low = float3(1), high = float3(0), sum = float3(0);
    for (uint y = 0; y < 8; y += 2) for (uint x = 0; x < 8; x += 2) {
        float3 c = src.read(min(p + uint2(x + ((y >> 1) & 1), y), last)).rgb;
        low = min(low, c); high = max(high, c); sum += c;
    }
    out[cell.y * grid.x + cell.x] = uchar4(uchar3(rint(sum / 16 * 255)), max3(high - low) < 0.10);
}

struct VOut { float4 position [[position]]; };

vertex VOut shadeVertex(uint id [[vertex_id]]) {
    VOut o;
    o.position = float4(id == 1 ? 3.0 : -1.0, id == 2 ? 3.0 : -1.0, 0, 1);
    return o;
}

typedef texture2d<float, access::read> Tex;

// 1 where a colour is the background of its surroundings, or so close to it
// that a lighter chip or panel would only look like a stain.
static float onPage(thread const float4 *page, float3 c) {
    float m = 0;
    for (int i = 0; i < 8; i++) m = max(m, page[i].a * (1 - smoothstep(0.06, 0.09, apart(c, page[i].rgb))));
    return m;
}

// True if the colour at p continues in a straight line for 80px. Longer than
// letters and the straight part of icon sides; too exact for photos.
static bool runs(Tex src, int2 p, int2 along, int every = 8, int needed = 80) {
    int2 size = int2(src.get_width(), src.get_height());
    float3 c = src.read(uint2(p)).rgb;
    int length = 0;
    for (int s = -1; s <= 1; s += 2) for (int k = every; k <= needed; k += every) {
        int2 q = p + along * k * s;
        if (any(q < 0) || any(q >= size) || apart(src.read(uint2(q)).rgb, c) >= 0.012) break;
        length += every;
        if (length >= needed) return true;
    }
    return false;
}

// A core's colour with its kind: 1 = a plain shape, 2 = a photo.
static uchar4 core(float3 c, uchar kind) { return uchar4(uchar3(rint(c * 255)), kind); }

// Finds the solid cores of shapes: on an 8px grid, the spots where a 32px disc
// fits inside. Icons, photos and buttons have one, letters don't.
// a = 1: rgb is the shape's colour, 2: the shape is a picture of many colours.
kernel void findCores(Tex src [[texture(0)]],
                      const device float4 *pages [[buffer(0)]],
                      device uchar4 *cores [[buffer(1)]],
                      const device float4 *tiles [[buffer(2)]],
                      device float *flats [[buffer(3)]],
                      uint2 cell [[thread_position_in_grid]],
                      uint2 grid [[threads_per_grid]]) {
    const int2 ring[16] = {int2(16, 0), int2(-16, 0), int2(0, 16), int2(0, -16), int2(11, 11), int2(-11, 11), int2(11, -11), int2(-11, -11),
                           int2(8, 0), int2(-8, 0), int2(0, 8), int2(0, -8), int2(15, 6), int2(-15, 6), int2(6, -15), int2(-6, 15)};
    int2 size = int2(src.get_width(), src.get_height()), p = int2(cell) * CELL + CELL / 2;
    int2 tileGrid = (size + TILE - 1) / TILE, t = min(p / TILE, tileGrid - 1);
    // Up to three different backgrounds in reach of the disc.
    float4 page[3];
    int known = 0;
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
        int2 g = clamp(t + int2(x, y), int2(0), tileGrid - 1);
        for (int k = 0; k < 2; k++) {
            float4 q = pages[(g.y * tileGrid.x + g.x) * 2 + k];
            bool fresh = q.a > 0;
            for (int i = 0; i < known; i++) if (apart(page[i].rgb, q.rgb) < 0.02) fresh = false;
            if (fresh && known < 3) page[known++] = q;
        }
    }
    float3 c = src.read(uint2(clamp(p, int2(0), size - 1))).rgb;

    // One colour throughout, with a margin for borders: the drawing only needs
    // to know how much of a page it is.
    bool flat = true;
    for (int y = -6; y < 6 && flat; y++) for (int x = -6 + (y & 1); x < 6 && flat; x += 2)
        flat = apart(src.read(uint2(clamp(p + int2(x, y), int2(0), size - 1))).rgb, c) < 0.010;
    float paper = -1;
    if (flat) {
        float4 near[8];
        int2 base = int2(floor(float2(p) / float(TILE) - 0.5));
        for (int i = 0; i < 4; i++) {
            int2 g = clamp(base + int2(i & 1, i >> 1), int2(0), tileGrid - 1);
            near[i] = pages[(g.y * tileGrid.x + g.x) * 2];
            near[i + 4] = pages[(g.y * tileGrid.x + g.x) * 2 + 1];
        }
        paper = onPage(near, c);
    }
    // Could a border pass through here? Two rows or columns close together, each
    // continuing for a while in a colour of its own.
    if (!flat) for (int a = 0; a < 2 && paper > -2; a++) {
        int2 along = a ? int2(0, 1) : int2(1, 0);
        float3 last = float3(0);
        int since = 99;
        for (int k = -7; k <= 7; k++) {
            int2 q = clamp(p + along.yx * k, int2(0), size - 1);
            since++;
            if (!runs(src, q, along)) continue;
            float3 now = src.read(uint2(q)).rgb;
            if (since <= 4 && apart(now, last) >= 0.012) { paper = -2; break; }
            last = now;
            since = 0;
        }
    }
    flats[cell.y * grid.x + cell.x] = paper;
    bool plain = true, inside = tiles[t.y * tileGrid.x + t.x].a < 0.4; // no main colour: not text on a card
    int alike = 0;
    for (int i = 0; i < 16; i++) {
        float3 q = src.read(uint2(clamp(p + ring[i], int2(0), size - 1))).rgb;
        if (apart(q, c) > 0.12) plain = false; else alike++;
        if (min(q.r, min(q.g, q.b)) > 0.88) inside = false; // white lettering over a picture
        for (int k = 0; k < known; k++) if (apart(q, page[k].rgb) < 0.08) inside = false;
    }
    // So is a long strip, such as a gutter or the edge of the Dock.
    for (int a = 0; a < 2 && !plain; a++) {
        int2 along = a ? int2(0, 1) : int2(1, 0);
        #define SAME(k) (apart(src.read(uint2(clamp(p + along.yx * (k), int2(0), size - 1))).rgb, c) < 0.02)
        plain = ((SAME(3) && SAME(-3)) || (SAME(3) && SAME(6)) || (SAME(-3) && SAME(-6))) && runs(src, p, along, 4, 120); // longer than the stems of headlines
        #undef SAME
    }
    // A colour that fills most of its surroundings is a surface as well, such as
    // a small button with its label in the way of the disc.
    float4 main = tiles[t.y * tileGrid.x + t.x];
    bool colored = max3(c) - min(c.r, min(c.g, c.b)) > 0.5;
    bool filled = (main.a > (colored ? 0.5 : 0.75) || (alike >= 13 && main.a > 0.6)) && apart(main.rgb, c) < 0.12; // a label may be in the way
    // Logos are smaller, but coloured; bold headlines rarely are.
    if (!plain && !filled && colored) {
        filled = true;
        for (int i = 0; i < 8 && filled; i++)
            filled = apart(src.read(uint2(clamp(p + ring[i] * 9 / 16, int2(0), size - 1))).rgb, c) < 0.12;
    }
    // The inside of a thick letter is of one colour too, but takes a closer look.
    if (!plain && paper >= 0 && paper < 0.5) flats[cell.y * grid.x + cell.x] = -1;
    cores[cell.y * grid.x + cell.x] = plain ? core(c, 1) : inside ? core(c, 2) : filled ? core(c, 1) : uchar4(0);
}

// Sums up lines of pixels between the centres of neighbouring tiles, see PageMap.
kernel void traceLines(Tex src [[texture(0)]], device uchar4 *out [[buffer(0)]],
                       const device float4 *tiles [[buffer(1)]],
                       uint2 cell [[thread_position_in_grid]], uint2 grid [[threads_per_grid]]) {
    int2 size = int2(src.get_width(), src.get_height()), p = int2(cell) * TILE + TILE / 2;
    device uchar4 *o = out + (cell.y * grid.x + cell.x) * 32;
    float4 here = tiles[cell.y * grid.x + cell.x];
    for (int way = 0; way < 2; way++) {
        uint2 beyond = min(cell + uint2(way == 0, way == 1), grid - 1);
        float4 there = tiles[beyond.y * grid.x + beyond.x];
        if (here.a < 0.99 || there.a < 0.99) continue;
        // Nothing drawn on either side, so no need to look.
        for (int k = 0; k < 8; k++) {
            o[(way * 8 + k) * 2] = uchar4(uchar3(rint(min(here.rgb, there.rgb) * 255)), 0);
            o[(way * 8 + k) * 2 + 1] = uchar4(uchar3(rint(max(here.rgb, there.rgb) * 255)), 0);
        }
    }
    for (int way = 0; way < 2; way++) for (int k = 0; k < 8; k++) {
        uint2 beyond = min(cell + uint2(way == 0, way == 1), grid - 1);
        if (here.a >= 0.99 && tiles[beyond.y * grid.x + beyond.x].a >= 0.99) continue;
        int2 along = way ? int2(0, 2) : int2(2, 0), q = p + (way ? int2(1, 0) : int2(0, 1)) * (k * 2 - TILE / 2 + 1);
        float3 low = float3(1), high = float3(0);
        if (any(q >= size)) { low = float3(0); high = float3(1); }
        for (int s = 0; s <= TILE / 2 && all(q < size); s++, q += along) {
            float3 c = src.read(uint2(q)).rgb;
            low = min(low, c); high = max(high, c);
        }
        o[(way * 8 + k) * 2] = uchar4(uchar3(rint(low * 255)), 0);
        o[(way * 8 + k) * 2 + 1] = uchar4(uchar3(rint(high * 255)), 0);
    }
}

// Finds the corner marks of QR codes, which cross-section as 1:1:3:1:1 stripes
// both ways. Works for any colours, sizes and light-on-dark codes; see Codes.swift.
struct Marks { atomic_uint count; packed_float3 at[MARKS]; }; // x, y, module size
static float stripes(Tex src, int2 p, float3 c, int2 along, int step, int most, int slack) {
    int2 size = int2(src.get_width(), src.get_height());
    int core = 1, off = 0, thin[4];
    for (int s = 0; s < 2; s++) {
        int2 q = p, way = along * step * (s ? 1 : -1);
        for (int stripe = 0; stripe < 3; stripe++) {
            int n = 0, limit = stripe ? most : most * 3;
            for (;; n++) {
                q += way;
                bool out = any(q < 0) || any(q >= size);
                if (out && stripe < 2) return 0;
                if (out || (apart(src.read(uint2(q)).rgb, c) > 0.3) != (stripe == 1)) break;
                if (n > limit) return 0;
            }
            if (stripe == 0) { core += n; off += s ? n : -n; } else thin[s * 2 + stripe - 1] = n + 1;
        }
    }
    if (abs(off) > slack) return 0; // one hit near the middle is enough
    float m = float(core + thin[0] + thin[1] + thin[2] + thin[3]) / 7;
    if (m * step < 1.7 || abs(core - 3 * m) > max(1.2, m * 0.7)) return 0;
    for (int i = 0; i < 4; i++) if (abs(thin[i] - m) > max(1.2, m * 0.5)) return 0;
    return m * step;
}
kernel void findMarks(Tex src [[texture(0)]],
                      const device float4 *tiles [[buffer(0)]],
                      device Marks &marks [[buffer(1)]],
                      constant int &spacing [[buffer(2)]], // between the spots tried
                      uint2 cell [[thread_position_in_grid]]) {
    int2 size = int2(src.get_width(), src.get_height()), p = int2(cell) * spacing + spacing / 2;
    if (any(p >= size)) return;
    bool large = spacing > 8;
    int2 grid = (size + TILE - 1) / TILE, t = p / TILE;
    if (!large && tiles[t.y * grid.x + t.x].a > 0.9) return; // nothing drawn here
    float3 c = src.read(uint2(p)).rgb;
    int step = large ? 4 : 1, most = large ? 16 : 20;
    float across = stripes(src, p, c, int2(1, 0), step, most, spacing / step + 1);
    if (across == 0 || (large && across < 16)) return;
    float down = stripes(src, p, c, int2(0, 1), step, most, spacing / step + 1);
    if (down == 0 || abs(across - down) > max(across, down) * 0.35) return;
    uint i = atomic_fetch_add_explicit(&marks.count, 1, memory_order_relaxed);
    if (i < MARKS) marks.at[i] = float3(float2(p), (across + down) / 2);
}

// Marks the cells within reach of any shape (1), so text elsewhere needn't
// search, and those well inside a photo (2), which need no closer look at all.
// Keeps the range of the shapes' colours too, whether borders are near (4)
// and the cells of icons (8).
struct Reach { uchar4 low, high; }; // rgb; low.a holds the flags
kernel void spreadAcross(const device uchar4 *cores [[buffer(0)]], device Reach *out [[buffer(1)]],
                         const device float *flats [[buffer(2)]],
                         uint2 cell [[thread_position_in_grid]], uint2 grid [[threads_per_grid]]) {
    Reach o = {uchar4(255, 255, 255, 2), uchar4(0)};
    for (int x = int(cell.x) - 4; x <= int(cell.x) + 4; x++) {
        int i = cell.y * grid.x + clamp(x, 0, int(grid.x) - 1);
        uchar4 core = cores[i];
        if (core.a > 0) {
            o.low.rgb = core.a == 2 ? uchar3(0) : min(o.low.rgb, core.rgb);
            o.high.rgb = core.a == 2 ? uchar3(255) : max(o.high.rgb, core.rgb);
            o.low.a |= 1;
        }
        if (abs(x - int(cell.x)) <= 1 && core.a != 2) o.low.a &= ~2;
        if (flats[i] < -1) o.low.a |= 4;
    }
    out[cell.y * grid.x + cell.x] = o;
}
kernel void spreadDown(const device Reach *in [[buffer(0)]], device Reach *out [[buffer(1)]],
                       const device uchar *icons [[buffer(3)]],
                       uint2 cell [[thread_position_in_grid]], uint2 grid [[threads_per_grid]]) {
    Reach o = {uchar4(255, 255, 255, 2), uchar4(0)};
    for (int y = int(cell.y) - 4; y <= int(cell.y) + 4; y++) {
        Reach q = in[clamp(y, 0, int(grid.y) - 1) * grid.x + cell.x];
        o.low.rgb = min(o.low.rgb, q.low.rgb);
        o.high.rgb = max(o.high.rgb, q.high.rgb);
        o.low.a |= q.low.a & 5;
        if (abs(y - int(cell.y)) <= 1 && !(q.low.a & 2)) o.low.a &= ~2;
    }
    if (icons[cell.y * grid.x + cell.x] == 1) o.low.a |= 8;
    // Lettering on a smooth gradient, such as the menu bar, isn't inside a photo.
    for (int y = -2; y <= 2 && (o.low.a & 2); y++) for (int x = -2; x <= 2; x++) {
        int2 g = clamp(int2(cell) + int2(x, y), int2(0), int2(grid) - 1);
        if (icons[g.y * grid.x + g.x] == 2) o.low.a &= ~2;
    }
    out[cell.y * grid.x + cell.x] = o;
}

// Is p, a pixel off the background bg, attached to a solid core?
static bool isShape(Tex src, int2 p, float3 c, float3 bg, const device uchar4 *cores,
                    const device Reach *shapes, float most = 0.35) {
    int2 size = int2(src.get_width(), src.get_height());
    int2 grid = (size + CELL - 1) / CELL, home = p / CELL;
    Reach reach = shapes[home.y * grid.x + home.x];
    if (!(reach.low.a & 1)) return false;
    // Blended edge pixels belong to whatever they border on.
    const int2 beside[4] = {int2(2, 0), int2(-2, 0), int2(0, 2), int2(0, -2)};
    int2 from = p;
    float3 own = c;
    float d = apart(c, bg);
    bool solid[2] = {false, false}; // matches a neighbour sideways, up or down
    for (int i = 0; i < 4; i++) {
        float3 q = src.read(uint2(clamp(p + beside[i], int2(0), size - 1))).rgb;
        float e = apart(q, bg);
        solid[i / 2] |= apart(q, own) < 0.02;
        if (e > d + 0.05) { d = e; c = q; from = p + beside[i]; }
    }
    if (solid[0] && solid[1]) { c = own; from = p; d = apart(c, bg); }
    bool white = min(c.r, min(c.g, c.b)) > 0.9; // lettering over a photo isn't part of it
    float same = min(most, d * 0.5), clear = min(0.2, d * 0.5);
    if ((any(c + same < float3(reach.low.rgb) / 255) || any(c - same > float3(reach.high.rgb) / 255))) return false;
    int tried = 0;
    // Nearest cells first: inside a shape the search ends at once.
    for (int ring = 0; ring <= 4; ring++) for (int y = -ring; y <= ring; y++)
        for (int x = -ring; x <= ring; x += (abs(y) == ring || ring == 0) ? 1 : 2 * ring) {
            int2 g = home + int2(x, y);
            int2 away = g * CELL + CELL / 2 - p;
            if (any(g < 0) || any(g >= grid) || away.x * away.x + away.y * away.y > 34 * 34) continue;
            uchar4 near = cores[g.y * grid.x + g.x];
            if (near.a == 0 || (near.a == 2 && white) || (near.a == 1 && apart(float3(near.rgb) / 255, c) >= same)) continue;
            // It only counts if no background lies in between.
            bool joined = true;
            for (int i = 1; i <= 5 && joined; i++)
                joined = apart(src.read(uint2(clamp(from + (g * CELL + CELL / 2 - from) * i / 6, int2(0), size - 1))).rgb, bg) > clear;
            if (joined) return true;
            if (++tried == 24) return false;
        }
    return false;
}

// Dividers and panel edges. A line up to 4px thick lights up itself; where two
// panels simply meet, the lighter one's last 2px do.
static bool isBorder(Tex src, int2 p, float3 c, int2 across,
                     thread const float4 *page, thread const float4 *tones) {
    const float seen = 0.012;
    int2 size = int2(src.get_width(), src.get_height());
    if (any(p - across * 8 < 0) || any(p + across * 8 >= size)) return false;
    #define AT(i) src.read(uint2(p + across * (i))).rgb
    int before = 0, after = 0; // distance to the first different colour
    for (int i = 1; i <= 4 && !before; i++) if (apart(AT(-i), c) >= seen) before = i;
    for (int i = 1; i <= 4 && !after; i++) if (apart(AT(i), c) >= seen) after = i;
    if (!before && !after) return false;
    int2 along = across.yx;
    if (before && after) {
        if (before + after > 5) return false;
        float x = luma(AT(-before)) - luma(c), y = luma(AT(after)) - luma(c);
        return x * y > 0 && runs(src, p, along)
            && runs(src, p - across * before, along) && runs(src, p + across * after, along);
    }
    int step = before ? -before : after;
    if (abs(step) > 2) return false;
    float3 other = AT(step);
    // Only where two backgrounds meet; buttons and cards show up on their own.
    if (onPage(page, c) < 0.5 || onPage(page, other) < 0.5) return false;
    if (luma(other) >= luma(c) || apart(AT(step + (step > 0 ? 5 : -5)), other) >= seen) return false;
    if (runs(src, p, along) && runs(src, p + across * step, along)) return true;
    // Rounded corners have no straight run. Accept them between two flat areas
    // of the main colours around here, stepping over the blended pixel.
    int way = step > 0 ? 1 : -1;
    float3 far = AT(step + way * 2);
    if (luma(far) >= luma(c) || apart(c, far) < 0.02 || apart(AT(step + way * 5), far) >= seen) return false;
    const int2 inside[5] = {int2(3, 0), int2(7, 0), int2(5, 4), int2(5, -4), int2(9, 0)};
    for (int i = 0; i < 5; i++) {
        int2 q = clamp(p - across * way * inside[i].x + along * inside[i].y, int2(0), size - 1);
        if (apart(src.read(uint2(q)).rgb, c) >= seen) return false;
    }
    bool known = false;
    for (int i = 0; i < 4; i++) known |= tones[i].a > 0.25 && min(apart(tones[i].rgb, c), apart(tones[i].rgb, far)) < seen;
    return known;
    #undef AT
}

// Lettering laid over a photo: pure white strokes with crisp edges. Bright
// spots in the photo itself fade out more softly.
static bool isCaption(Tex src, int2 p, float3 c) {
    if (min(c.r, min(c.g, c.b)) < 0.88) return false; // the menu bar's white is a little grey
    float edge = luma(c) - 0.03;
    int2 size = int2(src.get_width(), src.get_height());
    // Lettering leaves room around it; white buttons and QR codes don't.
    int white = 0;
    for (int y = -20; y <= 20; y += 10) for (int x = -28; x <= 28; x += 8) {
        int2 q = clamp(p + int2(x, y), int2(0), size - 1);
        white += luma(src.read(uint2(q)).rgb) > 0.9;
    }
    if (white > 31) return false; // of 40
    // Diagonals settle the joints of letters such as H.
    const int2 axes[4] = {int2(1, 0), int2(0, 1), int2(1, 1), int2(1, -1)};
    for (int a = 0; a < 4; a++) {
        int total = 0;
        bool crisp = true;
        for (int s = -1; s <= 1 && crisp; s += 2) {
            int k = 1;
            for (; k <= 24; k++) {
                int2 q = p + axes[a] * k * s;
                if (any(q < 0) || any(q >= size)) return false;
                if (luma(src.read(uint2(q)).rgb) < edge) break;
            }
            int2 q = clamp(p + axes[a] * (k + 2) * s, int2(0), size - 1);
            crisp = k <= 24 && luma(src.read(uint2(q)).rgb) < 0.78;
            total += k;
        }
        if (crisp && total <= (a < 2 ? 34 : 28)) return a > 1 || !runs(src, p, axes[a].yx, 8, 120);
    }
    return false;
}

// Cheap test that rules out borders for most pixels.
static bool nearEdge(Tex src, int2 p, float3 c) {
    int2 last = int2(src.get_width(), src.get_height()) - 1;
    const int2 around[8] = {int2(2, 0), int2(-2, 0), int2(0, 2), int2(0, -2), int2(4, 0), int2(-4, 0), int2(0, 4), int2(0, -4)};
    for (int i = 0; i < 8; i++)
        if (apart(src.read(uint2(clamp(p + around[i], int2(0), last))).rgb, c) >= 0.012) return true;
    return false;
}

// Highlights are eased so a white photo doesn't glare next to a dimmed page.
static float3 picture(float3 c, float level) { return c * level * (1 - 0.4 * luma(c) * (1 - level)); }

// Smooth random texture, fixed to the screen like the surface of a board.
static float hash(int2 p) {
    uint h = uint(p.x) * 374761393u + uint(p.y) * 668265263u;
    h = (h ^ (h >> 13)) * 1274126177u;
    return float((h ^ (h >> 16)) & 0xffffu) / 65535.0;
}
static float noise(float2 p) {
    int2 i = int2(floor(p));
    float2 f = p - floor(p);
    f = f * f * (3 - 2 * f);
    return mix(mix(hash(i), hash(i + int2(1, 0)), f.x), mix(hash(i + int2(0, 1)), hash(i + int2(1, 1)), f.x), f.y);
}

// A photo or icon as a chalk sketch: outlines, with hatching for the light parts.
static float sketch(Tex src, int2 p, float level, bool outlined) {
    int2 last = int2(src.get_width(), src.get_height()) - 1;
    #define L(x, y) luma(src.read(uint2(clamp(p + int2(x, y), int2(0), last))).rgb)
    float2 slope = float2(L(1, -1) + 2 * L(1, 0) + L(1, 1) - L(-1, -1) - 2 * L(-1, 0) - L(-1, 1),
                          L(-1, 1) + 2 * L(0, 1) + L(1, 1) - L(-1, -1) - 2 * L(0, -1) - L(1, -1));
    float light = L(0, 0);
    #undef L
    float outline = outlined ? smoothstep(0.25, 1.4, length(slope)) * 0.8 : 0;
    // Rubbed-in chalk carries the tones; fine strokes on top slant like a scribble.
    float across = float(p.x + p.y) / 4 + noise(float2(p) / 40) * 2;
    float stroke = 0.82 + 0.18 * sin(across * 6.2832);
    float tone = pow(light, 1.35) * stroke;
    return level * 1.5 * max(outline, tone);
}

// Codes stay as they are, evenly dimmed, or phones couldn't read them.
struct Codes { int count; float level; float4 boxes[CODES]; };
static bool inCode(float2 at, constant Codes &codes) {
    for (int i = 0; i < codes.count; i++) if (all(at >= codes.boxes[i].xy) && all(at < codes.boxes[i].zw)) return true;
    return false;
}

static float4 shadePixel(float2 at, bool border, Tex src, constant Params &u,
                         const device float4 *tiles, const device float4 *pages, const device uchar4 *cores, const device float *flats,
                         const device Reach *shapes) {
    int2 p = int2(at);
    if (p.x >= int(src.get_width()) || p.y >= int(src.get_height())) return float4(0, 0, 0, 1);
    float3 c = src.read(uint2(p)).rgb;

    // Nothing but one colour nearby is the usual case, so settle it first.
    int2 grid = (int2(src.get_width(), src.get_height()) + TILE - 1) / TILE;
    int cell = (p.y / CELL) * ((int(src.get_width()) + CELL - 1) / CELL) + p.x / CELL;
    float paper = flats[cell];
    if (paper >= 0) {
        // Protected video is captured as pure black: let the real screen show.
        if (max3(c) == 0 && u.chalk == 0) return float4(0, 0, 0, 1 - u.picture);
        float3 drawn = u.chalk > 0 ? float3(sketch(src, p, u.picture, false)) : picture(c, u.picture);
        return float4(mix(drawn, c * u.background, paper), 1);
    }
    uchar nearby = shapes[cell].low.a;
    if ((nearby & 8) && u.picture > u.background) { // the page shows round its corners
        float4 page[8];
        int2 base = int2(floor(at / float(TILE) - 0.5));
        for (int i = 0; i < 4; i++) {
            int2 g = clamp(base + int2(i & 1, i >> 1), int2(0), grid - 1);
            page[i] = pages[(g.y * grid.x + g.x) * 2];
            page[i + 4] = pages[(g.y * grid.x + g.x) * 2 + 1];
        }
        float3 drawn = u.chalk > 0 ? float3(sketch(src, p, u.picture, true)) : picture(c, u.picture);
        return float4(mix(drawn, c * u.background, onPage(page, c)), 1);
    }
    if (nearby & 10) return float4(u.chalk > 0 ? float3(sketch(src, p, u.picture, true)) : picture(c, u.picture), 1);

    // The closest of the four surrounding colours wins, so a boundary between
    // two panels doesn't read as contrast.
    float2 f = at / float(TILE) - 0.5;
    int2 base = int2(floor(f));
    float2 w = f - float2(base);
    float3 bg = float3(0);
    float4 page[8]; // tiles on a boundary carry two
    float4 other = float4(0); // the strongest surrounding colour that isn't this one
    float d = 10, flat = 0, own = 0;
    for (int j = 0; j < 2; j++) for (int i = 0; i < 2; i++) {
        int2 g = clamp(base + int2(i, j), int2(0), grid - 1);
        float4 t = tiles[g.y * grid.x + g.x];
        page[j * 2 + i] = pages[(g.y * grid.x + g.x) * 2];
        page[j * 2 + i + 4] = pages[(g.y * grid.x + g.x) * 2 + 1];
        float dist = apart(c, t.rgb);
        if (dist < d) { d = dist; bg = t.rgb; own = t.a; }
        if (dist >= 0.06 && t.a > other.a) other = t;
        flat += t.a * (i ? w.x : 1 - w.x) * (j ? w.y : 1 - w.y);
    }
    bool empty = flat > 0.9999 && d < 0.010;
    float here = onPage(page, c);
    // Bold lettering can outweigh its background, so a colour that covers less
    // than half may be the letters themselves.
    bool letters = false;
    if (d < 0.06 && here < 0.5 && own < 0.52) {
        if (other.a > 0.25) { bg = other.rgb; letters = true; }
        else if (own > 0.3) for (int i = 0; i < 8 && !letters; i++)
            if (page[i].a > 0 && apart(page[i].rgb, c) > 0.2) { bg = page[i].rgb; letters = true; }
        if (letters) d = apart(c, bg);
    } else if (d < 0.06 && here > 0.5 && other.a > 0.25 && !isShape(src, p, c, other.rgb, cores, shapes)) {
        // The page's own colour, but cut off from it: white lettering on a button.
        bg = other.rgb;
        letters = true;
        d = apart(c, bg);
    }
    float under = onPage(page, bg);
    // Soften the outline of pictures: their blended edge pixels match neither
    // side and would otherwise show as a bright hairline on a white page.
    if (!empty && here < 0.8 && (page[0].a + page[1].a + page[2].a + page[3].a) > 0) {
        int2 size = int2(src.get_width(), src.get_height()) - 1;
        const int2 beside[4] = {int2(1, 0), int2(-1, 0), int2(0, 1), int2(0, -1)};
        for (int i = 0; i < 4; i++)
            here = max(here, 0.8 * onPage(page, src.read(uint2(clamp(p + beside[i], int2(0), size))).rgb));
    }
    // Protected video is captured as pure black: let the real screen show.
    if (empty && u.chalk == 0 && max3(bg) == 0 && max3(c) == 0) return float4(0, 0, 0, 1 - u.picture);

    // Outline shapes, but not the clear space around lettering on a card.
    bool outlined = d >= 0.06 || flat < 0.4;
    if (u.chalk > 0 && !outlined && here < 0.5) {
        int2 size = int2(src.get_width(), src.get_height()) - 1;
        const int2 beside[4] = {int2(3, 0), int2(-3, 0), int2(0, 3), int2(0, -3)};
        for (int i = 0; i < 4; i++)
            outlined |= onPage(page, src.read(uint2(clamp(p + beside[i], int2(0), size))).rgb) > 0.5;
    }
    float3 drawn = u.chalk > 0 ? float3(sketch(src, p, u.picture, outlined)) : picture(c, u.picture);
    float3 plain = mix(drawn, c * u.background, here);

    if (empty) return float4(plain, 1);
    if (border) return float4(max(plain, float3(u.border)), 1);
    if (u.text <= u.background) return float4(plain, 1); // text isn't brightened

    // A pale chip splits its tiles between two shades of the same page.
    float support = max(smoothstep(0.40, 0.54, flat), smoothstep(0.5, 0.9, under) * smoothstep(0.26, 0.36, flat));
    if (letters) support = 1;
    if ((support < 0.5 || d < 0.06) && !letters && here < 0.5 && isCaption(src, p, c)
        && !isShape(src, p, c, luma(bg) > 0.85 ? float3(0) : bg, cores, shapes, 0.15)) return float4(float3(u.text), 1);
    // Around lettering over a photo, clear the board instead of sketching its outline.
    if (u.chalk > 0 && support < 0.5 && !letters && here < 0.5) {
        const int2 beside[4] = {int2(2, 0), int2(-2, 0), int2(0, 2), int2(0, -2)};
        for (int i = 0; i < 8; i++) {
            int2 q = clamp(p + beside[i & 3] * (i < 4 ? 1 : 2), int2(0), int2(src.get_width(), src.get_height()) - 1);
            float3 n = src.read(uint2(q)).rgb;
            if (isCaption(src, q, n) && !isShape(src, q, n, luma(bg) > 0.85 ? float3(0) : bg, cores, shapes, 0.15))
                return float4(max(c * u.picture * 0.3, float3(u.text * smoothstep(0.6, 1.0, luma(c)))), 1);
        }
    }
    if (support <= 0.001 || d < 0.02) return float4(plain, 1);
    if (isShape(src, p, c, bg, cores, shapes)) return float4(plain, 1);

    float behind = mix(u.picture, u.background, under); // level of the colour under the text
    float mask = smoothstep(0.06, 0.24, d) * support;
    if (u.chalk > 0) behind *= 0.3; // letters need a clear patch of board
    plain = mix(plain, c * behind, support); // no bright fringe around letters
    if (luma(c) >= luma(bg)) {
        // Chalk has one strength; only a hint of the original remains.
        if (u.chalk > 0) return float4(mix(plain, float3(u.text * (0.7 + 0.3 * max3(c))), mask), 1);
        float gain = min(1 + 0.75 * d, 1 / max(max3(c), 0.01)); // lifts dim grey text
        return float4(mix(plain, max(plain, c * gain * u.text), mask), 1);
    }
    // Dark text: once its page is dark enough, draw it light instead.
    if (u.chalk > 0 || max3(bg) * behind < u.text * 0.35) {
        float m = max3(c);
        float3 hue = m > 0.15 ? mix(c / m, float3(1), 0.5) : float3(1);
        return float4(mix(plain, hue * u.text, smoothstep(0.06, 0.58, d) * support), 1);
    }
    return float4(plain, 1);
}

// Chalk lines wander slightly, which makes straight edges look drawn by hand.
static float2 wandered(float2 at, Tex src) {
    float2 wander = float2(noise(at / 22), noise(at / 22 + 71)) - 0.5;
    return clamp(at + wander * 3, float2(0), float2(src.get_width(), src.get_height()) - 1);
}

// Borders get a pass of their own: the GPU runs two small shaders faster than
// one that holds everything.
struct Marked { float border [[color(1)]]; };
fragment Marked borderFragment(VOut in [[stage_in]],
                               Tex src [[texture(0)]],
                               constant Params &u [[buffer(0)]],
                               const device float4 *tiles [[buffer(1)]],
                               const device float4 *pages [[buffer(2)]],
                               const device float *flats [[buffer(4)]],
                               const device Reach *shapes [[buffer(5)]]) {
    int2 p = int2(u.chalk > 0 ? wandered(in.position.xy, src) : in.position.xy);
    int2 size = int2(src.get_width(), src.get_height()), cells = (size + CELL - 1) / CELL, grid = (size + TILE - 1) / TILE;
    if (any(p >= size)) discard_fragment();
    int cell = (p.y / CELL) * cells.x + p.x / CELL;
    if (!(shapes[cell].low.a & 4) || (shapes[cell].low.a & 10) || flats[cell] >= 0) discard_fragment();
    float3 c = src.read(uint2(p)).rgb;
    if (!nearEdge(src, p, c)) discard_fragment();
    float4 page[8], tones[4];
    int2 base = int2(floor((float2(p) + 0.5) / float(TILE) - 0.5));
    for (int i = 0; i < 4; i++) {
        int2 g = clamp(base + int2(i & 1, i >> 1), int2(0), grid - 1);
        tones[i] = tiles[g.y * grid.x + g.x];
        page[i] = pages[(g.y * grid.x + g.x) * 2];
        page[i + 4] = pages[(g.y * grid.x + g.x) * 2 + 1];
    }
    for (int a = 0; a < 2; a++) if (isBorder(src, p, c, int2(1 - a, a), page, tones)) return {1};
    discard_fragment();
    return {0};
}

// The whole screen is redrawn from one captured frame, so everything moves
// together when scrolling.
struct Drawn { float4 color [[color(0)]]; };
fragment Drawn shadeFragment(VOut in [[stage_in]], float marked [[color(1)]],
                              Tex src [[texture(0)]],
                              constant Params &u [[buffer(0)]],
                              const device float4 *tiles [[buffer(1)]],
                              const device float4 *pages [[buffer(2)]],
                              const device uchar4 *cores [[buffer(3)]],
                              const device float *flats [[buffer(4)]],
                              const device Reach *shapes [[buffer(5)]],
                              constant Codes &codes [[buffer(6)]]) {
    float2 at = in.position.xy;
    if (inCode(at, codes)) return {float4(src.read(uint2(at)).rgb * codes.level, 1)};
    if (u.chalk == 0) return {shadePixel(at, marked > 0.5, src, u, tiles, pages, cores, flats, shapes)};

    // Photos hold still: a wobble would smear their detail.
    int2 cell = int2(at) / CELL;
    uchar kind = shapes[cell.y * ((int(src.get_width()) + CELL - 1) / CELL) + cell.x].low.a;
    float3 c = shadePixel((kind & 10) ? at : wandered(at, src), marked > 0.5, src, u, tiles, pages, cores, flats, shapes).rgb;
    // Plain luma would nearly lose blue, so lean on the strongest channel too.
    float chalk = mix(luma(c), max3(c), 0.5);
    // Chalk skips over the pits in the board; the board keeps some dust.
    float grain = noise(at / 1.6) * 0.65 + noise(at / 4.5 + 13) * 0.35;
    chalk *= mix((kind & 10) ? 0.8 : 0.5, 1.0, smoothstep(0.22, 0.52, grain));
    float dust = 0.022 + 0.022 * noise(at / 130) + 0.012 * noise(at / 3);
    return {float4(float3(min(1.0, chalk + dust)), 1)};
}
"""
