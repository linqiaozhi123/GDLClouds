#[compute]
#version 450
#include "res://addons/volumetric_clouds/common.glslinc"
layout(set=0,binding=4,rgba16f) uniform restrict writeonly image3D flowOut;
layout(set=0,binding=5,rgba8) uniform restrict writeonly image3D modelOut;
layout(set=0,binding=6) uniform sampler3D restDensity;
layout(set=0,binding=7) uniform sampler3D erosionNoise;
layout(push_constant, std430) uniform Convection { vec4 seconds; } motion;

// Local coordinates in metres. Each thermal has its own age and radius.
// A rising core spreads into a cap and sinks along its flanks. Vary the
// pulse lengths, so the small turrets do not swell in sync with the tower.
vec3 thermal(vec3 p,vec3 center,float radius,float phase,float height) {
    vec2 q=(p.xz-center.xz)/radius;
    float r2=dot(q,q);
    float top=(p.y-center.y)/radius;
    float wave=phase-.38*top;
    float pulse=sin(wave)+.20*sin(2.*wave-.55);
    float rise=exp2(-1.76*r2)*(.89-.55*r2);
    float collar=exp2(-1.42*r2-1.28*top*top);
    vec2 outward=collar*q*(.53*pulse-.26*cos(wave));
    return height*vec3(outward.x,rise*pulse,outward.y);
}

// A stream function gives paired eddies in a rising, sheared air mass.
// The large overturns and the smaller entraining wisps travel at different rates.
vec3 overturn(vec3 p,vec2 horizontal,float period,float phase) {
    float a=dot(p.xz,horizontal)/period+phase*.31;
    float b=(p.y-.24*p.x)/period-phase;
    vec2 xz=horizontal*sin(a)*cos(b);
    return vec3(xz.x,-cos(a)*sin(b),xz.y);
}

// Newly condensed water forms on a rising column anchored in the rest
// volume. Dry air eats into the top first, leaving a broad, connected foot.
// The visible condensation front recedes as the updraft loses its supply.
float plume(vec3 p,vec3 foot,float travel,float radius,float age) {
    float u=fract(age);
    float life=smoothstep(.0,.40,u)*(1.-smoothstep(.60,1.,u));
    vec3 rel=p-foot;
    // Return to the foot with zero speed before the next cycle starts.
    float up=travel*(u+.14*sin(3.14159*u))*smoothstep(0.,.46,life);
    float h=clamp(rel.y,0.,up);
    vec2 offset=rel.xz-h*vec2(.13,.075);
    float spread=clamp((up-h)/radius,0.,1.65);
    // Several unequal caps emerge from a common, flared stem. Subordinate
    // lobes lag the leader and shear outward as it entrains surrounding air.
    vec3 v=vec3(offset,rel.y-h)/radius;
    float dist=length(v*vec3(.86,1.,1.15));
    float s=life*mix(.65,1.,smoothstep(.25,.64,u));
    float d=life+.41*spread-dist;
    d=max(d,.79*s+.19*spread-length(v+vec3(.79,.16,.43)));
    d=max(d,.67*life+.22*spread-length(v+vec3(-.75,-.26,.60)));
    d=max(d,.79*life+.22*spread-length(v+vec3(.27,-.78,.31)));
    return d-(1.-life)*1.18;
}

void main() {
    ivec3 id=ivec3(gl_GlobalInvocationID);
    vec3 uv=(vec3(id)+.5)/vec3(imageSize(flowOut));
    vec3 p=uv*vec3(6000.,1900.,3000.)-vec3(3000.,0.,1500.);
    float t=motion.seconds.x;
    float anchor=smoothstep(145.,485.,p.y);
    float onset=smoothstep(0.,14.,t);
    vec3 d=thermal(p,vec3(-2020.,830.,-315.),395.,.079*t-1.1,160.);
    d+=thermal(p,vec3(-1180.,1415.,-95.),365.,.059*t+.55,184.);
    d+=thermal(p,vec3(-638.,1550.,156.),314.,.082*t-1.9,170.);
    d+=thermal(p,vec3(-555.,827.,300.),275.,.103*t+.6,128.);
    d+=thermal(p,vec3(75.,1340.,263.),261.,.068*t-2.7,206.);
    d+=thermal(p,vec3(680.,604.,906.),244.,.101*t-1.26,185.);
    d+=thermal(p,vec3(1240.,535.,760.),298.,.085*t+1.66,171.);
    d+=thermal(p,vec3(1740.,610.,930.),224.,.093*t-2.10,138.);
    d+=thermal(p,vec3(2240.,418.,552.),278.,.116*t+.24,124.);
    // Low-frequency shear increases with altitude. The cap and the main
    // shoulder move across one another while the condensation level stays put.
    d.x+=uv.y*(87.*sin(.032*t-.00102*p.x)+23.*sin(.053*t+.003*p.z));
    d.z+=uv.y*48.*sin(.042*t+.002*p.x);
    vec3 breeze=vec3(3.1,9.4,-1.45)*t;
    vec3 a=p-breeze;
    vec4 humidity=textureLod(shapeTex,a/3950.+vec3(.61,.16,.31),0.)-vec4(.53,.48,.48,.48);
    vec4 wisps=textureLod(shapeTex,(p-.72*breeze)/1370.+.067*humidity.gbr,0.)-vec4(.53,.48,.48,.48);
    vec3 curls=overturn(p,vec2(.8,.6),175.,.076*t)*41.
              +overturn(p,vec2(-.6,.8),104.,.106*t+.85)*23.;
    curls+=humidity.grb*82.+wisps.grb*31.;
    d=onset*anchor*d*vec3(.76,.55,.79)+smoothstep(0.,6.,t)*mix(.05,1.,anchor)*.57*curls;
    // Prevent loss of material at the guard shell, even as dense caps rise.
    d.y*=mix(1.,smoothstep(0.,236.,1900.-p.y),smoothstep(0.,36.,d.y));
    d.x*=smoothstep(0.,265.,3000.-abs(p.x));
    d.z*=smoothstep(0.,192.,1500.-abs(p.z));
    vec3 q=p-d;
    float mass=plume(q,vec3(-2135.,609.,-310.),453.,178.,t/83.+.19);
    mass=max(mass,plume(q,vec3(-1370.,1330.,-55.),392.,168.,t/95.+.64));
    mass=max(mass,plume(q,vec3(-815.,1100.,385.),438.,157.,t/86.+.035));
    mass=max(mass,plume(q,vec3(-215.,1200.,160.),493.,168.,t/107.+.28));
    mass=max(mass,plume(q,vec3(30.,1280.,272.),466.,148.,t/98.+.85));
    mass=max(mass,plume(q,vec3(680.,438.,910.),432.,149.,t/68.+.12));
    mass=max(mass,plume(q,vec3(1120.,350.,543.),381.,152.,t/73.+.70));
    mass=max(mass,plume(q,vec3(1650.,416.,935.),409.,168.,t/92.+.39));
    mass=max(mass,plume(q,vec3(2200.,268.,574.),303.,144.,t/71.+.91));
    // Undulate the shell on scales larger than the fine mixing below.
    vec2 lobes=textureLod(erosionNoise,(q-.74*breeze)/2270.+.05*humidity.rgb,0.).ba;
    mass+=.39*wisps.r+.29*wisps.g+.22*humidity.g;
    mass+=smoothstep(-.55,.06,mass)*(.70*(lobes.x-.56)+.29*(lobes.y-.53));
    // Grow from inside. A uniform opacity ramp would light up a large
    // silhouette at once when the first R8 quantization level is crossed.
    mass-=2.1*(1.-smoothstep(0.,19.,t));
    imageStore(flowOut,id,vec4(d,mass));

    // Voxel modeling fields (Nubis Cubed, pp. 85, 92). Filter the advected
    // rest volume over this cell, then combine it with local condensation.
    // Keep density scale independent so light wisps can have a wide profile.
    vec3 size=vec3(6000.,1900.,3000.);
    vec3 base=uv-d/size;
    if(f.acShape.x==8.) {
        // The baked v4 texel already has the correct filter footprint.
        // Repeated eight-tap filtering would soften it on the first tick.
        vec4 rest=textureLod(restDensity,base,0.);
        float crown=smoothstep(-.14,.59,mass);
        crown*=smoothstep(110.,295.,p.y)*smoothstep(0.,100.,1900.-p.y);
        vec4 fresh=vec4(crown,.80,.76,.54*crown);
        float amount=smoothstep(.0,.40,crown-rest.r);
        vec4 cell=vec4(max(rest.r,crown),mix(rest.gb,fresh.gb,amount),max(rest.a,fresh.a));
        cell.b*=clamp(1.+.0012*d.y,.78,1.22);
        if(any(equal(id,ivec3(0))) || any(equal(id,imageSize(modelOut)-1))) cell=vec4(0.);
        imageStore(modelOut,id,cell);
        return;
    }
    vec3 dx=.25/vec3(imageSize(modelOut));
    float avg=0., peak=0.;
    for(int i=0;i<8;i++) {
        vec3 sign3=vec3(i&1,(i>>1)&1,(i>>2)&1)*2.-1.;
        vec4 source=textureLod(restDensity,base+dx*sign3,0.);
        float r=f.acShape.x>=7. ? source.a : source.r;
        avg+=r*.125;
        peak=max(peak,f.acShape.x>=7. ? source.r*source.b : r);
    }
    float growing=smoothstep(.06,.88,mass);
    float water=max(avg,.56*growing);
    float scale=clamp(.30+.42*peak+.34*water+.10*anchor+.24*humidity.g,.15,1.);
    float profile=max(smoothstep(.0,.85,avg/scale),growing);
    float type=smoothstep(.065,.51,water+.24*anchor+.56*wisps.g+.0009*d.y-.12);
    imageStore(modelOut,id,vec4(profile,type,scale,avg));
}
