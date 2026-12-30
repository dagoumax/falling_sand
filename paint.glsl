#[compute]
#version 450
#include "common.glslinc"
#include "tiles.glslinc"
layout(local_size_x = 16, local_size_y = 16) in;
layout(set = 0, binding = 1, rgba32f) uniform image2D state_img;

void main() {
    ivec2 delta = ivec2(gl_GlobalInvocationID.xy) - ivec2(radius);
    ivec2 p = mouse + delta;
    if (!inside(p) || delta.x * delta.x + delta.y * delta.y > radius * radius) return;
    vec4 old = imageLoad(state_img, p);
    if (brush == HEAT || brush == CHILL) {
        if (uint(old.r) == EMPTY || uint(old.r) == WALL) return;
        old.a = clamp(old.a + (brush == HEAT ? 85.0 : -48.0), -160.0, 1400.0);
        imageStore(state_img, p, old);
        wake(p);
        return;
    }
    if (brush != EMPTY && !solid(brush) && uint(old.r) != EMPTY) return;
    uint life = 0u;
    if (brush == FIRE) life = FIRE_LIFE + (hash_u(p, tick) & 127u);
    if (brush == SMOKE) life = SMOKE_LIFE + (hash_u(p, tick) & 127u);
    if (brush == ACID || brush == STEAM) life = 230u;
    if (brush == BEAM || brush == POWER) life = 255u;
    imageStore(state_img, p, cell(brush, life));
    wake(p);
}
