#[compute]
#version 450
#include "common.glslinc"
// 只写显示特效：XY 折射偏移、Z 闪光、W 正值是火星，负值是碎石。
// 同一事件用爆心、出生步与角度扇区产生稳定轨迹，不依赖渲染帧率。
layout(local_size_x = 16, local_size_y = 16) in;
layout(set = 0, binding = 0, rgba16f) uniform image2D effects;

float random1(uint x) {
    return float(hash_u(mouse, (tick - uint(radius)) ^ x) & 65535u) / 65535.0;
}

float debris(vec2 v, float age, bool rocks) {
    float n = rocks ? 29.0 : 67.0;
    v.y -= (rocks ? 425.0 : 195.0) * age * age - 60.0 * age;
    float polar = (atan(v.y, v.x + 0.00001) / 6.2831853 + 0.5) * n;
    uint i = uint(floor(polar)) * 17u + (rocks ? 5000u : 0u);
    float angle = (floor(polar) + 0.19 + 0.62 * random1(i)) / n * 6.2831853 - 3.14159265;
    float size = random1(i + 1u);
    float speed = (rocks ? 95.0 : 165.0) + (rocks ? 166.0 : 370.0) * random1(i + 2u);
    float traveled = 6.0 + age * speed / (1.0 + 1.05 * age);
    vec2 dir = vec2(cos(angle), sin(angle));
    vec2 local = vec2(dot(v, dir) - traveled, dot(v, vec2(-dir.y, dir.x)));
    float fade = 1.0 - smoothstep(0.10 + 0.21 * size, 0.34 + 0.39 * size, age);
    if (rocks) {
        float a = 14.0 * age + size * 11.0;
        local = mat2(cos(a), sin(a), -sin(a), cos(a)) * local;
        local /= 1.35 + 2.6 * size;
        if (max(abs(local.x), abs(local.y) * 1.35) > 1.0 || abs(local.x + local.y) > 1.3) return 0.0;
        return -fade * (local.y < -0.24 ? 1.0 : 0.44);
    }
    float tail = max(0.0, 1.0 - abs(local.x) / (local.x < 0.0 ? 6.0 + size * 13.0 : 1.7));
    return fade * tail * (1.0 - smoothstep(0.25, 1.5 + size, abs(local.y))) * 1.9;
}

void main() {
    ivec2 p = ivec2(gl_GlobalInvocationID.xy);
    if (phase == 0) {
        imageStore(effects, p, vec4(0.0));
        return;
    }
    p += mouse - ivec2(gl_NumWorkGroups.xy * gl_WorkGroupSize.xy / 2u);
    if (!inside(p)) return;
    vec2 delta = vec2(p - mouse);
    float r = length(delta);
    float age = float(radius) / 240.0;
    float ring = r - 10.0 - 198.0 * (1.0 - exp(-age * 5.0));
    float envelope = 1.0 - smoothstep(0.025, 0.36, age);
    float front = exp(-0.025 * ring * ring) * envelope;
    float flash = max(0.0, 1.0 - r / (38.0 + 300.0 * age)) * exp(-age * 15.0);
    vec4 v = imageLoad(effects, p);
    v.xy += 6.0 * delta / max(1.0, r) * front;
    v.z = max(v.z, flash * 1.86 + 0.28 * front);
    float particle = debris(delta, age, true);
    if (particle == 0.0) particle = debris(delta, age, false);
    if (abs(particle) > abs(v.w)) v.w = particle;
    imageStore(effects, p, v);
}
