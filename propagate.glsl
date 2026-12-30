#[compute]
#version 450
#include "common.glslinc"
// R 热光、G 天光、B 透光率。每轮从八邻域传播，斜向按较长距离衰减。
layout(local_size_x = 16, local_size_y = 16) in;
layout(set = 0, binding = 0, rgba16f) uniform readonly image2D src;
layout(set = 0, binding = 1, rgba16f) uniform writeonly image2D dst;

vec2 arriving(ivec2 p) {
    vec3 v = imageLoad(src, clamp(p, ivec2(0), ivec2(width / 4 - 1))).rgb;
    return v.rg * v.b;
}

void main() {
    ivec2 p = ivec2(gl_GlobalInvocationID.xy);
    vec4 c = imageLoad(src, p);
    vec2 axes = max(max(arriving(p + ivec2(1, 0)), arriving(p - ivec2(1, 0))),
                    max(arriving(p + ivec2(0, 1)), arriving(p - ivec2(0, 1))));
    vec2 diag = max(max(arriving(p + ivec2(1, 1)), arriving(p - ivec2(1, 1))),
                    max(arriving(p + ivec2(1,-1)), arriving(p - ivec2(1,-1))));
    vec2 light = max(axes * vec2(0.91, 0.94), diag * vec2(0.875, 0.91));
    c.rg = max(c.rg, light - vec2(0.012, 0.022));
    imageStore(dst, p, c);
}
