#[compute]
#version 450
#include "common.glslinc"
// R 热光、G 天光、B 透光率。每轮从八邻域传播，斜向按较长距离衰减。
layout(local_size_x = 16, local_size_y = 16) in;
layout(set = 0, binding = 0, rgba16f) uniform readonly image2D src;
layout(set = 0, binding = 1, rgba16f) uniform writeonly image2D dst;

vec3 arriving(ivec2 p) {
    vec4 v = imageLoad(src, clamp(p, ivec2(0), ivec2(width / 4 - 1)));
    return vec3(v.rg * v.b, v.a * max(v.b, 0.66));
}

void main() {
    ivec2 p = ivec2(gl_GlobalInvocationID.xy);
    vec4 c = imageLoad(src, p);
    vec3 axes = max(max(arriving(p + ivec2(1, 0)), arriving(p - ivec2(1, 0))),
                    max(arriving(p + ivec2(0, 1)), arriving(p - ivec2(0, 1))));
    vec3 diag = max(max(arriving(p + ivec2(1, 1)), arriving(p - ivec2(1, 1))),
                    max(arriving(p + ivec2(1,-1)), arriving(p - ivec2(1,-1))));
    vec2 light = max(axes.xy * vec2(0.91, 0.94), diag.xy * vec2(0.875, 0.91));
    c.rg = max(c.rg, light - vec2(0.012, 0.022));
    c.a = max(c.a, max(0.0, max(axes.z * 0.72, diag.z * 0.62) - 0.046));
    imageStore(dst, p, c);
}
