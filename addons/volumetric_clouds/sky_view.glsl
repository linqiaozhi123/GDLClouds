#[compute]
#version 450
#define AIR_INTEGRATION
#include "res://addons/volumetric_clouds/common.glslinc"
layout(set=0,binding=4,rgba16f) uniform restrict writeonly image2D skyOut;
layout(set=0,binding=5) uniform sampler2D beamTex;

vec3 sunlightAt(float h,float mu) {
    float edge=horizonCos(h);
    if (mu<edge) return vec3(0.);
    vec2 q=sqrt(vec2(sat((mu-edge)/(1.-edge)),sat(h/AIR_TOP)));
    return textureLod(beamTex,tableUV(q,textureSize(beamTex,0)),0.).rgb;
}

// Sky-view radiance depends on the view elevation and the azimuth relative
// to the sun. Rotating the camera never requires another integration.
void main() {
    ivec2 id=ivec2(gl_GlobalInvocationID.xy);
    ivec2 size=imageSize(skyOut);
    if (any(greaterThanEqual(id,size))) return;
    vec2 q=vec2(id)/vec2(size-1);
    float h=clamp(altitude(CAM),0.,79.9);
    vec3 up=normalize(vec3(CAM.x,RADIUS+CAM.y,CAM.z));
    float sunY=clamp(dot(SUN,up),-1.,1.);
    float theta=mix(asin(horizonCos(h)),1.570796327,q.y*q.y);
    float y=sin(theta);
    float mu=clamp(y*sunY+cos(theta)*sqrt(max(0.,1.-sunY*sunY))*cos(q.x*3.14159265),-1.,1.);
    float phaseR=.059683104*(1.+mu*mu);
    float g=f.airModel.w;
    float p=1.+g*g-2.*g*mu;
    float phaseM=.11936621*(1.-g*g)*(1.+mu*mu)/((2.+g*g)*p*sqrt(p));
    float end=airDistance(h,y);
    vec3 transmission=vec3(1.);
    vec3 radiance=vec3(0.);
    float t=0.;
    for (int i=1;i<=32;i++) {
        float next=end*sqr(float(i)/32.);
        float mid=.5*(t+next);
        float sampleH=pathHeight(h,y,mid);
        float solarCos=((RADIUS+h)*sunY+mid*mu)/(RADIUS+sampleH);
        vec3 sun=sunlightAt(sampleH,solarCos);
        vec3 profile=airProfile(sampleH);
        vec3 rayleigh=molecules()*profile.x;
        float mie=.91*aerosol()*profile.y;
        vec3 sigma=airOpticalDepth(profile);
        vec3 trans=exp(-sigma*(next-t));
        // A broad diffuse term approximates scattered sky and ground return.
        // Direct illumination uses the full spectral path towards the sun.
        vec3 diffuse=vec3(.006,.012,.023)*smoothstep(-.08,.34,solarCos)*exp(-sampleH*.055);
        vec3 source=sun*(phaseR*rayleigh+phaseM*mie)+diffuse*(rayleigh+mie);
        radiance+=transmission*source*(1.-trans)/max(vec3(1e-8),sigma);
        transmission*=trans;
        t=next;
    }
    imageStore(skyOut,id,vec4(vec3(11.8,14.,14.6)*radiance,1.));
}
