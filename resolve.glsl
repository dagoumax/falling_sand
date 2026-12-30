#[compute]
#version 450
#include "common.glslinc"
#include "tiles.glslinc"
#include "plans.glslinc"

layout(local_size_x = 16, local_size_y = 16) in;
layout(set = 0, binding = 1, rgba32f) uniform readonly image2D state_in;
layout(set = 0, binding = 2, std430) readonly buffer Plans { uint moves[]; };
layout(set = 0, binding = 3, rgba32f) uniform writeonly image2D state_out;

uint proposal(ivec2 p) {
    if (!inside(p) || tiles.enabled[tile_of(p)] == 0u) return 0u;
    return moves[index_of(p)];
}

// 交换链优先最上面一对。若没有申请，用本格坐标代表原地保留。
ivec2 offered_by(ivec2 p) {
    if (action_of(proposal(p + DELTA[UP])) == SWAP) return p + DELTA[UP];
    if (action_of(proposal(p - oil_offset())) == DIAGONAL_SWAP) return p - oil_offset();
    return p;
}

ivec2 accepted_from(ivec2 p) {
    ivec2 src = offered_by(p);
    if (src != p && offered_by(src) == src && action_of(proposal(p)) != LOCK) return src;
    return p;
}

// 源和目标使用相同裁决。每个方向最多一个候选，同优先级按固定顺序破平。
uint winner(ivec2 target) {
    if (action_of(proposal(target)) == LOCK) return 0u;
    uint best = 0u, best_rank = 0u;
    for (uint d = DOWN; d <= UP; ++d) {
        ivec2 src = target - DELTA[d];
        uint v = proposal(src);
        uint rank = (v >> 4) & 15u;
        if (action_of(v) != d || rank <= best_rank) continue;
        if (accepted_from(src) != src) continue;
        best = v;
        best_rank = rank;
    }
    return best;
}

// 计时、温度和耐久随源格搬移；仅换材质时重新赋予默认属性。
vec4 payload(ivec2 src, uint v) {
    vec4 s = imageLoad(state_in, src);
    if (uint(s.r) != material_of(v)) return unpack_cell(v);
    s.g = float(v >> 16);
    return s;
}

vec4 resolve_cell(ivec2 p, vec4 old, uint v) {
    uint d = action_of(v);
    if (d == LOCK) return payload(p, v);
    if (uint(old.r) == EMPTY) {
        uint incoming = winner(p);
        return incoming == 0u ? old : payload(p - DELTA[action_of(incoming)], incoming);
    }
    ivec2 src = accepted_from(p);
    if (src != p) return imageLoad(state_in, src);
    if (d == SWAP || d == DIAGONAL_SWAP) {
        ivec2 t = p + (d == SWAP ? DELTA[DOWN] : oil_offset());
        if (accepted_from(t) == p) return imageLoad(state_in, t);
    } else if (d >= DOWN && action_of(winner(p + DELTA[d])) == d) {
        return cell(EMPTY, 0u);
    }
    // 竞争失败时仍要让火烟老化；石头保留爆炸后的实际血量。
    return payload(p, v);
}

void main() {
    ivec2 p = ivec2(gl_GlobalInvocationID.xy);
    if (tiles.enabled[tile_of(p)] == 0u) return;
    vec4 old = imageLoad(state_in, p);
    uint v = moves[index_of(p)];
    vec4 next = resolve_cell(p, old, v);
    if (gas_cell(uint(next.r))) next.b = gas_cell(uint(old.r)) ? old.b : 0.0;
    imageStore(state_out, p, next);
    if (next != old || action_of(v) != STAY) wake(p);
}
