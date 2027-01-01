#[compute]
#version 450
#include "res://addons/volumetric_clouds/common.glslinc"
layout(set=0,binding=4,r8) uniform restrict writeonly image3D evolved;
layout(set=0,binding=5) uniform sampler3D restDensity;
layout(set=0,binding=6) uniform sampler3D flow;
layout(set=0,binding=7) uniform sampler3D modeling;
layout(set=0,binding=8) uniform sampler3D erosionNoise;
layout(push_constant, std430) uniform Convection { vec4 seconds; } motion;

void main() {
    ivec3 id=ivec3(gl_GlobalInvocationID);
    ivec3 extent=imageSize(evolved);
    if (any(greaterThanEqual(id,extent))) return;
    vec3 uv=(vec3(id)+.5)/vec3(extent);
    vec3 span=vec3(6000.,1900.,3000.);
    vec4 parcel=textureLod(flow,uv,0.);
    float rho=textureLod(restDensity,uv-parcel.xyz/span,0.).r;
    vec4 model=textureLod(modeling,uv,0.);
    if (rho>0. || model.r>0. || parcel.w>-.18) {
        // Up-res once per simulation tick. All rays subsequently see the
        // very same eroded density, including shadow and lighting lookups.
        float t=motion.seconds.x;
        vec3 q=(uv*span-vec3(2.2,7.65,-1.31)*t-.48*parcel.xyz)/1120.;
        vec4 n=textureLod(erosionNoise,q,0.);
        vec4 fine=textureLod(erosionNoise,2.23*q+.037*n.rgb,0.);
        float profile=model.r;
        float type=model.g;
        float scale=model.b;
        float wisps=mix(n.r,n.g,profile);
        float billows=mix(n.b,n.a,.72*sqrt(sqrt(profile)));
        float noise=mix(wisps,billows,type);
        float tiny=mix(fine.g,fine.a,type);
        // Retain unresolved features of the original sculpture. A broader
        // stem grows beneath the new caps and recedes as they evaporate.
        float residual=rho-model.a;
        float body=clamp(profile+1.08*residual,0.,1.);
        float threshold=clamp(.35+1.04*(.5-noise)+.44*(.5-tiny)-.075*type,.09,.72);
        float cut=sat((body-threshold)/(1.-threshold));
        float wet=scale*pow(cut,.54+.19*scale);
        // Break a developing cap into clusters before it reaches the visible
        // edge. Match the erosion scales to its radius, with relatively dry
        // channels where adjacent cells meet.
        float crest=parcel.w+.83*(n.b-.53)+.53*(n.a-.51)+.24*(fine.b-.53)+.28*(fine.g-.5);
        float crown=smoothstep(-.065,.48,crest)*smoothstep(-.165,.32,parcel.w);
        float floorFade=smoothstep(145.,305.,uv.y*span.y);
        float capFade=smoothstep(0.,105.,(1.-uv.y)*span.y);
        float airborne=1.-smoothstep(.0,.26,model.a);
        float mass=max(.49*rho+.51*wet*(1.-.70*airborne),.48*crown*floorFade*capFade);
        float humidity=.0018*parcel.y+.41*(tiny-.5)+.46*(noise-.5);
        mass*=clamp(1.+(1.32-.95*mass)*humidity,.08,1.8);
        rho=mix(rho,mass,smoothstep(0.,7.,t));
    }
    if (any(equal(id,ivec3(0))) || any(equal(id,extent-1))) rho=0.;
    imageStore(evolved,id,vec4(rho));
}
