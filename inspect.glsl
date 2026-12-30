#[compute]
#version 450
#include "common.glslinc"
layout(local_size_x = 1) in;
layout(set = 0, binding = 0, rgba32f) uniform readonly image2D state_in;
layout(set = 0, binding = 1, std430) writeonly buffer Probe { vec4 reading; };
void main() {
    reading = inside(mouse) ? imageLoad(state_in, mouse) : vec4(-1.0);
}
