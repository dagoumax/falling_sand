#[compute]
#version 450

// 材质 ID -> 颜色：火随生命值渐变、沙用哈希做颗粒色差、石头随血量变暗（受损可见）。

layout(local_size_x = 16, local_size_y = 16, local_size_z = 1) in;

layout(set = 0, binding = 0, rgba32f) uniform image2D state_in;
layout(set = 0, binding = 1, rgba8) uniform image2D out_img;

layout(push_constant, std430) uniform Params {
    uint frame;
    int pad0;
    ivec2 mouse;
    int radius;
    uint mat;
    uint flag;
    int pad1;
    int size_x;
    int size_y;
    ivec2 origin;
    int chunks_x;
    int pad2;
    int pad3;
    int pad4;
} pc;

const uint EMPTY = 0u;
const uint WALL = 1u;
const uint SAND = 2u;
const uint WATER = 3u;
const uint OIL = 4u;
const uint FIRE = 5u;
const uint SMOKE = 6u;
const uint STONE = 7u;
const uint LAVA = 8u;
const int CHUNK = 64;

uint hash_u(ivec2 p, uint seed) {
    uint h = uint(p.x) * 374761393u + uint(p.y) * 668265263u + seed * 1442695041u;
    h = (h ^ (h >> 13u)) * 1274126177u;
    h ^= h >> 16u;
    return h;
}

vec3 fire_color(float t) {
    if (t > 0.66) return mix(vec3(1.0, 0.9, 0.5), vec3(1.0, 0.6, 0.15), (t - 0.66) / 0.34);
    if (t > 0.33) return mix(vec3(1.0, 0.6, 0.15), vec3(0.85, 0.25, 0.05), (t - 0.33) / 0.33);
    return mix(vec3(0.85, 0.25, 0.05), vec3(0.3, 0.08, 0.04), t / 0.33);
}

void main() {
    ivec2 p = ivec2(gl_GlobalInvocationID.xy);
    if (p.x >= pc.size_x || p.y >= pc.size_y) return;
    vec4 st = imageLoad(state_in, p);
    uint id = uint(st.r + 0.5);
    uint life = uint(st.g + 0.5);
    float hp = st.b;
    vec3 col;
    if (id == EMPTY) col = vec3(0.06, 0.06, 0.09);
    else if (id == WALL) col = vec3(0.18, 0.17, 0.20);
    else if (id == STONE) {
        float h = clamp(hp / 100.0, 0.0, 1.0); // 受损变暗
        col = vec3(0.45, 0.43, 0.40) * (0.35 + 0.65 * h);
    }
    else if (id == SAND) {
        float v = float(hash_u(p, 7u) & 15u) / 15.0;
        col = mix(vec3(0.88, 0.74, 0.45), vec3(0.62, 0.50, 0.30), v);
    }
    else if (id == WATER) col = vec3(0.16, 0.38, 0.90);
    else if (id == OIL) col = vec3(0.35, 0.23, 0.10);
    else if (id == LAVA) {
        float flick = float(hash_u(p, pc.frame >> 3u) & 15u) / 15.0;
        col = mix(vec3(0.9, 0.28, 0.02), vec3(1.0, 0.72, 0.12), 0.5 + 0.5 * flick);
    }
    else if (id == FIRE) col = fire_color(clamp(float(life) / 240.0, 0.0, 1.0));
    else if (id == SMOKE) col = vec3(0.34, 0.33, 0.35);
    else col = vec3(1.0, 0.0, 1.0);
    imageStore(out_img, p, vec4(col, 1.0));
}
