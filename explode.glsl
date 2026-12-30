#[compute]
#version 450

// 爆炸 v2：径向炸飞 + 中心汽化 + 石头扣血
// 阶段 A：外环（0.5R..R）的可移动像素沿径向"炸飞"到圆外空位（搬移，不凭空增减）
// 阶段 B：中心汽化、石头按距离扣血碎裂成沙、油点燃、火烟吹散
// 单线程遍历整个区域，原地读写无竞争；落点被占则保留原位（不丢失物质）。

layout(local_size_x = 1, local_size_y = 1, local_size_z = 1) in;

layout(set = 0, binding = 0, rgba32f) uniform image2D state_img;

layout(set = 0, binding = 1, std430) buffer ChunkFlags {
    uint flags[];
} chunk_flags;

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

uint get_id(ivec2 q) {
    return uint(imageLoad(state_img, q).r + 0.5);
}

void mark(ivec2 c) {
    int ci = (c.y / CHUNK) * pc.chunks_x + (c.x / CHUNK);
    atomicOr(chunk_flags.flags[ci], 1u);
}

void main() {
    if (pc.flag != 3u) return;
    int r = pc.radius;
    ivec2 center = pc.mouse;
    float r2 = float(r * r);

    // ---- 阶段 A：外环可移动像素径向炸飞（搬到圆外空位）----
    for (int dy = -r; dy <= r; dy++) {
        for (int dx = -r; dx <= r; dx++) {
            ivec2 c = center + ivec2(dx, dy);
            if (c.x < 0 || c.y < 0 || c.x >= pc.size_x || c.y >= pc.size_y) continue;
            float d2 = float(dx * dx + dy * dy);
            if (d2 > r2 || d2 < r2 * 0.25) continue; // 只处理外环（0.5R..R）
            vec4 st = imageLoad(state_img, c);
            uint id = uint(st.r + 0.5);
            if (id != SAND && id != WATER && id != OIL && id != LAVA && id != FIRE && id != SMOKE) continue;
            float dl = sqrt(d2);
            vec2 dir = vec2(float(dx), float(dy)) / dl;
            // 沿径向找一个空位安放（被挡时继续往外飞），飞出 3~14 格
            ivec2 t = center;
            bool placed = false;
            uint base = hash_u(c, pc.frame) & 7u;
            for (int k = 0; k < 6; k++) {
                float push = float(r) + 3.0 + float((base + uint(k) * 5u) & 15u) * 0.7;
                t = center + ivec2(round(dir * push));
                if (t.x < 0 || t.y < 0 || t.x >= pc.size_x || t.y >= pc.size_y) continue;
                if (get_id(t) == EMPTY) { placed = true; break; }
            }
            if (!placed) continue; // 全被挡 → 保留原位（不丢失物质）
            imageStore(state_img, t, st);
            imageStore(state_img, c, vec4(0.0, 0.0, 0.0, 1.0));
            mark(t);
            mark(c);
        }
    }

    // ---- 阶段 B：中心破坏（汽化 / 扣血 / 点燃 / 吹散）----
    for (int dy = -r; dy <= r; dy++) {
        for (int dx = -r; dx <= r; dx++) {
            ivec2 c = center + ivec2(dx, dy);
            if (c.x < 0 || c.y < 0 || c.x >= pc.size_x || c.y >= pc.size_y) continue;
            float d2 = float(dx * dx + dy * dy);
            if (d2 > r2) continue;
            float falloff = 1.0 - sqrt(d2) / float(r);
            vec4 st = imageLoad(state_img, c);
            uint id = uint(st.r + 0.5);
            float hp = st.b;
            bool changed = false;
            if (id == STONE) {
                float nhp = hp - falloff * 160.0;
                if (nhp <= 0.0) {
                    st = vec4(float(SAND), 0.0, 0.0, 1.0); // 碎成沙
                    changed = true;
                } else if (nhp != hp) {
                    st.b = nhp;
                    changed = true;
                }
            } else if (id == SAND || id == WATER || id == LAVA) {
                if (falloff > 0.6) {
                    // 中心汽化，部分位置留下火球（爆炸的火光）
                    if ((hash_u(c, pc.frame ^ 0x2Bu) & 3u) == 0u) {
                        st = vec4(float(FIRE), float(100u + (hash_u(c, pc.frame) & 63u)), 0.0, 1.0);
                    } else {
                        st = vec4(0.0, 0.0, 0.0, 1.0);
                    }
                    changed = true;
                }
            } else if (id == OIL) {
                st = vec4(float(FIRE), float(120u + (hash_u(c, pc.frame) & 127u)), 0.0, 1.0); // 点燃
                changed = true;
            } else if (id == FIRE || id == SMOKE) {
                if (falloff > 0.4) {
                    st = vec4(0.0, 0.0, 0.0, 1.0);
                    changed = true;
                }
            }
            if (changed) {
                imageStore(state_img, c, st);
                mark(c);
            }
        }
    }
}
