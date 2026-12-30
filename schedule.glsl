#[compute]
#version 450
#include "common.glslinc"
#include "tiles.glslinc"

// 调度涵盖物性与移动两个阶段。一个工作组内部同步，避免把活跃块列表读回 CPU。
layout(local_size_x = 256) in;
shared uint previous[256];

void main() {
    int i = int(gl_LocalInvocationIndex);
    previous[i] = tiles.dirty[i];
    tiles.dirty[i] = 0u;
    if (i == 0) tiles.count = 0u;
    memoryBarrierBuffer();
    barrier();
    if (i >= tiles_x * tiles_x) return;
    int x = i % tiles_x, y = i / tiles_x;
    uint enabled = 0u;
    for (int j = max(0, y - 1); j <= min(tiles_x - 1, y + 1); ++j)
        for (int k = max(0, x - 1); k <= min(tiles_x - 1, x + 1); ++k)
            enabled |= previous[j * tiles_x + k];
    tiles.enabled[i] = enabled;
    if (enabled != 0u) atomicAdd(tiles.count, 1u);
}
