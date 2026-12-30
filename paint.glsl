#[compute]
#version 450

// 画笔：单个线程写入圆形区域（单线程读写同一纹理，无竞争）
// 画石头/墙时给石头填满血量；画完置位所在块的脏标记。

layout(local_size_x = 1, local_size_y = 1, local_size_z = 1) in;

layout(set = 0, binding = 0, rgba32f) uniform image2D state_out;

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

void main() {
    if (pc.flag == 0u || pc.flag == 3u) return; // 3 是爆炸，不在这里处理
    int r = pc.radius;
    for (int dy = -r; dy <= r; dy++) {
        for (int dx = -r; dx <= r; dx++) {
            ivec2 c = pc.mouse + ivec2(dx, dy);
            if (c.x < 0 || c.y < 0 || c.x >= pc.size_x || c.y >= pc.size_y) continue;
            if (dx * dx + dy * dy > r * r) continue;
            bool wrote = false;
            if (pc.flag == 2u) {
                imageStore(state_out, c, vec4(0.0, 0.0, 0.0, 1.0)); // 擦除
                wrote = true;
            } else {
                uint cur = uint(imageLoad(state_out, c).r + 0.5);
                uint m = pc.mat;
                if (m == STONE || m == WALL) {
                    float hp = (m == STONE) ? 100.0 : 0.0; // 石头满血，墙不可破坏
                    imageStore(state_out, c, vec4(float(m), 0.0, hp, 1.0));
                    wrote = true;
                } else if (cur == EMPTY) {
                    uint life = 0u;
                    if (m == FIRE) life = 120u + (hash_u(c, pc.frame) & 127u);
                    imageStore(state_out, c, vec4(float(m), float(life), 0.0, 1.0));
                    wrote = true;
                }
            }
            if (wrote) {
                int ci = (c.y / CHUNK) * pc.chunks_x + (c.x / CHUNK);
                atomicOr(chunk_flags.flags[ci], 1u);
            }
        }
    }
}
