#[compute]
#version 450
#define AIR_INTEGRATION
#include "res://addons/volumetric_clouds/common.glslinc"
layout(set=0,binding=4,rgba16f) uniform restrict writeonly image2D beamOut;

// Solar transmittance versus altitude and zenith cosine. Allocate most of
// the cells to grazing beams and low altitudes where extinction changes fast.
void main() {
    ivec2 id=ivec2(gl_GlobalInvocationID.xy);
    ivec2 size=imageSize(beamOut);
    if (any(greaterThanEqual(id,size))) return;
    vec2 q=vec2(id)/vec2(size-1);
    float h=AIR_TOP*q.y*q.y;
    float mu=mix(horizonCos(h),1.,q.x*q.x);
    float end=airDistance(h,mu);
    vec3 column=vec3(0.);
    float t=0.;
    for (int i=1;i<=48;i++) {
        float next=end*sqr(float(i)/48.);
        column+=airProfile(pathHeight(h,mu,.5*(t+next)))*(next-t);
        t=next;
    }
    imageStore(beamOut,id,vec4(exp(-airOpticalDepth(column)),1.));
}
