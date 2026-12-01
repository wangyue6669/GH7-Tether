#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

struct GenieSample {
    float2 uv;
    float coverage;
};

static GenieSample genieSample(float2 position, float progress, float2 outlet, float4 rect, float feather) {
    float slide = smoothstep(0.0, 0.74, progress);
    float trail = smoothstep(0.36, 1.0, progress);
    float left = mix(outlet.x - 5.0, rect.x, slide);
    float right = mix(outlet.x + 5.0, rect.x + rect.z, trail);
    float u = clamp((position.x - left) / max(1.0, right - left), 0.0, 1.0);
    float pinch = smoothstep(0.47, 1.0, progress);
    float bend = (1.0 - pinch) * (0.5 - 0.5 * cos(M_PI_F * u));
    float neck = min(13.0, rect.w);
    float halfHeight = 0.5 * mix(neck, rect.w, smoothstep(0.0, 0.43, progress));
    float center = rect.y + rect.w * 0.5;
    float top = mix(center - halfHeight, outlet.y - neck * 0.5, bend);
    float bottom = mix(center + halfHeight, outlet.y + neck * 0.5, bend);
    float edge = min(min(position.x - left, right - position.x), min(position.y - top, bottom - position.y));
    float alpha = smoothstep(-feather, feather, edge) * smoothstep(0.001, 0.06, progress);
    return {float2(u, clamp((position.y - top) / max(1.0, bottom - top), 0.0, 1.0)), alpha};
}

[[ stitchable ]] half4 menuGenie(float2 position, SwiftUI::Layer layer, float2 size,
                                float progress, float anchorY, float outletX, float4 rect, float feather) {
    GenieSample sample = genieSample(position, progress, float2(outletX, clamp(anchorY, 0.0, 1.0) * size.y),
                                     rect, feather);
    if (sample.coverage <= 0.0) return half4(0.0);
    return layer.sample(rect.xy + sample.uv * rect.zw) * half(sample.coverage);
}

// The offscreen acceptance renderer uses the same inverse warp as the SwiftUI layer effect.
kernel void menuGenieSnapshot(texture2d<half, access::sample> input [[texture(0)]],
                              texture2d<half, access::write> output [[texture(1)]],
                              constant float4 &rect [[buffer(0)]],
                              constant float4 &parameters [[buffer(1)]],
                              uint2 pixel [[thread_position_in_grid]]) {
    if (pixel.x >= output.get_width() || pixel.y >= output.get_height()) return;
    float2 point = (float2(pixel) + 0.5) / parameters.w;
    GenieSample sample = genieSample(point, parameters.x, parameters.yz, rect, 0.5 / parameters.w);
    constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    output.write(sample.coverage <= 0.0 ? half4(0.0) :
                 input.sample(linearSampler, sample.uv) * half(sample.coverage), pixel);
}
