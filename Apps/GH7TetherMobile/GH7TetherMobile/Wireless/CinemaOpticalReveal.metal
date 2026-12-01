#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

[[stitchable]] half4 cinemaOpticalReveal(float2 position, half4 color, float2 size,
                                         float progress, float peakGamma, float peakSat) {
    float t = clamp(progress, 0.0, 1.0);
    if (t >= 0.999) return color;
    if (t <= 0.001 || color.a <= 0.0h) return half4(0.0h, 0.0h, 0.0h, color.a);

    float2 uv = position / max(size, float2(1.0)) - float2(0.5, 0.48);
    float distance = length(uv * float2(1.0, 1.08)) * 2.0;
    float irisEase = 1.0 - pow(1.0 - t, 3.0);
    float waveFront = mix(-0.15, 1.60, irisEase);
    // Reverse the mask, keeping smoothstep's edges in ascending order.
    float radialMask = 1.0 - smoothstep(waveFront - 0.15, waveFront + 0.55, distance);
    float globalLift = smoothstep(0.0, 0.88, t);
    float localT = clamp(radialMask * globalLift * 0.82 + smoothstep(0.52, 1.0, t) * 0.55, 0.0, 1.0);
    float gamma = mix(peakGamma, 1.0, smoothstep(0.06, 0.94, localT));
    float exposure = pow(smoothstep(0.0, 0.84, localT), 1.25);

    float alpha = float(color.a);
    float3 rgb = max(float3(color.rgb) / alpha, float3(0.0));
    float3 revealed = pow(rgb, float3(gamma)) * exposure;
    float satBoost = 1.0 + (peakSat - 1.0) * sin(localT * M_PI_F) * (1.0 - smoothstep(0.68, 1.0, t));
    float luma = dot(revealed, float3(0.2126, 0.7152, 0.0722));
    revealed = mix(float3(luma), revealed, satBoost);
    return half4(half3(clamp(revealed, 0.0, 1.0) * alpha), color.a);
}
