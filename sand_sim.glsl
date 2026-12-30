#[compute]
#version 450

// 分块细胞自动机（Noita 式）：
// 每帧只对"活跃"的 64x64 块做 dispatch（CPU 维护活跃块列表），
// 每个线程只写自己的像素（拉取式），跨块读取安全。
// 脏块标记：状态变化 / 可动材质（沙水油火烟）且确实还能动 → atomicOr 置位。
// CPU 读回后扩展一圈缓冲块，保证跨界移动有目标线程接住，不丢物质。

layout(local_size_x = 16, local_size_y = 16, local_size_z = 1) in;

layout(set = 0, binding = 0, rgba32f) uniform image2D state_in;
layout(set = 0, binding = 1, rgba32f) uniform image2D state_out;

layout(set = 0, binding = 2, std430) buffer ChunkFlags {
    uint flags[];
} chunk_flags;

// 通用反应表：reaction[id_a * NMAT + id_b] = 材质 a 碰到材质 b 变成什么
// 编码：目标材质 | (生命值 << 8)；0 = 无反应。数据驱动，加反应只需改表。
layout(set = 0, binding = 3, std430) buffer ReactionTable {
    uint flags[];
} reaction_buf;

layout(push_constant, std430) uniform Params {
    uint frame;      // 全局步计数器（frame * SUBSTEPS + 子步）
    int pad0;
    ivec2 mouse;
    int radius;
    uint mat;
    uint flag;
    int pad1;
    int size_x;
    int size_y;
    ivec2 origin;    // 本 dispatch 的块原点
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

vec4 pack_state(uint id, uint life) {
    return vec4(float(id), float(life), 0.0, 1.0);
}

bool in_bounds(ivec2 q) {
    return q.x >= 0 && q.y >= 0 && q.x < pc.size_x && q.y < pc.size_y;
}

uint get_id(ivec2 q) {
    if (!in_bounds(q)) return WALL; // 世界边缘视作墙
    return uint(imageLoad(state_in, q).r + 0.5);
}

uint get_life(ivec2 q) {
    if (!in_bounds(q)) return 0u;
    return uint(imageLoad(state_in, q).g + 0.5);
}

bool is_liquid(uint id) {
    return id == WATER || id == OIL;
}

bool passable(uint id) {
    return id == EMPTY || is_liquid(id);
}

bool passable_diag(uint id) {
    return id == EMPTY;
}

const uint NMAT = 9u;

// 解码反应表项：目标材质 + 生命值（石头固定满血）
vec4 pack_reaction(uint r) {
    uint mid = r & 0xFFu;
    uint life = (r >> 8) & 0xFFu;
    float hp = (mid == STONE) ? 100.0 : 0.0;
    return vec4(float(mid), float(life), hp, 1.0);
}

// 查反应表：q 的 8 邻域里有没有让材质 id 发生反应的
uint check_reaction(ivec2 q, uint id) {
    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            if (dx == 0 && dy == 0) continue;
            uint n = get_id(q + ivec2(dx, dy));
            uint r = reaction_buf.flags[id * NMAT + n];
            if (r != 0u) return r;
        }
    }
    return 0u;
}

// 反应触发判定：表项高 16 位是概率（0 = 必触发，N = N/65536 概率/步）
bool react_trigger(uint r, ivec2 p) {
    uint prob = r >> 16;
    if (prob == 0u) return true;
    return (hash_u(p, pc.frame) & 65535u) < prob;
}

// ---------- 沙子 ----------

bool sand_down(ivec2 q) {
    return passable(get_id(q + ivec2(0, 1)));
}

int sand_diag(ivec2 q) {
    bool l = passable_diag(get_id(q + ivec2(-1, 1)));
    bool r = passable_diag(get_id(q + ivec2(1, 1)));
    if (!l && !r) return 0;
    if (l && !r) return -1;
    if (!l && r) return 1;
    return (hash_u(q, pc.frame) & 1u) == 0u ? -1 : 1;
}

bool sand_leaves(ivec2 q, int dir) {
    ivec2 t = q + ivec2(dir, 1);
    ivec2 above = t + ivec2(0, -1);
    if (get_id(above) == SAND && sand_down(above)) return false;
    if (dir == -1) {
        ivec2 q2 = t + ivec2(-1, -1);
        if (get_id(q2) == SAND && !sand_down(q2) && sand_diag(q2) == 1) return false;
    } else {
        ivec2 q2 = t + ivec2(1, -1);
        if (get_id(q2) == SAND && !sand_down(q2) && sand_diag(q2) == -1) return false;
    }
    return true;
}

// 沙本步会不会因反应而熔化（概率反应触发）——此时它不会下落/斜滑
bool sand_melts(ivec2 q) {
    uint r = check_reaction(q, SAND);
    return r != 0u && react_trigger(r, q);
}

// 沙本步真的会下落（未熔化 + 下方可通过）——源端与接受端共用，保证镜像同步
bool sand_will_fall(ivec2 q) {
    return get_id(q) == SAND && sand_down(q) && !sand_melts(q);
}

bool sand_incoming(ivec2 p) {
    ivec2 qv = p + ivec2(0, -1);
    if (sand_will_fall(qv)) return true;
    ivec2 qL = p + ivec2(-1, -1);
    if (get_id(qL) == SAND && !sand_down(qL) && sand_diag(qL) == 1 && sand_leaves(qL, 1) && !sand_melts(qL)) return true;
    ivec2 qR = p + ivec2(1, -1);
    if (get_id(qR) == SAND && !sand_down(qR) && sand_diag(qR) == -1 && sand_leaves(qR, -1) && !sand_melts(qR)) return true;
    return false;
}

// 前向声明（liq_into 需要判断源是否会被反应改变）
uint check_reaction(ivec2 q, uint id);

// ---------- 液体（水/油通用） ----------

bool liq_down(uint m, ivec2 q) {
    uint b = get_id(q + ivec2(0, 1));
    if (m == WATER) return b == EMPTY || b == OIL;
    if (m == LAVA) return b == EMPTY || b == WATER || b == OIL; // 岩浆最重，穿过水油下沉
    return b == EMPTY;
}

int liq_side(uint m, ivec2 q) {
    bool l = get_id(q + ivec2(-1, 0)) == EMPTY;
    bool r = get_id(q + ivec2(1, 0)) == EMPTY;
    if (!l && !r) return 0;
    if (l && !r) return -1;
    if (!l && r) return 1;
    return (hash_u(q, pc.frame) & 1u) == 0u ? -1 : 1;
}

// 概率移动（Noita 式）：液体每帧只有部分格子真的尝试横流 → 水面自然波动
// 只用于横向流动（下落保持全速）；源端和接受端共用（liq_into 内），镜像同步不破坏守恒
bool liq_try(ivec2 q) {
    return (hash_u(q, pc.frame + 0x9E3779B9u) & 1u) == 0u;
}

// 岩浆粘稠：每 2 步才动一次（冷却/熔化反应不受门控影响）
bool lava_moves() {
    return (pc.frame & 1u) == 0u;
}

vec4 pack_stone() {
    return vec4(float(STONE), 0.0, 100.0, 1.0); // 满血石头
}

bool liq_into(uint m, ivec2 q, ivec2 t) {
    if (get_id(t) != EMPTY) return false;
    if (sand_incoming(t)) return false; // 目标会被沙占据（优先级最高），液体不流
    if ((m == WATER || m == OIL) && !liq_try(q)) return false; // 概率横流：水面波动（Noita 式）
    if (liq_down(m, q)) return false; // 能下落就绝不横流，否则会被目标格复制
    if (check_reaction(q, m) != 0u) return false; // 源会被反应改变时绝不移动（防止幽灵复制）
    if (m == LAVA && !lava_moves()) return false; // 门控必须在两端同步
    // 目标被更高优先级的液体横向占据（优先级：水 > 油 > 岩浆）——源端镜像接受端
    if (m != WATER) {
        ivec2 qL2 = t + ivec2(-1, 0);
        ivec2 qR2 = t + ivec2(1, 0);
        if ((get_id(qL2) == WATER && liq_side(WATER, qL2) == 1) || (get_id(qR2) == WATER && liq_side(WATER, qR2) == -1)) return false;
    }
    if (m == LAVA) {
        ivec2 qL2 = t + ivec2(-1, 0);
        ivec2 qR2 = t + ivec2(1, 0);
        if ((get_id(qL2) == OIL && liq_side(OIL, qL2) == 1) || (get_id(qR2) == OIL && liq_side(OIL, qR2) == -1)) return false;
    }
    ivec2 above = t + ivec2(0, -1);
    uint a = get_id(above);
    if ((a == WATER || a == OIL || a == LAVA) && liq_down(a, above)) return false; // 任何液体垂直下落都优先
    if (q == t + ivec2(-1, 0)) {
        return liq_side(m, q) == 1;
    }
    if (q == t + ivec2(1, 0)) {
        if (liq_side(m, q) != -1) return false;
        ivec2 q2 = t + ivec2(-1, 0);
        if (get_id(q2) == m && liq_side(m, q2) == 1) return false;
        return true;
    }
    return false;
}


// ---------- 火与烟 ----------

bool nearby_id(ivec2 q, uint m) {
    return get_id(q + ivec2(-1, 0)) == m || get_id(q + ivec2(1, 0)) == m
        || get_id(q + ivec2(0, -1)) == m || get_id(q + ivec2(0, 1)) == m;
}

bool fire_near_water(ivec2 q) {
    return nearby_id(q, WATER);
}

bool fire_nearby(ivec2 q) {
    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            if (dx == 0 && dy == 0) continue;
            if (get_id(q + ivec2(dx, dy)) == FIRE) return true;
        }
    }
    return false;
}

vec4 fire_rise_result(ivec2 q) {
    uint r = check_reaction(q, FIRE); // 火会被反应改变（如水浇灭成烟）→ 目标接受反应结果
    if (r != 0u && react_trigger(r, q)) return pack_reaction(r);
    uint fl = get_life(q) > 0u ? (get_life(q) - 1u) : 0u;
    if (fl == 0u) return pack_state(SMOKE, 160u + (hash_u(q, pc.frame) & 127u));
    return pack_state(FIRE, fl);
}

int smoke_side(ivec2 q) {
    bool l = get_id(q + ivec2(-1, 0)) == EMPTY;
    bool r = get_id(q + ivec2(1, 0)) == EMPTY;
    if (!l && !r) return 0;
    if (l && !r) return -1;
    if (!l && r) return 1;
    return (hash_u(q, pc.frame) & 1u) == 0u ? -1 : 1;
}

bool smoke_into(ivec2 q, ivec2 t) {
    if (get_id(t) != EMPTY) return false;
    if (get_life(q) <= 1u) return false;
    if (get_id(q + ivec2(0, -1)) != EMPTY) {
        if (q == t + ivec2(-1, 0)) return smoke_side(q) == 1;
        if (q == t + ivec2(1, 0)) return smoke_side(q) == -1;
    }
    return false;
}

// ---------- 睡眠判定：真正还能动的像素才让块保持活跃 ----------

bool sand_can_move(ivec2 q) {
    return sand_down(q) || sand_diag(q) != 0;
}

bool liq_can_move(uint m, ivec2 q) {
    return liq_down(m, q) || liq_side(m, q) != 0;
}

void main() {
    ivec2 p = pc.origin + ivec2(gl_GlobalInvocationID.xy);
    if (p.x >= pc.size_x || p.y >= pc.size_y) return;

    vec4 cur = imageLoad(state_in, p);
    uint id = uint(cur.r + 0.5);
    uint life = uint(cur.g + 0.5);
    vec4 nv = cur;

    if (id == WALL || id == STONE) {
        nv = cur; // 静态材质（血量在 B 通道，爆炸 shader 负责扣）
    } else if (id == SAND) {
        uint r = check_reaction(p, SAND);
        if (r != 0u && react_trigger(r, p)) {
            nv = pack_reaction(r); // 反应表：沙+岩浆 → 熔化（低概率，慢慢沉没）
        } else if (sand_down(p)) {
            uint b = get_id(p + ivec2(0, 1));
            nv = is_liquid(b) ? pack_state(b, 0) : pack_state(EMPTY, 0);
        } else {
            int d = sand_diag(p);
            if (d != 0 && sand_leaves(p, d)) nv = pack_state(EMPTY, 0);
        }
    } else if (id == WATER) {
        uint r = check_reaction(p, WATER);
        if (r != 0u && react_trigger(r, p)) {
            nv = pack_reaction(r); // 反应表：水+岩浆/火 → 蒸汽
        } else if (sand_will_fall(p + ivec2(0, -1))) {
            nv = pack_state(SAND, 0); // 沙下沉穿过水（沙源端同条件，镜像同步）
        } else if (liq_down(WATER, p) && !sand_incoming(p + ivec2(0, 1))) {
            uint b = get_id(p + ivec2(0, 1));
            nv = (b == OIL) ? pack_state(OIL, 0) : pack_state(EMPTY, 0);
        } else {
            int d = liq_side(WATER, p);
            if (d != 0 && liq_into(WATER, p, p + ivec2(d, 0))) nv = pack_state(EMPTY, 0);
        }
    } else if (id == OIL) {
        uint r = check_reaction(p, OIL);
        if (r != 0u && react_trigger(r, p)) {
            nv = pack_reaction(r); // 反应表：油+火/岩浆 → 点燃
        } else if (sand_will_fall(p + ivec2(0, -1))) {
            nv = pack_state(SAND, 0); // 沙下沉穿过油（镜像同步）
        } else if (get_id(p + ivec2(0, -1)) == WATER && liq_down(WATER, p + ivec2(0, -1))) {
            nv = pack_state(WATER, 0);
        } else if (get_id(p + ivec2(0, -1)) == LAVA && liq_down(LAVA, p + ivec2(0, -1)) && lava_moves()) {
            nv = pack_state(LAVA, 0); // 岩浆比油重，穿过油下沉（与岩浆端交换）
        } else if (liq_down(OIL, p) && !sand_incoming(p + ivec2(0, 1))) {
            nv = pack_state(EMPTY, 0);
        } else {
            int d = liq_side(OIL, p);
            if (d != 0 && liq_into(OIL, p, p + ivec2(d, 0))) nv = pack_state(EMPTY, 0);
        }
    } else if (id == LAVA) {
        uint r = check_reaction(p, LAVA);
        if (r != 0u && react_trigger(r, p)) {
            nv = pack_reaction(r); // 反应表：岩浆+水 → 冷却成石
        } else if (lava_moves()) {
            if (liq_down(LAVA, p) && !sand_incoming(p + ivec2(0, 1))) {
                uint b = get_id(p + ivec2(0, 1));
                nv = is_liquid(b) ? pack_state(b, 0) : pack_state(EMPTY, 0);
            } else {
                int d = liq_side(LAVA, p);
                if (d != 0 && liq_into(LAVA, p, p + ivec2(d, 0))) nv = pack_state(EMPTY, 0);
            }
        }
    } else if (id == FIRE) {
        uint r = check_reaction(p, FIRE);
        if (r != 0u && react_trigger(r, p)) {
            nv = pack_reaction(r); // 反应表：火+水 → 烟（灭火）
        } else if (get_id(p + ivec2(0, -1)) == EMPTY) {
            nv = pack_state(EMPTY, 0);
        } else {
            uint fl = life > 0u ? (life - 1u) : 0u;
            if (fl == 0u) nv = pack_state(SMOKE, 160u + (hash_u(p, pc.frame) & 127u));
            else nv = pack_state(FIRE, fl);
        }
    } else if (id == SMOKE) {
        uint sl = life > 0u ? (life - 1u) : 0u;
        if (sl == 0u) {
            nv = pack_state(EMPTY, 0);
        } else if (get_id(p + ivec2(0, -1)) == EMPTY) {
            nv = pack_state(EMPTY, 0);
        } else {
            int d = smoke_side(p);
            if (d != 0 && smoke_into(p, p + ivec2(d, 0))) nv = pack_state(EMPTY, 0);
            else nv = pack_state(SMOKE, sl);
        }
    } else {
        // EMPTY：看谁要进我这里（按优先级）
        ivec2 q = p + ivec2(0, -1);
        uint a = get_id(q);
        bool got = false;
        if (sand_incoming(p)) {
            nv = pack_state(SAND, 0);
            got = true;
        } else if (a == WATER && liq_down(WATER, q) && check_reaction(q, WATER) == 0u) {
            nv = pack_state(WATER, 0);
            got = true;
        } else if (a == OIL && liq_down(OIL, q) && check_reaction(q, OIL) == 0u) {
            nv = pack_state(OIL, 0);
            got = true;
        } else if (a == LAVA && liq_down(LAVA, q) && check_reaction(q, LAVA) == 0u && lava_moves()) {
            nv = pack_state(LAVA, 0);
            got = true;
        } else {
            ivec2 qL = p + ivec2(-1, 0);
            ivec2 qR = p + ivec2(1, 0);
            uint idL = get_id(qL);
            uint idR = get_id(qR);
            if (idL == WATER && liq_into(WATER, qL, p)) {
                nv = pack_state(WATER, 0);
                got = true;
            } else if (idR == WATER && liq_into(WATER, qR, p)) {
                nv = pack_state(WATER, 0);
                got = true;
            } else if (idL == OIL && liq_into(OIL, qL, p)) {
                nv = pack_state(OIL, 0);
                got = true;
            } else if (idR == OIL && liq_into(OIL, qR, p)) {
                nv = pack_state(OIL, 0);
                got = true;
            } else if (idL == LAVA && liq_into(LAVA, qL, p)) {
                nv = pack_state(LAVA, 0);
                got = true;
            } else if (idR == LAVA && liq_into(LAVA, qR, p)) {
                nv = pack_state(LAVA, 0);
                got = true;
            }
        }
        if (!got) {
            ivec2 qd = p + ivec2(0, 1);
            uint b = get_id(qd);
            if (b == FIRE) {
                nv = fire_rise_result(qd);
            } else if (b == SMOKE && get_life(qd) > 1u) {
                nv = pack_state(SMOKE, get_life(qd) - 1u);
            } else {
                ivec2 qL = p + ivec2(-1, 0);
                ivec2 qR = p + ivec2(1, 0);
                uint idL = get_id(qL);
                uint idR = get_id(qR);
                if (idL == SMOKE && smoke_into(qL, p)) nv = pack_state(SMOKE, get_life(qL) - 1u);
                else if (idR == SMOKE && smoke_into(qR, p)) nv = pack_state(SMOKE, get_life(qR) - 1u);
                else nv = pack_state(EMPTY, 0);
            }
        }
    }

    imageStore(state_out, p, nv);

    // 脏块标记：状态变了 / 还能动的材质 → 置位（火烟每步掉血必置位）
    uint nid = uint(nv.r + 0.5);
    if (nv != cur || (nid == SAND && sand_can_move(p))
            || (nid == SAND && !sand_can_move(p) && check_reaction(p, SAND) != 0u)
            || ((nid == WATER || nid == OIL || nid == LAVA) && liq_can_move(nid, p))) {
        int ci = (p.y / CHUNK) * pc.chunks_x + (p.x / CHUNK);
        atomicOr(chunk_flags.flags[ci], 1u);
    }
}
