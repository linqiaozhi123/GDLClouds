#[compute]
#version 450
#define BAKE_ENVELOPE
#include "res://addons/volumetric_clouds/common.glslinc"
layout(set=0,binding=4,r8) uniform restrict writeonly image3D envelopeOut;
layout(set=0,binding=5,r8) uniform restrict writeonly image3D occupiedOut;
shared uint occupied;

vec3 thermalSeed(vec2 cell) {
    vec3 a=fract(cell.xyx*vec3(.1031,.1030,.0973));
    a+=dot(a,a.yzx+33.33);
    return fract((a.xxy+a.yzz)*a.zyx);
}

// One short condensation shelf supports a few staggered updrafts.
// Heights and secondary lobes use a separate random stream from position.
float cluster(vec2 q,vec2 cell,float h,float growth) {
    vec2 key=mod(cell+PATCH_COUNT*.5,PATCH_COUNT)-PATCH_COUNT*.5;
    vec3 seed=thermalSeed(key+vec2(11.,5.));
    vec2 center=(.18+.64*seed.yz);
    vec2 dx=q-(cell+center)*PATCH_SIZE;
    vec2 radial=dx/vec2(1.92+1.17*seed.z,1.69+.91*seed.y);
    float r2=dot(radial,radial);
    if (r2>=2.48) return 0.;
    vec4 air=textureLod(weatherTex,(key+center)*PATCH_SIZE/38.+vec2(.41,.29),0.);
    float wet=.17+.72*f.ac.z+.13*(air.r-.5);
    float activeGroup=smoothstep(-.04,.055,wet-seed.x);
    if (activeGroup<=0.) return 0.;
    float angle=(seed.y-.5)*.94;
    float cs=cos(angle),sn=sin(angle);
    vec2 p=mat2(cs,-sn,sn,cs)*dx;
    float lift=(f.ac.z-.60)*.45+.17*(air.r-.5)-.12*(1.-smoothstep(.04,.29,f.ac.z));
    float shelf=.157-.213*r2-4.4*sqr(max(h-.062,0.));
    shelf+=growth*(.058+.17*(air.a-.5)-.31*h);
    float body=-2.;
    for (int i=0;i<5;i++) {
        float k=float(i);
        vec3 site=thermalSeed(key*3.17+vec2(k+31.,seed.z*19.+7.));
        float maturity=smoothstep(-.085,.065,.34+.43*f.ac.z-site.x);
        if (maturity<=0.) continue;
        vec3 shape=thermalSeed(key*1.87+vec2(58.+k,3.8+seed.y*9.));
        // Stagger the five possible cores along a short, irregular front.
        vec2 offset=(site.yz-.5)*vec2(2.72+seed.z,2.1+seed.y);
        offset.x=mix(offset.x,(k-2.)*.84,.58);
        float height=.39+.51*shape.x+.15*(air.g-.5);
        height*=mix(.48,1.,maturity);
        float width=.53+.28*shape.y+.12*seed.z;
        vec2 drift=h*vec2(.18+.24*shape.z,.25*(shape.y-.5));
        vec2 r=(p-offset-drift)/width;
        float cap=max(0.,(h-height+.245)/.245);
        float stem=dot(r,r)+cap*cap;
        vec2 bud=r-vec2((shape.z-.5)*1.52,.43);
        float lobe=1.62*dot(bud,bud)+sqr((h-height+.17)*5.7);
        float core=.34*(1.-min(stem,lobe))-.082*h-(1.-maturity)*.96;
        body=max(body,core);
    }
    float mass=max(shelf,body)+lift;
    // Store signed distance-like headroom on both sides of the boundary.
    // Fade before truncation so noise cannot reveal a planar cutoff.
    return sat(mass+.52)*activeGroup*(1.-smoothstep(1.52,2.48,r2));
}

void main() {
    ivec3 id=ivec3(gl_GlobalInvocationID);
    ivec3 size=imageSize(envelopeOut);
    // Each 8x8x4 group also emits one occupancy voxel for the view march.
    if (gl_LocalInvocationIndex==0u) occupied=0u;
    barrier();
    vec2 tile=(vec2(id.xy)+.5)*PATCH_COUNT/vec2(size.xy);
    float h=float(id.z)/float(size.z-1);
    // Centres are inset by 18%. At the maximum radius a patch extends
    // less than half a cell beyond its edge, hence at most four candidates.
    vec2 first=floor(tile-.5);
    float growth=smoothstep(.32,.73,f.ac.z)*smoothstep(.55,1.8,f.ac.y);
    float fieldValue=0.;
    for (int j=0;j<2;j++) for (int i=0;i<2;i++)
        fieldValue=max(fieldValue,cluster(tile*PATCH_SIZE,first+vec2(i,j),h,growth));
    imageStore(envelopeOut,id,vec4(fieldValue));
    if (fieldValue>0.) atomicOr(occupied,1u);
    barrier();
    if (gl_LocalInvocationIndex==0u)
        imageStore(occupiedOut,ivec3(gl_WorkGroupID),vec4(float(occupied)));
}
