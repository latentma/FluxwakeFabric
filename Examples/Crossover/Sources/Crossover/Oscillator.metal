#include <metal_stdlib>
using namespace metal;

// Unit mass. x'' = load - k*x - c*v - beta*x^3. All cases start from rest.
static inline float2 slope(float2 s, float4 p) {
    return float2(s.y, p.w - p.x*s.x - p.y*s.y - p.z*s.x*s.x*s.x);
}

kernel void sweep(device const float4 *params [[buffer(0)]],
                  device float4 *results [[buffer(1)]],
                  constant uint &steps [[buffer(2)]],
                  uint i [[thread_position_in_grid]]) {
    constexpr float h = 1.0f / 1024.0f;
    const float4 p = params[i];
    float2 s = 0.0f;
    float peak = 0.0f;
    float dissipated = 0.0f;
    for (uint step=0; step<steps; ++step) {
        float2 k1 = slope(s,p);
        float2 k2 = slope(s + (h*0.5f)*k1,p);
        float2 k3 = slope(s + (h*0.5f)*k2,p);
        float2 k4 = slope(s + h*k3,p);
        float v0 = s.y;
        s += (h / 6.0f) * (k1 + 2.0f*(k2+k3) + k4);
        peak = max(peak, abs(s.x));
        dissipated += (p.y*h*0.5f)*(v0*v0 + s.y*s.y);
    }
    results[i] = float4(s, peak, dissipated);
}
