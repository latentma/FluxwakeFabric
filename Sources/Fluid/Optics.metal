#include <metal_stdlib>
using namespace metal;

// The renderer only reads the published FP32 field. The optical mapping below
// describes a visualization of signed pressure, not a second wave simulation.
struct Lens {
    float4 eye;     // w = tangent of half the vertical field of view
    float4 forward;
    float4 right;
    float4 up;
    float4 ball;    // xyz in display coordinates, w = radius
    float4 output;  // width, height, display gain, number of partitions
};

constant float3 extent = float3(1.5f, 1.0f, 1.0f);
constant float3 sun = float3(-.48f, .8f, .36f);
constant float3 aqua = float3(.05f, .92f, 1.f);
constant float3 violet = float3(.53f, .19f, 1.16f);
constant float3 amber = float3(1.6f, .43f, .048f);

vertex float4 volumeVertex(uint i [[vertex_id]]) {
    return float4(i == 1 ? 3.f : -1.f, i == 2 ? 3.f : -1.f, 0.f, 1.f);
}

inline float2 interval(float3 o, float3 d) {
    float3 inv = copysign(1.f / max(abs(d), float3(1.e-7f)), d);
    float3 a = (-extent - o) * inv, b = (extent - o) * inv;
    float3 nearP = min(a, b), farP = max(a, b);
    return float2(max(max(nearP.x, nearP.y), max(0.f,nearP.z)), min(min(farP.x,farP.y),farP.z));
}

inline float sphereHit(float3 o, float3 d, float4 ball) {
    float3 p = o - ball.xyz;
    float b = dot(d, p), h = b*b - (dot(p, p) - ball.w*ball.w);
    if (h <= 0.f || ball.w <= 0.f) return 1.e5f;
    float t = -b - sqrt(h);
    return t > .0001f ? t : 1.e5f;
}

inline float field(texture3d<float> volume, float3 point) {
    constexpr sampler s(coord::normalized, filter::linear, address::clamp_to_edge);
    // A horizontal ray travels along solver Z. X is the contiguous texture axis.
    float3 uvw = .5f + point.zyx * float3(.5f, .5f, 1.f/3.f);
    return volume.sample(s, uvw, level(0.f)).r;
}

inline float3 palette(float q) {
    float a = abs(q);
    float3 base = q < 0.f ? mix(aqua, violet, smoothstep(.06f,.34f,a))
                          : mix(float3(.09f,.64f,.99f), amber, smoothstep(.035f,.17f,a));
    return mix(base, float3(1.5f,1.4f,1.2f), .56f*smoothstep(.36f,1.1f,a));
}

inline float3 sky(float3 ray) {
    float horizon = exp(-5.f * abs(ray.y + .16f));
    return float3(.0017f,.0031f,.009f)
        + mix(float3(.009f,.028f,.055f), float3(.029f,.013f,.053f), saturate(.5f + .8f*ray.x)) * horizon;
}

// Shadow rays sample the same snapshot as the primary ray.
inline float visibility(texture3d<float> v, float3 p, constant Lens &l) {
    if (sphereHit(p, sun, l.ball) < 10.f) return .12f;
    float2 span = interval(p, sun);
    float ds = max(0.f, span.y - span.x) * .125f;
    float density = 0.f;
    for (int j = 0; j < 8; ++j)
        density += abs(field(v, p + sun * (span.x + (float(j)+.5f)*ds)));
    return exp(-3.5f * density * ds * l.output.z);
}

inline float3 integratePressure(texture3d<float> v, float3 o, float3 d, float limit,
                    float3 behind, constant Lens &l, bool secondary) {
    float2 span = interval(o, d);
    span.y = min(limit, span.y);
    if (span.y <= span.x) return behind;
    int count = secondary ? 30 : 84;
    float ds = (span.y - span.x) / float(count);
    float3 rgb = 0.f;
    float transmittance = 1.f, previous = 0.f, shade = 1.f;
    bool surface = false;
    for (int i = 0; i < count; ++i) {
        float t = span.x + (float(i) + .5f) * ds;
        float3 p = o + d*t;
        float q = field(v,p) * l.output.z;
        float a = abs(q);
        if (a > .007f) {
            float3 col = palette(q);
            // A lit isobar gives the front of the wave a readable silhouette.
            if (!secondary && !surface && i > 0 && a >= .12f && previous < .12f) {
                surface = true;
                float3 at = p - d * ds * saturate((a - .12f) / max(a - previous, 1.e-6f));
                float3 h = float3(1.f / 48.f,0.f,0.f);
                float3 grad = float3(field(v, at+h)-field(v, at-h),
                                     field(v, at+h.yxz)-field(v, at-h.yxz),
                                     field(v, at+h.zyx)-field(v, at-h.zyx));
                float3 n = -sign(q) * grad * rsqrt(dot(grad,grad) + 1.e-10f);
                float tr = visibility(v, at + .014f*n, l);
                float rim = pow(1.f - saturate(dot(n,-d)), 3.f);
                float glint = pow(saturate(dot(reflect(d,n),sun)), 38.f);
                shade = .44f + .56f * tr;
                rgb += transmittance * (col * (.11f + .30f*tr*saturate(dot(sun,n)))
                     + (.53f*rim + glint*tr)*mix(col, float3(1.f), .55f));
            }
            float a0 = a - .083f, a1 = a - .32f;
            float lines = .5f*exp(-3800.f*a0*a0) + .95f*exp(-850.f*a1*a1);
            float opacity = 1.f-exp(-ds*min(9.f, max(0.f,a-.012f)*5.3f));
            float source = opacity * (.6f + min(a, 1.5f)) + lines*ds;
            rgb += transmittance * shade * source * col;
            transmittance *= 1.f - opacity;
            if (transmittance < .014f) break;
        }
        previous = a;
    }
    return rgb + transmittance * behind;
}

inline float3 metalBall(float3 d, float3 n, float3 reflection, float tr) {
    float3 v = reflect(d,n);
    float edge = pow(1.f-saturate(dot(-d,n)), 3.f);
    float strip = exp(-95.f*abs(v.y-.43f));
    float highlight = pow(saturate(dot(v,sun)), 94.f);
    float3 tint = mix(aqua, violet, saturate(.5f+.8f*v.x));
    return float3(.018f,.035f,.062f) * (.5f+tr*saturate(dot(n,sun)))
         + tint * (.8f*strip + .52f*edge) + reflection * (.68f + edge)
         + float3(1.f,.88f,.75f) * highlight * tr * 3.f;
}

inline float3 stage(texture3d<float> v, float3 p, float3 d, constant Lens &l) {
    float2 a = abs(p.xz) - extent.xz;
    float dist = max(a.x,a.y);
    if (dist > 1.25f) return sky(d);
    // Ranks own equal slabs of solver Z. Use the same rank palette as the HUD.
    float ranks = clamp(l.output.w, 1.f, 4.f);
    float slab = (p.x + extent.x) * (ranks / (2.f * extent.x));
    float rank = clamp(floor(slab), 0.f, ranks - 1.f);
    float3 zone = rank < 1.f ? aqua : rank < 2.f ? violet
                : rank < 3.f ? amber : float3(1.32f, .13f, .53f);
    float2 cell = abs(fract(p.xz * 4.f + .5f)-.5f);
    float grid = 1.f-smoothstep(.002f,.019f,min(cell.x,cell.y));
    float border = exp(-155.f*abs(dist));
    float3 floorTint = float3(.004f,.012f,.025f) + zone*(.008f+.026f*grid+.7f*border);
    if (ranks > 1.f && abs(p.z) < 1.005f) {
        float nearest = clamp(round(slab), 1.f, ranks - 1.f);
        float split = abs(slab - nearest) * (2.f * extent.x / ranks);
        floorTint += float3(.5f,.79f,1.f) * (.55f*exp(-split*188.f)+.07f*exp(-split*30.f));
    }
    if (dist < .48f) {
        float tr = visibility(v,p,l);
        float3 bounce = d * float3(1.f,-1.f,1.f);
        float hit = sphereHit(p,bounce,l.ball);
        float3 farColor = sky(bounce);
        if (hit < 10.f) {
            float3 point = p + hit*bounce;
            float3 n = normalize(point-l.ball.xyz);
            farColor = metalBall(bounce,n,sky(reflect(bounce,n)),tr);
        }
        float3 mirror = integratePressure(v,p,bounce,hit,farColor,l,true);
        floorTint = floorTint * (.22f + .78f*tr) + mirror * (.23f+.44f*pow(1.f+d.y,4.f));
    }
    return mix(sky(d), floorTint, exp(-max(0.f,dist)*3.8f));
}

inline float boxLine(float3 p) {
    float3 q = abs(abs(p)-extent);
    return exp(-165.f * min(min(max(q.x,q.y),max(q.x,q.z)),max(q.y,q.z)));
}

fragment float4 volumePixel(float4 xy [[position]], texture3d<float> v [[texture(0)]],
                            constant Lens &l [[buffer(0)]]) {
    float2 uv = (2.f*xy.xy-l.output.xy) / l.output.y;
    float3 o = l.eye.xyz;
    float3 d = normalize(l.forward.xyz + l.eye.w * (uv.x*l.right.xyz - uv.y*l.up.xyz));
    float3 bg = sky(d);
    float hit = sphereHit(o,d,l.ball);
    if (hit < 10.f) {
        float3 p = o + d*hit;
        float3 n = normalize(p - l.ball.xyz);
        float3 r = reflect(d,n);
        float3 bounce = integratePressure(v,p+.002f*n,r,1.e5f,sky(r),l,true);
        bg = metalBall(d,n,bounce,visibility(v,p+.002f*n,l));
    } else if (d.y < -.001f) {
        bg = stage(v,o+d*((-1.016f-o.y)/d.y),d,l);
    }
    float2 span = interval(o,d);
    if (span.y > span.x && hit >= span.y)
        bg += float3(.022f,.056f,.10f) * boxLine(o+d*span.y);
    float3 light = integratePressure(v,o,d,hit,bg,l,false);
    if (span.y > span.x)
        light += float3(.08f,.17f,.26f)*boxLine(o+d*span.x);
    // The target uses the sRGB hardware encode path.
    return float4(1.f-exp(-1.48f*max(light,float3(0.f))),1.f);
}
