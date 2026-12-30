#[compute]
#version 450
#include "common.glslinc"
#include "tiles.glslinc"
#include "plans.glslinc"

// 第一阶段只看旧状态。不会在目标还未同意时清除源格。
layout(local_size_x = 16, local_size_y = 16) in;
layout(set = 0, binding = 1, rgba32f) uniform readonly image2D state_in;
layout(set = 0, binding = 2, std430) writeonly buffer Plans { uint moves[]; };
layout(set = 0, binding = 3, std430) readonly buffer Reactions { uint rules[]; };

layout(set = 0, binding = 4, rgba32f) uniform readonly image2D original;

uint id_at(ivec2 p) {
    if (!inside(p)) return WALL;
    return uint(imageLoad(state_in, p).r);
}

uint reaction(ivec2 p, uint id) {
    // 同一材质每步只对第一个相邻反应掷一次骰子。
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            if (x == 0 && y == 0) continue;
            uint other = id_at(p + ivec2(x, y));
            uint r = rules[id * NMAT + other];
            if (r == 0u) continue;
            uint probability = r >> 16;
            if (probability == 0u || (hash_u(p, tick) & 65535u) < probability) return r;
            wake(p); // 静止的沙仍然需要在之后的步中尝试熔化
            return 0u;
        }
    }
    return 0u;
}

uint side(ivec2 p, bool diagonal) {
    int dy = diagonal ? 1 : 0;
    bool l = id_at(p + ivec2(-1, dy)) == EMPTY;
    bool r = id_at(p + ivec2(1, dy)) == EMPTY;
    if (!l && !r) return STAY;
    bool go_left = l && (!r || (hash_u(p, tick) & 1u) == 0u);
    if (diagonal) return go_left ? DL : DR;
    return go_left ? LEFT : RIGHT;
}

uint propose(ivec2 p, uint m, uint life) {
    if (m != uint(imageLoad(original, p).r)) return plan(LOCK, 0u, m, life);
    if (m == EMPTY) {
        ivec2 below_cell = p + DELTA[DOWN];
        if (id_at(below_cell) == WOOD && imageLoad(state_in, below_cell).g > 0.0 &&
            (hash_u(p, tick) & 7u) == 0u) return plan(LOCK, 0u, FIRE, 90u);
        return 0u;
    }
    if (m == WALL) return plan(STAY, 0u, m, 0u);
    uint r = reaction(p, m);
    if (r != 0u) return plan(LOCK, 0u, r & 255u, (r >> 8) & 255u);
    if (solid(m)) return plan(STAY, 0u, m, life);

    if (m == FIRE || m == SMOKE || m == STEAM) {
        if (life <= 1u) {
            if (m == SMOKE) return plan(LOCK, 0u, EMPTY, 0u);
            return plan(LOCK, 0u, SMOKE, SMOKE_LIFE + (hash_u(p, tick) & 127u));
        }
        if (id_at(p + DELTA[UP]) == EMPTY) return plan(UP, 2u, m, life - 1u);
        uint drift = m == FIRE ? STAY : side(p, false);
        if (m != FIRE && id_at(p + DELTA[LEFT]) == EMPTY && id_at(p + DELTA[RIGHT]) == EMPTY) {
            float bias = imageLoad(state_in, p + DELTA[LEFT]).b - imageLoad(state_in, p + DELTA[RIGHT]).b;
            if (abs(bias) > 0.1) drift = bias > 0.0 ? RIGHT : LEFT;
        }
        return plan(drift, 1u, m, life - 1u);
    }

    uint below = id_at(p + DELTA[DOWN]);
    if (m == SAND) {
        if (below == WATER || below == OIL) return plan(SWAP, 0u, m, 0u);
        if (below == EMPTY) return plan(DOWN, 9u, m, 0u);
        return plan(side(p, true), 8u, m, 0u);
    }
    // 仅在 2×2 水油界面交换对角两格，避免穿墙。目标正上方是油，无法同时申请垂直交换。
    if (m == WATER && below == WATER) {
        ivec2 offset = oil_offset();
        if (id_at(p + ivec2(offset.x, 0)) == OIL && id_at(p + offset) == OIL)
            return plan(DIAGONAL_SWAP, 0u, WATER, life);
        if (id_at(p - ivec2(offset.x, 0)) == OIL && id_at(p + ivec2(-offset.x, 1)) == OIL)
            wake(p);
    }
    bool swap_down = (m == WATER && below == OIL)
        || (m == LAVA && (below == WATER || below == OIL));
    uint dir = swap_down ? SWAP : (below == EMPTY ? DOWN : side(p, false));
    if (dir == STAY) return plan(STAY, 0u, m, life);
    bool slow = (m == LAVA || m == MOLTEN) ? (tick & 1u) != 0u
        : (dir == LEFT || dir == RIGHT) && (hash_u(p, tick + 0x9E3779B9u) & 1u) != 0u;
    if (slow) {
        wake(p);
        return plan(STAY, 0u, m, life);
    }
    uint rank = dir == DOWN ? 7u : (m == WATER ? 6u : (m == OIL ? 5u : 4u));
    return plan(dir, rank, m, life);
}

void main() {
    ivec2 p = ivec2(gl_GlobalInvocationID.xy);
    if (tiles.enabled[tile_of(p)] == 0u) return;
    vec4 old = imageLoad(state_in, p);
    moves[index_of(p)] = propose(p, uint(old.r), uint(old.g));
}
