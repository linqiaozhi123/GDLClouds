#[compute]
#version 450
#include "res://addons/volumetric_clouds/common.glslinc"
layout(set=0,binding=4,rg8) uniform restrict writeonly image3D nextField;
layout(set=0,binding=5) uniform sampler3D previousField;
layout(push_constant, std430) uniform DistancePass { ivec4 axis; } pass;

// Separable, truncated L-infinity distance transform. RG encode distance
// to occupied / distance to dilute space in units of eight bricks. Using
// max instead of Euclidean length gives a conservative empty-space bound.
void main() {
    ivec3 p=ivec3(gl_GlobalInvocationID);
    ivec3 size=imageSize(nextField);
    if(any(greaterThanEqual(p,size))) return;
    ivec3 axis=pass.axis.xyz;
    vec2 best=texelFetch(previousField,p,0).rg;
    for(int i=1;i<8;++i) {
        vec2 a=texelFetch(previousField,max(p-i*axis,ivec3(0)),0).rg;
        vec2 b=texelFetch(previousField,min(p+i*axis,size-1),0).rg;
        best=min(best,max(min(a,b),float(i)*.125));
    }
    // Across a coarse brick the nearest dilute centre is now either 2d
    // or 2d-1 fine cells away. Restore the mean interior depth once, after
    // the last axis, without filling dilute cells or changing R.
    if (axis.z!=0 && fineHeroDistance() && best.g>0.)
        best.g=min(1.,best.g+.0625);
    imageStore(nextField,p,vec4(best,0.,0.));
}
