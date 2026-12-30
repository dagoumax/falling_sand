#[compute]
#version 450
#include "common.glslinc"
// 一组对应一列，找出第一格实心遮挡。单像素屋顶也能遮光。
layout(local_size_x = 64) in;
layout(set = 0, binding = 0, rgba32f) uniform readonly image2D state_in;
layout(set = 0, binding = 1, std430) writeonly buffer Roof { int roof[]; };
shared int first;

void main() {
    int x = int(gl_WorkGroupID.x);
    int lane = int(gl_LocalInvocationIndex);
    if (lane == 0) first = width;
    barrier();
    for (int y = lane; y < width; y += 64) {
        uint m = uint(imageLoad(state_in, ivec2(x, y)).r);
        if (m == WALL || m == STONE || m == SAND) {
            atomicMin(first, y);
            break;
        }
    }
    barrier();
    if (lane == 0) roof[x] = first;
}
