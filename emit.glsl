#[compute]
#version 450
#include "common.glslinc"
layout(local_size_x = 16, local_size_y = 16) in;
layout(set = 0, binding = 0, rgba32f) uniform readonly image2D state_in;
layout(set = 0, binding = 1, std430) readonly buffer Roof { int roof[]; };
layout(set = 0, binding = 2, rgba16f) uniform writeonly image2D light_seed;
layout(set = 0, binding = 3, rgba16f) uniform writeonly image2D gas;
layout(set = 0, binding = 4, rgba16f) uniform readonly image2D blast;

// 4×4 区域取最亮热源和最不透光的格，保留细墙、细火苗。
void main() {
    ivec2 q = ivec2(gl_GlobalInvocationID.xy);
    float sky = 0.0, heat = 0.0, pass = 1.0;
    float smoke = 0.0, flame = 0.0, current = 0.0;
    for (int x = 0; x < 4; ++x) {
        int top = roof[q.x * 4 + x];
        sky += clamp(float(top - q.y * 4) * 0.25, 0.0, 1.0) * 0.25;
        for (int y = 0; y < 4; ++y) {
            ivec2 p = q * 4 + ivec2(x, y);
            vec4 s = imageLoad(state_in, p);
            uint m = uint(s.r);
            if ((solid(m) && m != ICE) || m == SAND) pass = 0.0;
            if (m == OIL || m == WATER || m == ACID || m == ICE) pass = min(pass, 0.87);
            if (m == SMOKE || m == STEAM) smoke += min(1.0, s.g / 100.0);
            if (conductor(m)) current = max(current, s.g / 255.0);
            if (m == WOOD && s.g > 0.0) heat = max(heat, 0.74);
            if (m == FIRE) {
                float f = clamp(s.g / 140.0, 0.0, 1.0);
                heat = max(heat, 0.48 + f * 0.46);
                flame += 0.4 + f * 0.6;
            }
            if (m == LAVA || m == MOLTEN) heat = 1.12;
            if (phase > 0) heat = max(heat, imageLoad(blast, p).z);
        }
    }
    float t = float(tick) / 240.0;
    heat *= 0.96 + 0.04 * sin(t * 11.0 + float(q.x) * 0.43 + float(q.y) * 0.21);
    // 实心格仅接收光，不向另一侧传递。火源恰在边界时仍能照亮开放侧。
    imageStore(light_seed, q, vec4(heat, sky, pass, current));
    imageStore(gas, q, vec4(smoke, flame, 0.0, 0.0) / 16.0);
}
