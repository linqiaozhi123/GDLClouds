#[compute]
#version 450
#define AIR_INTEGRATION
#include "res://addons/volumetric_clouds/common.glslinc"
layout(set=0,binding=4,rgba16f) uniform restrict writeonly image2D multipleOut;
layout(set=0,binding=5) uniform sampler2D beamTex;

// One 8x8 workgroup per texel. Each lane integrates one equal solid angle
// on the sphere, accumulating the direct source and the response to unit
// isotropic incident radiance. No dependence on the observer or time.
shared vec3 firstOrder[64];
shared vec3 response[64];

void main() {
    ivec2 id=ivec2(gl_WorkGroupID.xy);
    vec2 q=vec2(id)/vec2(imageSize(multipleOut)-1);
    float h=AIR_TOP*q.y*q.y;
    float u=1.5*q.x-.5;
    float sunY=u*abs(u);
    int i=int(gl_LocalInvocationIndex);
    float y=(float(i)+.5)/32.-1.;
    float az=float(i)*2.39996323;
    float mu=y*sunY+sqrt(max(0.,(1.-y*y)*(1.-sunY*sunY)))*cos(az);
    float r=RADIUS+h;
    bool ground=y<horizonCos(h);
    float end=airDistance(h,y);
    if (ground) {
        float b=-r*y;
        float c=h*(2.*RADIUS+h);
        end=c/(b+sqrt(max(0.,b*b-c)));
    }

    const float inv4PI=.07957747155;
    const float albedo=.12;
    vec3 direct=vec3(0.), gain=vec3(0.), throughput=vec3(1.);
    float t=0.;
    for (int j=1;j<=20;j++) {
        float fStep=float(j)/20.;
        // Place short segments at the denser end of the ray.
        float next=end*(ground ? 1.-sqr(1.-fStep) : sqr(fStep));
        float mid=.5*(t+next);
        float z=pathHeight(h,y,mid);
        float solarCos=(r*sunY+mid*mu)/(RADIUS+z);
        vec3 profile=airProfile(z);
        vec3 sigma=airOpticalDepth(profile);
        vec3 scatter=molecules()*profile.x+MIE_ALBEDO*aerosol()*profile.y;
        vec3 tr=exp(-sigma*(next-t));
        vec3 weight=throughput*(1.-tr)*scatter/max(sigma,vec3(1e-8));
        // Approximate redistribution as isotropic for the indirect field.
        // The view integral retains the directional single-scattering lobes.
        direct+=weight*sunlightAt(beamTex,z,solarCos)*inv4PI;
        gain+=weight;
        throughput*=tr;
        t=next;
    }
    if (ground) {
        float cosine=(r*sunY+end*mu)/RADIUS;
        direct+=throughput*albedo*(4.*inv4PI)*max(cosine,0.)*sunlightAt(beamTex,0.,cosine);
        gain+=throughput*albedo;
    }
    firstOrder[i]=direct;
    response[i]=gain;
    for (int stride=32;stride>0;stride>>=1) {
        barrier();
        if (i<stride) {
            firstOrder[i]+=firstOrder[i+stride];
            response[i]+=response[i+stride];
        }
    }
    if (i==0) {
        // Sum the geometric series <L1> / (1 - <gain>) per channel.
        vec3 field=firstOrder[0]/max(vec3(.64),64.-response[0]);
        imageStore(multipleOut,id,vec4(field,1.));
    }
}
