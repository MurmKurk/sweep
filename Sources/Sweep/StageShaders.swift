/// The shaders of the stage. They are compiled when the app starts, so building Sweep needs no Metal toolchain.
///
/// One camera looks straight down at the table from 1500 points. Prints are curved meshes, flakes are single quads that
/// cut their own shape out of the photo. Every flake of a print uses the same seeds and the same ragged noise, so at the
/// moment a print breaks its flakes cover it exactly.
let stageShaders = """
#include <metal_stdlib>
using namespace metal;

struct Scene {
    float2 size;        // of the stage, in points
    float2 eye;         // the camera is above this point
    float distance;     // and this high
    float dark;         // 1 in dark appearance
    float2 unused;
};

struct Sheet {
    float2 at;          // middle, on the stage
    float2 size;        // before scaling
    float4 crop;        // the share of the photo that shows, from its middle; zw = how the picture is turned
    float2 grip;        // where it is held, from its middle
    float2 unused;
    float4 curl;        // xx, xy, yy; w = corner radius
    float4 turn;        // angle, yaw, pitch in radians; w = scale
    float4 look;        // lift, alpha, how far the photo has faded in, gloss
    float4 blank;       // colour while there is no photo
};

struct Shred {
    float4 crop;
    float2 size;
    float2 grid;        // columns, rows
    float radius;
    float mix;
    float4 blank;
};

struct Cell {
    float2 seed;        // middle of a flake, on the print
    float2 low, high;   // the box around it, from there
};

struct Flake {
    float2 at;
    float z;
    float scale;
    float angle;
    float axis;
    float tumble;
    float tear;
    float shade;        // below 0 while it flies
    float seed;         // its number in the grid
    float shadow;       // 1 draws the shadow, 0 the flake
    float alpha;
};

constant float3 sun = float3(-0.2948, -0.5585, 0.7757);
constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(8));

/// From a place on the print, measured from its middle, to a place in the photo. Video frames come out of the camera on
/// their side.
static float2 inPhoto(float2 at, float2 size, float4 crop) {
    float2 d = at / size * crop.xy;
    return float2(crop.z * d.x + crop.w * d.y, crop.z * d.y - crop.w * d.x) + 0.5;
}

static float4 project(float3 p, constant Scene &s) {
    float w = max(0.2, 1 - p.z / s.distance);
    float2 at = s.eye + (p.xy - s.eye) / w;
    return float4(float2(at.x / s.size.x * 2 - 1, 1 - at.y / s.size.y * 2) * w, 0.5 * w, w);
}

static float roundBox(float2 p, float2 extent, float r) {
    float2 q = abs(p) - extent + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

static float3 turned(float3 v, float4 t) {
    float ca = cos(t.x), sa = sin(t.x), cy = cos(t.y), sy = sin(t.y), cp = cos(t.z), sp = sin(t.z);
    v = float3(v.x * ca - v.y * sa, v.x * sa + v.y * ca, v.z);
    v = float3(v.x * cy + v.z * sy, v.y, -v.x * sy + v.z * cy);
    return float3(v.x, v.y * cp - v.z * sp, v.y * sp + v.z * cp);
}

/// Light from the top left, and two windows that glide over the gloss when the paper tilts. Paper that lies flat shows
/// the photo exactly as it is.
static float3 lit(float3 colour, float3 n, float depth, float gloss) {
    float diffuse = dot(n, sun) / sun.z;
    colour *= mix(1.0, clamp(diffuse, 0.25, 1.4), depth);
    float2 r = (2 * n.z * n - float3(0, 0, 1)).xy;
    float2 b = abs(float2(abs(r.x), r.y) - float2(0.56, -0.30)) - float2(0.20, 0.34);
    return colour + gloss * (1 - smoothstep(-0.16, 0.12, max(b.x, b.y)));
}

// MARK: Prints

struct SheetOut {
    float4 position [[position]];
    float2 local;
    float3 normal;
};

constant int across = 18, down = 22;

vertex SheetOut sheetVertex(uint id [[vertex_id]], constant Scene &scene [[buffer(0)]], constant Sheet &p [[buffer(1)]]) {
    // Two triangles per square of the mesh.
    constexpr int2 corners[6] = { int2(0, 0), int2(1, 0), int2(0, 1), int2(1, 0), int2(1, 1), int2(0, 1) };
    int square = int(id) / 6;
    int2 at = int2(square % across, square / across) + corners[id % 6];
    float2 local = (float2(at) / float2(across, down) - 0.5) * (p.size + 3 / p.turn.w);
    float extent = p.size.y * 0.5;
    float2 q = (local - p.grip) / extent;
    float2 bent = float2(p.curl.x * q.x + p.curl.y * q.y, p.curl.y * q.x + p.curl.z * q.y);
    float rise = dot(q, bent);
    float2 flat = (local - bent * rise * (2.0 / 3.0) * extent) * p.turn.w;
    float3 v = turned(float3(flat, rise * extent * p.turn.w), p.turn);
    SheetOut out;
    out.position = project(float3(p.at + v.xy, v.z + p.look.x * 26), scene);
    out.local = local;
    out.normal = turned(normalize(float3(-2 * bent, 1)), p.turn);
    return out;
}

fragment float4 sheetFragment(SheetOut in [[stage_in]], constant Sheet &p [[buffer(1)]], texture2d<float> photo [[texture(0)]]) {
    float d = roundBox(in.local, p.size * 0.5, p.curl.w);
    float px = max(length(dfdx(in.local)), length(dfdy(in.local)));
    float mask = saturate(0.5 - d / px) * p.look.y;
    float4 c = photo.sample(smooth, inPhoto(in.local, p.size, p.crop));
    float3 colour = mix(p.blank.rgb, c.rgb, p.look.z);
    colour = lit(colour, normalize(in.normal), 0.75, p.look.w);
    // A hair of shadow on the rim, so a white photo still ends somewhere.
    colour *= 1 - 0.16 * smoothstep(-1.4 / p.turn.w, 0.0, d);
    return float4(colour * mask, mask);
}

struct ShadowOut {
    float4 position [[position]];
    float2 local;
};

vertex ShadowOut shadowVertex(uint id [[vertex_id]], constant Scene &scene [[buffer(0)]], constant Sheet &p [[buffer(1)]]) {
    float2 corner = float2(id & 1, id >> 1) * 2 - 1;
    float2 extent = p.size * 0.5 * p.turn.w * float2(cos(p.turn.y), cos(p.turn.z));
    // As far as the shadow can be seen, see below.
    float high = p.look.x + 3.7 * (abs(p.curl.x) + 2 * abs(p.curl.y) + abs(p.curl.z));
    float2 local = corner * (extent + min(82 + 84 * high, 170.0));
    float ca = cos(p.turn.x), sa = sin(p.turn.x);
    ShadowOut out;
    out.position = project(float3(p.at + float2(local.x * ca - local.y * sa, local.x * sa + local.y * ca), 0), scene);
    out.local = local;
    return out;
}

static float cast(float2 p, float2 extent, float r, float soft) {
    return 0.5 - 0.5 * tanh(1.15 * (roundBox(p, extent, r) + soft * 0.12) / soft);
}

fragment float4 shadowFragment(ShadowOut in [[stage_in]], constant Scene &scene [[buffer(0)]], constant Sheet &p [[buffer(1)]]) {
    float2 extent = p.size * 0.5 * p.turn.w * float2(cos(p.turn.y), cos(p.turn.z));
    float ca = cos(p.turn.x), sa = sin(p.turn.x), lift = p.look.x;
    float small = mix(0.30, 1.0, saturate((p.turn.w - 0.2) / 0.8));
    // Where the paper bows up, its shadow gets wider and softer.
    float2 q = (in.local / p.turn.w - p.grip) / (p.size.y * 0.5);
    q = clamp(q, -1.3, 1.3);
    float rise = max(0.0, p.curl.x * q.x * q.x + 2 * p.curl.y * q.x * q.y + p.curl.z * q.y * q.y);
    float high = lift + rise * 2.2;
    float2 near = float2(0, 3 + 7 * high) * small, far = float2(0, 22 + 26 * high) * small;
    near = float2(near.x * ca + near.y * sa, -near.x * sa + near.y * ca);
    far = float2(far.x * ca + far.y * sa, -far.x * sa + far.y * ca);
    float r = p.curl.w * p.turn.w;
    float a = 0.17 * (1 - 0.45 * saturate(high)) * cast(in.local - near, extent, r, (5 + 12 * high) * small);
    float b = (0.22 + 0.04 * lift) * cast(in.local - far, extent, r, (25 + 24 * high) * small);
    float alpha = (1 - (1 - a) * (1 - b)) * p.look.y * mix(1.0, 1.9, scene.dark);
    return float4(float3(0.078, 0.094, 0.157) * (1 - scene.dark) * alpha, alpha);
}

// MARK: Flakes

struct FlakeOut {
    float4 position [[position]];
    float2 at;                          // place on the print, in its points
    float3 normal [[flat]];
    float2 seed [[flat]];
    int2 cell [[flat]];
    float tear [[flat]];
    float shade [[flat]];
    float soft [[flat]];                // above 0 for a shadow
    float alpha [[flat]];
};

vertex FlakeOut flakeVertex(uint id [[vertex_id]], uint n [[instance_id]], constant Scene &scene [[buffer(0)]],
                            constant Shred &p [[buffer(1)]], constant Flake *flakes [[buffer(2)]], constant Cell *cells [[buffer(3)]]) {
    Flake f = flakes[n];
    int number = int(f.seed), cols = int(p.grid.x);
    float2 cell = p.size / p.grid;
    bool resting = f.shade >= 0;
    float height = resting ? 0 : 7 + abs(f.z) * 0.16;
    float soft = f.shadow > 0.5 ? (resting ? 2.6 : 3.5 + height * 0.35) / f.scale : 0;
    // The ragged edge, the soft edge of a shadow, and a pixel or two.
    float margin = min(cell.x, cell.y) * 0.1 + soft * 1.4 + 2 / f.scale;
    Cell own = cells[number];
    float2 local = float2(id & 1 ? own.high.x + margin : own.low.x - margin, id >> 1 ? own.high.y + margin : own.low.y - margin);
    float ca = cos(f.angle), sa = sin(f.angle), c = cos(f.tumble), s = sin(f.tumble);
    float3 v = float3(local.x * ca - local.y * sa, local.x * sa + local.y * ca, 0) * f.scale;
    float3 k = float3(cos(f.axis), sin(f.axis), 0);
    v = v * c + cross(k, v) * s + k * dot(k, v) * (1 - c);
    FlakeOut out;
    float3 at = float3(f.at + v.xy, f.z + v.z);
    if (f.shadow > 0.5) at = float3(f.at + v.xy + (resting ? float2(0.8, 2.0) : float2(0.6, 1.0) * height), 0);
    out.position = project(at, scene);
    out.seed = own.seed;
    out.at = out.seed + local;
    out.normal = float3(k.y * s, -k.x * s, c);
    out.cell = int2(number % cols, number / cols);
    out.tear = f.tear;
    out.shade = f.shade;
    out.soft = soft;
    out.alpha = f.alpha;
    return out;
}

static float hash(float2 p) {
    float3 q = fract(float3(p.xyx) * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

static float noise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3 - 2 * f);
    return mix(mix(hash(i), hash(i + float2(1, 0)), f.x), mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), f.x), f.y);
}

/// Paper does not tear along straight lines.
static float2 ragged(float2 p) {
    return float2(noise(p * 0.21) + 0.5 * noise(p * 0.55 + 7), noise(p * 0.21 + 31) + 0.5 * noise(p * 0.55 + 53)) - 0.75;
}

fragment float4 flakeFragment(FlakeOut in [[stage_in]], constant Shred &p [[buffer(1)]], constant Cell *cells [[buffer(3)]],
                              texture2d<float> photo [[texture(0)]]) {
    float2 cell = p.size / p.grid;
    float2 w = in.at + ragged(in.at) * min(cell.x, cell.y) * 0.13;
    // Distance to the nearest edge with a neighbour, and to the edge of the print.
    float b = 1e5;
    float2 own = w - in.seed;
    int2 grid = int2(p.grid);
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            int2 c = in.cell + int2(x, y);
            if ((x == 0 && y == 0) || any(c < 0) || any(c >= grid)) continue;
            float2 other = cells[c.y * grid.x + c.x].seed, d = w - other;
            b = min(b, (dot(d, d) - dot(own, own)) / (2 * distance(other, in.seed)));
        }
    }
    b = min(b, -roundBox(in.at, p.size * 0.5, p.radius));
    if (in.soft > 0) {
        float a = 0.34 * smoothstep(-in.soft, in.soft, b) * in.alpha * min(1.0, in.tear * 2);
        return float4(float3(0.04, 0.05, 0.10) * a, a);
    }
    float px = max(length(dfdx(in.at)), length(dfdy(in.at)));
    // While the edges still touch, neighbours overlap by a pixel, so no light falls through.
    float edge = -roundBox(in.at, p.size * 0.5, p.radius);
    float mask = saturate(min(b / px + 0.5 + 1.2 * (1 - saturate(in.tear * 4)), edge / px + 0.5)) * in.alpha;
    if (mask <= 0) discard_fragment();

    float3 n = in.normal;
    float3 colour;
    if (n.z >= 0) {
        float4 c = photo.sample(smooth, inPhoto(in.at, p.size, p.crop));
        colour = mix(p.blank.rgb, c.rgb, p.mix);
        // The white core of the paper along the tear.
        float core = in.tear * (0.7 + 1.5 * noise(in.at * 0.35 + 11)) * max(1.0, cell.x * 0.045);
        colour = mix(float3(0.97, 0.965, 0.95), colour, smoothstep(core * 0.35, core + px * 0.5, b));
    } else {
        n = -n;
        colour = float3(0.945, 0.940, 0.925) - 0.03 * noise(in.at * 0.9);
    }
    // Scraps of paper are never quite flat.
    float2 lean = own / cell * (0.35 * in.tear);
    n = normalize(n + float3(lean.x * 0.5, lean.y, 0));
    colour = lit(colour, n, 0.85 * in.tear + 0.75 * (1 - in.tear), 0.16);
    if (in.shade >= 0) colour = mix(colour, float3(0.06, 0.07, 0.12), 0.04 + 0.22 * in.shade);
    return float4(colour * mask, mask);
}
"""
