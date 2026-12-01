#include <metal_stdlib>
using namespace metal;

constant uint scopeWidth = 640;
constant uint lumaLevels = 256;

kernel void waveformAccumulate(
    device const uchar4 *pixels [[buffer(0)]],
    device atomic_uint *counts [[buffer(1)]],
    constant uint &sampleWidth [[buffer(2)]],
    uint2 pixel [[thread_position_in_grid]]
) {
    const uchar4 argb = pixels[pixel.y * sampleWidth + pixel.x];
    const uint luma = (54u * argb.y + 183u * argb.z + 19u * argb.w) >> 8;
    atomic_fetch_add_explicit(&counts[luma * scopeWidth + pixel.x], 1u, memory_order_relaxed);
}

kernel void waveformResolve(
    device atomic_uint *counts [[buffer(0)]],
    device uchar *density [[buffer(1)]],
    device uchar4 *rgba [[buffer(2)]],
    device uint *levelTotals [[buffer(3)]],
    constant uint &sampleWidth [[buffer(4)]],
    uint2 point [[thread_position_in_grid]]
) {
    const uint column = point.x * sampleWidth / scopeWidth;
    const uint row = point.y * scopeWidth;
    const uint hits = atomic_load_explicit(&counts[row + column], memory_order_relaxed);
    const float intensity = clamp(log2(1.0f + float(hits) * 2.0f) / 8.5f, 0.0f, 1.0f);
    const uint signal = uint(round(intensity * 255.0f));
    density[row + point.x] = uchar(signal);

    const uint3 tint = point.y >= 253 ? uint3(255, 78, 68) : uint3(248, 250, 255);
    const uint flippedRow = (lumaLevels - 1u - point.y) * scopeWidth;
    rgba[flippedRow + point.x] = uchar4(uchar3((tint * signal + 127u) / 255u), 255);

    if (point.x == 0) {
        uint total = 0;
        for (uint x = 0; x < sampleWidth; ++x) {
            total += atomic_load_explicit(&counts[row + x], memory_order_relaxed);
        }
        levelTotals[point.y] = total;
    }
}
