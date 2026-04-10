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

// ── Final merge: scene + bloom → exposure → ACES → gamma ────────────────────
fragment float4 displayFragment(
    DisplayVertex    in         [[stage_in]],
    constant float  &exposure   [[buffer(0)]],
    texture2d<float> tex        [[texture(0)]],
    texture2d<float> bloomTex   [[texture(1)]])
{
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float3 hdr   = tex.sample(s, in.uv).rgb;

    // Gem bloom (alpha ≈ 1.0)
    float3 bloom = bloomTex.sample(s, in.uv).rgb;

    float3 c = (hdr + bloom * 0.6) * pow(2.0, exposure);
    c = aces(c);
    c = pow(c, float3(1.0 / 2.2));
    return float4(c, 1.0);
}
