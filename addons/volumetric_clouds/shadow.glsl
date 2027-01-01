#[compute]
#version 450
#define SKY_SAMPLING
#define TOWER_SAMPLING
#define HERO_SAMPLING
#include "res://addons/volumetric_clouds/common.glslinc"
layout(set=0,binding=4,rgba16f) uniform restrict writeonly image2D lightMap;

// Integrate the sky once per frame. Equal areas on the projected disk
// sample cosine-weighted irradiance. The outer ring estimates lateral light.
// Align the azimuth quadrature to the sun, not to the viewing direction.
vec3 skyProbe(bool rim) {
    vec2 axis=SUN.xz;
    axis=dot(axis,axis)>.00001 ? normalize(axis) : vec2(0.,1.);
    vec3 flux=vec3(0.);
    int rings=rim ? 1 : 4;
    for (int j=0;j<rings;j++) {
        float y=rim ? .173 : sqrt((float(j)+.5)/4.);
        float r=sqrt(1.-y*y);
        for (int k=0;k<12;k++) {
            float a=(float(k)+.5)*.523598776;
            vec2 v=r*(axis*cos(a)+vec2(-axis.y,axis.x)*sin(a));
            flux+=atmosphere(vec3(v.x,y,v.y));
        }
    }
    return flux/float(rings*12);
}

// Coarse vertical extinction for ambient occlusion. Store the three layers
// separately: a patch of low cloud must not shadow a tower above it.
vec3 verticalDepth(vec2 xz) {
    vec3 sum=vec3(0.);
    float curvature=dot(xz,xz)*(.5/RADIUS);
    int count=f.quality.y>4. ? 8 : 5;
    for (int i=0;i<count;i++) {
        float h=(float(i)+.5)/float(count);
        vec3 p=vec3(xz.x,0.,xz.y);
        if (f.cloud.x>.001) {
            p.y=BASE+h*HEIGHT-curvature;
            sum.x+=broadDensity(p);
        }
        if (f.ac.z>.001) {
            p.y=f.ac.x+h*f.ac.y-curvature;
            sum.y+=acDensity(p,h,0.);
        }
        if (f.stratus.z>.001) {
            p.y=f.stratus.x+h*f.stratus.y-curvature;
            sum.z+=asDensity(p,h,0.);
        }
    }
    return sum*vec3(HEIGHT*f.cloud.z,f.ac.y*f.ac.w,f.stratus.y*f.stratus.w)/float(count);
}

// One optical-depth integral per deck serves clouds, terrain and air.
// layer = base altitude, thickness, coverage, extinction in km^-1.
float projectedDepth(vec3 p,vec3 source,vec4 layer,int deck,bool outer) {
    if (layer.z<=.001) return 0.;
    float rise=layer.x-altitude(p);
    float nearT=layerDistance(p,source,rise);
    float farT=layerDistance(p,source,rise+layer.y);
    bool localHero=deck==1 && f.acShape.x>=6.;
    if (localHero) {
        vec2 spanXZ=heroInterval(p,source,vec2(nearT,farT));
        nearT=spanXZ.x;
        farT=spanXZ.y;
    }
    bool bank=deck!=1 && localBanks();
    if (bank) {
        vec2 bounds=clippedBank(p,source,vec2(nearT,farT),deck==2);
        nearT=bounds.x;
        farT=bounds.y;
    }
    float span=farT-nearT;
    if (span<=0.) return 0.;
    vec3 start=p+source*nearT;
    bool fine=f.quality.y>4.;
    int count=deck==0 ? (fine ? 18 : 10) : (deck==1 ? (fine ? 10 : 6) : 5);
    // Share v4's condensation profile and moving detail with the camera.
    // The atlas footprint is independent of the current camera zoom.
    if (localHero) count=clamp(int(ceil(span/(outer ? .08 : .035))),1,192);
    if (bank) count=clamp(int(ceil(span/.20)),1,64);
    float stride=span/float(count);
    float phase=.5;

    // At grazing angles a height-only grid repeats small cloud silhouettes
    // along the light direction. Lock sample planes to the advected field.
    // Keep the same pitch across adjacent rays, including the curved horizon.
    float horizontal=length(source.xz);
    float pitch=deck==0 ? .46*SCALE : (deck==1 ?
        (f.acShape.x>3.5 ? .36 : .24)*f.midMotion.x : 1.4*f.midMotion.y);
    if (!fine) pitch*=1.5;
    if (outer) pitch=max(.62,pitch);
    // Decide the sampling mode once for the whole cascade. Testing each
    // local curved span against this threshold would leave a visible seam.
    float estimate=layer.y*horizontal/max(.015,source.y);
    if (!bank && !localHero && estimate>float(count)*pitch) {
        int budget=deck==0 ? (fine ? 48 : 32) : (deck==1 ? (fine ? 80 : 52) : 16);
        if (outer) budget=min(budget,32);
        // Estimate the shared grazing pitch at the reference point. At
        // the extreme limb fall back to a coarser full-length integral.
        pitch=max(pitch,max(estimate,span*horizontal)/float(budget));
        vec2 wind=deck==0 ? WIND : (deck==1 ? f.midWind.xy : f.midWind.zw);
        float anchor=dot(start.xz-wind,source.xz)/horizontal;
        phase=fract(.5-anchor/pitch);
        stride=pitch/horizontal;
        count=clamp(int(ceil(span/stride-phase)),1,budget);
    }

    float tau=0.;
    for (int i=0;i<count;i++) {
        vec3 samplePos=start+(float(i)+phase)*stride*source;
        float h=(altitude(samplePos)-layer.x)/layer.y;
        float rho=deck==0 ? broadDensity(samplePos) :
            (deck==1 ? acDensity(samplePos,h,0.) : asDensity(samplePos,h,0.));
        tau+=rho*(stride*layer.w);
        // Per-layer cutoff keeps upper cloud shadows independent of lower decks.
        if (tau>=16.) break;
    }
    return tau;
}

void main() {
    ivec2 id=ivec2(gl_GlobalInvocationID.xy);
    // A single workgroup refreshes just the sky probes, even with active
    // clouds. A full atlas dispatch also fills these two reserved texels.
    if (gl_NumWorkGroups.x==1u) {
        if (id==ivec2(0,0)) imageStore(lightMap,DOME_PROBE,vec4(skyProbe(false),1.));
        if (id==ivec2(1,0)) imageStore(lightMap,RIM_PROBE,vec4(skyProbe(true),1.));
        return;
    }
    ivec2 size=imageSize(lightMap);
    if (any(greaterThanEqual(id,size))) return;
    bool outer=id.x>=512;
    if (outer && id.y>=256) {
        if (id==DOME_PROBE || id==RIM_PROBE) {
            imageStore(lightMap,id,vec4(skyProbe(id==RIM_PROBE),1.));
        } else if (id.y>=258 && id.x<766) {
            vec2 q=(vec2(id-ivec2(512,258))+.5)/COLUMN_SIZE-.5;
            imageStore(lightMap,id,vec4(verticalDepth(columnCenter()+q*COLUMN_SPAN),1.));
        }
        return;
    }
    vec2 xz=outer ? (vec2(id-ivec2(512,0))+.5)/256.-.5 : (vec2(id)+.5)/512.-.5;
    vec3 p=vec3(0.,lightPlaneY(),0.);
    p.xz=outer ? outerCenter()+xz*OUTER_SPAN : shadowCenter()+xz*SHADOW_SPAN;
    vec3 tau=vec3(0.);
    vec3 source=directSource();
    if (litColumns()) {
        tau.x=projectedDepth(p,source,vec4(BASE,HEIGHT,f.cloud.x,f.cloud.z),0,outer);
        tau.y=projectedDepth(p,source,f.ac,1,outer);
        tau.z=projectedDepth(p,source,f.stratus,2,outer);
    }
    // Average the light that reaches the receiver at broken cloud edges.
    vec3 transmission=exp(-tau);
    imageStore(lightMap,id,vec4(transmission.x*transmission.y*transmission.z,transmission));
}
