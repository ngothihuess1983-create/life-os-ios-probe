#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// Stationary fibres stay in paper space when a ticket is rotated.
[[ stitchable ]] half4 stock(float2 p, half4 ink) {
    float2 cell = floor(p * float2(1.35, 2.4));
    float grain = fract(52.982 * fract(dot(cell, float2(0.06711, 0.005837))));
    half fleck = half((grain - 0.5) * 0.034);
    return half4(clamp(ink.rgb + fleck * ink.a, half3(0), half3(ink.a)), ink.a);
}

// A finite wave packet. Displace the printed calendar and light the near slope.
[[ stitchable ]] half4 pool(float2 p, SwiftUI::Layer layer, float2 touch, float t) {
    float2 delta = p - touch;
    float radius = length(delta);
    float x = radius - t * 390.0;
    float envelope = exp(-x*x / 1720.0) * (1.0 - smoothstep(0.28, 1.12, t));
    float2 dir = delta / max(radius, 1.0);
    half4 c = layer.sample(p + dir * (3.6 * sin(x * 0.22) * envelope));
    half light = half(0.11 * envelope * cos(x * 0.22) * dot(dir, float2(-0.52, -0.85)));
    return half4(clamp(c.rgb + c.a * light, half3(0), half3(c.a)), c.a);
}
