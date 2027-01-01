#[compute]
#version 450
#include "res://addons/volumetric_clouds/common.glslinc"
layout(set=0,binding=4,rg8) uniform restrict writeonly image3D blocks;
layout(set=0,binding=5) uniform sampler3D droplets;

// Each 8x8 workgroup covers one 8^3 brick of the final R8 volume, even
// along a partially filled edge. Include every nonzero texel for skipping.
// Only the softer, interior distance used by lighting has a mass threshold.
shared uint water;
void main() {
    ivec3 brick=ivec3(gl_WorkGroupID);
    ivec3 p=8*brick+ivec3(gl_LocalInvocationID);
    ivec3 size=textureSize(droplets,0);
    if (gl_LocalInvocationIndex==0u) water=0u;
    barrier();
    float sum=0.;
    if (p.x<size.x && p.y<size.y) {
        for(int z=0;z<8 && p.z+z<size.z;++z)
            sum+=texelFetch(droplets,p+ivec3(0,0,z),0).r;
    }
    if (sum>0.) atomicAdd(water,uint(round(255.*sum)));
    barrier();
    if(gl_LocalInvocationIndex==0u)
        imageStore(blocks,brick,vec4(float(water==0u),float(water>5222u),0.,0.));
}
