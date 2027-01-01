#[compute]
#version 450
#define TOWER_SAMPLING
#define HERO_SAMPLING
#define HERO_DISTANCE
#include "res://addons/volumetric_clouds/common.glslinc"
layout(set=0,binding=4,rgba8) uniform restrict writeonly image3D transport;

layout(push_constant, std430) uniform DensityState { vec4 clock; } hero;
// Integrate filtered water for the v3/v4 light grid. The view march replaces
// the first 84 m with a local integral and looks up this grid at its endpoint.
// The v4 near field includes the same advected detail as the silhouette.
float voxelDensity(vec3 uv) {
    vec4 m=textureLod(heroTex,uv,0.);
    if(f.acShape.x==8.) return cumulusWater(m,uv.y);
    return f.acShape.x==7. ? sat(.49*m.a+.51*m.b*m.r) : m.r;
}
float lightDensity(vec3 p,float h) {
    vec3 uv=vec3(p.x/6.+.5,h,p.z/3.+.5);
    if (h<=0. || h>=1. || any(lessThan(uv,vec3(0.))) || any(greaterThan(uv,vec3(1.))))
        return 0.;
    return voxelDensity(uv);
}
// Static in the cloud's local frame. A change of view does not change the
// beam, the path to open sky or the source available to nearby droplets.
float skyVisibility(vec3 uv,vec3 axis) {
    vec3 dir=axis/vec3(6.,f.ac.y,3.);
    float sum=0.;
    float ds=.026;
    float t=0.;
    for (int i=0;i<10;i++) {
        vec3 q=uv+(t+.5*ds)*dir;
        if (q.y>1. || sum*f.ac.w>13.) break;
        sum+=ds*voxelDensity(q);
        t+=ds;
        ds*=1.39;
    }
    return exp(-.36*sum*f.ac.w);
}

void main() {
    ivec3 id=ivec3(gl_GlobalInvocationID);
    vec3 uv=(vec3(id)+.5)/vec3(imageSize(transport));
    vec3 p=vec3(uv.x*6.-3.,f.ac.x+uv.y*f.ac.y,uv.z*3.-1.5);
    p.y-=.5*dot(p.xz,p.xz)/RADIUS;
    vec3 sun=directSource();
    float distanceLeft=heroInterval(p,sun,vec2(0.,7.)).y;
    float depth=0.;
    int empty=0;
    // Midpoints along a straight world-space ray. The distant tail still
    // matters to high orders after the collimated beam has disappeared.
    for (float t=.012;t<distanceLeft;t+=.024) {
        vec3 a=p+t*sun;
        float h=(altitude(a)-f.ac.x)/f.ac.y;
        if (h<=0. || h>=1. || depth>54.) break;
        if(hero.clock.x>0. && (t<.013 || empty>=4)) {
            float safe=clearDistance(a,h);
            if(safe>.048) {
                // Keep the original 24 m lattice. The loop increment advances
                // one more sample, so leave the last partial step intact.
                t+=(floor(safe/.024)-1.)*.024;
                empty=4;
                continue;
            }
            empty=0;
        }
        float rho=lightDensity(a,h);
        empty=rho>0. ? 0 : empty+1;
        depth+=.024*f.ac.w*rho;
    }
    float sky=.28*skyVisibility(uv,vec3(0.,1.,0.));
    sky+=.18*(skyVisibility(uv,vec3(.8,.6,0.))+skyVisibility(uv,vec3(-.8,.6,0.))
             +skyVisibility(uv,vec3(0.,.6,.8))+skyVisibility(uv,vec3(0.,.6,-.8)));
    imageStore(transport,id,vec4(exp(-.36*depth),exp(-.078*depth),sky,voxelDensity(uv)));
}
