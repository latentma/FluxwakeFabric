#include <metal_stdlib>
using namespace metal;

// p at integer times, u at half times. Each velocity belongs to its
// lower-index cell, including the periodic face between the last and first.
struct Grid {
    uint n, depth, origin, distributed;
    float4 center;
    float4 source;
    uint reset, rebuild, restore, pad;
};
constant float courant = .36f;

inline float3 location(uint3 q, constant Grid& g) {
    return (float3(q) + .5f) / float3(g.n, g.n, g.n * 3 / 2);
}
inline float norm2(float3 d) {
    d.z *= 1.5f;
    return dot(d,d);
}
inline bool solid(uint3 q, constant Grid& g) {
    return norm2(location(q,g) - g.center.xyz) < g.center.w * g.center.w;
}
inline float pulse(float3 a, float3 b) {
    return exp(-norm2(a-b) / (2.f * .083f * .083f));
}
kernel void prepareField(device float* p, device float4* v, device uchar* mask,
                         device float* low, constant Grid& g, uint i [[thread_position_in_grid]]) {
    uint n = g.n, plane = n*n;
    uint3 c(i%n, i/n%n, g.origin+i/plane);
    float3 x = location(c,g);
    if (g.rebuild) {
        bool wall = solid(c,g);
        bool a = wall || solid(uint3((c.x+1)%n,c.y,c.z),g);
        bool b = wall || solid(uint3(c.x,(c.y+1)%n,c.z),g);
        bool d = wall || solid(uint3(c.x,c.y,(c.z+1)%(n*3/2)),g);
        mask[i] = uchar(a | (b<<1) | (d<<2) | (wall<<3));
    }
    uchar m = mask[i];
    if (g.reset) {
        p[i] = pulse(x,float3(.5f,.5f,.275f)) - .7f*pulse(x,float3(.5f,.5f,.725f));
        v[i] = 0.f;
    }
    if (!g.restore) {
        if (g.source.w != 0) p[i] += g.source.w * pulse(x,g.source.xyz);
        if (m & 8) p[i] = 0.f;
        float4 w = v[i];
        v[i] = float4((m&1) ? 0.f : w.x, (m&2) ? 0.f : w.y, (m&4) ? 0.f : w.z, 0.f);
    }
    if (i < plane) low[i] = p[i];
}

kernel void velocities(device const float* p, device float4* v, device const uchar* mask,
                       device float* high, constant Grid& g, device const float* fromNext,
                       uint i [[thread_position_in_grid]]) {
    uint n=g.n, plane=n*n, k=i%plane;
    bool last = i >= plane*(g.depth-1);
    float right = last ? (g.distributed ? fromNext[k] : p[k]) : p[i+plane];
    float3 edge = float3(p[i+1-((i+1)%n == 0 ? n:0)],
                         p[i+n-(k+n>=plane ? plane:0)],right);
    float3 w = v[i].xyz - courant * (edge - p[i]);
    uchar m = mask[i];
    w = float3((m&1) ? 0.f : w.x,(m&2) ? 0.f : w.y,(m&4) ? 0.f : w.z);
    v[i] = float4(w,0.f);
    if (last) high[k] = w.z;
}

kernel void pressures(device float* p, device const float4* v, device const uchar* mask,
                      device float* low, constant Grid& g, device const float* fromPrevious,
                      uint i [[thread_position_in_grid]]) {
    uint n=g.n, plane=n*n;
    float back = i<plane ? (g.distributed ? fromPrevious[i] : v[i+plane*(g.depth-1)].z)
                         : v[i-plane].z;
    float3 diff = v[i].xyz - float3(v[i+(i%n==0?n:0)-1].x,
                                    v[i+(i%plane<n?plane:0)-n].y,back);
    float value = p[i] - courant * (diff.x + diff.y + diff.z);
    p[i] = value;
    if (i < plane) low[i] = value;
}

// Only the visualization is sampled down. The solver never reads this image.
kernel void visualize(device const float* p, device float* output, constant Grid& g,
                      uint i [[thread_position_in_grid]]) {
    uint s = g.n/48, x = (i%48)*s+s/2, y = (i/48%48)*s+s/2, z = (i/(48*48))*s+s/2;
    output[i] = p[x + g.n*(y + g.n*z)];
}
