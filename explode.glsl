#[compute]
#version 450
#include "common.glslinc"
#include "tiles.glslinc"
layout(local_size_x = 16, local_size_y = 16) in;
layout(set = 0, binding = 1, rgba32f) uniform image2D state_img;
// 在物理阶段结束后复用提案缓冲；下一步会重建被唤醒区域的提案。
layout(set = 0, binding = 2, std430) buffer Reservations { uint claims[]; };

void damage(ivec2 p, vec4 old, float f) {
    uint m = uint(old.r);
    vec4 next = old;
    if (m == STONE) {
        next.b -= f * 160.0;
        if (next.b <= 0.0) next = cell(SAND, 0u);
    } else if ((m == SAND || m == WATER || m == LAVA) && f > 0.6) {
        next = (hash_u(p, tick ^ 43u) & 3u) == 0u
            ? cell(FIRE, 100u + (hash_u(p, tick) & 63u)) : cell(EMPTY, 0u);
    } else if (m == OIL) {
        next = cell(FIRE, FIRE_LIFE + (hash_u(p, tick) & 127u));
    } else if ((m == FIRE || m == SMOKE) && f > 0.4) {
        next = cell(EMPTY, 0u);
    }
    if (next != old) {
        imageStore(state_img, p, next);
        wake(p);
    }
}

void main() {
    // 0 清空覆盖区；1..12 六轮申请/搬移；13 计算中心伤害。
    int span = phase == 0 ? radius + 15 : radius;
    ivec2 d = ivec2(gl_GlobalInvocationID.xy) - ivec2(span);
    ivec2 p = mouse + d;
    if (!inside(p)) return;
    if (phase == 0) {
        claims[index_of(p)] = 0u;
        return;
    }
    float dist = length(vec2(d));
    if (dist > float(radius)) return;
    vec4 old = imageLoad(state_img, p);
    if (phase == 13) {
        damage(p, old, 1.0 - dist / float(radius));
        return;
    }
    uint m = uint(old.r);
    if (dist < float(radius) * 0.5 || m == EMPTY || m == WALL || m == STONE) return;
    uint attempt = uint((phase - 1) / 2);
    uint jitter = ((hash_u(p, tick) & 7u) + attempt * 5u) & 15u;
    float push = float(radius) + 3.0 + float(jitter) * 0.7;
    ivec2 t = mouse + ivec2(round(vec2(d) * (push / dist)));
    if (!inside(t)) return;
    // 目标均在圆外，和源区不相交。轮次优先，其次按唯一源索引裁决。
    uint ticket = ((attempt + 1u) << 24) | uint(index_of(p));
    if ((phase & 1) != 0) {
        if (uint(imageLoad(state_img, t).r) == EMPTY) atomicMax(claims[index_of(t)], ticket);
    } else if (claims[index_of(t)] == ticket) {
        imageStore(state_img, t, old);
        imageStore(state_img, p, cell(EMPTY, 0u));
        wake(t);
        wake(p);
    }
}
