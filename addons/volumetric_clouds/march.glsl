#[compute]
#version 450
#define SKY_SAMPLING
#define TOWER_SAMPLING
#define LIGHT_INTEGRAL
#include "res://addons/volumetric_clouds/common.glslinc"
layout(set=0,binding=4,rgba16f) uniform restrict writeonly image2D cloudOut;
layout(set=0,binding=5,rgba16f) uniform restrict writeonly image2D distanceOut;
layout(set=0,binding=6) uniform sampler2D sceneDepth;
layout(set=0,binding=7) uniform sampler2D columnsTex;
layout(set=0,binding=9) uniform sampler3D volumeTex;
layout(set=0,binding=10) uniform sampler3D occupancyTex;
layout(set=0,binding=14,r16f) uniform restrict writeonly image2D flashOut;

LightPath towerLight(vec3 p,float rho,vec3 lightDir,float jitter,float detail,float column) {
    float side=float(textureSize(volumeTex,0).x);
    vec2 q=(p.xz-lightCenter(side))/LIGHT_SPAN;
    vec2 rel=abs((p.xz-CAM.xz)/LIGHT_SPAN);
    float blend=1.-smoothstep(.425,.48,max(rel.x,rel.y));
    if (f.windStep.z<.5 || blend<=0.)
        return selfDepth(p,rho,f.ac,lightDir,jitter,true,detail,column);
    // Preserve tight self shadows with a short local ray before sampling
    // the remaining path from a world-space field shared by many rays.
    float heightLeft=lightDir.y>=0. ? f.ac.x+f.ac.y-altitude(p) : altitude(p)-f.ac.x;
    float stepLen=min(.12*f.midMotion.x, max(0.,heightLeft)/max(.07,abs(lightDir.y)));
    vec3 nearP=p+lightDir*(stepLen*.5);
    float mid=acDensity(nearP,(altitude(nearP)-f.ac.x)/f.ac.y,detail);
    vec3 farP=p+lightDir*stepLen;
    vec3 uv=vec3(q+.5+lightDir.xz*stepLen/LIGHT_SPAN,(altitude(farP)-f.ac.x)/f.ac.y);
    vec4 v=textureLod(volumeTex,uv,0.);
    float localOD=(.22*rho+.78*mid)*stepLen*f.ac.w;
    float tau=localOD-2.*log(max(.00001,v.r));
    // High sub-voxel transmittance variance signals a mixed boundary.
    float variance=max(0.,v.a-v.r*v.r);
    float trust=1.-smoothstep(.02,.22,variance);
    float phi=v.g*mix(.45,1.,trust)*smoothstep(.0,.22,v.b+mid);
    LightPath cached=LightPath(tau,phi);
    if (blend<1.) {
        LightPath full=selfDepth(p,rho,f.ac,lightDir,jitter,true,detail,column);
        cached.tau=mix(full.tau,tau,blend);
        cached.phi=mix(full.phi,phi,blend);
    }
    return cached;
}

// The sky can illuminate regions in shadow from the sun. Estimate the
// overhead optical thickness independently of the solar shadow projection.
vec3 skyColumns(vec3 pos,vec3 rho) {
    vec2 q=(pos.xz-columnCenter())/COLUMN_SPAN;
    float edge=max(abs(q.x),abs(q.y));
    vec3 proxy=rho*vec3(HEIGHT*f.cloud.z,f.ac.y*f.ac.w,f.stratus.y*f.stratus.w)*.43;
    if (edge>=.49) return proxy;
    vec2 uv=(vec2(512.,258.)+(q+.5)*COLUMN_SIZE)/vec2(textureSize(columnsTex,0));
    vec3 column=textureLod(columnsTex,uv,0.).rgb;
    return mix(column,proxy,smoothstep(.36,.49,edge));
}

// Single and low orders keep their directional lobe. The high-order term
// carries the incident spectrum but has no dependence on the view angle.
vec3 lighting(float mu,float phase,float rho,LightPath path,float occluderTau,
              vec3 incident,vec3 diffuseSource,vec3 sky) {
    float first=phase*exp(-path.tau);
    float few=.43*exp(-path.tau*.28);
    float edge=mix(.39,1.06,1.-exp(-rho*5.));
    edge=mix(edge,1.,smoothstep(.34,.99,mu));
    float forward=(first+few)*edge*exp(-occluderTau);
    float phi=path.phi;
    // Increase fill at intermediate depths, with a soft ceiling in dense
    // cores. The full path (including disconnected banks) still occludes.
    float escape=1./(1.+.058*path.tau);
    float diffuse=f.solarTint.w*.42*phi/(1.+1.24*phi)*escape;
    diffuse*=smoothstep(.0,.22,rho)*exp(-.35*occluderTau);
    return sky+incident*forward+diffuseSource*diffuse;
}

struct Radiance {
    vec3 scattered;
    float trans;
    float weighted;
    float first;
    float drift;
    float veil;
    float flash;
};

void marchSegment(inout Radiance result, vec2 interval, int mask, vec3 d, vec3 air, vec3 mist,
                  vec3 sun,vec3 ambient,vec3 horizonLight,float mu,float phase,float jitter) {
    float len=interval.y-interval.x;
    if (len<.001 || mask==0) return;
    bool low=(mask&1)!=0;
    bool ac=(mask&2)!=0;
    bool stratus=(mask&4)!=0;
    bool towers=ac && f.acShape.x>3.5;
    bool towerOnly=mask==2 && towers;
    // Only turrets also consume their own projected shadow. The other
    // single-layer modes get all their self-shadowing from the light ray.
    bool crossShadow=litColumns() && (towers || (low && (f.ac.z>.001 || f.stratus.z>.001))
        || (ac && (f.cloud.x>.001 || f.stratus.z>.001)) || (stratus && (f.cloud.x>.001 || f.ac.z>.001)));
    bool direct=f.optics.w>0. && (SUN.y>-.093 || f.moonlight.w>0.);
    vec3 lightDir=directSource();
    float focus=smoothstep(.976,.999,mu);
    float sunset=afterglow();
    float warm=exp(8.4*(mu-1.))*(1.-.6*smoothstep(.30,.60,d.y));
    float vivid=clearTwilight();
    float pixelAngle=2.*f.up.w/float(imageSize(cloudOut).y);
    float slant=.29*HAZE*smoothstep(.012,.085,SUN.y)*(1.-smoothstep(.19,.43,SUN.y))/max(.08,SUN.y);
    float cutoff=mix(.0025,.000002,focus);
    // Thin decks need fewer samples unless the view grazes the cloud base.
    float budget=low ? 1. : (ac ? .48 : .25);
    if (ac) budget=max(budget,.43+.26*smoothstep(1.,8.,len));
    if (towers) budget=max(budget,1.);
    // A second cloud layer can split one continuous crossing into several
    // events. Allocate the budget by crossed height instead of paying for a
    // complete slab at every event. Retain full sampling on long grazing rays.
    float midSlope=d.y+dot(CAM.xz+d.xz*(.5*(interval.x+interval.y)),d.xz)/RADIUS;
    float depth=min(low ? HEIGHT : FAR,min(ac ? f.ac.y : FAR,stratus ? f.stratus.y : FAR));
    float fraction=sat(len*abs(midSlope)/depth);
    budget*=mix(.22,1.,max(fraction,smoothstep(3.,13.,len)));
    float steps=(1.+.44*focus)*f.quality.x*budget*mix(1.,1.74,smoothstep(3.,19.,len));
    float ratio=1.01+28.*smoothstep(4.,48.,len)/(1.+interval.x*.45);
    float growth=log(ratio)/steps;
    float initial=max(.003,len*growth/(ratio-1.));
    float t=interval.x+jitter*initial;
    float skipped=0.;
    int empty=0;
    // The filtered binary mask is zero only in the interior of empty blocks.
    // Stay within half a block minus the trilinear envelope footprint.
    float maxSlope=abs(d.y)+(length(CAM.xz)+interval.y)/RADIUS;
    float jump=min(.40*f.midMotion.x,.06*f.ac.y/max(.001,maxSlope));
    for(int i=0;i<352;i++) {
        if (t>=interval.y || result.trans<cutoff) break;
        float ds=initial+(t-interval.x)*growth;
        // Use the wider of the pixel footprint and the axial sample spacing.
        // Smooth transitions keep the cloud edge stable as FOV/quality change.
        float footprint=max(t*pixelAngle,.23*ds);
        float coarse=smoothstep(.03,.19,footprint/SCALE);
        float acDetail=1.-smoothstep(.025,.14,footprint/f.midMotion.x);
        vec3 pos=CAM+d*t;
        float y=altitude(pos);
        vec3 h=(y-vec3(BASE,f.ac.x,f.stratus.x))/vec3(HEIGHT,f.ac.y,f.stratus.y);
        if (towerOnly && jump>2.*ds && empty>0) {
            vec2 q=(pos.xz-f.midWind.xy)/f.midMotion.x+f.wind.zw;
            if (textureLod(occupancyTex,towerCoord(q,h.y),0.).r==0.) {
                t+=jump;
                skipped=0.;
                continue;
            }
        }
        vec3 rho=vec3(0.);
        if (low) {
            float raw=field(pos,h.x,coarse);
            if (mask==1 && raw<-.043) {
                empty++;
                skipped=empty>=2 && ds<.22*SCALE ? ds : 0.;
                // In the dry part of a weather cell the signed field is well
                // below even maximum erosion. Bound strides by the detail
                // scale and retrace from the first skipped step on re-entry.
                if (empty>=3 && raw<-.165 && ds<.073*SCALE)
                    skipped=min(3.*ds,.22*SCALE-ds);
                t+=ds+skipped;
                continue;
            }
            if (skipped>0.) {
                t-=skipped;
                skipped=0.;
                empty=0;
                continue;
            }
            empty=0;
            // Erosion is at least mix(-.042,.043,coarse). Keep a small
            // rounding margin and leave the stride/retrace decision above intact.
            if (raw>=mix(-.042,.043,coarse)-.000001)
                rho.x=sat((raw-erosion(pos,h.x,t,coarse))*5.8);
        }
        if (ac) rho.y=acDensity(pos,h.y,acDetail);
        if (towerOnly) {
            // In empty space, probe at up to twice the step. Revisit the
            // skipped sample before integrating a newly detected edge.
            if (rho.y<=0.) {
                empty++;
                skipped=empty>=2 && ds<min(.115*f.midMotion.x,.06*f.ac.y) ? ds : 0.;
                t+=ds+skipped;
                continue;
            }
            if (skipped>0.) {
                t-=skipped;
                skipped=0.;
                empty=0;
                continue;
            }
            empty=0;
        }
        if (stratus) rho.z=asDensity(pos,h.z,1.-smoothstep(.045,.22,footprint/f.midMotion.y));
        vec3 sigma=rho*vec3(f.cloud.z,f.ac.w,f.stratus.w);
        float extinction=dot(sigma,vec3(1.));
        if (extinction>.0) {
            // When layers intersect, add absorption per metre and weight each
            // source by that medium's share. Never composite whole slabs twice.
            vec3 share=sigma/extinction;
            vec3 shadow=crossShadow ? depthAbove(readColumns(columnsTex,projectColumn(pos)),y) : vec3(0.);
            vec3 column=skyColumns(pos,rho);
            vec3 overhead=column*(1.-smoothstep(vec3(.04),vec3(.81),h));
            float skyDepth=dot(overhead,vec3(1.));
            float openSky=exp(-.155*skyDepth);
            float lateral=exp(-.047*skyDepth);
            vec3 sky=ambient*(.10+.54*openSky)+horizonLight*(.08+.22*lateral);
            // Aerosols filter incoming light before it enters the cloud.
            // Only water droplets contribute to the diffusion source.
            float aerosolDepth=slant*exp(-max(0.,y)*f.acShape.w);
            vec3 incident=sun*exp(-.85*aerosolDepth);
            vec3 diffuseSource=incident;
            if (sunset>0.) {
                float depression=min(0.,SUN.y+dot(pos.xz,SUN.xz)/RADIUS);
                float clearance=y-.5*RADIUS*depression*depression;
                float beam=smoothstep(.12,3.15,clearance);
                // Long grazing paths filter sunlight more strongly in the
                // blue. The diffuse dome still lights the part in shadow.
                float grazing=beam*(.12+.88*pow(sat(mu),4.));
                float reddening=vivid*warm;
                vec3 tint=mix(sunColor(),horizonLight,.29*(1.-reddening));
                tint*=exp(-reddening*vec3(.0,.8,2.25));
                float strength=(1.0+.8*warm)*(1.+1.45*reddening);
                vec3 grazingLight=tint*grazing*strength*f.optics.w*(1.-.8*STORM);
                // The diffuse source does not inherit the observer-facing
                // forward lobe. Only the direct term has a solar aureole.
                vec3 horizonSun=sunColor()*beam*f.optics.w*(1.-.8*STORM);
                diffuseSource=mix(incident,horizonSun,sunset);
                incident=mix(incident,grazingLight,sunset);
                sky*=1.-sunset*vivid*(.49+.38*warm);
            }
            // In moonless darkness only ambient sky and tower bounce survive.
            vec3 L=sky;
            if (direct || towers) {
                L=vec3(0.);
                if (rho.x>0.) {
                    LightPath path=lightDepth(pos,rho.x,jitter,lightDir,coarse,column.x);
                    L+=share.x*lighting(mu,phase,rho.x,path,shadow.y+shadow.z,incident,diffuseSource,sky);
                }
                if (rho.y>0.) {
                    LightPath path;
                    if (towers) path=towerLight(pos,rho.y,lightDir,jitter,acDetail,column.y);
                    else path=selfDepth(pos,rho.y,f.ac,lightDir,jitter,true,acDetail,column.y);
                    float gain=mix(.78,1.48,smoothstep(.55,1.8,f.ac.y));
                    vec3 fill=sky;
                    if (towers) {
                        // Under a thick core, a short cone can miss the next lobe.
                        // Compare it with the sun-aligned column through this point.
                        // The column includes material behind the sample, so trust
                        // it only where the ray enters through the base.
                        float overheadOD=overhead.y;
                        float sheltered=(1.-exp(-.24*overheadOD))*(1.-smoothstep(.08,.35,h.y));
                        float support=smoothstep(.012,.16,lightDir.y)*sheltered;
                        path.tau+=support*min(max(0.,shadow.y-path.tau),7.);
                        // Some skylight enters through the exposed sides. Grazing
                        // sunlight can still arrive directly through gaps at dusk.
                        // Downwelling diffuse light fades towards the core.
                        // A short path to the lower boundary also admits light
                        // reflected from below, including in a broad solar shadow.
                        float toBase=max(0.,h.y-.035)*f.ac.y*f.ac.w;
                        float bounce=exp(-toBase*(.11+.46*rho.y));
                        fill+=sheltered*(ambient*.09+horizonLight*.11)*(.15+1.96*bounce);
                        gain=mix(gain,1.,sheltered);
                        // Slant light outlines the exposed sides of a turret.
                        // Keep sheltered bases and overhead sun unchanged.
                        float side=(1.-sheltered)*(1.-smoothstep(.24,.65,lightDir.y))
                                  *smoothstep(.015,.14,lightDir.y);
                        float facing=exp(-path.tau*.6);
                        float wrap=smoothstep(-.70,.08,mu);
                        gain*=mix(1.,mix(.65,1.28,facing)*mix(.50,1.22,wrap),side);
                        fill*=1.-.16*side*(1.-facing);
                    }
                    L+=share.y*lighting(mu,phase,rho.y,path,shadow.x+shadow.z,incident*gain,diffuseSource,fill);
                }
                if (rho.z>0.) {
                    LightPath path=selfDepth(pos,rho.z,f.stratus,lightDir,jitter,false,0.,column.z);
                    L+=share.z*lighting(mu,.43+.15*phase,rho.z,path,shadow.x+shadow.y,incident*.42,diffuseSource,sky);
                }
            }
            // Air changes radiance, never the cloud's optical depth. Only
            // taper extinction in the outer guard band of the ray budget.
            vec3 clear=airTransmission(t,y,d.y);
            // Past several optical depths the path source converges to
            // the background radiance. Avoid a dark cutout at the horizon.
            float horizon=(1.-smoothstep(.012,.29,luminance(clear)))*(1.-.78*sunset*vivid);
            L=mix(mix(mist,air,horizon),L,clear);
            extinction*=1.-smoothstep(.80*f.quality.z,f.quality.z,t);
            float segment=min(ds, interval.y-t+ds*jitter);
            float opacity=1.-exp(-extinction*segment);
            float weight=result.trans*opacity;
            // Accumulate in the same optical order as the clouds, keeping
            // short-lived light out of the long-lived radiance history.
            if (f.weatherFX.y>0.) {
                vec3 offset=(pos-f.strike.xyz)/max(.3,f.strike.w);
                offset.y*=1.28;
                float d2=dot(offset,offset);
                float scatter=1./(1.+d2*6.);
                result.flash+=weight*(scatter*scatter*3.6+exp(-d2*.74)*.38);
            }
            if (opacity>.01) result.first=min(result.first,t);
            result.scattered+=L*weight;
            result.weighted+=t*weight;
            result.drift+=weight*dot(share,vec3(1.,f.midMotion.zw));
            result.veil+=weight*share.z;
            result.trans*=1.-opacity;
        }
        t+=ds;
    }
}

void main() {
    ivec2 id=ivec2(gl_GlobalInvocationID.xy);
    if (f.resolve.w>0.) id.x=2*id.x+((id.y+int(f.resolve.w)-1)&1);
    if (f.resolve.w<0.) {
        // Visit each site of a 4x2 tile once, distributing early samples.
        int i=int(-f.resolve.w)-1;
        id=id*ivec2(4,2)+ivec2(2*(i&1)+((i>>1)&1),(i^(i>>1)^(i>>2))&1);
    }
    ivec2 size=imageSize(cloudOut);
    if (any(greaterThanEqual(id,size))) return;
    if (f.weatherFX.y>0.) imageStore(flashOut,id,vec4(0.));
    vec2 uv=(vec2(id)+.5)/vec2(size);
    vec3 d=ray(uv);
    // Reject rays before evaluating the sky, probe lighting and phase function.
    vec2 empty=vec2(FAR,-FAR);
    vec2 low=f.cloud.x>.001 ? shell(CAM,d,f.layer.xy) : empty;
    vec2 ac=f.ac.z>.001 ? shell(CAM,d,f.ac.xy) : empty;
    vec2 stratus=f.stratus.z>.001 ? shell(CAM,d,f.stratus.xy) : empty;
    vec3 begin=vec3(low.x,ac.x,stratus.x);
    vec3 end=vec3(low.y,ac.y,stratus.y);
    begin=mix(vec3(FAR),begin,lessThan(begin,end));
    float start=min(begin.x,min(begin.y,begin.z));
    if (start>=FAR) {
        imageStore(cloudOut,id,vec4(0.,0.,0.,1.));
        imageStore(distanceOut,id,vec4(FAR,FAR,1.,0.));
        return;
    }
    float z=textureLod(sceneDepth,uv,0.).r;
    float stop=z>.0 ? linearDistance(z,d) : FAR;
    // Do not march the sky behind opaque terrain. Keep a guard band for
    // silhouettes: several full-resolution pixels share a single cloud ray.
    if (z>0. && stop<=start) {
        vec2 guard=1.5/vec2(size);
        vec4 neighbors=vec4(textureLod(sceneDepth,uv+guard,0.).r,
            textureLod(sceneDepth,uv-guard,0.).r,textureLod(sceneDepth,uv+vec2(guard.x,-guard.y),0.).r,
            textureLod(sceneDepth,uv+vec2(-guard.x,guard.y),0.).r);
        float farZ=min(min(neighbors.x,neighbors.y),min(neighbors.z,neighbors.w));
        if (farZ>0. && linearDistance(farZ,d)<start*.96) {
            imageStore(cloudOut,id,vec4(0.,0.,0.,1.));
            imageStore(distanceOut,id,vec4(max(3.,start),FAR,1.,0.));
            return;
        }
    } else if (stop>start) end=min(end,vec3(stop));
    vec3 lightDir=directSource();
    float mu=dot(d,lightDir);
    // Broad side scattering and a narrow silver lining. Lowering the sun
    // broadens the second lobe across the upper shoulders of distant towers.
    float lowSun=1.-smoothstep(.02,.33,lightDir.y);
    float phase=.54+.50*(.70*hg(mu,.48)+.24*hg(mu,-.30)+
                          (.065+.115*lowSun)*hg(mu,.81-.20*lowSun));
    vec3 air=atmosphere(d);
    vec3 dome=texelFetch(columnsTex,DOME_PROBE,0).rgb;
    vec3 rim=texelFetch(columnsTex,RIM_PROBE,0).rgb;
    vec3 mist=pathRadiance(air,d,dome,rim);
    vec3 sun=sunColor()*f.optics.w*(1.-.58*STORM)*smoothstep(-.093,.125,SUN.y);
    // Grey water droplets scatter the actual hemispherical illumination.
    // An achromatic return approximates light bounced from ground and clouds.
    vec3 ambient=mix(dome,vec3(luminance(dome)),.28);
    vec3 horizonLight=mix(rim,vec3(luminance(rim)),.39);
    float exposure=mix(.42,.82,daylight())*(1.-.34*STORM);
    ambient*=exposure;
    horizonLight*=.68*exposure;
    float moon=(1.-smoothstep(-.24,-.093,SUN.y))*min(3.,f.moonlight.w);
    sun+=f.moonTint.rgb*vec3(.023,.035,.058)*moon*f.options.z*f.optics.w*(1.-.74*STORM);
    float jitter=fract(52.982*fract(dot(vec2(id),vec2(.06711056,.00583715)))+f.quality.w);
    Radiance r=Radiance(vec3(0.),1.,0.,FAR,0.,0.,0.);
    // Sweep ray intersections in camera order, jumping over empty altitude
    // gaps. This works from the ground, inside a cloud, and looking down.
    float t=start;
    for(int part=0;part<5;part++) {
        bvec3 pending=greaterThan(end,vec3(t));
        bvec3 future=greaterThan(begin,vec3(t));
        vec3 event=mix(vec3(FAR),mix(end,begin,future),pending);
        float next=min(event.x,min(event.y,event.z));
        if (next>=FAR || r.trans<mix(.0025,.000002,smoothstep(.976,.999,mu))) break;
        int mask=(pending.x && !future.x ? 1 : 0)
                |(pending.y && !future.y ? 2 : 0)
                |(pending.z && !future.z ? 4 : 0);
        if (mask!=0) marchSegment(r,vec2(t,next),mask,d,air,mist,sun,ambient,horizonLight,mu,phase,jitter);
        t=next;
    }
    float dist=r.trans<.999 ? r.weighted/(1.-r.trans) : max(3.,start);
    float drift=r.trans<.999 ? r.drift/(1.-r.trans) : 1.;
    imageStore(cloudOut,id,vec4(r.scattered,r.trans));
    imageStore(distanceOut,id,vec4(dist,min(r.first,dist),drift,r.veil));
    if (f.weatherFX.y>0.) imageStore(flashOut,id,vec4(r.flash));
}
