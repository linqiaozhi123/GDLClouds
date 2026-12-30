#[compute]
#version 450
#include "res://addons/volumetric_clouds/common.glslinc"
layout(set=0,binding=4) uniform sampler2D lightMap;
layout(set=0,binding=5) uniform sampler2D localMean;
layout(set=0,binding=6,rgba16f) uniform restrict writeonly image2D shaftSums;

// Save four integrals along the ray. Compose stops at the actual scene
// depth, even on a foreground silhouette smaller than one shaft texel.
void main() {
    ivec2 id=ivec2(gl_GlobalInvocationID.xy);
    ivec2 size=imageSize(shaftSums);
    if (any(greaterThanEqual(id,size))) return;
    vec3 d=ray((vec2(id)+.5)/vec2(size));
    vec2 interval=shaftInterval(d);
    float span=interval.y-interval.x;
    if (span<=.001) {
        imageStore(shaftSums,id,vec4(0.));
        return;
    }
    float h=altitude(CAM);
    float slope=d.y+dot(CAM.xz,d.xz)/RADIUS;
    float base=lowestBase();
    vec2 origin=projectColumn(CAM+d*interval.x);
    vec2 delta=(d.xz-SUN.xz*(d.y/SUN.y))*span;
    // Spend more of the same budget along the long last interval. For
    // short projections the sun ray stays within a handful of texels.
    ivec4 taps=f.quality.y<5. ? ivec4(1,3,5,9) : ivec4(2,5,10,19);
    float projectedLength=length(delta);
    if (projectedLength<1.) taps=(taps+1)/2;
    float integral=0.;
    vec4 prefix=vec4(0.);
    vec4 ends=SHAFT_ENDS;
    float start=0.;
    for (int k=0;k<4;k++) {
        float end=ends.x;
        int count=taps.x;
        float stepSize=(end-start)/float(count);
        // Long projected steps would repeatedly hit or miss the same
        // narrow gap on adjacent rays, leaving false stripes on slopes.
        float filterWeight=smoothstep(.14,.56,stepSize*projectedLength);
        float sum=0.;
        for (int i=0;i<count;i++) {
            float u=start+(float(i)+.5)*stepSize;
            vec2 q=origin+delta*u;
            float t=interval.x+u*span;
            float y=h+t*(slope+t*(.5/RADIUS)*(1.-d.y*d.y));
            float fade=1.-smoothstep(base-.04,base+.32,y);
            vec2 rel=(q-shadowCenter())/COLUMN_SPAN;
            fade*=1.-smoothstep(.39,.49,max(abs(rel.x),abs(rel.y)));
            vec2 neighborhood=textureLod(localMean,rel+.5,0.).rg;
            float lit=neighborhood.g;
            if (filterWeight<1.) lit=mix(readColumns(lightMap,q).r,lit,filterWeight);
            // Open sky and uniformly covered regions both contribute zero.
            // Keep the shadow side weaker to preserve diffuse illumination.
            float beam=lit-neighborhood.r;
            sum+=(beam-.65*min(0.,beam))*fade*exp(-max(0.,y)*f.acShape.w-.09*t);
        }
        integral+=sum*(stepSize*span);
        prefix=vec4(prefix.yzw,integral);
        start=end;
        taps=taps.yzwx;
        ends=ends.yzwx;
    }
    imageStore(shaftSums,id,prefix);
}
