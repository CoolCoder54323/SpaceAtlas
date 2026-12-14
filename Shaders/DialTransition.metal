#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// Advance 0...1 as the overview falls inward, then 1...2 as the map opens.
[[ stitchable ]] half4 dialTransition(float2 position, SwiftUI::Layer overview,
                                      float4 bounds, float2 anchor, float phase) {
    float2 size = bounds.zw;
    float2 center = size * anchor;
    float reach = length(max(center, size - center));
    float2 delta = (position - bounds.xy - center) / reach;
    float r = length(delta);
    float pull = smoothstep(0.0f, 1.0f, phase);
    float opening = smoothstep(1.0f, 2.0f, phase);
    float edge = 1.14f * opening;
    float cover = 1.0f - smoothstep(0.0f, 0.105f, edge - r);
    if (cover < 0.001f) return half4(0);

    float3 color = float3(0.004f, 0.008f, 0.021f);
    if (phase < 1.0f) {
        // Inverse radial flow. Inner orbits wind faster and cross the horizon first.
        float angle = -pull * (0.22f + 1.55f / (r + 0.16f));
        float c = cos(angle), s = sin(angle);
        float2 ray = float2(c * delta.x - s * delta.y, s * delta.x + c * delta.y);
        float radius = sqrt(r * r + 0.24f * powr(pull, 5.0f)) / max(0.01f, 1.0f - pull * pull);
        float2 samplePoint = center + reach * ray * (radius / max(0.00001f, r));
        float2 margin = min(samplePoint, size - samplePoint);
        float feather = smoothstep(0.0f, 0.5f + 0.19f * reach * pull, min(margin.x, margin.y));
        float horizon = 0.095f * sin(M_PI_F * pull);
        float light = smoothstep(horizon, horizon + 0.045f * pull + 0.0001f, r);
        float3 source = float3(overview.sample(bounds.xy + clamp(samplePoint, 0.0f, size)).rgb);
        color = mix(color, source, light * feather * (1.0f - smoothstep(0.58f, 1.0f, pull)));
    }

    // A thin bright rim and a wider, cooler band trace the rotating disk.
    float ring = 0.105f * sin(M_PI_F * pull) + 0.012f * pull + max(0.0f, edge - 0.046f);
    float dist = abs(r - ring);
    float energy = smoothstep(0.0f, 0.34f, phase) * (1.0f - smoothstep(1.0f, 1.72f, phase));
    float azimuth = atan2(delta.y, delta.x);
    float arms = 0.5f + 0.5f * cos(3.0f * azimuth - 15.0f * phase + 21.0f * log(1.0f + 8.0f * r));
    float glint = 0.5f + 0.5f * sin(azimuth - 9.0f * phase);
    color += energy * (float3(1.0f, 0.87f, 0.62f) * exp(-dist * 560.0f)
                     + float3(1.0f, 0.47f, 0.16f) * (0.22f + glint) * exp(-dist * 95.0f)
                     + float3(0.14f, 0.38f, 0.94f) * arms * exp(-dist * 20.0f) * smoothstep(ring - 0.02f, ring, r));
    return half4(half3(color), 1.0h) * half(cover);
}
