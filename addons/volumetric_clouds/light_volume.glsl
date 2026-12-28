#[compute]
#version 450
#define TOWER_SAMPLING
#define LIGHT_INTEGRAL
#include "res://addons/volumetric_clouds/common.glslinc"
layout(set=0,binding=4,rgba16f) uniform restrict writeonly image3D volumeOut;
layout(set=0,binding=7) uniform sampler2D columnsTex;

// Cache transport, not radiance. Keep the spectrum and phase function live.
void main() {
    ivec3 id=ivec3(gl_GlobalInvocationID);
    ivec3 size=imageSize(volumeOut);
    if (any(greaterThanEqual(id,size))) return;
    vec3 uv=(vec3(id)+.5)/vec3(size);
    vec2 xz=lightCenter(float(size.x))+(uv.xy-.5)*LIGHT_SPAN;
    float h=uv.z;
    vec3 p=vec3(xz.x,f.ac.x+h*f.ac.y-.5*dot(xz,xz)/RADIUS,xz.y);
    float rho=acDensity(p,h,0.);
    vec2 q=(p.xz-columnCenter())/COLUMN_SPAN;
    vec2 sampleUV=(vec2(512.,258.)+(q+.5)*COLUMN_SIZE)/vec2(textureSize(columnsTex,0));
    float column=textureLod(columnsTex,sampleUV,0.).g;
    LightPath path=selfDepth(p,rho,f.ac,directSource(),.5,true,0.,column);
    float phi=max(0.,path.deposits.x-path.deposits.y);
    imageStore(volumeOut,id,vec4(exp(-.5*path.tau),phi,rho,exp(-path.tau)));
}
