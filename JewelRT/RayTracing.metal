// RayTracing.metal — Path-traced PBR jewellery render.
// Features: GGX Cook-Torrance, clearcoat, 3-light studio setup,
//           GGX-importance-sampled IBL, temporal accumulation,
//           multi-model scene, per-model material (metal / gemstone).
//           Gemstones: Snell refraction, TIR, Beer-Lambert absorption, dispersion.
// Requires Metal ray-tracing API (iOS 16+ / A15+ / M1+).

#include <metal_stdlib>
#include <metal_raytracing>
#include "ShaderTypes.h"

using namespace metal;
using namespace raytracing;

// ─────────────────────────────────────────────────────────────────────────────
// Pseudo-random — PCG hash
// ─────────────────────────────────────────────────────────────────────────────

static uint pcg(uint v) {
    uint state = v * 747796405u + 2891336453u;
    uint word  = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
    return (word >> 22u) ^ word;
}
static float randF(uint seed) {
    return float(pcg(seed)) * (1.0 / 4294967296.0);
}

// ─────────────────────────────────────────────────────────────────────────────
// PBR helpers
// ─────────────────────────────────────────────────────────────────────────────

static float distributionGGX(float NdotH, float alpha2) {
    float d = NdotH * NdotH * (alpha2 - 1.0) + 1.0;
    return alpha2 / (M_PI_F * d * d);
}
static float geometrySchlick(float NdotV, float k) {
    return NdotV / (NdotV * (1.0 - k) + k);
}
static float geometrySmith(float NdotV, float NdotL, float roughness) {
    float r = roughness + 1.0, k = (r * r) * 0.125;
    return geometrySchlick(NdotV, k) * geometrySchlick(NdotL, k);
}
static float3 fresnelSchlick(float cosTheta, float3 F0) {
    return F0 + (1.0 - F0) * pow(saturate(1.0 - cosTheta), 5.0);
}
static float3 cookTorrance(float3 N, float3 V, float3 L,
                            float3 F0, float roughness, float3 lightColor) {
    float3 H      = normalize(V + L);
    float  NdotV  = max(dot(N, V), 1e-4);
    float  NdotL  = max(dot(N, L), 0.0);
    float  NdotH  = max(dot(N, H), 0.0);
    float  VdotH  = max(dot(V, H), 0.0);
    float  alpha2 = max(roughness * roughness * roughness * roughness, 1e-6);
    float  D = distributionGGX(NdotH, alpha2);
    float  G = geometrySmith(NdotV, NdotL, roughness);
    float3 F = fresnelSchlick(VdotH, F0);
    return (D * G * F) / (4.0 * NdotV * NdotL + 1e-4) * lightColor * NdotL;
}

// ─────────────────────────────────────────────────────────────────────────────
// GGX importance sampling
// ─────────────────────────────────────────────────────────────────────────────

static float3 sampleGGX(uint seed, float roughness, float3 N) {
    float alpha    = roughness * roughness;
    float xi0      = randF(seed);
    float xi1      = randF(pcg(seed));
    float phi      = 2.0 * M_PI_F * xi0;
    float cosTheta = sqrt((1.0 - xi1) / fma(alpha * alpha - 1.0, xi1, 1.0));
    float sinTheta = sqrt(saturate(1.0 - cosTheta * cosTheta));
    float3 Ht = float3(sinTheta * cos(phi), sinTheta * sin(phi), cosTheta);
    float3 up = abs(N.z) < 0.999 ? float3(0, 0, 1) : float3(1, 0, 0);
    float3 T  = normalize(cross(up, N));
    float3 B  = cross(N, T);
    return normalize(T * Ht.x + B * Ht.y + N * Ht.z);
}

// ─────────────────────────────────────────────────────────────────────────────
// Blue skybox — used only for primary ray misses (visible background).
// IBL (gem/jewel/floor lighting) uses the HDR env map via envRadiance().
// ─────────────────────────────────────────────────────────────────────────────

static float3 skyBlue(float3 dir) {
    dir = normalize(dir);
    float t = saturate(dir.z * 0.5 + 0.5);
    // horizon: soft light blue → zenith: deep sky blue
    return mix(float3(0.55, 0.75, 0.95), float3(0.10, 0.35, 0.80), t);
}

// ─────────────────────────────────────────────────────────────────────────────
// HDR environment sampling — equirectangular map, Z-up world space.
// dir is in Z-up; we rotate to Y-up before sampling the latitude-longitude map.
// ─────────────────────────────────────────────────────────────────────────────
static float3 envRadiance(float3 dir, texture2d<float, access::sample> envTex) {
    constexpr sampler s(filter::linear, address::repeat, coord::normalized);
    // Z-up (x,y,z) → Y-up (x,z,−y)
    float3 d = normalize(float3(dir.x, dir.z, -dir.y));
    float u  = atan2(d.x, -d.z) / (2.0 * M_PI_F) + 0.5;
    float v  = 0.5 - asin(clamp(d.y, -1.0f, 1.0f)) / M_PI_F;
    return envTex.sample(s, float2(u, v)).rgb;
}

// ─────────────────────────────────────────────────────────────────────────────
// Gem environment — high-contrast studio palette derived from the HDR map.
//   • Square for contrast (kills washed-out ambient, keeps bright hotspots)
//   • Mild saturation lift so hotspots tint facets, midtones stay neutral
// ─────────────────────────────────────────────────────────────────────────────
static float3 gemEnv(float3 dir, texture2d<float, access::sample> envTex) {
    float3 col = envRadiance(normalize(dir), envTex);

    // Contrast + saturation boost so per-facet fire reads as vivid colour.
    // Square for contrast first (kills washed-out ambient, keeps bright hotspots),
    // then lift saturation so each channel diverges strongly.
    col = col * col;
    float lum = dot(col, float3(0.2126, 0.7152, 0.0722));
    col = mix(float3(lum), col, 2.2);

    return max(col, float3(0));
}

// ─────────────────────────────────────────────────────────────────────────────
// Stable per-surface-point seed — no frame index, so glitters don't flicker
// during temporal accumulation.
// ─────────────────────────────────────────────────────────────────────────────

static uint hitSeed(float3 p) {
    uint hx = pcg(as_type<uint>(p.x + 100.0));
    uint hy = pcg(as_type<uint>(p.y + 100.0));
    uint hz = pcg(as_type<uint>(p.z + 100.0));
    return pcg(hx ^ (hy * 2654435761u) ^ (hz * 40503u));
}

// ─────────────────────────────────────────────────────────────────────────────
// Gem glitter — pixel-stable micro-facet sparkles
// ─────────────────────────────────────────────────────────────────────────────

#define GLITTER_COUNT 12

static float3 computeGlitter(
    float3 N, float3 V, float3 hitPt,
    float3 lightDirs[3], float3 lightColors[3],
    float density,
    float brightness,
    texture2d<float, access::sample> envTex)
{
    float3 color = float3(0);

    float3 up = abs(N.z) < 0.999 ? float3(0,0,1) : float3(1,0,0);
    float3 T  = normalize(cross(up, N));
    float3 B  = cross(N, T);

    uint ps = hitSeed(hitPt);

    for (int g = 0; g < GLITTER_COUNT; g++) {
        uint gs = pcg(ps + uint(g) * 1699u);

        float xi0      = randF(gs);
        float xi1      = randF(pcg(gs));
        float phi      = 2.0 * M_PI_F * xi0;
        float cosTheta = 1.0 - xi1 * density * density;
        float sinTheta = sqrt(saturate(1.0 - cosTheta * cosTheta));

        float3 microN = normalize(
            T * (sinTheta * cos(phi)) +
            B * (sinTheta * sin(phi)) +
            N *  cosTheta);

        if (dot(microN, V) <= 0.0) continue;

        for (int li = 0; li < 3; li++) {
            float3 H         = normalize(V + lightDirs[li]);
            float  align     = saturate(dot(microN, H));
            float  sharpness = 2500.0 / max(density, 0.1);
            float  flash     = pow(align, sharpness);

            if (flash < 1e-5) continue;

            // Spectral tint — disperse R/G/B along the microfacet tangent frame
            // so each flash reads as a vivid prismatic colour rather than white.
            float3 mirrorDir = reflect(-V, microN);
            // Dispersion axis: perpendicular to both the mirror direction and the
            // surface normal — this is the natural "prism" axis for a facet.
            float3 dispAxis = normalize(cross(mirrorDir, microN) + float3(1e-4));
            float3 tint;
            tint.r = gemEnv(normalize(mirrorDir + dispAxis * 0.08), envTex).r;
            tint.g = gemEnv(mirrorDir,                               envTex).g;
            tint.b = gemEnv(normalize(mirrorDir - dispAxis * 0.08), envTex).b;
            // No minimum clamp — channels must diverge freely for vivid fire.

            color += lightColors[li] * tint * flash * brightness;
        }
    }
    return color;
}

// Dark polished marble — jewellery display surface.
// Base: near-black with a warm charcoal undertone.
// Subtle veining: soft sinusoidal wisps in very dark grey.
// Radial vignette: darkens toward edges so the gem stays the visual focus.
static float3 floorSurface(float3 hitPt, thread float &outRoughness) {
    // Radial distance from scene centre (in world metres)
    float r = length(hitPt.xy);

    // Soft sinusoidal marble veins — low frequency, very low contrast
    float vein = sin(hitPt.x * 18.0 + hitPt.y * 11.0) * 0.5 + 0.5;
    vein      *= sin(hitPt.x * 7.0  - hitPt.y * 14.0) * 0.5 + 0.5;
    vein       = pow(vein, 3.0);   // thin, sparse wisps

    // Base: very dark warm charcoal
    float3 base = float3(0.028, 0.024, 0.020);
    // Vein: slightly lighter dark grey with a cool tone
    float3 veinCol = float3(0.055, 0.050, 0.048);
    float3 marble  = mix(base, veinCol, vein * 0.5);

    // Radial vignette — darkens beyond ~0.15 m from centre
    float vignette = 1.0 - smoothstep(0.10, 0.55, r);
    marble *= mix(0.25, 1.0, vignette);   // edges go very dark

    // outRoughness unused — floor roughness is fixed at 0.90 in the kernel
    outRoughness = 0.90;

    return marble;
}

// ─────────────────────────────────────────────────────────────────────────────
// Shared intersector
// ─────────────────────────────────────────────────────────────────────────────

static intersector<triangle_data, instancing> makeIntersector() {
    intersector<triangle_data, instancing> i;
    i.assume_geometry_type(geometry_type::triangle);
    i.force_opacity(forced_opacity::opaque);
    return i;
}

// ─────────────────────────────────────────────────────────────────────────────
// Ambient Occlusion
// ─────────────────────────────────────────────────────────────────────────────

// 4-sample AO — averaged per frame, temporal accumulation gives smooth result.
// Each sample is an independent cosine-weighted hemisphere ray so they decorrelate
// across frames and converge quickly to a soft contact shadow.
static float computeAO(float3 hitPt, float3 N, float aoRadius,
                        instance_acceleration_structure accel, uint seed)
{
    float3 up = abs(N.z) < 0.999 ? float3(0, 0, 1) : float3(1, 0, 0);
    float3 T  = normalize(cross(up, N));
    float3 B  = cross(N, T);

    float ao = 0.0;
    for (int i = 0; i < 4; i++) {
        uint   s        = pcg(seed ^ uint(i) * 0x5851F42Du);
        float  xi0      = randF(s);
        float  xi1      = randF(pcg(s));
        float  phi      = 2.0 * M_PI_F * xi0;
        float  cosTheta = sqrt(xi1);
        float  sinTheta = sqrt(1.0 - xi1);
        float3 aoDir    = normalize(T * (sinTheta * cos(phi))
                                  + B * (sinTheta * sin(phi))
                                  + N *  cosTheta);
        ray aoRay;
        aoRay.origin       = hitPt + N * 5e-4;
        aoRay.direction    = aoDir;
        aoRay.min_distance = 1e-3;
        aoRay.max_distance = aoRadius;
        ao += makeIntersector().intersect(aoRay, accel, 0xFF).type
              == intersection_type::none ? 1.0 : 0.0;
    }
    return ao * 0.25;  // average
}

// ─────────────────────────────────────────────────────────────────────────────
// Barycentric normal interpolation
// ─────────────────────────────────────────────────────────────────────────────

static float3 interpolateNormal(
    uint primID, float2 bary,
    device float3 *normals, device uint *indices,
    uint indexOffset, float4x4 normalMatrix)
{
    uint   base  = indexOffset + primID * 3;
    uint   i0    = indices[base + 0];
    uint   i1    = indices[base + 1];
    uint   i2    = indices[base + 2];
    float3 bc    = float3(1.0 - bary.x - bary.y, bary.x, bary.y);
    float3 localN = bc.x * normals[i0] + bc.y * normals[i1] + bc.z * normals[i2];
    return normalize((normalMatrix * float4(normalize(localN), 0.0)).xyz);
}

// ─────────────────────────────────────────────────────────────────────────────
// Jewel shading — multi-light PBR + clearcoat + IBL (metals / opaque jewellery)
// ─────────────────────────────────────────────────────────────────────────────

static float3 shadeJewel(
    float3 hitPt, float3 N, float3 V,
    constant Uniforms &u,
    device ModelInstanceData &mi,
    instance_acceleration_structure accel,
    uint seed,
    texture2d<float, access::sample> envTex)
{
    float3 baseColor = mi.baseColorMetallic.xyz;
    float  metallic  = mi.baseColorMetallic.w;
    float  roughness = mi.roughnessIor.x;
    float  ior       = mi.roughnessIor.y;
    float  clearcoat = mi.clearcoatParams.x;
    float  ccRough   = max(mi.clearcoatParams.y, 0.02);
    float  iblScale  = u.envParams.x;

    float  f0d = (ior - 1.0) / (ior + 1.0);
    float3 F0  = mix(float3(f0d * f0d), baseColor, metallic);
    float3 diffAlbedo = baseColor * (1.0 - metallic);
    const float3 F0cc = float3(0.04);

    float3 color = float3(0.0);

    float3 lightDirs[3] = {
        normalize(-u.lightDirIntensity.xyz),
        normalize(-u.fillLightDirIntensity.xyz),
        normalize(-u.rimLightDirIntensity.xyz)
    };
    float3 lightColors[3] = {
        u.lightColor.xyz     * u.lightDirIntensity.w,
        u.fillLightColor.xyz * u.fillLightDirIntensity.w,
        u.rimLightColor.xyz  * u.rimLightDirIntensity.w
    };

    for (int li = 0; li < 3; li++) {
        float3 L    = lightDirs[li];
        float  NdotL = max(dot(N, L), 0.0);
        if (NdotL <= 0.0) continue;
        float3 lightC = lightColors[li];
        float3 H      = normalize(V + L);
        float  VdotH  = max(dot(V, H), 0.0);
        float3 F      = fresnelSchlick(VdotH, F0);
        float3 spec   = cookTorrance(N, V, L, F0, roughness, lightC);
        float3 kD     = (1.0 - F) * (1.0 - metallic);
        float3 diff   = kD * diffAlbedo * lightC * NdotL / M_PI_F;
        if (clearcoat > 0.0) {
            float3 Fcc    = fresnelSchlick(VdotH, F0cc);
            float3 ccMask = clearcoat * Fcc;
            spec         *= (1.0 - ccMask);
            diff         *= (1.0 - ccMask);
            color        += clearcoat * cookTorrance(N, V, L, F0cc, ccRough, lightC);
        }
        color += spec + diff;
    }

    float ao = computeAO(hitPt, N, 0.04, accel, pcg(pcg(seed)));

    {
        float3 H_s   = sampleGGX(seed, roughness, N);
        float3 L_s   = reflect(-V, H_s);
        float  NdotL = max(dot(N, L_s), 0.0);
        float  NdotV = max(dot(N, V),   1e-4);
        float  NdotH = max(dot(N, H_s), 1e-4);
        float  VdotH = max(dot(V, H_s), 0.0);
        float3 F     = fresnelSchlick(VdotH, F0);
        float  G     = geometrySmith(NdotV, NdotL, roughness);
        float3 weight = F * G * VdotH / (NdotV * NdotH + 1e-4);
        color += weight * envRadiance(L_s, envTex) * iblScale;
    }
    {
        float3 a0 = envRadiance(N,                                        envTex);
        float3 a1 = envRadiance(normalize(N + float3( 0.57, 0.0,  0.57)), envTex);
        float3 a2 = envRadiance(normalize(N + float3(-0.57, 0.0, -0.57)), envTex);
        float3 ambient = (a0 + a1 + a2) * (1.0 / 3.0);
        float3 Famb = fresnelSchlick(max(dot(N, V), 0.0), F0);
        float3 kD   = (1.0 - Famb) * (1.0 - metallic);
        color += kD * diffAlbedo * ambient * iblScale * 0.30 * ao;
    }
    if (clearcoat > 0.0) {
        float3 ccRefl = reflect(-V, N);
        float3 Fcc    = fresnelSchlick(max(dot(N, V), 0.0), F0cc);
        float3 ccIBL  = clearcoat * Fcc * envRadiance(ccRefl, envTex) * iblScale * (1.0 - ccRough * 0.65);
        color += ccIBL * ao;
    }

    // ── Micro-flake glitter ───────────────────────────────────────────────────
    // Two layers mimic real polished metal:
    //   Fine  — dense (35 % coverage), moderate tilt, medium sharpness.
    //           These are the many small glints across the whole surface.
    //   Coarse — sparse (5 % coverage), wide tilt, mirror-sharp.
    //           Rare but very intense hot-spots, like a ring catching sunlight.
    // hitPt seeds the hash so sparkles are surface-fixed and accumulate cleanly.
    {
        float3 up_ = abs(N.z) < 0.999 ? float3(0, 0, 1) : float3(1, 0, 0);
        float3 T_  = normalize(cross(up_, N));
        float3 B_  = cross(N, T_);

        // — Fine layer —
        float3 fp1 = hitPt * 520.0;
        float3 h1  = fract(sin(float3(
            dot(fp1, float3(127.1, 311.7,  74.7)),
            dot(fp1, float3(269.5, 183.3, 246.1)),
            dot(fp1, float3( 13.5, 271.9, 124.6)))) * 43758.5453);
        if (h1.z < 0.65) {                          // 65 % coverage
            float2 tilt1 = (h1.xy * 2.0 - 1.0) * 0.40;
            float3 mN1   = normalize(N + T_ * tilt1.x + B_ * tilt1.y);
            for (int li = 0; li < 3; li++) {
                float ndh = max(dot(mN1, normalize(V + lightDirs[li])), 0.0);
                color += lightColors[li] * pow(ndh, 500.0) * 5.0;
            }
        }

        // — Coarse layer (intense flashes) —
        float3 fp2 = hitPt * 180.0;
        float3 h2  = fract(sin(float3(
            dot(fp2, float3(269.5, 183.3, 246.1)),
            dot(fp2, float3( 13.5, 271.9, 124.6)),
            dot(fp2, float3(127.1, 311.7,  74.7)))) * 43758.5453);
        if (h2.z > 0.95) {                          // 5 % coverage
            float2 tilt2 = (h2.xy * 2.0 - 1.0) * 0.55;
            float3 mN2   = normalize(N + T_ * tilt2.x + B_ * tilt2.y);
            for (int li = 0; li < 3; li++) {
                float ndh = max(dot(mN2, normalize(V + lightDirs[li])), 0.0);
                color += lightColors[li] * pow(ndh, 1500.0) * 18.0;
            }
        }
    }

    return color;
}

// ─────────────────────────────────────────────────────────────────────────────
// Gemstone shading — per-facet mirror reflection + refraction/TIR/Beer-Lambert
//
// Key insight: a polished gem facet is a near-perfect mirror.
// Using the exact reflect(-V,N) direction (zero variance) gives each facet a
// distinct, sharp environment colour — the "every facet has its own hue" look
// that real cut stones show. GGX spread is then blended on top for micro-gloss.
//
// Pipeline:
//   1. Fresnel split (reflected vs refracted fraction)
//   2. Reflected:
//        a. Mirror IBL: reflect(-V,N) → skyRadiance  (zero noise, sharp per-facet)
//        b. Glossy IBL: GGX-perturbed sample × roughness blend
//        c. Pinpoint studio sparkles (very low roughness)
//   3. Transmitted: Snell refraction → back-face hit
//        a. Exit: Beer-Lambert absorption + spectral dispersion (diamond)
//        b. TIR:  one internal bounce, then exit or env sample
//   4. Subtle AO at prong/setting contact
// ─────────────────────────────────────────────────────────────────────────────

static float3 shadeGemstone(
    float3 hitPt, float3 N, float3 V,
    constant Uniforms &u,
    device ModelInstanceData &mi,
    uint instID,
    device float3 *modelNormals,
    device uint   *modelIndices,
    device ModelInstanceData *instances,
    instance_acceleration_structure accel,
    uint seed,
    texture2d<float, access::sample> envTex)
{
    float  ior      = mi.roughnessIor.y;
    float  rough    = mi.roughnessIor.x;          // 0.02–0.08 for polished gems
    float3 gemColor = mi.baseColorMetallic.xyz;
    float  iblScale = u.envParams.x;

    float  f0d = (ior - 1.0) / (ior + 1.0);
    float3 F0  = float3(f0d * f0d);

    float cosV   = max(dot(N, V), 0.0);
    float fresnel = fresnelSchlick(cosV, F0).x;

    float3 lightDirs[3] = {
        normalize(-u.lightDirIntensity.xyz),
        normalize(-u.fillLightDirIntensity.xyz),
        normalize(-u.rimLightDirIntensity.xyz)
    };
    float3 lightColors[3] = {
        u.lightColor.xyz     * u.lightDirIntensity.w,
        u.fillLightColor.xyz * u.fillLightDirIntensity.w,
        u.rimLightColor.xyz  * u.rimLightDirIntensity.w
    };

    // ── 1. Reflected component ────────────────────────────────────────────────
    float3 reflColor = float3(0);

    // a) Mirror IBL — exact reflect direction, high-contrast gem environment.
    //    For colored stones the reflection carries a subtle body-color tint:
    //    light hitting the surface travels a tiny sub-surface path before
    //    scattering back, picking up the gem's selective absorption.
    {
        float3 mirrorDir  = reflect(-V, N);
        float3 Fmirror    = fresnelSchlick(cosV, F0);
        float  mirrorW    = 1.0 - rough * rough;
        // Thin surface-layer tint — 8% path equivalent gives faint body color
        float3 surfaceSigma = max(float3(0), -log(clamp(gemColor, 0.02, 1.0)));
        float3 surfaceTint  = exp(-surfaceSigma * 0.008 * 22.0);
        float mirrorScale = (ior > 2.0) ? 3.2 : 2.2;
        reflColor += Fmirror * gemEnv(mirrorDir, envTex) * surfaceTint * iblScale * mirrorW * mirrorScale;
    }

    // b) Glossy IBL omitted — weight = rough² ≈ 0.0004 for gems (negligible),
    //    and the stochastic GGX sample is the primary noise source.
    //    The mirror term (a) handles all meaningful IBL for polished stones.

    // c) Pinpoint studio sparkles — roughness clamped very low for tight glints.
    //    Each analytical light produces a tiny, intense highlight per facet.
    {
        float sparkRough = max(rough * 0.35, 0.015);
        for (int li = 0; li < 3; li++) {
            float3 L     = lightDirs[li];
            float  NdotL = max(dot(N, L), 0.0);
            if (NdotL <= 0.0) continue;
            reflColor += cookTorrance(N, V, L, F0, sparkRough, lightColors[li] * 3.5);
        }
    }

    // d) Glitter micro-facets — pixel-stable random mirror flakes.
    //    Diamond: dense, spectrally-dispersed (high IOR → more fire).
    //    Emerald: sparser, cooler, greener cast.
    {
        float density    = (ior > 2.0) ? 0.42 : 0.32;   // diamond wider spread = more glitters
        float brightness = (ior > 2.0) ? 14.0 : 9.0;
        float3 Fgli = fresnelSchlick(cosV, F0);
        reflColor += Fgli * computeGlitter(N, V, hitPt,
                                           lightDirs, lightColors,
                                           density, brightness, envTex);
    }

    // ── 2. Transmitted component — multi-bounce refraction (up to 5 bounces) ───
    //
    // Each bounce:
    //   • Tries to exit using Cauchy per-wavelength IOR (R/G/B refract at different angles)
    //     → produces the spectral dispersion "fire" on every exit attempt, not just the last
    //   • If TIR, reflects and continues; throughput decays by Fresnel each bounce
    //   • Beer-Lambert absorption accumulates over total path length
    //
    // This mirrors what iJewel3D / physical path tracers do with 12+ bounces
    // (we use 5 — sufficient for the dominant light paths in a cut gem).
    // ─────────────────────────────────────────────────────────────────────────────

    // Cauchy dispersion: n(λ) = ior + B/λ²  — 5 spectral bands (R, Y, G, C, B)
    // Diamond B = 0.038 (artistic exaggeration for vivid fire), emerald B = 0.008
    float  cauchyB  = (ior > 2.0) ? 0.038 : 0.008;
    // 5-wavelength spectral band: red, orange-yellow, green, cyan, blue
    float iorR = ior - cauchyB;          // red   (~700 nm)
    float iorY = ior - cauchyB * 0.5;   // yellow (~580 nm)
    float iorG = ior;                    // green  (~530 nm, reference)
    float iorC = ior + cauchyB * 0.5;   // cyan   (~490 nm)
    float iorB = ior + cauchyB;          // blue   (~450 nm)

    // Absorption coefficient from Beer-Lambert: sigma = -ln(gemColor)
    float3 sigma = max(float3(0), -log(clamp(gemColor, 0.02, 1.0)));

    float3 transColor  = float3(0);
    float3 throughput  = float3(1.0);   // energy remaining after each bounce
    float  totalPath   = 0.0;
    float3 curDir      = normalize(refract(-V, N, 1.0 / ior));
    float3 curOrigin   = hitPt - N * 5e-4;

    bool entryValid = dot(curDir, curDir) > 0.25;

    if (entryValid) {
        for (int bounce = 0; bounce < 5; bounce++) {

            // Early exit if energy is negligible
            if (max(throughput.r, max(throughput.g, throughput.b)) < 0.015) break;

            ray innerRay;
            innerRay.origin       = curOrigin;
            innerRay.direction    = curDir;
            innerRay.min_distance = 1e-3;
            innerRay.max_distance = 0.40;

            auto innerHit = makeIntersector().intersect(innerRay, accel, 0xFF);

            if (innerHit.type == intersection_type::none) {
                // Ray escaped through an open mesh or very thin sliver
                transColor += throughput * gemEnv(curDir, envTex) * exp(-sigma * totalPath * 22.0);
                break;
            }
            if (innerHit.instance_id != instID) {
                // Hit floor or another model — treat as dark background
                transColor += throughput * gemEnv(curDir, envTex) * 0.3
                            * exp(-sigma * totalPath * 22.0);
                break;
            }

            // ── Hit own face ──────────────────────────────────────────────────
            float3 faceHitPt = innerRay.origin + innerRay.direction * innerHit.distance;
            totalPath += innerHit.distance;

            float3 absorption = exp(-sigma * totalPath * 22.0);

            float3 faceN = interpolateNormal(
                               innerHit.primitive_id,
                               innerHit.triangle_barycentric_coord,
                               modelNormals, modelIndices,
                               mi.indexOffset, mi.normalMatrix);
            if (dot(faceN, curDir) < 0.0) faceN = -faceN;  // point toward interior

            float cosI  = abs(dot(curDir, -faceN));
            float Fface = fresnelSchlick(cosI, F0).x;

            // ── Try spectral exit — 5 wavelength bands ───────────────────────
            float3 exitR_ = refract(curDir, -faceN, iorR);
            float3 exitY_ = refract(curDir, -faceN, iorY);
            float3 exitG_ = refract(curDir, -faceN, iorG);
            float3 exitC_ = refract(curDir, -faceN, iorC);
            float3 exitB_ = refract(curDir, -faceN, iorB);

            bool canR = dot(exitR_, exitR_) > 0.25;
            bool canY = dot(exitY_, exitY_) > 0.25;
            bool canG = dot(exitG_, exitG_) > 0.25;
            bool canC = dot(exitC_, exitC_) > 0.25;
            bool canB = dot(exitB_, exitB_) > 0.25;

            float3 tirDir   = normalize(reflect(curDir, -faceN));
            float3 tirColor = gemEnv(tirDir, envTex);

            // Sample env for each band, fall back to TIR colour if total internal reflection
            float eR = canR ? gemEnv(normalize(exitR_), envTex).r : tirColor.r;
            float eY = canY ? dot(gemEnv(normalize(exitY_), envTex), float3(0.7, 0.6, 0.0)) : dot(tirColor, float3(0.7, 0.6, 0.0));
            float eG = canG ? gemEnv(normalize(exitG_), envTex).g : tirColor.g;
            float eC = canC ? dot(gemEnv(normalize(exitC_), envTex), float3(0.0, 0.6, 0.7)) : dot(tirColor, float3(0.0, 0.6, 0.7));
            float eB = canB ? gemEnv(normalize(exitB_), envTex).b : tirColor.b;

            // Composite 5 bands → RGB (CIE-like weights, energy-conserving)
            float3 exitColor;
            exitColor.r = (eR + eY * 0.5) / 1.5;
            exitColor.g = (eY * 0.3 + eG + eC * 0.3) / 1.6;
            exitColor.b = (eC * 0.5 + eB) / 1.5;

            // Transmitted fraction this bounce
            transColor += throughput * absorption * (1.0 - Fface) * exitColor;

            // Reflected fraction continues bouncing
            throughput *= Fface * absorption;
            curDir      = tirDir;
            curOrigin   = faceHitPt - faceN * 5e-4;
        }

        // Diamond needs a brightness lift: gemEnv squares env values for fire contrast,
        // which darkens transmission by ~2x. Compensate here so diamonds read as
        // bright white/colourful rather than murky. Emerald is unaffected (body colour
        // absorbs most transmission anyway).
        float transScale = (ior > 2.0) ? 2.4 : 1.0;
        transColor *= iblScale * transScale;
    }

    // ── 3. Combine reflected + transmitted via entry Fresnel ─────────────────
    // AO removed from gemstones: the binary 0/1 AO sample causes visible noise
    // on bright mirror reflections before temporal accumulation converges.
    // Gems sit in metal settings — contact darkening comes from the metal AO.
    return fresnel * reflColor + (1.0 - fresnel) * transColor;
}

// ─────────────────────────────────────────────────────────────────────────────
// Main kernel
// ─────────────────────────────────────────────────────────────────────────────

kernel void rayTracingKernel(
    uint2                                  tid          [[thread_position_in_grid]],
    constant Uniforms                     &u            [[buffer(0)]],
    instance_acceleration_structure        accel        [[buffer(1)]],
    device float3                         *modelNormals [[buffer(2)]],
    device uint                           *modelIndices [[buffer(3)]],
    device ModelInstanceData              *instances    [[buffer(4)]],
    texture2d<float, access::write>        outTex       [[texture(0)]],
    texture2d<float, access::read_write>   accTex       [[texture(1)]],
    texture2d<float, access::sample>       envTex       [[texture(2)]])
{
    if (tid.x >= u.width || tid.y >= u.height) return;

    uint seed = pcg(pcg(tid.x + 1u) ^ pcg(tid.y * 7919u + 1u))
              ^ pcg(u.frameIndex * 6271u);

    // ── Camera ray ───────────────────────────────────────────────────────────
    float2 pixel  = float2(tid) + 0.5;
    float2 ndc    = pixel / float2(u.width, u.height) * 2.0 - 1.0;
    float  aspect = float(u.width) / float(u.height);
    float  tanH   = u.cameraOrigin.w;

    float3 camPos = u.cameraOrigin.xyz;
    float3 fwd    = u.cameraForward.xyz;
    float3 right  = u.cameraRight.xyz;
    float3 up     = u.cameraUp.xyz;

    float3 rayDir = normalize(fwd + ndc.x * aspect * tanH * right - ndc.y * tanH * up);

    ray primary;
    primary.origin       = camPos;
    primary.direction    = rayDir;
    primary.min_distance = 1e-3;
    primary.max_distance = INFINITY;

    // ── Primary intersection ─────────────────────────────────────────────────
    auto hit = makeIntersector().intersect(primary, accel, 0xFF);

    float3 color = float3(0.0);
    float  gemFlag = 0.0;   // 1.0 for gemstone pixels — used to gate bloom

    if (hit.type == intersection_type::none) {
        color = skyBlue(rayDir);

    } else if (hit.instance_id < u.modelCount) {
        // ── Model hit (jewel or gemstone) ────────────────────────────────────
        device ModelInstanceData &mi = instances[hit.instance_id];
        float3 hitPt = primary.origin + primary.direction * hit.distance;
        float3 N     = interpolateNormal(hit.primitive_id,
                                          hit.triangle_barycentric_coord,
                                          modelNormals, modelIndices,
                                          mi.indexOffset, mi.normalMatrix);
        if (dot(N, -rayDir) < 0.0) N = -N;

        if (mi.isStone) {
            color   = shadeGemstone(hitPt, N, -rayDir, u, mi,
                                    hit.instance_id,
                                    modelNormals, modelIndices, instances,
                                    accel, seed, envTex);
            gemFlag = 1.0;
        } else {
            color   = shadeJewel(hitPt, N, -rayDir, u, mi, accel, seed, envTex);
            gemFlag = 0.3;   // metal — distinct from sky (0.0) for glitter post-process
        }

    } else {
        // ── Floor — physically correct rough surface ──────────────────────────
        // Each frame casts one GGX-scattered ray. The direction changes every frame
        // (different seed). Temporal accumulation averages them — after N frames the
        // floor reflection looks exactly like N scattered rays, noise-free.
        // roughness 0.0 = mirror, 0.45 = satin table, 1.0 = fully diffuse.
        const float floorRough = 0.45;

        float3 hitPt    = primary.origin + primary.direction * hit.distance;
        float3 N        = float3(0, 0, 1);

        // Floor disabled or ray arrived from below — pass through and find the ring.
        if (u.floorEnabled == 0 || dot(rayDir, N) > 0.0) {
            ray passRay;
            passRay.origin       = hitPt + rayDir * 1e-3;
            passRay.direction    = rayDir;
            passRay.min_distance = 1e-4;
            passRay.max_distance = INFINITY;
            auto passHit = makeIntersector().intersect(passRay, accel, 0xFF);
            if (passHit.type != intersection_type::none && passHit.instance_id < u.modelCount) {
                device ModelInstanceData &pmi = instances[passHit.instance_id];
                float3 pPt = passRay.origin + passRay.direction * passHit.distance;
                float3 pN  = interpolateNormal(passHit.primitive_id,
                                               passHit.triangle_barycentric_coord,
                                               modelNormals, modelIndices,
                                               pmi.indexOffset, pmi.normalMatrix);
                if (dot(pN, -rayDir) < 0.0) pN = -pN;

                // Mirror the shading frame into the upper hemisphere when
                // the ray came from below (rayDir.z > 0). All studio lights
                // have z > 0, so bottom-facing normals would receive no
                // direct light and sample the dark env-map bottom. Mirroring
                // N.z and V.z preserves every dot-product ratio while keeping
                // the frame in the lit upper hemisphere.
                float3 shadingN = pN;
                float3 shadingV = -rayDir;
                if (rayDir.z > 0.0) {
                    shadingN.z = abs(shadingN.z);
                    shadingV.z = abs(shadingV.z);
                }

                if (pmi.isStone) {
                    color   = shadeGemstone(pPt, shadingN, shadingV, u, pmi,
                                            passHit.instance_id,
                                            modelNormals, modelIndices, instances,
                                            accel, seed, envTex);
                    gemFlag = 1.0;
                } else {
                    color   = shadeJewel(pPt, shadingN, shadingV, u, pmi, accel, seed, envTex);
                    gemFlag = 0.3;   // metal seen through disabled floor
                }
            } else {
                color = skyBlue(rayDir);
            }
        } else {

        float3 V        = -rayDir;
        float  iblScale = u.envParams.x;

        float  unused;
        float3 albedo = floorSurface(hitPt, unused);

        // Diffuse + ambient so floor is visible even with reflection off
        float3 L      = normalize(-u.lightDirIntensity.xyz);
        float3 lightC = u.lightColor.xyz * u.lightDirIntensity.w;
        float  NdotL  = max(dot(N, L), 0.0);
        float3 ambient = albedo * 0.25;
        float3 diffuse = ambient + albedo * lightC * NdotL * (1.0 / M_PI_F) * 0.15;

        // Contact AO — soft shadow where ring meets floor, always on.
        float ao = computeAO(hitPt, N, 0.18, accel, pcg(seed ^ 0xDEADBEEFu));
        ao = pow(ao, 2.5);

        // 4 GGX-scattered rays averaged per frame — temporal accumulation
        // converges 4× faster (noise ∝ 1/√(frames × samples)).
        float3 reflColor = float3(0.0);
        int    reflCount = 0;
        for (int si = 0; si < 4; si++) {
            uint   s_i     = pcg(seed ^ uint(si) * 0x9E3779B9u ^ 0xA5A5A5A5u);
            float3 H_refl  = sampleGGX(s_i, floorRough, N);
            float3 reflDir = reflect(rayDir, H_refl);
            if (dot(reflDir, N) <= 0.0) continue;

            float3 sampleColor = skyBlue(reflDir) * iblScale;  // default: sky

            // Only cast a ray (and shade the ring) when reflection is enabled
            if (u.floorReflection == 1) {
                ray reflRay;
                reflRay.origin       = hitPt + N * 1e-3;
                reflRay.direction    = normalize(reflDir);
                reflRay.min_distance = 1e-3;
                reflRay.max_distance = INFINITY;

                auto reflHit = makeIntersector().intersect(reflRay, accel, 0xFF);
                if (reflHit.type != intersection_type::none && reflHit.instance_id < u.modelCount) {
                    device ModelInstanceData &rmi = instances[reflHit.instance_id];
                    float3 rPt = reflRay.origin + reflRay.direction * reflHit.distance;
                    float3 rN  = interpolateNormal(reflHit.primitive_id,
                                                   reflHit.triangle_barycentric_coord,
                                                   modelNormals, modelIndices,
                                                   rmi.indexOffset, rmi.normalMatrix);
                    if (dot(rN, -reflDir) < 0.0) rN = -rN;
                    if (rmi.isStone) {
                        sampleColor = shadeGemstone(rPt, rN, -reflDir, u, rmi,
                                                    reflHit.instance_id,
                                                    modelNormals, modelIndices, instances,
                                                    accel, pcg(s_i), envTex);
                    } else {
                        sampleColor = shadeJewel(rPt, rN, -reflDir, u, rmi,
                                                 accel, pcg(s_i), envTex);
                    }
                }
            }
            reflColor += sampleColor;
            reflCount++;
        }
        reflColor = reflCount > 0 ? reflColor / float(reflCount) : skyBlue(N) * iblScale;

        float cosTheta = max(dot(N, V), 0.0);
        float F = 0.04 + 0.96 * pow(1.0 - cosTheta, 5.0);
        F = clamp(F, 0.30, 0.75);
        // Apply AO to entire output — floor albedo is near-black so diffuse alone
        // is invisible; AO must dim the reflection too to be noticeable.
        color = (diffuse + reflColor * F) * ao;
        } // end floor-enabled else
    }

    // ── Temporal accumulation ─────────────────────────────────────────────────
    // Alpha encodes pixel type for post-processing:
    //   0.0 = sky / metal    (no bloom, no floor reflection blend)
    //   0.5 = floor          (display pass blends in blurred floorReflTex)
    //   1.0 = gemstone       (bloom applied)
    float  w   = 1.0 / float(u.frameIndex + 1);
    float4 prev = accTex.read(tid);
    float4 acc  = mix(prev, float4(color, gemFlag), w);
    accTex.write(acc, tid);
    outTex.write(acc, tid);
}
