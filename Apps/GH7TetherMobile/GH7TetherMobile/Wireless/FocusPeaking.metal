#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

static float peakLuma(half4 color) {
    return dot(float3(color.rgb), float3(0.2126, 0.7152, 0.0722));
}

static half4 blendPeak(half4 base, float tl, float t, float tr, float l, float r,
                       float bl, float b, float br, float4 tint) {
    float dx = tr + 2.0 * r + br - tl - 2.0 * l - bl;
    float dy = bl + 2.0 * b + br - tl - 2.0 * t - tr;
    half energy = half(smoothstep(0.50, 1.18, length(float2(dx, dy))) * tint.a);
    return half4(mix(base.rgb, half3(tint.rgb) * base.a, energy), base.a);
}

[[ stitchable ]] half4 focusPeaking(float2 p, SwiftUI::Layer layer, float4 tint, float2 size) {
    float2 x = float2(size.x, 0.0);
    float2 y = float2(0.0, size.y);
    return blendPeak(layer.sample(p), peakLuma(layer.sample(p-x-y)), peakLuma(layer.sample(p-y)),
                     peakLuma(layer.sample(p+x-y)), peakLuma(layer.sample(p-x)), peakLuma(layer.sample(p+x)),
                     peakLuma(layer.sample(p-x+y)), peakLuma(layer.sample(p+y)), peakLuma(layer.sample(p+x+y)), tint);
}

// Offline readback uses the same Sobel kernel and blend as the SwiftUI layer.
kernel void focusPeakingSnapshot(texture2d<half, access::sample> input [[texture(0)]],
                                 texture2d<half, access::write> output [[texture(1)]],
                                 constant float4 &tint [[buffer(0)]],
                                 uint2 pixel [[thread_position_in_grid]]) {
    if (pixel.x >= output.get_width() || pixel.y >= output.get_height()) return;
    constexpr sampler sampling(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 pixelSize = 1.0 / float2(input.get_width(), input.get_height());
    float2 p = (float2(pixel) + 0.5) * pixelSize;
    float2 x = float2(pixelSize.x, 0.0);
    float2 y = float2(0.0, pixelSize.y);
    output.write(blendPeak(input.sample(sampling,p), peakLuma(input.sample(sampling,p-x-y)),
        peakLuma(input.sample(sampling,p-y)), peakLuma(input.sample(sampling,p+x-y)),
        peakLuma(input.sample(sampling,p-x)), peakLuma(input.sample(sampling,p+x)),
        peakLuma(input.sample(sampling,p-x+y)), peakLuma(input.sample(sampling,p+y)),
        peakLuma(input.sample(sampling,p+x+y)), tint), pixel);
}
