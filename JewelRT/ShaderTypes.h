#pragma once
#include <simd/simd.h>

// Per-model instance data — PBR material + geometry buffer layout.
// One entry per model in the scene, indexed by hit.instance_id in the shader.
typedef struct {
    simd_float4      baseColorMetallic;  // xyz = linear base colour, w = metallic [0,1]
    simd_float4      roughnessIor;       // x = roughness, y = IOR (→ dielectric F0), zw unused
    simd_float4      clearcoatParams;    // x = strength, y = roughness, zw unused
    matrix_float4x4  normalMatrix;       // transpose(inverse(modelMatrix)) for this model
    uint32_t         indexOffset;        // first element in merged index buffer
    uint32_t         triCount;
    uint32_t         isStone;            // 0 = metal, 1 = gemstone
    uint32_t         pad;
} ModelInstanceData;

// Global per-frame uniforms — camera, lights, environment.
// Flat, 16-byte-aligned; safe to share between Swift and Metal.
typedef struct {
    // ── Camera ──────────────────────────────────────────────────────────────
    simd_float4 cameraOrigin;           // xyz = position,  w = tan(halfFovY)
    simd_float4 cameraForward;          // xyz = forward,   w = unused
    simd_float4 cameraRight;            // xyz = right,     w = unused
    simd_float4 cameraUp;               // xyz = up,        w = unused

    // ── Key light (main directional) ─────────────────────────────────────────
    simd_float4 lightDirIntensity;      // xyz = direction (world, un-negated), w = intensity
    simd_float4 lightColor;             // xyz = linear colour, w = unused

    // ── Fill light (soft secondary) ──────────────────────────────────────────
    simd_float4 fillLightDirIntensity;  // xyz = direction, w = intensity
    simd_float4 fillLightColor;

    // ── Rim light (back-edge highlight) ──────────────────────────────────────
    simd_float4 rimLightDirIntensity;   // xyz = direction, w = intensity
    simd_float4 rimLightColor;

    // ── Environment / HDR ────────────────────────────────────────────────────
    simd_float4 envParams;              // x = IBL scale,  y = exposure (EV stops)

    // ── Scalars ──────────────────────────────────────────────────────────────
    uint32_t width;
    uint32_t height;
    uint32_t frameIndex;
    uint32_t modelCount;               // number of model instances; floor = modelCount
    uint32_t floorReflection;          // 0 = off, 1 = on
    uint32_t floorEnabled;             // 0 = hidden, 1 = visible (default)
    uint32_t padding[2];
} Uniforms;
