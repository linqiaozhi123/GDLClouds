#[compute]
#version 450
#include "res://addons/volumetric_clouds/common.glslinc"
layout(set=0,binding=4) uniform sampler2D lightMap;
layout(set=0,binding=5,rg16f) uniform restrict writeonly image2D localMean;

// An 8x8 group shares a four-cell apron. Filter each of the 16x16
// cells over four quadrants before computing the 9x9 reference.
shared float tile[16][16];
shared float rows[16][8];
void main() {
    ivec2 id=ivec2(gl_GlobalInvocationID.xy);
    ivec2 lane=ivec2(gl_LocalInvocationID.xy);
    vec2 stepSize=COLUMN_SPAN/vec2(imageSize(localMean));
    for (int j=0;j<16;j+=8) for (int i=0;i<16;i+=8) {
        vec2 q=(vec2(id+ivec2(i,j)) - 3.5)*stepSize - .5*COLUMN_SPAN;
        vec2 p=shadowCenter()+q;
        vec2 a=.25*stepSize;
        vec2 b=vec2(a.x,-a.y);
        tile[lane.y+j][lane.x+i]=.25*(readColumns(lightMap,p-a).r+readColumns(lightMap,p+a).r
                                    +readColumns(lightMap,p-b).r+readColumns(lightMap,p+b).r);
    }
    barrier();
    for (int j=lane.y;j<16;j+=8) {
        float row=0.;
        for (int i=0;i<9;i++) row+=tile[j][lane.x+i];
        rows[j][lane.x]=row;
    }
    barrier();
    float visibility=0.;
    for (int i=0;i<9;i++) visibility+=rows[lane.y+i][lane.x];
    imageStore(localMean,id,vec4(visibility/81.,tile[lane.y+4][lane.x+4],0.,0.));
}
