#[compute]
#version 450
#define SKY_SAMPLING
#define TOWER_SAMPLING
#define LIGHT_INTEGRAL
#define HERO_SAMPLING
#define HERO_DISTANCE
#include "res://addons/volumetric_clouds/common.glslinc"
layout(set=0,binding=4,rgba16f) uniform restrict writeonly image2D cloudOut;
layout(set=0,binding=5,rgba16f) uniform restrict writeonly image2D distanceOut;
layout(set=0,binding=6) uniform sampler2D sceneDepth;
layout(set=0,binding=7) uniform sampler2D columnsTex;
layout(set=0,binding=9) uniform sampler3D volumeTex;
layout(set=0,binding=14,r16f) uniform restrict writeonly image2D flashOut;
layout(set=0,binding=11) uniform sampler3D lowPaths;
layout(set=0,binding=12) uniform sampler3D middlePaths;
layout(set=0,binding=15) uniform sampler3D veilPaths;
layout(set=0,binding=20) uniform sampler3D heroTransport;
layout(set=0,binding=21) uniform sampler3D heroIrradiance;
layout(push_constant, std430) uniform PathScale { vec4 inverseSpan; } paths;
// 0 is general, 1 low only, 2 without turrets, 3 specialized for v4.
layout(constant_id=0) const int MARCH_MODE=0;
const bool LOW_ONLY=MARCH_MODE==1;
const bool V4=MARCH_MODE==3;
bool cumulus() { return V4 || f.acShape.x==8.; }

float pathWeight(float distanceXZ,float invSpan,float trust) {
    return invSpan>0. ? trust*(1.-smoothstep(.42,.485,distanceXZ*invSpan)) : 0.;
}

LightPath lookupPath(sampler3D volume,vec3 uv,float rho,float correction) {
    vec4 v=textureLod(volume,uv,0.);
    float depth=-2.*log(max(v.x,.001));
    float core=-log(max(v.a,.001))/.085;
    depth=mix(depth,core,1.-smoothstep(.0,.09,v.x));
    depth=max(0.,depth+correction*(rho-v.z));
    return LightPath(depth,v.y/max(.001,1.-v.y));
}

LightPath mixPath(LightPath live,LightPath cached,float blend) {
    return LightPath(mix(live.tau,cached.tau,blend),mix(live.phi,cached.phi,blend));
}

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

float shortRayWater(vec3 uv) {
    // Trilinear filtering in sqrt space biases mixed cells slightly low.
    float v=textureLod(volumeTex,uv,0.).r;
    return v*(.05+.95*v);
}

// Split the sun ray at 84 m. In v4 a single 47 m cache voxel can contain
// several optical depths. Resolve the exposed side of a lobe before
// switching to filtered transport. Weights are path lengths in km.
float cumulusSunDepth(vec3 uv,vec3 dir,float rho) {
    float column;
    if (V4 && (int(f.windStep.z)&2)!=0 && f.quality.x>70.) {
        // Resolve the interface live. Probe the same world-space distances
        // further along the path using the local fine grid.
        if (f.quality.x>100.)
            column=.008*rho+.020*cumulusDensity(uv+.018*dir,.004)
                  +.026*shortRayWater(uv+.041*dir)+.030*shortRayWater(uv+.069*dir);
        else
            column=.012*rho+.036*(cumulusDensity(uv+.030*dir,.005)+shortRayWater(uv+.066*dir));
    } else if (f.quality.x>100.) {
        column=.008*rho+.020*cumulusDensity(uv+.018*dir,.004)
              +.026*cumulusDensity(uv+.041*dir,.006)+.030*cumulusDensity(uv+.069*dir,.008);
    } else if (f.quality.x>70.) {
        column=.012*rho+.036*(cumulusDensity(uv+.030*dir,.005)+cumulusDensity(uv+.066*dir,.008));
    } else {
        vec3 mid=uv+.061*dir;
        column=.009*rho+.031*cumulusDensity(uv+.020*dir,.005)
              +.044*cumulusWater(textureLod(heroTex,mid,0.),mid.y);
    }
    return column*f.ac.w;
}

vec3 heroLighting(vec3 pos,float h,float rho,float mu,float phase,vec3 lightDir,vec3 incident,
                  vec3 diffuseSource,vec3 ambient,vec3 rim,float otherTau,float skyTau) {
    vec3 uv=vec3(pos.x/6.+.5,h,pos.z/3.+.5);
    vec3 dir=lightDir/vec3(6.,f.ac.y,3.);
    int count=int(f.quality.y);
    float ds=.084/float(count);
    float nearTau=0.;
    if (cumulus()) {
        nearTau=cumulusSunDepth(uv,dir,rho);
    } else {
        for (int k=0;k<count;k++)
            nearTau+=textureLod(heroTex,uv+dir*(ds*(float(k)+.5)),0.).r;
        nearTau*=ds*f.ac.w;
    }
    vec3 farUV=uv+.084*dir;
    vec2 farT=textureLod(heroTransport,farUV,0.).rg;
    if (any(greaterThan(abs(farUV-.5),vec3(.5)))) farT=vec2(1.);
    float beam=exp(-nearTau)*pow(farT.r,1./.36);
    float few=exp(-.36*nearTau)*farT.r;
    float broad=exp(-.078*nearTau)*farT.g;
    vec2 localSky=textureLod(heroTransport,uv,0.).ba;
    float sky=localSky.x;
    float bounce=textureLod(heroIrradiance,uv,0.).r;
    // Blend in the depth-aware term with the developing cloud. The sky
    // integral already accounts for the mass overhead. Occlude its
    // directional part again only where the sample is locally enclosed.
    float inside=0.;
    float innerLight=0.;
    if (paths.inverseSpan.w!=0.) {
        vec3 tc=uv;
        float depth=textureLod(occupancyTex,tc,0.).g*8.*brickPitch();
        float profile=smoothstep(.0,.175,depth);
        inside=profile*smoothstep(0.,7.,abs(paths.inverseSpan.w));
        float decay=mix(.25,mix(.25,.05,sat(depth/.128)),sat(mu/.90));
        innerLight=inside*pow(broad,decay/.078);
        sky*=sqrt(max(.035,1.-.90*inside));
    }
    if (cumulus()) {
        // Sky paths already include the mean water content of each cell.
        // Resolve the exposed filaments while reducing the isotropic floor
        // under thick, connected lobes. Keep lateral light below overhangs.
        float exposure=sqrt(max(.02,1.-sat(.58*rho+.72*localSky.y)));
        float open=exposure*sky;
        float underside=1.-smoothstep(.05,.45,h);
        vec3 fill=ambient*(.135+.63*open)+rim*(.21+.17*exposure+.07*sky);
        fill=mix(fill,vec3(luminance(fill)),.24);
        float ground=(.008+.028*underside)*smoothstep(.015,.135,lightDir.y);
        // Light scattered towards the viewer penetrates farther when the
        // source is behind the cloud. Only the diffuse orders lose colour.
        float forward=smoothstep(.30,.96,mu);
        // Broaden the grazing response on the side walls. A high sun already
        // illuminates the crown through both the sky and the short paths.
        float grazing=1.-smoothstep(.10,.48,lightDir.y);
        float wrap=(.056+.042*grazing)*broad+(.105+.26*forward)*innerLight;
        float through=.105*sqrt(broad)*(.30+.70*open)*(1.-.65*underside);
        float powder=mix(1.-.38*exp(-6.*rho),1.,forward);
        float direct=(phase*beam+.214*few)*(.53+.49*grazing)*powder;
        vec3 returned=mix(diffuseSource,vec3(luminance(diffuseSource)),.38)
            *(ground+through+(.68+.33*grazing)*bounce);
        vec3 scattered=incident*direct*exp(-otherTau)
            +(diffuseSource*wrap+returned)*f.solarTint.w*exp(-.36*otherTau);
        return fill*exp(-.16*skyTau)+scattered;
    }
    vec3 dome=ambient*(.17+.59*sky)+rim*(.29+.25*sky);
    dome*=exp(-.16*skyTau);
    vec3 direct=incident*(phase*1.07*beam+.40*few)*exp(-otherTau);
    // Long paths lose directional memory. Exposed surfaces also receive
    // light reflected from surrounding illuminated cloud banks.
    float indirect=(.17-.037*inside)*broad+1.38*bounce+.041*sky+.14*innerLight;
    return dome+direct+diffuseSource*f.solarTint.w*indirect*exp(-.36*otherTau);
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

// Three clipped decks give at most six ordered boundaries. Use the same
// half-open events for planning and integration, including nested decks.
int nextSegment(vec3 begin,vec3 end,float t,out float next) {
    bvec3 pending=greaterThan(end,vec3(t));
    bvec3 future=greaterThan(begin,vec3(t));
    vec3 event=mix(vec3(FAR),mix(end,begin,future),pending);
    next=min(event.x,min(event.y,event.z));
    return (pending.x && !future.x ? 1 : 0)
          |(pending.y && !future.y ? 2 : 0)
          |(pending.z && !future.z ? 4 : 0);
}

const int MIN_CELLS=3;
float segmentDemand(float a,float b,int mask,vec3 d,float baseSteps) {
    float len=b-a;
    bool low=(mask&1)!=0;
    bool ac=(mask&2)!=0;
    bool stratus=(mask&4)!=0;
    // A grazing ray can cross the entire hero with little change in altitude.
    // Request cells for its physical length, within the shared ray budget.
    if (ac && cumulus()) {
        float nearView=1.-smoothstep(.1,2.4,a);
        // The shared budget only grants extra cells for the first 350 m.
        // Leave room for four later intervals even at the lowest tier.
        float allowance=1.72+.32*(1.-smoothstep(.0,.35,a));
        return max(float(MIN_CELLS),min(len/mix(.009,.0025,nearView),baseSteps*allowance));
    }
    if (ac && f.acShape.x>=6.)
        return max(float(MIN_CELLS),min(len/.009,1.72*baseSteps));
    if (localBanks()) return clamp(len/.105,3.,max(8.,baseSteps*.27));
    float rate=low || (ac && MARCH_MODE==0 && f.acShape.x>3.5) ? 1. :
        (ac ? max(.48,.43+.26*smoothstep(1.,8.,len)) : .25);
    float slope=d.y+dot(CAM.xz+d.xz*(.5*(a+b)),d.xz)/RADIUS;
    float depth=min(low ? HEIGHT : FAR,min(ac ? f.ac.y : FAR,stratus ? f.stratus.y : FAR));
    float fraction=sat(len*abs(slope)/depth);
    rate*=mix(.22,1.,max(fraction,smoothstep(3.,13.,len)));
    return max(float(MIN_CELLS),min(len/.003,baseSteps*rate*mix(1.,1.74,smoothstep(3.,19.,len))));
}

// Share one grazing-ray allowance. Reserve samples for every nonempty
// interval before spending any on a thick foreground or overlap.
float budgetScale(vec3 begin,vec3 end,float start,vec3 d,float baseSteps,int cap) {
    if (dot(vec3(lessThan(begin,end)),vec3(1.))<=1.) return 1.;
    float extra=0.;
    int reserved=0;
    float t=start;
    for (int part=0;part<5;part++) {
        float next;
        int mask=nextSegment(begin,end,t,next);
        if (next>=FAR) break;
        if (mask!=0 && next-t>=.001) {
            float demand=segmentDemand(t,next,mask,d,baseSteps);
            // Keep nearby detail independent of distant layer intersections.
            if (part==0 && t<.35) reserved+=int(ceil(demand));
            else {
                extra+=demand-float(MIN_CELLS);
                reserved+=MIN_CELLS+1; // allow rounding the last partial cell up
            }
        }
        t=next;
    }
    return min(1.,float(cap-reserved)/max(extra,.001));
}

// A failed empty-space probe costs one iteration. Preserve the geometric
// spacing when fitting the rest of the interval into the remaining cells.
float retraceStride(float left,vec2 interval,float growth,int count) {
    float next=(interval.y-left)*growth/(pow(1.+growth,float(count))-1.);
    return next-(left-interval.x)*growth;
}

void marchSegment(inout Radiance result, vec2 interval, int mask, int cells, float steps, vec3 d, vec3 air, vec3 mist,
                  vec3 sun,vec3 ambient,vec3 horizonLight,float mu,float phase,float jitter) {
    float len=interval.y-interval.x;
    if (len<.001 || mask==0) return;
    bool low=(mask&1)!=0;
    bool ac=(mask&2)!=0;
    bool stratus=(mask&4)!=0;
    bool towers=MARCH_MODE==0 && ac && f.acShape.x==4.;
    bool skipHero=mask==2 && paths.inverseSpan.w>0.;
    bool towerOnly=mask==2 && towers;
    // Turrets and local companion banks also use their own projected shadow.
    bool overlap=(low && (f.ac.z>.001 || f.stratus.z>.001))
        || (ac && (f.cloud.x>.001 || f.stratus.z>.001)) || (stratus && (f.cloud.x>.001 || f.ac.z>.001));
    bool crossShadow=litColumns() && (localBanks() || (!LOW_ONLY && (towers || overlap)));
    bool direct=f.optics.w>0. && (SUN.y>-.093 || f.moonlight.w>0.);
    vec3 lightDir=directSource();
    float focus=smoothstep(.976,.999,mu);
    float trust=1.-focus;
    float horizontal=max(abs(d.x),abs(d.z));
    float sunset=afterglow();
    float warm=exp(8.4*(mu-1.))*(1.-.6*smoothstep(.30,.60,d.y));
    float vivid=clearTwilight();
    float pixelAngle=2.*f.up.w/float(imageSize(cloudOut).y);
    float slant=.29*HAZE*smoothstep(.012,.085,SUN.y)*(1.-smoothstep(.19,.43,SUN.y))/max(.08,SUN.y);
    float cutoff=mix(.0025,.000002,focus);
    // Geometric cells span the entire interval in exactly the assigned
    // count. Jitter moves the evaluation point, never the cell boundaries.
    float ratio=1.01+28.*smoothstep(4.,48.,len)/(1.+interval.x*.45);
    // Keep the number of cells bounded. Grade them towards the eye for
    // flights into a turret, on the same lattice with or without SDF skips.
    if (mask==2 && cumulus())
        ratio+=min(10.,3.5*len)*(1.-smoothstep(.05,1.85,interval.x));
    // Keep the spacing continuous as the ray crosses a budget threshold.
    // The last partial cell is integrated only up to the actual boundary.
    float growth=exp(log(ratio)/steps)-1.;
    float initial=len*growth/(ratio-1.);
    float left=interval.x;
    float skipped=0.;
    int empty=0;
    // The filtered binary mask is zero only in the interior of empty blocks.
    // Stay within half a block minus the trilinear envelope footprint.
    float maxSlope=abs(d.y)+(length(CAM.xz)+interval.y)/RADIUS;
    float jump=min(.40*f.midMotion.x,.06*f.ac.y/max(.001,maxSlope));
    for(int i=0;i<cells;i++) {
        if (left>=interval.y || result.trans<cutoff) break;
        float remaining=interval.y-left;
        float ds=i+1==cells ? remaining : min(remaining,initial+(left-interval.x)*growth);
        // Probe only unmixed intervals. Crossing a low or high deck would
        // invalidate this distance. A jump consumes a cell from the same
        // ray budget and lands on a geometric cell boundary.
        if (skipHero && (i==0 || empty>=4)) {
            vec3 start=CAM+d*left;
            float safe=clearDistance(start,(altitude(start)-f.ac.x)/f.ac.y);
            if (safe>2.*ds) {
                float n=floor(log(1.+growth*safe/ds)/log(1.+growth));
                float span=ds*(pow(1.+growth,n)-1.)/growth;
                left+=min(remaining,min(span,safe));
                empty=4;
                continue;
            }
            empty=0;
        }
        float t=left+jitter*ds;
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
                left+=jump;
                skipped=0.;
                continue;
            }
        }
        vec3 rho=vec3(0.);
        if (low && localBanks()) {
            rho.x=bankDensity(pos,h.x,false);
        } else if (low) {
            float raw=field(pos,h.x,coarse);
            if (mask==1 && raw<-.043) {
                empty++;
                skipped=empty>=2 && ds<.22*SCALE ? ds : 0.;
                // In the dry part of a weather cell the signed field is well
                // below even maximum erosion. Bound strides by the detail
                // scale and retrace from the first skipped step on re-entry.
                if (empty>=3 && raw<-.165 && ds<.073*SCALE)
                    skipped=min(3.*ds,.22*SCALE-ds);
                if (i+2>=cells || ds+skipped>=remaining) skipped=0.;
                left+=ds+skipped;
                continue;
            }
            if (skipped>0.) {
                left-=skipped;
                initial=max(initial,retraceStride(left,interval,growth,cells-i-1));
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
        if (ac && cumulus())
            rho.y=cumulusDensity(vec3(pos.x/6.+.5,h.y,pos.z/3.+.5),footprint);
        else if (ac) rho.y=acDensity(pos,h.y,acDetail);
        if (skipHero) empty=rho.y>0. ? 0 : empty+1;
        if (towerOnly) {
            // In empty space, probe at up to twice the step. Revisit the
            // skipped sample before integrating a newly detected edge.
            if (rho.y<=0.) {
                empty++;
                skipped=empty>=2 && ds<min(.115*f.midMotion.x,.06*f.ac.y) ? ds : 0.;
                if (i+2>=cells || ds+skipped>=remaining) skipped=0.;
                left+=ds+skipped;
                continue;
            }
            if (skipped>0.) {
                left-=skipped;
                initial=max(initial,retraceStride(left,interval,growth,cells-i-1));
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
            // With no direct source, keep v4's cached sky visibility and
            // tower bounce. Both incident terms already vanish in this case.
            vec3 L=sky;
            if (direct || towers || (ac && cumulus())) {
                float reuse=trust*smoothstep(.65,1.6,t);
                L=direct ? vec3(0.) : sky*(share.x+share.z);
                if (direct && localBanks() && (rho.x>0. || rho.z>0.)) {
                    // Distant banks reuse the sun-aligned atlas and sky columns.
                    // Their own deck is attenuated in proportion to height.
                    float tau=shadow.x+shadow.y+shadow.z;
                    vec3 fill=ambient*(.23+.30*openSky)+horizonLight*.22;
                    vec3 glow=incident*(.051*phase*exp(-tau)+.017*exp(-.38*tau));
                    L+=(share.z+share.x)*(fill+glow);
                }
                if (direct && rho.x>0. && !localBanks()) {
                    float blend=pathWeight(t*horizontal,paths.inverseSpan.x,reuse);
                    LightPath path=LightPath(0.,0.);
                    if (blend>0.) path=lookupPath(lowPaths,vec3((pos.xz-WIND)*paths.inverseSpan.x,h.x),
                                                  rho.x,f.cloud.z*.075*SCALE);
                    if (blend<1.) path=mixPath(lightDepth(pos,rho.x,jitter,lightDir,coarse,column.x),path,blend);
                    L+=share.x*lighting(mu,phase,rho.x,path,shadow.y+shadow.z,incident,diffuseSource,sky);
                }
                if (rho.y>0. && (V4 || f.acShape.x>=6.)) {
                    L+=share.y*heroLighting(pos,h.y,rho.y,mu,phase,lightDir,incident,diffuseSource,
                        ambient,horizonLight,shadow.x+shadow.z,overhead.x+overhead.z);
                } else if (rho.y>0.) {
                    // Turret billows cast fine shadows below the grid pitch.
                    // Retain local rays longer on their sun-facing ridges.
                    float blend=pathWeight(t*horizontal,paths.inverseSpan.y,
                        towers ? reuse*smoothstep(5.,8.,t) : reuse);
                    LightPath path=LightPath(0.,0.);
                    if (blend>0.) path=lookupPath(middlePaths,vec3((pos.xz-f.midWind.xy)*paths.inverseSpan.y,h.y),
                                                  rho.y,f.ac.w*.045*f.midMotion.x);
                    if (direct && blend<1.) {
                        LightPath live;
                        if (towers) live=towerLight(pos,rho.y,lightDir,jitter,acDetail,column.y);
                        else live=selfDepth(pos,rho.y,f.ac,lightDir,jitter,true,acDetail,column.y);
                        path=mixPath(live,path,blend);
                    }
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
                if (direct && rho.z>0. && !localBanks()) {
                    float blend=pathWeight(t*horizontal,paths.inverseSpan.z,reuse);
                    LightPath path=LightPath(0.,0.);
                    if (blend>0.) path=lookupPath(veilPaths,vec3((pos.xz-f.midWind.zw)*paths.inverseSpan.z,h.z),
                                                  rho.z,f.stratus.w*.09*f.midMotion.y);
                    if (blend<1.) path=mixPath(selfDepth(pos,rho.z,f.stratus,lightDir,jitter,false,0.,column.z),path,blend);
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
            float opacity=1.-exp(-extinction*ds);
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
        left+=ds;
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
    vec2 ac=!LOW_ONLY && f.ac.z>.001 ? shell(CAM,d,f.ac.xy) : empty;
    if (f.acShape.x>=6.) ac=heroInterval(CAM,d,ac);
    vec2 stratus=!LOW_ONLY && f.stratus.z>.001 ? shell(CAM,d,f.stratus.xy) : empty;
    if (localBanks()) {
        low=clippedBank(CAM,d,low,false);
        stratus=clippedBank(CAM,d,stratus,true);
    }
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
    float focus=smoothstep(.976,.999,mu);
    float baseSteps=f.quality.x*(1.+.44*focus);
    int cap=int(ceil((start<.35 ? 2.50 : 1.74)*baseSteps));
    float scale=LOW_ONLY ? 1. : budgetScale(begin,end,start,d,baseSteps,cap);
    int available=cap;
    // Sweep ray intersections in camera order, jumping over empty altitude
    // gaps. This works from the ground, inside a cloud, and looking down.
    float t=start;
    for(int part=0;part<(LOW_ONLY ? 1 : 5);part++) {
        float next=end.x;
        int mask=1;
        if (!LOW_ONLY) mask=nextSegment(begin,end,t,next);
        if (next>=FAR || r.trans<mix(.0025,.000002,focus)) break;
        if (mask!=0 && next-t>=.001) {
            float demand=segmentDemand(t,next,mask,d,baseSteps);
            float share=part==0 && t<.35 ? 1. : scale;
            float steps=min(float(available),mix(float(MIN_CELLS),demand,share));
            int cells=int(ceil(steps));
            available-=cells;
            // Lower only the isolated low deck's rate, after reserving all
            // slots. Mixed intervals and the hero retain the original grid.
            if (V4 && (int(f.windStep.z)&1)!=0 && mask==1) {
                float distant=smoothstep(3.,12.,t);
                float budget=mix(44.,38.,distant);
                steps=mix(steps,min(steps,budget),smoothstep(.55,2.8,t));
                cells=int(ceil(steps));
            }
            marchSegment(r,vec2(t,next),mask,cells,steps,d,air,mist,sun,ambient,horizonLight,mu,phase,jitter);
        }
        t=next;
    }
    float dist=r.trans<.999 ? r.weighted/(1.-r.trans) : max(3.,start);
    float drift=r.trans<.999 ? r.drift/(1.-r.trans) : 1.;
    imageStore(cloudOut,id,vec4(r.scattered,r.trans));
    imageStore(distanceOut,id,vec4(dist,min(r.first,dist),drift,r.veil));
    if (f.weatherFX.y>0.) imageStore(flashOut,id,vec4(r.flash));
}
