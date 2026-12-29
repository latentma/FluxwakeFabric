#include <metal_stdlib>
using namespace metal;

// One writer per element. State persists across commands on the same device.
// args = {first element, patch length, patch base, scalar increment}.
kernel void accumulate(device float *state [[buffer(0)]],
                       device const float *delta [[buffer(1)]],
                       constant uint4 &args [[buffer(2)]],
                       device float *roi [[buffer(3)]],
                       constant uint2 &view [[buffer(4)]],
                       uint i [[thread_position_in_grid]]) {
    float change = float(args.w);
    if (i >= args.x && i - args.x < args.y)
        change += delta[args.z + (i - args.x)];
    float updated = state[i] + change;
    state[i] = updated;
    if (i >= view.x && i - view.x < view.y)
        roi[i - view.x] = updated;
}
