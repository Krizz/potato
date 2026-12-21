#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

constant float3 filmColors[] = {
    float3(0.95, 0.02, 0.06), float3(1.0, 0.35, 0.02), float3(1.0, 0.85, 0.1), float3(0.25, 1.0, 0.35),
    float3(0.0, 0.8, 1.0), float3(0.1, 0.35, 1.0), float3(0.3, 0.12, 0.85), float3(0.08, 0.04, 0.3),
};
constant float filmStops[] = { 0, 0.09, 0.18, 0.28, 0.4, 0.6, 0.8, 1 };

// Thin warm bands then a broad blue one, as light splits in a soap film; 0 is the inner edge.
static float3 film(float p) {
    p = saturate(p);
    for (int i = 1; i < 8; i++) {
        if (p <= filmStops[i]) {
            return mix(filmColors[i - 1], filmColors[i], (p - filmStops[i - 1]) / (filmStops[i] - filmStops[i - 1]));
        }
    }
    return filmColors[7];
}

static float wave(float a, float flow, float energy) {
    return 0.5 * sin(2 * a + 0.8 * flow)
         + 0.35 * sin(3 * a - 1.1 * flow + 1.7)
         + energy * 0.3 * sin(5 * a + 2.3 * flow + 0.6)
         + energy * energy * 0.2 * sin(7 * a - 3.1 * flow + 2.2);
}

/// flow and spin are phases the app accumulates, so speeding them up never makes the shape jump.
/// level: voice loudness 0–1; thinking and active: 0–1 blends between idle, listening and working.
[[ stitchable ]] half4 orb(float2 position, half4 color, float2 size, float time, float flow, float spin,
                          float level, float thinking, float active) {
    // The orb spans 80% of the view; the margin lets its glow fade out instead of hitting the edge.
    float2 uv = (position - size * 0.5) / (min(size.x, size.y) * 0.5) * 1.25;
    float r = length(uv);
    float a = atan2(uv.y, uv.x);

    float voice = max(level, 0.0);
    float energy = saturate(voice * 1.3 + 0.35 * thinking);
    float shape = wave(a + spin, flow, energy);
    float radius = 0.64 + 0.06 * level + (0.012 + 0.045 * energy) * shape;
    float width = (0.17 + 0.05 * energy) * (1 + 0.35 * sin(a + 0.6 * time + 1.3));
    float t = (r - radius) / width;

    // A sharp red inner edge fading out through the colors, with a little glow on both sides.
    float band = smoothstep(-0.04, 0.0, t) * smoothstep(1.2, 0.7, t) * (0.7 + 0.3 * exp(-4 * max(t, 0.0)));
    float3 light = film(t + 0.04 * sin(3 * a - time)) * band * 1.25;
    light += float3(0.9, 0.05, 0.25) * exp(8 * min(t, 0.0)) * 0.18 * step(t, 0.0);
    light += float3(0.15, 0.3, 1.0) * exp(-3 * max(t - 1, 0.0)) * 0.22 * step(1.0, t);

    float rim = 0.93 + 0.012 * energy * shape;
    float edge = exp(-pow((r - rim) / 0.02, 2));
    float haze = smoothstep(rim + 0.01, rim - 0.15, r) * smoothstep(radius, radius + 0.3, r);
    float fog = smoothstep(radius - 0.4, radius, r) * step(r, radius) * (0.7 + 0.3 * sin(2 * a - 0.7 * time));
    light += float3(0.3, 0.36, 0.95) * (0.22 * edge + 0.06 * haze) + float3(0.05, 0.05, 0.22) * fog;

    float sweep = pow(0.5 + 0.5 * cos(a - 1.25 * time), 3);
    light *= mix(1.0, 0.45 + 0.9 * sweep, thinking);
    light *= mix(0.3, 1.0, active) * (1 + 0.08 * sin(1.3 * time) * (1 - active)) * (0.92 + 0.25 * voice);

    light *= smoothstep(1.25, 1.05, r);
    return half4(half3(1 - exp(-light * 1.3)), 1);
}
