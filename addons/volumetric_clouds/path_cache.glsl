#[compute]
#version 450
#define TOWER_SAMPLING
#define LIGHT_INTEGRAL
#define HERO_SAMPLING
#include "res://addons/volumetric_clouds/common.glslinc"

layout(set=0,binding=4,rgba8) uniform restrict writeonly image3D samplesOut;
layout(set=0,binding=7) uniform sampler2D columnsTex;
layout(push_constant, std430) uniform Region {
    ivec4 rect; // unwrapped first cell and update size in the moving grid
    int deck;
    float pitch;
    int firstSlice;
    int sliceStride;
} region;

void main() {
    ivec3 id=ivec3(gl_GlobalInvocationID);
    id.z=region.firstSlice+region.sliceStride*id.z;
    if (any(greaterThanEqual(id.xy,region.rect.zw))) return;
    ivec3 size=imageSize(samplesOut);
    ivec2 cell=region.rect.xy+id.xy;
    int deck=region.deck;
    vec2 drift=deck==0 ? WIND : (deck==1 ? f.midWind.xy : f.midWind.zw);
    vec4 layer=deck==0 ? f.layer : (deck==1 ? f.ac : f.stratus);
    vec2 xz=(vec2(cell)+.5)*region.pitch+drift;
    float h=(float(id.z)+.5)/float(size.z);
    vec3 p=vec3(xz.x,layer.x+h*layer.y-.5*dot(xz,xz)/RADIUS,xz.y);
    vec3 lightDir=directSource();
    vec2 q=(xz-columnCenter())/COLUMN_SPAN;
    vec2 uv=(vec2(512.,258.)+(q+.5)*COLUMN_SIZE)/vec2(textureSize(columnsTex,0));
    vec3 depths=textureLod(columnsTex,uv,0.).rgb;
    float rho;
    LightPath path;
    if (deck==0) {
        rho=broadDensity(p);
        path=lightDepth(p,rho,.5,lightDir,1.,depths.x);
    } else {
        rho=deck==1 ? acDensity(p,h,0.) : asDensity(p,h,0.);
        path=selfDepth(p,rho,layer,lightDir,.5,deck==1,0.,deck==1 ? depths.y : depths.z);
    }
    // Interpolate visibility, not optical depth. Preserve a slower tail
    // for diffuse light in deep shadow. Compress the unbounded diffuse term.
    vec4 taps=vec4(exp(-.5*path.tau),path.phi/(1.+path.phi),rho,exp(-.085*path.tau));
    // Wrap only the two horizontal axes. All grid sides are powers of two.
    imageStore(samplesOut,ivec3(cell & (size.xy-1),id.z),taps);
}
