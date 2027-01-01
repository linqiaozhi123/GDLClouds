#[compute]
#version 450
#define TOWER_SAMPLING
#define HERO_SAMPLING
#include "res://addons/volumetric_clouds/common.glslinc"
layout(set=0,binding=4,r8) uniform restrict writeonly image3D nearWater;

// A camera-independent density cache for the last two short sunlight
// intervals. Encode the square root to preserve dilute filaments in R8.
void main() {
    ivec3 id=ivec3(gl_GlobalInvocationID);
    vec3 uv=(vec3(id)+.5)/vec3(imageSize(nearWater));
    imageStore(nearWater,id,vec4(sqrt(cumulusDensity(uv,.006))));
}
