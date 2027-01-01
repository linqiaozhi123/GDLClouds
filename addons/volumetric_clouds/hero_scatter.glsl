#[compute]
#version 450
#include "res://addons/volumetric_clouds/common.glslinc"
layout(set=0,binding=4,r8) uniform restrict writeonly image3D diffuse;
layout(set=0,binding=5) uniform sampler3D transport;

// Gather warm irradiance from illuminated volumes along 16 sphere directions.
// Each chord loses energy both to the return path and to geometric spreading.
// This is a bounded secondary source approximation, not a diffusion solver.
void main() {
    ivec3 id=ivec3(gl_GlobalInvocationID);
    vec3 uv=(vec3(id)+.5)/vec3(imageSize(diffuse));
    float sum=0.;
    for (int i=0;i<16;i++) {
        float y=(float(i)+.5)*.125-1.;
        float a=float(i)*2.399963;
        vec3 axis=vec3(sqrt(1.-y*y)*vec2(cos(a),sin(a)),y).xzy;
        vec3 d=axis/vec3(6.,f.ac.y,3.);
        float t=0., ds=.04, trans=1., wideTrans=1.;
        for (int k=0;k<6;k++) {
            vec4 v=textureLod(transport,uv+(t+.5*ds)*d,0.);
            float tau=v.a*f.ac.w*ds;
            float attenuation=exp(-.27*tau);
            float source=.58*v.x+.42*v.y;
            float gathered=trans*(1.-attenuation)*source;
            if (f.acShape.x==8.) {
                // Higher orders spread beyond the local shadow of a lobe.
                // Reuse this chord and its broad sunlight moment, and keep
                // both integrals bounded by the returning transmittance.
                float wide=exp(-.065*tau);
                float flux=wideTrans*(1.-wide)*sqrt(v.y);
                gathered=mix(gathered,flux,.36);
                wideTrans*=wide*exp(-.68*ds);
            }
            sum+=gathered;
            trans*=attenuation*exp(-1.55*ds);
            t+=ds;
            ds*=1.56;
        }
    }
    imageStore(diffuse,id,vec4(sum/16.));
}
