// Shaders.metal — Bloom threshold + display pass (exposure → bloom merge → ACES → gamma).

#include <metal_stdlib>
using namespace metal;

struct DisplayVertex {
    float4 position [[position]];
    float2 uv;
};

// Full-screen triangle pair (6 verts, no VBO needed)
vertex DisplayVertex displayVertex(uint vid [[vertex_id]]) {
    const float2 pos[6] = {
        {-1,-1},{-1, 1},{ 1,-1},
        { 1,-1},{-1, 1},{ 1, 1}
    };
    const float2 uvs[6] = {
        {0,1},{0,0},{1,1},
        {1,1},{0,0},{1,0}
    };
    DisplayVertex out;
    out.position = float4(pos[vid], 0, 1);
    out.uv       = uvs[vid];
    return out;
}

// ── Bloom threshold pass ─────────────────────────────────────────────────────
// Extracts pixels whose luminance exceeds the threshold — these are the bright
// specular highlights and gem facets that should "glow".
fragment float4 bloomThresholdFragment(
    DisplayVertex    in  [[stage_in]],
    texture2d<float> tex [[texture(0)]],
    constant float  &threshold [[buffer(0)]])
{
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float4 px  = tex.sample(s, in.uv);
    float3 c   = px.rgb;
    float  lum = dot(c, float3(0.2126, 0.7152, 0.0722));
    // Only bloom gemstone pixels (alpha == 1.0); skip metal, floor, sky.
    bool isGem = px.a > 0.5;
    return (isGem && lum > threshold) ? float4(c, 1.0) : float4(0.0, 0.0, 0.0, 1.0);
}

// ── ACES filmic tone mapping (Narkowicz approximation) ───────────────────────
static float3 aces(float3 x) {
    const float a = 2.51, b = 0.03, c = 2.43, d = 0.59, e = 0.14;
    return clamp((x * (a * x + b)) / (x * (c * x + d) + e), 0.0, 1.0);
}

// ── Glitter / diffraction-star filter ────────────────────────────────────────
// 4-point star burst on bright metal highlights.
// Metal pixels are tagged alpha ≈ 0.3 by the ray tracer (sky = 0.0, gem = 1.0).
// Each output pixel accumulates HDR energy from nearby metal highlights that lie
// along one of the four star arms, weighted by an exponential distance falloff.
fragment float4 glitterFragment(
    DisplayVertex    in        [[stage_in]],
    texture2d<float> tex       [[texture(0)]],
    constant float2 &texSize   [[buffer(0)]])
{
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 uv = in.uv;
    float2 px = 1.0 / texSize;   // one-pixel step in UV space

    float3 star = float3(0.0);
    const int   N    = 20;    // samples per half-arm (80 texture reads total per arm)
    const float step = 4.0;   // pixel spacing between consecutive samples

    // 4 arms: horizontal, vertical, and both diagonals
    const float2 dirs[4] = {
        float2( 1.0,  0.0),
        float2( 0.0,  1.0),
        float2( 0.7071067811865476,  0.7071067811865476),
        float2(-0.7071067811865476,  0.7071067811865476)
    };

    for (int d = 0; d < 4; d++) {
        for (int sgn = -1; sgn <= 1; sgn += 2) {
            float2 dir = dirs[d] * float(sgn);
            for (int i = 1; i <= N; i++) {
                float t   = float(i) / float(N);
                float w   = exp(-t * 3.5);   // bright near source, fades quickly
                float2 suv = uv + dir * px * (float(i) * step);
                float4 spx = tex.sample(s, suv);

                // Only metal pixels (alpha in (0.1, 0.45)) seed the star;
                // threshold at 2.0 so only specular hotspots generate arms.
                bool  isMetal = spx.a > 0.1 && spx.a < 0.45;
                float lum     = dot(spx.rgb, float3(0.2126, 0.7152, 0.0722));
                float excess  = isMetal ? max(lum - 2.0, 0.0) : 0.0;
                star += spx.rgb * (excess * w);
            }
        }
    }

    // Normalise: luminance-2 highlight at full strength gives ~0.3 peak arm brightness
    star *= 0.2 / float(N);
    return float4(star, 0.0);
}

// ── Final merge: scene + bloom + glitter → exposure → ACES → gamma ──────────
fragment float4 displayFragment(
    DisplayVertex    in              [[stage_in]],
    constant float  &exposure        [[buffer(0)]],
    constant float  &glitterStrength [[buffer(1)]],
    texture2d<float> tex             [[texture(0)]],
    texture2d<float> bloomTex        [[texture(1)]],
    texture2d<float> glitterTex      [[texture(2)]])
{
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float3 hdr     = tex.sample(s, in.uv).rgb;
    float3 bloom   = bloomTex.sample(s, in.uv).rgb;
    float3 glitter = glitterTex.sample(s, in.uv).rgb;

    float3 c = (hdr + bloom * 0.6 + glitter * glitterStrength) * pow(2.0, exposure);
    c = aces(c);
    c = pow(c, float3(1.0 / 2.2));
    return float4(c, 1.0);
}
