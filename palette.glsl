#[compute]
#version 450
#include "common.glslinc"
layout(local_size_x = 16, local_size_y = 16) in;
layout(set = 0, binding = 0, rgba32f) uniform readonly image2D state_in;
layout(set = 0, binding = 1, rgba8) uniform writeonly image2D out_img;
layout(set = 0, binding = 2) uniform sampler2D lighting;
layout(set = 0, binding = 3) uniform sampler2D gases;
layout(set = 0, binding = 4) uniform sampler2D cave;
layout(set = 0, binding = 5, rgba16f) uniform readonly image2D effects;
layout(set = 0, binding = 6, rgba8) uniform readonly image2D plume;

float random_at(ivec2 p) {
    return float(hash_u(p, 5647u) & 65535u) / 65535.0;
}

float noise2(vec2 p) {
    ivec2 k = ivec2(floor(p));
    vec2 f = smoothstep(0.0, 1.0, fract(p));
    return mix(mix(random_at(k), random_at(k + ivec2(1, 0)), f.x),
               mix(random_at(k + ivec2(0, 1)), random_at(k + ivec2(1)), f.x), f.y);
}

uint id_at(ivec2 p) {
    return inside(p) ? uint(imageLoad(state_in, p).r) : WALL;
}

vec2 uv(vec2 p) { return (p + 0.5) / float(width); }
vec3 cavern(vec2 p) { return textureLod(cave, uv(p), 0.0).rgb; }
vec2 gas(vec2 p) { return textureLod(gases, uv(p), 0.0).rg; }

vec3 water(ivec2 p, float t, vec2 light) {
    vec2 pos = vec2(p);
    // 到最近水面的距离决定浅水颜色、反射带宽和折射强度。
    int depth = 0;
    for (; depth < 32; ++depth)
        if (id_at(p - ivec2(0, depth + 1)) != WATER) break;
    float d = float(depth);
    float waves = sin(pos.x * 0.123 + t * 3.1) + 0.62 * sin(pos.x * 0.259 - t * 4.3);
    float ripple = sin(0.38 * pos.y + waves + t * 2.2);
    vec2 bend = vec2(4.5 * ripple + 2.0 * waves, 2.8 * sin(pos.x * 0.121 + 2.3 * t));
    vec3 behind = cavern(pos + floor(bend));
    vec3 reflected = cavern(vec2(pos.x + bend.x, pos.y - 3.0 * d - 14.0 + ripple * 7.0));
    float caustic = noise2(floor(pos / 2.0) * vec2(0.12, 0.42) + 0.4 * bend);
    caustic = smoothstep(0.65, 0.97, caustic);
    vec3 blue = mix(vec3(0.04, 0.68, 0.86), vec3(0.028, 0.22, 0.55), smoothstep(0.0, 32.0, d));
    vec3 c = blue * 0.76 + behind * 0.56 + reflected * 0.33;
    c += vec3(0.08, 0.28, 0.41) * caustic;
    // 瀑布的交错空格要与水面区分，减少高频闪烁。
    bool falling = depth < 2 && (id_at(p - ivec2(0, 2)) == WATER ||
        (depth == 1 && id_at(p) == EMPTY));
    if (falling) {
        float stream = noise2(floor(pos * 0.5) * vec2(0.43, 0.06) - vec2(0.0, t * 5.0));
        return mix(vec3(0.035, 0.38, 0.71), vec3(0.50, 0.95, 1.0), stream) * (0.68 + 0.32 * light.y);
    }
    float stripe = 1.0 - smoothstep(0.1, 1.1, abs(d - 1.2 - waves * 0.87));
    c += vec3(0.48, 0.80, 0.78) * (stripe * 0.62 + (depth == 0 ? 0.42 : 0.0));
    c *= 0.48 + 0.52 * light.y;
    c += vec3(1.0, 0.53, 0.12) * light.x * (0.45 + 0.40 * ripple);
    return c;
}

vec3 rock(ivec2 p, uint m, float hp, float sky) {
    vec2 q = vec2(p);
    float grain = random_at(p);
    float veins = noise2(floor(q / 3.0) * 0.13);
    float strata = noise2(floor(q / 2.0) * vec2(0.064, 0.128) + veins * 0.73);
    strata *= 0.72 + 0.35 * veins;
    float chips = random_at(p / 3);
    vec3 c = mix(vec3(0.07, 0.073, 0.14), vec3(0.245, 0.27, 0.38), floor(strata * 5.0) * 0.23);
    c += 0.044 * chips + 0.018 * grain;
    if (m == STONE) {
        c = c * 1.32 + vec3(0.085, 0.08, 0.085);
        float damage = 1.0 - clamp(hp / float(MAX_HP), 0.0, 1.0);
        float cracks = 1.0 - smoothstep(0.01, 0.085, abs(strata + 0.18 * chips - 0.61));
        c *= 1.0 - damage * (0.39 + 0.54 * cracks);
    }
    uint above = id_at(p + ivec2(0, -1));
    if (above != m) c += vec3(0.22, 0.30, 0.37);
    else if (id_at(p + ivec2(0, -3)) != m) c += vec3(0.09, 0.125, 0.15) * chips;
    if (id_at(p - ivec2(1, 0)) != m) c += vec3(0.09, 0.11, 0.14);
    if (id_at(p + ivec2(0, 1)) == EMPTY) c *= 0.63;
    return c * (0.43 + 0.57 * sky);
}

vec3 molten(ivec2 p, float t) {
    vec2 q = floor(vec2(p) * 0.5) * 2.0;
    float swirl = noise2(q / 21.0 + vec2(t * 0.42, t * 0.29));
    float n = noise2(q / 8.0 + vec2(-t * 0.52, t * 0.44) + 2.0 * swirl);
    float f = 0.55 * n + 0.45 * swirl;
    vec3 c = mix(vec3(0.72, 0.046, 0.018), vec3(1.0, 0.405, 0.016), smoothstep(0.13, 0.61, f));
    c = mix(c, vec3(1.0, 0.88, 0.27), smoothstep(0.61, 0.85, f));
    if (id_at(p - ivec2(0, 1)) != LAVA && id_at(p - ivec2(0, 2)) != LAVA) c = vec3(1.0, 0.91, 0.49);
    return c;
}

// 烟雾由当前格寿命和周围气体密度共同决定；只在显示层扩散。
vec3 atmosphere(vec3 bg, ivec2 p, uint m, float life, float t, vec2 light) {
    vec2 pos = vec2(p);
    vec2 near_gas = gas(pos);
    vec2 loft = gas(pos + vec2(0, 14));
    if (m == EMPTY && near_gas == vec2(0.0) && loft == vec2(0.0)
        && gas(pos + vec2(0, 5)) == vec2(0.0) && gas(pos + vec2(0, -5)) == vec2(0.0)) return bg;
    vec2 cell_pos = floor(pos * 0.5);
    float eddy = noise2(cell_pos * vec2(0.125, 0.064) + vec2(t, 4.0 * t));
    float reach = noise2(cell_pos * vec2(0.068, 0.045) + vec2(-0.6 * t, 2.3 * t));
    pos += floor(vec2(eddy - 0.5, reach - 0.2) * vec2(15.0, 28.0));
    near_gas = mix(near_gas, gas(pos), 0.81);
    vec2 cloud = (gas(pos + vec2(-4, -4)) + gas(pos + vec2(4, -4)) +
                  gas(pos + vec2(-4, 4)) + gas(pos + vec2(4, 4))) * 0.25;
    if (m == SMOKE || m == STEAM || cloud.r + near_gas.r > 0.001) {
        float billow = noise2(floor(pos / 2.0) * 0.10 + vec2(1.4 * t, 4.0 * t));
        float fog = 0.28 * near_gas.r + 0.76 * cloud.r +
                    0.66 * gas(pos + vec2((billow - 0.5) * 16.0, 7.0)).r;
        if (m == SMOKE) fog += 0.083 * min(life / 85.0, 1.0);
        if (m == STEAM) fog += 0.24;
        vec3 mist = mix(vec3(0.17, 0.19, 0.27), vec3(0.55, 0.64, 0.74), billow) * (0.48 + 0.52 * light.y);
        if (m == STEAM) mist += vec3(0.33, 0.32, 0.28);
        bg = mix(bg, mist, min(0.85, fog * (0.65 + 0.49 * billow)));
    }
    if (m == FIRE || near_gas.g + cloud.g > 0.0) {
        float tongue = noise2(vec2(floor(pos.x / 2.0) * 0.32, pos.y * 0.076 + t * 10.0));
        float hot = (m == FIRE ? 0.05 + min(life / 158.0, 1.0) * 0.12 : 0.0)
            + (near_gas.g * 0.92 + cloud.g * 1.38) * (0.42 + tongue);
        vec3 fire = mix(vec3(1.0, 0.16, 0.012), vec3(1.0, 0.69, 0.06), smoothstep(0.04, 0.74, hot));
        fire = mix(fire, vec3(1.0, 0.98, 0.65), smoothstep(0.74, 1.24, hot));
        bg = mix(bg, fire, smoothstep(0.0, 0.41, hot));
    }
    return bg;
}

void main() {
    ivec2 p = ivec2(gl_GlobalInvocationID.xy);
    vec4 fx = phase == 0 ? vec4(0.0) : imageLoad(effects, p);
    ivec2 q = clamp(p - ivec2(round(fx.xy)), ivec2(0), ivec2(width - 1));
    vec2 pos = vec2(q);
    vec4 st = imageLoad(state_in, q);
    uint m = uint(st.r);
    float t = float(tick) / 240.0;
    vec4 field = textureLod(lighting, uv(pos), 0.0);
    vec2 light = field.rg;
    float heat = light.x;
    float sky = light.y;
    vec3 c;
    if (m == STONE || m == WALL) {
        c = rock(q, m, st.b, sky);
    } else if (m == SAND) {
        float grain = 0.69 * random_at(q) + 0.31 * random_at(q / 3);
        c = mix(vec3(0.63, 0.31, 0.105), vec3(1.0, 0.855, 0.49), grain);
        if (id_at(q - ivec2(0, 1)) != SAND) c += vec3(0.24, 0.25, 0.19);
        c *= 0.72 + 0.28 * sky;
    } else if (m == WATER) {
        c = water(q, t, light);
    } else if (m == ICE) {
        float veins = noise2(floor(pos * 0.5) * 0.147);
        c = cavern(pos + vec2(veins * 9.0)) * 0.51 + mix(vec3(0.13,0.48,0.72),vec3(0.65,0.96,1.0),veins);
        if (abs(veins-0.54) < 0.02 || id_at(q-ivec2(0,1)) != ICE) c += vec3(0.30);
    } else if (m == METAL || m == POWER) {
        float stripe = fract((pos.x + pos.y * 1.5) / 29.0);
        float glint = 1.0 - smoothstep(0.0,0.16,abs(stripe - 0.35));
        c = vec3(0.37,0.46,0.56) * (0.8 + 0.4 * sky) + 0.16 * glint + random_at(q) * 0.05;
        if (m == POWER) c = stripe < 0.4 ? vec3(0.022,0.17,0.26) : vec3(0.22,0.88,0.99);
        if (id_at(q-ivec2(0,1)) != m) c += vec3(0.27);
        c = mix(c, vec3(1.0,0.19,0.03), smoothstep(230.0,720.0,st.a));
    } else if (m == MOLTEN) {
        c = mix(molten(q,t), vec3(1.0,0.87,0.43),0.54);
    } else if (m == WOOD || m == CHARCOAL) {
        float rings = noise2(floor(pos / 2.0) * vec2(0.07, 0.69));
        c = mix(vec3(0.27,0.107,0.06),vec3(0.82,0.50,0.23),rings);
        if (m == CHARCOAL) c = vec3(0.06,0.048,0.078) + 0.12 * rings;
        if (m == WOOD && st.g > 0.0) c = mix(vec3(0.17,0.034,0.012), molten(q,t), rings * 0.93);
    } else if (m == BEAM) {
        c = rock(q, m, st.b, sky) + vec3(0.24,0.14,0.08);
        if (q.y % 9 == 0 || (q.x + (q.y / 9 % 2) * 10) % 20 == 0) c *= 0.5;
        if (st.g < 70.0) c.r += 0.36 * (0.5 + 0.5 * sin(t * 30.0));
    } else if (m == ACID) {
        float bubbles = noise2(floor(pos / 2.0) * 0.42 + vec2(0.0, t * 5.0));
        c = mix(vec3(0.12,0.41,0.045),vec3(0.71,0.99,0.036),bubbles);
        if (bubbles > 0.84 || id_at(q - ivec2(0,1)) != ACID) c = vec3(0.91,1.0,0.49);
    } else if (m == OIL) {
        float film = 0.5 + 0.5 * sin(pos.x * 0.13 + t * 1.4 + pos.y * 0.3);
        c = mix(vec3(0.16, 0.091, 0.16), vec3(0.37, 0.21, 0.096), film);
        if (id_at(q - ivec2(0, 1)) != OIL) c += mix(vec3(0.2, 0.42, 0.45), vec3(0.53, 0.28, 0.24), film);
        c *= 0.36 + 0.64 * sky;
    } else if (m == LAVA) {
        c = molten(q, t);
    } else {
        vec3 bg = cavern(pos) * (0.29 + 0.58 * sky);
        c = atmosphere(bg, q, m, st.g, t, light);
        // 对落水、熔岩瀑布中单格的交错间隙做透明覆盖，避免横纹闪烁。
        if (m == EMPTY) {
            uint above = id_at(q - ivec2(0, 1));
            if ((above == LAVA || above == WATER) && id_at(q + ivec2(0, 1)) == above) {
                vec3 drop = above == LAVA ? molten(q, t) : water(q, t, light);
                c = mix(c, drop, 0.95);
                if (above == LAVA) heat *= 0.06;
            }
        }
    }
    // 暖色漫反射与短距离泛光。
    if (m != LAVA) {
        float glow = heat * (0.28 + 0.50 * heat);
        c += vec3(1.0, 0.235, 0.048) * glow * (m == FIRE ? 0.45 : 0.85);
    }
    float pulse = 0.82 + 0.18 * sin(pos.x * 0.28 + pos.y * 0.14 - t * 17.0);
    c += vec3(0.015,0.38,0.58) * field.a * pulse;
    if (conductor(m)) c += vec3(0.11,0.55,0.74) * pulse * (st.g / 255.0);
    if (phase > 0) {
        vec4 fireball = imageLoad(plume, p);
        c = c * (1.0 - fireball.a) + fireball.rgb;
        c += vec3(0.31,0.20,0.13) * max(0.0, fx.z - 1.0);
        if (fx.w > 0.0) c += vec3(1.74, 0.54, 0.074) * fx.w + vec3(0.24,0.33,0.25) * max(0.0, fx.w-1.18);
        if (fx.w < 0.0) c = mix(c, mix(vec3(0.135, 0.072, 0.09), vec3(1.0, 0.56, 0.18),
                                    smoothstep(0.39, 0.97, -fx.w)), smoothstep(0.0, 0.32, -fx.w));
    }
    imageStore(out_img, p, vec4(c, 1.0));
}
