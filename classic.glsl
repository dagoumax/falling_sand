#[compute]
#version 450
#include "common.glslinc"
layout(local_size_x = 16, local_size_y = 16) in;
layout(set = 0, binding = 0, rgba32f) uniform readonly image2D state_in;
layout(set = 0, binding = 1, rgba8) uniform writeonly image2D out_img;

vec3 fire_color(float t) {
    if (t > 0.66) return mix(vec3(1.0, 0.9, 0.5), vec3(1.0, 0.6, 0.15), (t - 0.66) / 0.34);
    if (t > 0.33) return mix(vec3(1.0, 0.6, 0.15), vec3(0.85, 0.25, 0.05), (t - 0.33) / 0.33);
    return mix(vec3(0.85, 0.25, 0.05), vec3(0.3, 0.08, 0.04), t / 0.33);
}

void main() {
    ivec2 p = ivec2(gl_GlobalInvocationID.xy);
    if (p.x >= width || p.y >= width) return;
    vec4 st = imageLoad(state_in, p);
    uint id = uint(st.r + 0.5);
    uint life = uint(st.g + 0.5);
    float hp = st.b;
    vec3 col;
    if (id == EMPTY) col = vec3(0.06, 0.06, 0.09);
    else if (id == WALL) col = vec3(0.18, 0.17, 0.20);
    else if (id == STONE) {
        float h = clamp(hp / float(MAX_HP), 0.0, 1.0); // 受损变暗
        col = vec3(0.45, 0.43, 0.40) * (0.35 + 0.65 * h);
    }
    else if (id == SAND) {
        float v = float(hash_u(p, 7u) & 15u) / 15.0;
        col = mix(vec3(0.88, 0.74, 0.45), vec3(0.62, 0.50, 0.30), v);
    }
    else if (id == WATER) col = vec3(0.16, 0.38, 0.90);
    else if (id == OIL) col = vec3(0.35, 0.23, 0.10);
    else if (id == LAVA) {
        float flick = float(hash_u(p, tick >> 3u) & 15u) / 15.0;
        col = mix(vec3(0.9, 0.28, 0.02), vec3(1.0, 0.72, 0.12), 0.5 + 0.5 * flick);
    }
    else if (id == FIRE) col = fire_color(clamp(float(life) / 240.0, 0.0, 1.0));
    else if (id == SMOKE) col = vec3(0.34, 0.33, 0.35);
    else if (id == ICE) col = vec3(0.55, 0.90, 1.0);
    else if (id == WOOD) col = life > 0u ? vec3(0.89, 0.26, 0.06) : vec3(0.52, 0.28, 0.12);
    else if (id == CHARCOAL) col = vec3(0.14, 0.12, 0.17);
    else if (id == METAL) col = vec3(0.62, 0.70, 0.78);
    else if (id == MOLTEN) col = vec3(1.0, 0.84, 0.5);
    else if (id == ACID) col = vec3(0.64, 0.98, 0.1);
    else if (id == POWER) col = vec3(0.08, 0.98, 0.93);
    else if (id == STEAM) col = vec3(0.79, 0.81, 0.93);
    else if (id == BEAM) col = vec3(0.66, 0.43, 0.3);
    else col = vec3(1.0, 0.0, 1.0);
    if (conductor(id) && life > 0u) col = mix(col, vec3(0.04, 1.0, 1.0), float(life) / 380.0);
    imageStore(out_img, p, vec4(col, 1.0));
}
