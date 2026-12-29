#[compute]
#version 450
#define SKY_SAMPLING
#define TOWER_SAMPLING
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

// Solar or lunar transmittance projected on a plane through the cloud base. This one
// integral feeds both surface shadows and air scattering below the clouds.
float middleDepth(vec3 p,vec3 source,vec4 layer,bool ac) {
    if (layer.z<=.001) return 0.;
    float slope=max(source.y,.075);
    int count=ac ? (f.quality.y>4. ? 10 : 6) : 5;
    float stride=layer.y/(slope*float(count));
    vec3 start=p+source*((layer.x-BASE)/slope);
    float phase=.5;
    if (f.acShape.x>3.5 && f.ac.z>.001) {
        float nearT=layerDistance(p,source,layer.x-BASE);
        float farT=layerDistance(p,source,layer.x+layer.y-BASE);
        start=p+source*nearT;
        if (ac) {
            // A shallow light ray can traverse tens of kilometres. Bound the
            // horizontal step relative to tower width to avoid dotted shadows.
            float span=(farT-nearT)*length(source.xz);
            float pitch=(f.quality.y>4. ? .36 : .53)*f.midMotion.x;
            if (span>pitch*float(count)) {
                // Lock the integration planes to the moving field. Sampling
                // each column at equal *heights* duplicates each small wisp
                // many times across the ground when sunlight is almost flat.
                pitch=max(pitch,layer.y/(max(.055,source.y)*76.));
                float anchor=dot(start.xz-f.midWind.xy,normalize(source.xz));
                phase=fract(.5-anchor/pitch);
                stride=pitch/length(source.xz);
                count=clamp(int(ceil(span/pitch-phase)),1,96);
            } else stride=(farT-nearT)/float(count);
        } else {
            stride=(farT-nearT)/float(count);
        }
    }
    float sum=0.;
    for(int i=0;i<count;i++) {
        vec3 samplePos=start+(float(i)+phase)*stride*source;
        float h=(altitude(samplePos)-layer.x)/layer.y;
        sum+=ac ? acDensity(samplePos,h,0.) : asDensity(samplePos,h,0.);
    }
    return sum*stride*layer.w*.74;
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
    vec3 p=vec3(0.,BASE,0.);
    p.xz=outer ? outerCenter()+xz*OUTER_SPAN : shadowCenter()+xz*SHADOW_SPAN;
    p.y=BASE-dot(p.xz,p.xz)*(.5/RADIUS);
    float sum=0.;
    vec3 source=directSource();
    if (litColumns() && f.cloud.x>.001) {
        int count=f.quality.y>4. ? 18 : 10;
        float stride=HEIGHT/(float(count)*max(source.y,.075));
        if (f.acShape.x>3.5 && f.ac.z>.001) stride=layerDistance(p,source,HEIGHT)/float(count);
        for (int i=0; i<count; i++) {
            sum+=broadDensity(p+(float(i)+.5)*stride*source);
        }
        sum*=stride*f.cloud.z*.65;
    }
    float ac=0.,asDepth=0.;
    if (litColumns()) {
        ac=middleDepth(p,source,f.ac,true);
        asDepth=middleDepth(p,source,f.stratus,false);
    }
    // Ground visibility plus separate optical depths for inter-layer shadows.
    imageStore(lightMap,id,vec4(exp(-sum-ac-asDepth),sum,ac,asDepth));
}
