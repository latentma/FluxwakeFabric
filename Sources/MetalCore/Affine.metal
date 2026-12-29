#include <metal_stdlib>
using namespace metal;

kernel void affine(device const float *x [[buffer(0)]],
                   device float *y [[buffer(1)]],
                   constant uint2 &shape [[buffer(2)]],
                   uint i [[thread_position_in_grid]]) {
    if (i < shape.x) y[i] = x[i] * 2.0f + 1.0f;
    // Exercise a byte-exact 1..3 B tail without reading or writing padding.
    if (i == 0 && shape.y) {
        device const uchar *inTail = reinterpret_cast<device const uchar *>(x + shape.x);
        device uchar *outTail = reinterpret_cast<device uchar *>(y + shape.x);
        for (uint j = 0; j < shape.y; ++j) outTail[j] = inTail[j] ^ 0xa5u;
    }
}
