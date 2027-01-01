#[compute]
#version 450
#include "res://addons/volumetric_clouds/common.glslinc"
layout(set=0,binding=4,rg8) uniform restrict writeonly image3D blocks;
layout(set=0,binding=5) uniform sampler3D model;

// FLOW_GRID is exactly divisible by 8 x 8 x 2. Each lane reads a pair of
// model centres along Z, sharing its peak water with the other three XY
// lanes in the same coarse brick. Only G retains the old water footprint.
shared float pairWater[64];
void seedFine() {
    ivec3 p=ivec3(gl_GlobalInvocationID)*ivec3(1,1,2);
    ivec3 q=p+ivec3(0,0,1);
    vec4 a=texelFetch(model,p,0);
    vec4 b=texelFetch(model,q,0);
    float h=(float(p.y)+.5)/float(textureSize(model,0).y);
    uint lane=gl_LocalInvocationIndex;
    pairWater[lane]=max(a.a*cumulusBase(h,a.a),b.a*cumulusBase(h,b.a));
    barrier();
    float peak=max(max(pairWater[lane],pairWater[lane^1u]),
                   max(pairWater[lane^8u],pairWater[lane^9u]));
    float dense=float(peak>.24);
    // Both live erosion (.048) and filtered sunlight (.07) vanish below
    // the threshold. The unfiltered distance query accounts for support.
    imageStore(blocks,p,vec4(float(cumulusCore(a)<.045),dense,0.,0.));
    imageStore(blocks,q,vec4(float(cumulusCore(b)<.045),dense,0.,0.));
}

// One workgroup per 8^3 atlas brick, exactly like hero_blocks.glsl. The v3
// modeling volume is four voxels per channel cell, so a brick spans 2^3 model
// texels. Include one texel of halo for trilinear support and profile bleed.
void main() {
    if (fineHeroDistance()) {
        seedFine();
        return;
    }
    // The compact v4 dispatch assigns one brick to each lane instead of
    // disabling 63 lanes. Keep the same model halo and both thresholds.
    bool compact=f.acShape.x==8. && (int(f.windStep.z)&4)!=0;
    ivec3 brick=ivec3(compact ? gl_GlobalInvocationID : gl_WorkGroupID);
    if (any(greaterThanEqual(brick,imageSize(blocks)))) return;
    if (!compact && (gl_LocalInvocationID.x!=0 || gl_LocalInvocationID.y!=0)) return;
    ivec3 modelSize=textureSize(model,0);
    ivec3 origin=brick*2;
    float peak=0.;
    float dense=0.;
    for (int z=-1;z<=2;z++) for (int y=-1;y<=2;y++) for (int x=-1;x<=2;x++) {
        ivec3 c=origin+ivec3(x,y,z);
        if (any(lessThan(c,ivec3(0))) || any(greaterThanEqual(c,modelSize))) continue;
        vec4 m=texelFetch(model,c,0);
        peak=max(peak,max(m.r,m.a));
        if (x>=0 && x<=1 && y>=0 && y<=1 && z>=0 && z<=1) {
            float h=(float(c.y)+.5)/float(modelSize.y);
            float water=f.acShape.x==8. ? m.a*cumulusBase(h,m.a) : m.a;
            dense=max(dense,water);
        }
    }
    // R seeds the distance-to-nonempty transform; G seeds the depth-inside
    // dense-mass transform. The thresholds are conservative for skipping.
    imageStore(blocks,brick,vec4(peak<=.012 ? 1. : 0., dense>.24 ? 1. : 0., 0., 0.));
}
