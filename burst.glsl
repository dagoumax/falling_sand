#[compute]
#version 450
#include "common.glslinc"
// 特效独立于物质纹理。XY 为局部折射，Z 为照明强度，W 为余烬或岩屑。
// 烟火使用预乘透明度，连续爆炸按出生顺序叠加。
layout(local_size_x = 16, local_size_y = 16) in;
layout(set = 0, binding = 0, rgba16f) uniform image2D effects;
layout(set = 0, binding = 1, rgba8) uniform image2D plume;
layout(set = 0, binding = 2, rgba32f) uniform readonly image2D matter;

float rand1(uint i) {
    return float(hash_u(mouse, (tick - uint(radius)) ^ i) & 65535u) / 65535.0;
}
float grain(ivec2 p) {
    return float(hash_u(p, 8443u) & 65535u) / 65535.0;
}
float noise_at(vec2 p) {
    ivec2 i = ivec2(floor(p));
    vec2 f = smoothstep(0.0, 1.0, fract(p));
    return mix(mix(grain(i), grain(i + ivec2(1, 0)), f.x),
               mix(grain(i + ivec2(0, 1)), grain(i + ivec2(1)), f.x), f.y);
}
float billow(vec2 q) {
    mat2 octave = mat2(1.68, -1.35, 1.35, 1.68);
    return 0.52 * noise_at(q) + 0.28 * noise_at(octave * q)
        + 0.14 * noise_at(octave * octave * q) + 0.06 * noise_at(9.4 * q);
}

// 以逆抛物线定位轨迹。短拖尾沿速度切线逐渐变细，碎石独立自转。
float fragments(vec2 d, float t, uint layer) {
    bool stone = layer == 0u;
    float gravity = stone ? 490.0 : (layer == 1u ? 250.0 : 115.0);
    float lift = stone ? 128.0 : 108.0;
    float count = stone ? 43.0 : (layer == 1u ? 91.0 : 143.0);
    vec2 offset = vec2(t * (rand1(835u + layer) - 0.5) * 85.0, t * (gravity * t - lift));
    vec2 v = d - offset;
    float sector = floor((atan(v.y, v.x + 0.0001) / 6.2831853 + 0.5) * count);
    uint i = 3189u * (layer + 1u) + uint(sector) * 23u;
    float size = rand1(i + 1u);
    float start = rand1(i + 2u) * 0.057;
    float age = t - start;
    if (age < 0.0 || rand1(i) < (stone ? 0.34 : 0.48)) return 0.0;
    float fade = 1.0 - smoothstep(0.13 + size * 0.31, 0.24 + size * 0.52, age);
    if (fade <= 0.0) return 0.0;
    float angle = (sector + 0.12 + 0.76 * rand1(i+3u)) * 6.2831853 / count - 3.14159265;
    vec2 dir = vec2(cos(angle), sin(angle));
    float speed = (stone ? 122.0 : 205.0) + (stone ? 230.0 : 551.0) * pow(rand1(i+4u), 1.6);
    float drag = stone ? 0.77 : 2.24;
    float advance = 1.0 / (1.0 + age * drag);
    vec2 l = v - dir * (8.0 + 22.0 * rand1(i+5u) + speed * age * advance);
    if (stone) {
        float spin = 7.0 * size + t * (37.0 * rand1(i+6u) - 18.0);
        l = mat2(cos(spin), -sin(spin), sin(spin), cos(spin)) * l;
        l /= 1.2 + 3.2 * size * size;
        if (abs(l.y) > 0.75 || abs(l.x) > 1.0 || abs(l.x - 0.7 * l.y) > 0.9) return 0.0;
        return -fade * (l.y < -0.38 ? 1.0 : (l.x > -0.42 ? 0.42 : 0.63));
    }
    vec2 tangent = normalize(dir * speed * advance * advance + vec2(0, 2.0 * gravity * t - lift));
    float along = dot(l, tangent);
    float across = abs(dot(l, vec2(-tangent.y, tangent.x)));
    float trail = (layer == 1u ? 15.0 : 4.0) * advance * advance * size;
    float streak = clamp(1.0 + min(along, 0.0) / (1.0 + trail), 0.0, 1.0);
    streak *= 1.0 - smoothstep(0.0, 1.15, max(0.0, along));
    float hot = 1.0 - smoothstep(0.12, 0.55 + size, across);
    return fade * (1.9 * streak * hot + 0.34 * exp(-0.15 * dot(l,l))) * (layer == 1u ? 1.0 : 0.62);
}

vec3 ramp(float f) {
    vec3 c = mix(vec3(0.24, 0.033, 0.018), vec3(0.96, 0.145, 0.015), smoothstep(0.02, 0.26, f));
    c = mix(c, vec3(1.0, 0.54, 0.045), smoothstep(0.24, 0.55, f));
    c = mix(c, vec3(1.0, 0.9, 0.38), smoothstep(0.50, 0.73, f));
    return mix(c, vec3(1.0, 1.0, 0.91), smoothstep(0.71, 0.96, f));
}

void main() {
    ivec2 p = ivec2(gl_GlobalInvocationID.xy);
    if (phase == 0) {
        imageStore(effects, p, vec4(0));
        imageStore(plume, p, vec4(0));
        return;
    }
    p += mouse - ivec2(gl_NumWorkGroups.xy * gl_WorkGroupSize.xy / 2u);
    if (!inside(p)) return;
    vec2 d = vec2(p - mouse);
    float t = float(radius) / 240.0;
    float r = length(d);
    float speed = 1.0 - exp(-t * 10.0);
    float size = 13.0 + 51.0 * speed + 18.0 * t;
    vec2 q = floor(d / 2.0) * 2.0;
    q.y += 14.0 * speed + t * t * 76.0;
    q.x += sin(6.0 * t + rand1(22u) * 6.28) * 13.0 * t;
    vec4 fx = imageLoad(effects, p);
    float flash = exp(-t * 34.0 - r * r / 1700.0);
    float energy = 0.0;
    bool blocked = solid(uint(imageLoad(matter, p).r));
    if (length(q) < 1.85 * size) {
        vec2 seed = 80.0 * vec2(rand1(502u), rand1(911u));
        vec2 coord = q / size;
        vec2 eddy = vec2(noise_at(coord * 2.47 + seed + t), noise_at(coord * 2.13 - seed - t));
        coord += (eddy - 0.5) * (0.53 + t * 0.25);
        vec2 swirl = coord * 2.25 + seed + vec2(t * 0.63, t * 2.0);
        float n = billow(swirl);
        float edge = length(coord * vec2(1.0, 1.0 - 0.26 * t)) + 0.92 * (n - 0.50);
        float body = 1.0 - smoothstep(0.83, 1.04 + 0.3 * t, edge);
        float curls = billow(swirl * 1.8 + vec2(0.0, 1.4 * t) + eddy * 1.6);
        float cooling = smoothstep(0.055, 0.58, t);
        float fuel = 1.06 - 0.77 * edge + 1.42 * (curls - 0.5) - 1.21 * cooling;
        fuel += 0.46 * flash;
        float burning = smoothstep(-0.04, 0.19, fuel) * (1.0 - smoothstep(0.32, 0.65, t));
        vec3 soot = mix(vec3(0.047, 0.043, 0.068), vec3(0.33, 0.29, 0.32),
                        clamp(curls + n * 0.43 - 0.24 * coord.y - 0.26, 0.0, 1.0));
        soot += vec3(0.46, 0.085, 0.01) * max(0.0, 0.9 - edge) * (1.0 - cooling);
        vec3 color = mix(soot, ramp(fuel), burning);
        float opacity = body * (1.0 - smoothstep(0.30, 1.05, t + 0.20 * (n - 0.5)));
        if (blocked) opacity *= 0.24;
        opacity *= mix(0.82, 1.0, burning);
        vec4 prev = imageLoad(plume, p);
        imageStore(plume, p, vec4(color, 1.0) * opacity + prev * (1.0 - opacity));
        energy = opacity * burning * clamp(fuel + 0.32, 0.0, 1.28);
        fx.xy += (eddy - 0.5) * 7.0 * opacity;
    }
    // 不绘制发白的圆圈。稀疏、带纹理的压力前沿仅折射周围的实际像素。
    float turbulence = noise_at(d / 34.0 + rand1(915u) * 8.0);
    float wave = r - 12.0 - 182.0 * (1.0 - exp(-t * 6.0)) + 17.0 * turbulence;
    fx.xy += d / max(1.0, r) * (3.0 + 7.5 * turbulence) *
        exp(-0.008 * wave * wave) * (1.0 - smoothstep(0.03, 0.34, t));
    fx.z = max(fx.z, energy + flash * 1.35);
    float particle = 0.0;
    if (t < 0.82 && !blocked) {
        particle = fragments(d, t, 0u);
        if (particle == 0.0) particle = max(fragments(d, t, 1u), fragments(d, t, 2u));
    }
    if (abs(particle) > abs(fx.w)) fx.w = particle;
    imageStore(effects, p, fx);
}
