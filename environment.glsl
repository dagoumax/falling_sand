#[compute]
#version 450
#include "common.glslinc"
#include "tiles.glslinc"
// 每个物理步先计算局部物性，再让移动阶段读取同一份快照。
// 温度、气压和电势都是游戏量，不作工程测量。四邻域传输避免斜穿薄壁。
layout(local_size_x = 16, local_size_y = 16) in;
layout(set = 0, binding = 1, rgba32f) uniform readonly image2D previous;
layout(set = 0, binding = 2, rgba32f) uniform writeonly image2D conditioned;
const ivec2 OFF[4] = ivec2[4](ivec2(-1,0), ivec2(1,0), ivec2(0,-1), ivec2(0,1));

float conduct(uint m) {
    if (m == METAL || m == MOLTEN) return 0.22;
    if (m == ICE || m == WATER) return 0.14;
    if (m == WOOD || m == CHARCOAL || m == SAND) return 0.035;
    if (m == STONE || m == BEAM) return 0.05;
    return 0.11;
}

vec4 update_cell(ivec2 p, vec4 s) {
    uint m = uint(s.r);
    if (m == WALL) return s;
    float heat = 0.0, volts = 0.0, support = 0.0, load = 0.0;
    float pressure = 0.0, acid = 0.0, spent = 0.0;
    bool ignite = false, wet = false, contact = false;
    bool air = gas_cell(m);
    for (int j = 0; j < 4; j++) {
        ivec2 q = p + OFF[j];
        if (!inside(q)) {
            pressure -= s.b; // 世界边缘可泄压
            continue;
        }
        vec4 n = imageLoad(previous, q);
        uint other = uint(n.r);
        if (gas_cell(other)) {
            pressure += n.b - s.b;
            load = max(load, n.b);
        }
        if (m == EMPTY) continue;
        if (other != EMPTY && other != WALL) {
            heat += (n.a - s.a) * min(conduct(m), conduct(other));
        }
        if (conductor(other)) volts = max(volts, n.g);
        if (other == POWER) volts = 255.0;
        if (other == WALL || other == STONE || other == METAL) support = 256.0;
        if (other == BEAM) support = max(support, n.g);
        if (other == ACID && n.g > 0.0) acid += 1.0;
        if (soluble(other)) spent += 1.0;
        if (other == WATER) wet = true;
        if (other == FIRE || other == LAVA || other == MOLTEN) contact = true;
        if (other == FIRE || other == LAVA || other == MOLTEN ||
            (other == WOOD && n.g > 0.0) || (conductor(other) && n.g > 12.0)) ignite = true;
    }

    if (air) {
        // 密闭气体持续升压，开放空间通过扩散泄压。B 始终留在原坐标。
        float source = m == STEAM ? 1.25 : (m == FIRE ? 0.24 : 0.0);
        s.b = clamp(0.992 * (s.b + 0.21 * pressure) + source, 0.0, 160.0);
        if (s.b < 0.005) s.b = 0.0;
        if (m == EMPTY) return s;
    }
    // 不可破坏的墙绝热；热端持续供热，熔铁与蒸汽可冷却。
    s.a = clamp(s.a + heat, -160.0, 1400.0);
    if (m == LAVA) s.a = 1120.0;
    else if (m == FIRE) s.a = 650.0;
    else if (m == MOLTEN) s.a -= 0.85;
    else if (m == STEAM) s.a -= 0.22;
    else if (m != ICE) s.a = mix(s.a, 20.0, 0.001);
    if (abs(s.a - 20.0) < 0.03) s.a = 20.0;

    if (m == POWER) s.g = 255.0;
    if (m == METAL || m == WATER) {
        s.g = max(0.0, volts - (m == METAL ? 1.0 : 3.0));
        if (s.g > 0.0) s.a += 0.045 * s.g / 255.0;
    }
    if (soluble(m) || m == ICE) {
        float wear = m == METAL ? 1.25 : (m == STONE ? 2.25 : 3.5);
        if (soluble(m)) s.b -= acid * wear;
        s.b -= max(0.0, load - (m == METAL ? 83.0 : 34.0)) * 0.18;
        if (s.b <= 0.0) {
            if (acid > 0.0) return cell(EMPTY, 0u);
            // 压裂产生短命尘雾，允许气流穿过破口；承重失效仍碎成沙。
            return m == ICE ? cell(WATER, 0u) : cell(SMOKE, 68u);
        }
    }
    if (m == ACID) {
        s.g -= spent + (wet ? 8.0 : 0.0);
        if (s.g <= 0.0) return cell(WATER, 0u);
    }
    if (m == BEAM) {
        // 邻接锚点提供支撑；断开后即使成环也会逐步衰减，不会自支撑。
        s.g = max(0.0, max(s.g, support) - 1.0);
        if (s.g <= 0.0) return cell(SAND, 0u);
    }
    if (m == WOOD) {
        if (wet) s.g = 0.0;
        else if (s.g > 0.0) {
            s.a = 485.0;
            s.g -= 1.0;
            if (s.g == 0.0) return cell(CHARCOAL, 0u);
        } else if (ignite || s.a > 215.0) {
            s.g = 150.0 + float(hash_u(p, tick) & 63u);
        }
    }
    if (m == OIL && !contact && (s.a >= 185.0 || ignite)) return cell(FIRE, 145u);
    if (m == WATER && s.a < -2.0) return vec4(float(ICE), 0.0, float(MAX_HP), s.a);
    if (m == WATER && !contact && s.a >= 100.0) return cell(STEAM, 230u);
    if (m == ICE && !contact && s.a > 3.0) return cell(WATER, 0u);
    if (m == STEAM && (s.a < 83.0 || s.g <= 1.0)) return vec4(float(WATER), 0.0, 0.0, 65.0);
    if (m == METAL && s.a >= 725.0) return vec4(float(MOLTEN), 0.0, 0.0, s.a);
    if (m == MOLTEN && s.a < 615.0) return vec4(float(METAL), 0.0, float(MAX_HP), s.a);
    return s;
}

void main() {
    ivec2 p = ivec2(gl_GlobalInvocationID.xy);
    if (tiles.enabled[tile_of(p)] == 0u) return;
    vec4 old = imageLoad(previous, p);
    vec4 next = update_cell(p, old);
    imageStore(conditioned, p, next);
    if (old != next) wake(p);
}
