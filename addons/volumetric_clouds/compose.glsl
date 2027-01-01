#[compute]
#version 450
#define SKY_SAMPLING
#include "res://addons/volumetric_clouds/common.glslinc"
layout(set=0,binding=4) uniform sampler2D clouds;
layout(set=0,binding=5) uniform sampler2D distances;
layout(set=0,binding=6) uniform sampler2D sceneDepth;
layout(set=0,binding=7,rgba16f) uniform restrict image2D scene;
layout(set=0,binding=8) uniform sampler2D lightMap;

layout(set=0,binding=9) uniform sampler2D body0;
layout(set=0,binding=10) uniform sampler2D body1;
layout(set=0,binding=11) uniform sampler2D body2;
layout(set=0,binding=12) uniform sampler2D body3;
layout(set=0,binding=14) uniform sampler2D beamTex;
layout(set=0,binding=15) uniform sampler2D flashTex;
layout(set=0,binding=17) uniform sampler2D shaftSums;
layout(set=0,binding=18) uniform sampler2D waterHeights;
layout(push_constant, std430) uniform WaterSettings {
    vec4 grid;
} waterSettings;

// A stationary sky in equatorial space. The observer rotates under it.
vec3 equatorial(vec3 d) {
    vec2 lat=f.clockData.xy;
    float meridian=dot(d.yz,lat.yx);
    float pole=dot(d.yz,vec2(lat.x,-lat.y));
    float a=f.clockData.z;
    return vec3(meridian*cos(a)-d.x*sin(a),meridian*sin(a)+d.x*cos(a),pole);
}

vec3 randomCell(vec3 p) {
    p=fract(p*vec3(.1031,.1030,.0973));
    p+=dot(p,p.yxz+33.33);
    return fract((p.xxy+p.yxx)*p.zyx);
}

// Equal angular point sizes on all six faces. Constrain each centre to its
// own cell, and attenuate the excess point density near the cube corners.
vec3 starLayer(vec3 dir,float freq,float odds,float strength,float pixel) {
    vec3 a=abs(dir);
    vec3 p=dir.xyz;
    float side=1.;
    if (a.x>max(a.y,a.z)) {p=dir.yzx;side=2.;}
    else if (a.y>a.z) {p=dir.zxy;side=3.;}
    vec2 g=p.xy*(freq/abs(p.z));
    vec3 seed=vec3(floor(g),sign(p.z)*side+freq);
    vec3 r=randomCell(seed);
    float edge=abs(p.z);
    if (r.z>odds*f.stars.x*edge*edge*edge) return vec3(0.);
    vec3 rnd=randomCell(seed+19.);
    vec2 offset=fract(g)-(.19+.62*r.xy);
    float dist=length(offset)*edge/(freq*pixel);
    float hot=pow(rnd.x,6.);
    float q=sqr(dist)/(.29+hot*.28);
    float shine=exp(-q)+.065*hot*exp(-q*.09);
    float scint=1.+f.stars.w*sin(114.*r.y+f.clockData.w*(1.+3.*r.x));
    vec3 color=mix(vec3(.57,.78,1.),vec3(1.,.79,.57),smoothstep(.45,.96,rnd.y));
    return color*shine*scint*strength*(.092+1.92*hot);
}

vec3 starlight(vec3 d,float pixel) {
    float dark=1.-smoothstep(-.245,-.025,SUN.y);
    if (dark<=0. || d.y<.003) return vec3(0.);
    vec3 p=equatorial(d);
    float b=dot(p,vec3(-.86767,-.19808,.45598));
    float strip=exp(-20.*b*b);
    vec3 result=vec3(0.);
    if (f.stars.z>.0 && strip>.001) {
        vec3 warp=textureLod(shapeTex,.68*p,0.).rgb-.5;
        vec3 n=textureLod(shapeTex,p*1.65+warp*.16,0.).rgb;
        vec3 dust=textureLod(detailTex,p*2.9+.19*warp,0.).rgb;
        vec3 threads=textureLod(shapeTex,p*5.9+.22*dust,0.).rgb-.5;
        float wisps=dot(n,vec3(.55,.29,.16))-.50+.13*threads.r;
        float lane=b+.21*wisps+.073*warp.g;
        float knots=sat(.57+1.8*wisps+.74*(dust.r-.5));
        float haze=strip*knots*(.43+exp(-89.*lane*lane));
        haze*=1.-.86*exp(-580.*sqr(lane+.043*(dust.b-.5)+.028*threads.b));
        haze*=max(.28,1.+.95*threads.r+.29*threads.g);
        vec3 nebula=mix(vec3(.021,.033,.078),vec3(.067,.046,.061),sat(.5+2.2*warp.x));
        result=nebula*haze*f.stars.z;
    }
    if (f.stars.x>0. && f.stars.y>0.) {
        vec3 stars=starLayer(p,43.,.13,1.28,pixel);
        stars+=starLayer(p.zxy,94.,.125+.13*strip,.51,pixel);
        stars+=starLayer(p.yzx,162.,.075+.13*strip,.145,pixel);
        result+=stars*f.stars.y;
    }
    return result*dark*smoothstep(.003,.31,d.y)*(1.-.66*STORM);
}

vec4 bodySample(int i,vec2 uv,float footprint) {
    vec4 color;
    if (i==0) color=textureLod(body0,uv,log2(footprint*textureSize(body0,0).x));
    else if (i==1) color=textureLod(body1,uv,log2(footprint*textureSize(body1,0).x));
    else if (i==2) color=textureLod(body2,uv,log2(footprint*textureSize(body2,0).x));
    else color=textureLod(body3,uv,log2(footprint*textureSize(body3,0).x));
    color.rgb=pow(max(vec3(0.),color.rgb),vec3(2.2));
    return color;
}

// Fraunhofer diffraction by a spherical droplet in the forward direction.
// Airy intensity (2 J1(x)/x)^2. Series around zero, asymptotic form outside.
// x = 2*pi*r*sin(theta)/wavelength, all lengths in micrometres.
vec3 airy(vec3 x) {
    vec3 q=min(x,vec3(4.));
    vec3 a=.25*q*q;
    vec3 core=1.-a*(.5-a*(1./12.-a*(1./144.-a*(1./2880.-a*(1./86400.-a*(1./3628800.-a/203212800.))))));
    vec3 inv=1./max(x,vec3(3.));
    vec3 t=x-2.35619449;
    vec3 tail=1.59576912*inv*sqrt(inv)*((1.+.1171875*inv*inv)*cos(t)-.375*inv*sin(t));
    vec3 amp=mix(core,tail,smoothstep(vec3(3.4),vec3(4.),x));
    return amp*amp;
}

// An extended source and a distribution of droplet sizes soften the rings.
// The broad aureole is aerosol scattering, separate from the spectral corona.
vec3 coronaProfile(float r,float angularRadius) {
    vec3 x=6.2831853*f.corona.z*r/vec3(.655,.546,.459);
    if (x.g>18.) return vec3(0.);
    vec3 peak=airy(x);
    float blur=clamp(angularRadius*.41*f.corona.z,.0,.74);
    vec3 smoothProfile=.5*(airy(x*.91)+airy(x*1.09));
    vec3 profile=mix(peak,smoothProfile,.42+blur*.58);
    return profile*(1.-smoothstep(11.,18.,x.g));
}

// The direct image is attenuated once by the final compositor. The in-scattered
// component below is already integrated: tau*exp(-tau) for single scattering,
// with a broader lobe for successive scattering. Both vanish in an opaque core.
vec3 halo(float edge,float radius,float trans,float strength,float gain,float scale) {
    if (edge>.58 || trans<.0001) return vec3(0.);
    float tau=-log(max(trans,.00001));
    float single=tau*trans;
    float multiple=tau*tau*exp(-.91*tau);
    float aerosol=clamp(HAZE*(.65+.35*exp(-max(0.,CAM.y)*.35)),.15,2.);
    float broad=exp(-edge/(.057+.37*radius))+.235*exp(-edge/(.18+.55*radius));
    float scatter=(single*.81+multiple*.26)*f.corona.w*gain;
    vec3 value=vec3(broad*(.20*aerosol*trans+scatter));
    if (strength>.0) {
        vec3 profile=coronaProfile(edge,radius);
        // Compress the central HDR peak to preserve chromatic fringes under tonemapping.
        float diffraction=(aerosol*trans*.115+single*2.35*gain)*strength;
        value+=profile*(5.6/(1.+7.*profile))*diffraction;
    }
    // Multiple scattering randomizes the wavefront; opaque samples near the
    // march cutoff have no resolvable directional signal.
    return value*scale*smoothstep(.00035,.006,trans)*(1.-smoothstep(.38,.58,edge));
}

vec3 satellites(vec3 d,vec3 sky,vec3 air,float pixel,float trans,out vec3 aureole) {
    aureole=vec3(0.);
    float y=d.y+sqrt(max(0.,CAM.y)*2./RADIUS);
    if (y<=0.) return sky;
    float day=daylight();
    float clear=smoothstep(0.,.095,y);
    for (int i=0;i<int(f.options.w);i++) {
        vec4 body=f.bodies[3*i];
        vec4 color=f.bodies[3*i+1];
        vec4 light=f.bodies[3*i+2];
        vec4 material=f.reflectors[i];
        float opacity=clear*mix(1.,color.w,day);
        float c=dot(d,body.xyz);
        if (c<=0. || opacity<=0.) continue;
        float radius=body.w;
        vec3 tangent=d-c*body.xyz;
        float dist=length(tangent);
        float outside=max(0.,dist-radius);
        float edge=1.-smoothstep(radius-pixel*.67,radius+pixel*.67,dist);
        if (outside<.58 && material.x>0.) {
            // A crescent scatters more light on the illuminated limb.
            float side=dot(tangent,light.xyz)/max(dist,radius);
            float asymmetry=mix(1.,clamp(1.+side*1.14,.09,2.),smoothstep(.002,.041,radius));
            float extent=clamp(radius/.0045,.25,1.);
            vec3 source=color.rgb*material.x*asymmetry*opacity*extent*mix(1.,.12,day);
            vec3 glow=halo(outside,radius,trans,f.corona.y,.70,.22);
            aureole+=source*glow*vec3(.68,.87,1.14)*(1.-edge*trans);
        }
        if (dist>radius+pixel) continue;
        vec3 up=abs(body.y)>.9999 ? vec3(0.,0.,-1.) : vec3(0.,1.,0.);
        vec3 right=normalize(cross(body.xyz,up));
        up=cross(right,body.xyz);
        vec2 q=vec2(dot(right,tangent),-dot(up,tangent))/radius;
        float ca=cos(light.w), sa=sin(light.w);
        vec2 uv=.5+.5*mat2(ca,-sa,sa,ca)*q;
        vec4 texel=bodySample(i,uv,.5*pixel/radius);
        float viewCos=sqrt(sat(1.-dot(q,q)));
        vec3 normal=tangent/radius-body.xyz*viewCos;
        float incidence=dot(normal,light.xyz);
        float mu0=max(0.,incidence);
        float terminator=smoothstep(0.,clamp(pixel/radius,.009,.18),mu0);
        // Lommel-Seeliger lunar regolith plus diffuse reflection. The texture
        // supplies albedo, never self-emission. Earthshine fades at full moon.
        float regolith=2.*mu0/max(.003,mu0+viewCos);
        float lit=mix(mu0,regolith,mix(.20,.78,material.z))*terminator;
        vec3 disk=color.rgb*texel.rgb*(vec3(.50,.67,1.)*material.y+lit);
        disk+=color.rgb*vec3(.17,.35,.52)*pow(sat(dot(q,q)),8.)*mu0*(1.-material.z);
        disk+=air*mix(.84,1.,day);
        sky=mix(sky,disk,edge*opacity*texel.a);
    }
    return sky;
}

// Keep radiance linear for probes and volume lighting. Roll off only the
// visible sky in a linear output view, before adding the HDR solar disk.
vec3 visibleAir(vec3 air) {
    if (f.resolve.x<=0. || f.airModel.x<=0.) return air;
    vec3 x=air*f.resolve.x;
    vec3 excess=max(x-.38,vec3(0.));
    vec3 mapped=min(x,vec3(.38))+.61*(1.-exp(-excess/.61));
    // A shared shoulder preserves amber colour when just the red channel
    // would clip. Let the daylight shoulder soften the bright midday aureole.
    float peak=max(x.r,max(x.g,x.b));
    float shoulder=.38+.61*(1.-exp(-max(0.,peak-.38)/.61));
    vec3 twilight=x*min(1.,shoulder/max(.001,peak));
    mapped=mix(twilight,mapped,smoothstep(.015,.15,SUN.y));
    return mix(air,mapped/f.resolve.x,smoothstep(-.13,-.06,SUN.y));
}

// A short, distant bank in world coordinates. Restrict the quadrature to
// the tangent belt, so clear zenith pixels never enter the density loop.
vec3 distantBank(vec3 d) {
    float y=d.y+dot(CAM.xz,d.xz)/RADIUS;
    float height=altitude(CAM);
    if (height>1.65 || y<-.005 || y>.165) return vec3(1.,0.,0.);
    vec2 interval=shell(CAM,d,vec2(1.72,.97));
    float begin=max(15.,interval.x);
    float end=min(46.,interval.y);
    if (end<=begin) return vec3(1.,0.,0.);
    float stride=(end-begin)/12.;
    float trans=1., light=0., distanceSum=0.;
    for (int i=0;i<12;i++) {
        float t=begin+stride*(float(i)+.5);
        vec3 p=CAM+t*d;
        float h=(altitude(p)-1.72)/.97;
        vec2 q=p.xz-WIND;
        float humidity=textureLod(weatherTex,q/31.+vec2(.27,.51),0.).r;
        if (humidity<.40) continue;
        vec4 n=textureLod(shapeTex,vec3(q/10.,h*.165+.42),0.);
        float mass=dot(n,vec4(.48,.31,.15,.06))+.47*(humidity-.5);
        mass-=.858-.24*f.weatherFX.x+.5*sqr(h-.37);
        float edge=smoothstep(15.,22.,t)*(1.-smoothstep(34.,46.,t));
        float rho=sat(6.*mass)*edge*smoothstep(.0,.16,h)*(1.-smoothstep(.72,1.,h));
        float alpha=1.-exp(-rho*stride*1.75);
        light+=trans*alpha*h;
        distanceSum+=trans*alpha*t;
        trans*=1.-alpha;
    }
    float fade=smoothstep(0.,.2,f.weatherFX.x)*(1.-smoothstep(1.,1.65,height));
    // Use one opacity-weighted distance for the air in front of the bank.
    return vec3(mix(1.,trans,fade),light*fade,distanceSum/max(1e-6,1.-trans));
}

// Full-resolution discs, thin high clouds and ray-marched clouds share one
// optical path. Sky and veil are composited behind the volume.
vec3 skyBackground(vec3 d,vec3 air,float volumeT,out vec3 glow) {
    float mu=dot(d,SUN);
    float day=daylight();
    vec3 sun=sunColor();
    float highT=1., iceDistance=0.;
    if (d.y>.035 && f.layer.w>0. && altitude(CAM)<9.6) {
        // Intersect a thin ice layer at 9.6 km. Curvature stops the pattern
        // from collapsing into parallel lines near the horizon.
        float t=sphere(CAM,d,9.6).y;
        iceDistance=t;
        vec2 p=(CAM.xz+d.xz*t)/51.-WIND*.027;
        float cirrus;
        if (f.acShape.x==2. && f.ac.z>.001) {
            // Ice streamers follow the wind, perpendicular to the Ac crests.
            vec2 wind=f.acShape.yz;
            vec2 along=vec2(dot(p,wind),dot(p,vec2(-wind.y,wind.x)));
            vec4 humidity=textureLod(weatherTex,along*.64+vec2(.12,.67),0.);
            vec2 q=along*vec2(.59,3.75)+.34*(humidity.gb-.5);
            q.y+=.17*sin(2.4*along.x+1.3*along.y);
            vec4 streak=textureLod(weatherTex,q,0.);
            float fibres=textureLod(weatherTex,q*vec2(1.6,3.8)+.11*streak.bg,0.).a;
            cirrus=1.55*smoothstep(.45,.90,.71*streak.g+.29*fibres)
                  *smoothstep(.39,.65,humidity.r)*smoothstep(.06,.29,d.y);
        } else {
            vec2 warp=textureLod(weatherTex,p*.67,0.).rg-.5;
            vec2 q=vec2(p.x+.51*p.y,p.y*3.)+.15*warp;
            vec4 n=textureLod(weatherTex,q,0.);
            float w=textureLod(weatherTex,q*2.4,0.).a;
            cirrus=smoothstep(.43,.97,.65*n.g+.21*n.a+.14*w)
                *smoothstep(.35,.68,warp.x+.5)*smoothstep(.035,.29,d.y);
        }
        highT=exp(-1.25*cirrus*f.layer.w);
    }
    vec3 bank=f.weatherFX.x>0. ? distantBank(d) : vec3(1.,0.,0.);
    float trans=volumeT*highT*bank.x;
    float pixel=2.*f.up.w/float(imageSize(scene).y)*clamp(dot(d,f.front.xyz),.62,1.);
    vec3 sky=visibleAir(air)+starlight(d,pixel);
    float angle=length(d-SUN);
    float power=smoothstep(-.026,.025,SUN.y);
    float screening=1.-.98*stormCover();
    const float solarRadius=.00465;
    float disc=38.*(1.-smoothstep(solarRadius-pixel*.67,solarRadius+pixel*.67,angle));
    if (disc>0. && f.airModel.x>.5) {
        // The limb sets progressively. Use the beam through each visible
        // part of the disc, including a depressed horizon at high altitude.
        vec3 up=normalize(vec3(CAM.x,RADIUS+CAM.y,CAM.z));
        float y=dot(d,up);
        float edge=f.columns.z;
        float visible=smoothstep(-pixel*.67,pixel*.67,y-edge);
        vec2 uv=beamUV(max(0.,altitude(CAM)),y,edge,textureSize(beamTex,0));
        vec3 beam=textureLod(beamTex,uv,0.).rgb;
        sky+=sun*disc*visible*beam*screening;
    } else sky+=sun*disc*power*screening;
    sky=satellites(d,sky,air,pixel,trans,glow);
    if (power>.0 && angle<.60) {
        // The physical sky already includes clear-air forward scattering.
        float overlap=skyBlend()*trans;
        glow+=sun*power*screening*halo(max(0.,angle-solarRadius),solarRadius,trans,f.corona.x,.85,3.20-2.24*overlap);
    }
    if (highT>=1. && bank.x>=1.) return sky;
    // Thin ice clouds see the same irradiance as the volume. They are
    // outside the optically thick regime and get no diffusion boost.
    vec3 dome=texelFetch(lightMap,DOME_PROBE,0).rgb;
    vec3 rim=texelFetch(lightMap,RIM_PROBE,0).rgb;
    vec3 veil=mix(dome,rim,.42);
    veil=mix(veil,vec3(luminance(veil)),.36);
    float grazing=afterglow();
    float directional=mix(.58+.44*pow(sat(mu),6.),.12+.87*pow(sat(mu),5.),grazing);
    veil+=sun*directional*day*f.optics.w*(1.-.78*STORM);
    if (highT<1. && f.airModel.x>.5)
        veil=mix(visibleAir(air),veil,airTransmission(iceDistance,9.6,d.y));
    sky=mix(veil,sky,highT);
    if (bank.x<1.) {
        float lift=bank.y/max(.0001,1.-bank.x);
        vec3 reflected=mix(dome,rim,.5)*(.44+.42*lift);
        reflected+=sun*(.14+1.25*lift)*day*(1.-.74*STORM);
        vec3 clear=f.airModel.x>.5 ? airTransmission(bank.z,altitude(CAM+d*bank.z),d.y) : vec3(.62);
        vec3 distant=mix(visibleAir(air),reflected,clear);
        sky=mix(distant,sky,bank.x);
    }
    return sky;
}


// Filter only the penumbra, using the angular diameter of the sun.
// Preserve the ambient part of an already lit opaque scene.
float surfaceShadow(vec3 p) {
    float strength=projectedLight()*f.optics.y;
    if (strength<=0.) return 0.;
    float h=altitude(p);
    vec2 q=projectColumn(p);
    vec4 column=readColumns(lightMap,q);
    float lit=cloudTransmission(column,h);
    vec3 source=directSource();
    float path=max(0.,lowestBase()-h)/max(.075,source.y);
    float radius=clamp(.00465*path,.022,.13);
    if (f.quality.y>4.) {
        vec2 x=vec2(radius,0.);
        vec2 y=x.yx;
        float sum=cloudTransmission(readColumns(lightMap,q+x),h)
                 +cloudTransmission(readColumns(lightMap,q-x),h)
                 +cloudTransmission(readColumns(lightMap,q+y),h)
                 +cloudTransmission(readColumns(lightMap,q-y),h);
        lit=(2.*lit+sum)/6.;
    }
    return (1.-lit)*min(.90,strength);
}

// Read the same signed integral at the full-resolution receiver and
// separately at the first cloud for partially transparent silhouettes.
float shaftAt(vec4 sums,float u) {
    const vec4 starts=vec4(0.,SHAFT_ENDS.xyz);
    vec4 w=clamp((u-starts)/(SHAFT_ENDS-starts),0.,1.);
    return dot(sums,w-vec4(w.yzw,0.));
}

vec3 cloudShafts(vec3 d,vec2 uv,float dist,float front,float opacity,vec3 color) {
    if (SUN.y<=.015 || f.optics.y<=0. || f.strikeAxis.z<=0. || STORM>=1.) return color;
    vec2 interval=shaftInterval(d);
    if (dist<=interval.x || interval.y-interval.x<=.001) return color;
    float invRange=1./(interval.y-interval.x);
    vec4 sums=textureLod(shaftSums,uv,0.);
    float contrast=mix(shaftAt(sums,(dist-interval.x)*invRange),
                       shaftAt(sums,(min(front,dist)-interval.x)*invRange),opacity);
    float mu=sat(dot(d,SUN));
    float phase=.036+.23*pow(mu,5.)+.14*pow(mu,25.);
    float gain=phase*HAZE*f.optics.y*f.strikeAxis.z*(1.-STORM)*smoothstep(.015,.17,SUN.y);
    float beam=contrast*gain;
    // A gap can add directional light, while a covered region only trims a
    // small part of the diffuse return. Keep shafts from crushing receivers.
    float loss=min(0.,beam);
    return color+sunColor()*max(0.,beam)+color*(.16*loss/(.16+abs(loss)));
}

// RGB stores integrated light and A stores *transmission*. Apply the
// shoulder to cloud radiance per unit opacity, so a translucent fringe
// retains the same hue and brightness as the adjacent opaque cloud.
vec4 protectHighlights(vec4 c) {
    float exposure=f.resolve.x;
    if (exposure<=0.) return c;
    float peak=max(c.r,max(c.g,c.b))*exposure;
    float opacity=sat(1.-c.a);
    float knee=.36*opacity;
    if (peak<=knee) return c;
    float room=.62*opacity;
    float excess=peak-knee;
    float mapped=knee+room*excess/max(1e-6,room+excess);
    c.rgb*=mapped/peak;
    return c;
}

// Recover contrast on both the integrated light and its matching coverage.
// Limit ringing around dark cores, bright edges and low-resolution gaps.
vec4 reconstructClouds(vec2 uv) {
    vec4 c=textureLod(clouds,uv,0.);
    if (f.resolve.y<=0. || c.a>=1.) return protectHighlights(c);
    vec2 px=1./vec2(textureSize(clouds,0));
    vec4 a=textureLod(clouds,uv-vec2(px.x,0.),0.);
    vec4 b=textureLod(clouds,uv+vec2(px.x,0.),0.);
    vec4 e=textureLod(clouds,uv-vec2(0.,px.y),0.);
    vec4 g=textureLod(clouds,uv+vec2(0.,px.y),0.);
    vec4 lo=min(min(a,b),min(e,g));
    vec4 hi=max(max(a,b),max(e,g));
    vec4 delta=(c-.25*(a+b+e+g))*f.resolve.y*1.45;
    vec4 margin=.08*(hi-lo);
    c=clamp(c+delta,max(vec4(0.),min(lo,c)-margin),max(hi,c)+margin);
    c.a=sat(c.a);
    return protectHighlights(c);
}

// Trace from the water, not the camera. The height field uses the same
// nonuniform grid as the shore. The angular margin softens the solar limb.
float waterTerrainLight(vec3 p) {
    vec2 scale=waterSettings.grid.xy;
    vec2 origin=p.xz*1000.;
    float light=1.;
    float summit=waterSettings.grid.z;
    float t=8.;
    for (int i=0;i<80;i++) {
        if (summit>0. && (SUN.y-.00465)*t>summit) break;
        vec2 uv=.5+asinh((origin+SUN.xz*t)*scale.x)*scale.y;
        if (any(greaterThan(abs(uv-.5),vec2(.5)))) break;
        float height=textureLod(waterHeights,uv,0.).r;
        float clearance=SUN.y-height/t;
        light=min(light,smoothstep(-.00465,.00465,clearance));
        if (light<=0.) break;
        t=t*1.08+10.;
    }
    return light;
}

float waterSunVisibility(vec3 p) {
    bool terrain=waterSettings.grid.x>0. && waterSettings.grid.y>0.;
    float z=dot(SUN,f.front.xyz);
    vec2 xy=vec2(dot(SUN,f.right.xyz)/f.right.w,-dot(SUN,f.up.xyz)/f.up.w);
    vec2 uv=.5+.5*xy/max(.01,z);
    float frame=z>0. ? 1.-smoothstep(.46,.50,max(abs(uv.x-.5),abs(uv.y-.5))) : 0.;
    float light=1.;
    if (!terrain) {
        // Scenes without terrain data use the visible solar disc and fade
        // low-angle glints as the sun leaves the frame.
        light=smoothstep(.18,.45,SUN.y);
        if (frame>0.) {
            float visible=0.;
            vec2 radius=.0014/(z*vec2(f.right.w,f.up.w));
            for (int i=0;i<4;i++) {
                vec2 tap=uv+radius*vec2((i&1)==0 ? -1. : 1.,i<2 ? -1. : 1.);
                visible+=.25*(1.-step(1e-7,textureLod(sceneDepth,tap,0.).r));
            }
            light=mix(light,visible,frame);
        }
    }
    if (lowestBase()<FAR) {
        if (frame>0.) light*=mix(1.,sat(textureLod(clouds,uv,0.).a),frame);
        if (SUN.y>.015)
            light=min(light,cloudTransmission(readColumns(lightMap,projectColumn(p)),altitude(p)));
    }
    light*=1.-stormCover();
    if (terrain && light>0.) light*=waterTerrainLight(p);
    return light;
}

vec3 waterGlint(vec3 p,vec3 d,vec2 slope) {
    if (SUN.y<=0. || f.options.x>.5) return vec3(0.);
    // Slope required to reflect sunlight straight into the camera.
    vec2 target=(SUN.xz-d.xz)/(SUN.y-d.y);
    if (dot(target,target)>.16) return vec3(0.);
    // Filter subpixel waves into a broader, dimmer highlight at grazing angles.
    float footprintM=2000.*f.up.w*length(p-CAM)/(float(imageSize(scene).y)*max(.01,-d.y));
    float detail=1.-smoothstep(.25,2.5,footprintM);
    vec2 chop=textureLod(weatherTex,p.xz*vec2(1.7,4.3)-WIND*.18,0.).gb-.5;
    vec2 fine=textureLod(weatherTex,p.xz*vec2(11.,27.)+WIND*.41,0.).ra-.5;
    float mid=1.-smoothstep(2.,12.,footprintM);
    vec2 delta=target-slope-vec2(.17,.23)*chop*mid-vec2(.19,.28)*fine*detail;
    float sharpness=mix(160.,390.,detail);
    float lobe=exp(-dot(delta,delta)*sharpness)*(sharpness/300.);
    if (lobe<.0005) return vec3(0.);
    float light=waterSunVisibility(p);
    if (light<=0.) return vec3(0.);
    vec3 beam=vec3(1.);
    if (f.airModel.x>.5)
        beam=textureLod(beamTex,beamUV(0.,SUN.y,0.,textureSize(beamTex,0)),0.).rgb;
    return sunColor()*beam*(light*lobe*2.6*smoothstep(0.,.05,SUN.y));
}

// A small screen-space sky reflection for horizontal, opaque sea-level water.
vec3 reflectedSky(vec3 p,vec3 d) {
    vec2 waves=textureLod(weatherTex,p.xz*vec2(.25,.74)-WIND*.07,0.).ga-.5;
    float sunset=afterglow();
    vec2 slope=vec2(.037,.044)*waves;
    if (sunset>0.) {
        // Short capillary waves break up the long mirrored bands. Filter
        // them with distance so that the far shoreline stays legible.
        vec2 ripple=textureLod(weatherTex,p.xz*vec2(4.9,10.4)-WIND*.27,0.).gb-.5;
        vec2 fine=textureLod(weatherTex,p.xz*vec2(13.,18.)+WIND*.43,0.).ra-.5;
        vec2 micro=.032*ripple+.034*fine;
        slope=mix(slope, .22*slope+smoothstep(.01,.18,-d.y)*micro,sunset);
    }
    vec3 reflected=reflect(d,normalize(vec3(slope.x,1.,slope.y)));
    float z=dot(reflected,f.front.xyz);
    vec2 xy=vec2(dot(reflected,f.right.xyz)/f.right.w,-dot(reflected,f.up.xyz)/f.up.w);
    vec2 uv=.5+.5*xy/max(.01,z);
    float fade=1.-smoothstep(.48,.51,max(abs(uv.x-.5),abs(uv.y-.5)));
    vec3 reflectedAir=visibleAir(atmosphere(reflected));
    vec3 color=reflectedAir;
    vec4 c=lowestBase()<FAR ? protectHighlights(textureLod(clouds,uv,0.)) : vec4(0.,0.,0.,1.);
    vec3 haloLight=vec3(0.);
    if (f.options.x<.5 && fade>0.) {
        color=satellites(reflected,color,color,.004,clamp(c.a,0.,1.),haloLight);
    }
    vec3 spec=mix(reflectedAir,c.rgb+c.a*color+haloLight,fade);
    float ridge=1.-step(.0000001,textureLod(sceneDepth,uv,0.).r);
    float specular=.17+sunset*mix(-.024,.36,clearTwilight());
    return spec*(.025+specular*ridge*fade)*pow(1.-sat(reflected.y),3.)+waterGlint(p,d,slope);
}

float channelNoise(float t,float seed) {
    vec2 k=floor(t)+vec2(0.,1.)+seed;
    vec2 r=fract(k*.1031);
    r*=r+33.33;
    r=fract(r*(r+r))-.5;
    return mix(r.x,r.y,fract(t));
}

float leader(float t,float seed) {
    return .32*channelNoise(t*4.,seed)+.13*channelNoise(t*11.,seed+63.)
          +.056*channelNoise(t*32.,seed+11.)+.026*channelNoise(t*81.,seed+92.)
          +.013*channelNoise(t*151.,seed+39.);
}

float channelLight(float width,float dx,float pixel) {
    float r=max(width,pixel*.58);
    return min(1.,width/r)*exp(-sqr(dx/r))+.085*exp(-abs(dx)/(.009+pixel));
}

// The discharge plane is anchored at inception. The angular footprint
// controls line filtering as the camera moves, even at half cloud resolution.
vec3 discharge(vec3 d,float dist,vec2 uv,vec4 cloud,float front,float gate) {
    vec3 toStorm=f.strike.xyz-CAM;
    vec2 axis=f.strikeAxis.xy;
    float den=dot(axis,d.xz);
    float span=f.strike.w;
    vec3 tint=vec3(.55,.69,1.);
    float glow=f.weatherFX.y;
    float scattered=textureLod(flashTex,uv,0.).r*gate;
    vec3 light=glow*scattered*tint;
    if (dist<FAR) {
        vec3 v=(d*dist-toStorm)/span;
        light+=tint*(.14*glow/(1.+dot(v,v)))*cloud.a;
    }
    if (abs(den)<.01) return light;
    float t=dot(toStorm.xz,axis)/den;
    if (t<=0. || t>=dist) return light;
    vec3 local=(t*d-toStorm)/span;
    float x=dot(local.xz,vec2(-axis.y,axis.x));
    float h=.42-local.y;
    if (abs(x)>.95 || h<0. || h>1.16) return light;
    float seed=f.weatherFX.w;
    float pixel=2.*f.up.w*t/(span*float(imageSize(scene).y));
    float lean=channelNoise(2.2,seed+36.)*.68;
    float spine=leader(h,seed)+lean*(h-.5);
    float end=smoothstep(0.,.12,h)*(1.-smoothstep(.83,1.03,h));
    float energy=channelLight(.0032,x-spine,pixel)*end;
    for (int i=0;i<6;i++) {
        float k=float(i);
        float fork=.20+k*.112+.085*channelNoise(k,seed+18.);
        float reach=.27+.32*channelNoise(k,seed+27.);
        float u=(h-fork)/reach;
        if (u<=0. || u>=1.) continue;
        float side=(i&1)==0 ? -1. : 1.;
        float start=leader(fork,seed)+lean*(fork-.5);
        float branch=start+side*u*(.19+.21*channelNoise(k,seed+82.));
        branch+=.50*(leader(h,seed+7.+k)-leader(fork,seed+7.+k));
        energy+=.38*(1.-u)*channelLight(.0016,x-branch,pixel);
    }
    // Only a diffuse trace escapes through a dense foreground cloud.
    float trans=mix(1.,cloud.a,smoothstep(-.12,.45,t-front));
    vec3 core=vec3(.73,.80,1.)*energy*4.8;
    float bloom=exp(-abs(x-spine)*26.)*end;
    return light+f.weatherFX.z*(trans*core+tint*.28*bloom*mix(.12,1.,trans));
}

void main() {
    ivec2 id=ivec2(gl_GlobalInvocationID.xy);
    ivec2 size=imageSize(scene);
    if (any(greaterThanEqual(id,size))) return;
    vec2 uv=(vec2(id)+.5)/vec2(size);
    vec3 d=ray(uv);
    float z=texelFetch(sceneDepth,id,0).r;
    bool clearSky=lowestBase()>=FAR;
    bool needsAir=z>0. ? f.options.y>.5 : f.options.x<.5;
    if (clearSky && !needsAir && (z<=0. || f.sun.w<.5)) return;
    vec3 air=needsAir ? atmosphere(d) : vec3(0.);
    vec3 background=imageLoad(scene,id).rgb;
    vec3 glow=vec3(0.);
    float dist=FAR;
    if (z>0.) {
        dist=linearDistance(z,d);
        vec3 p=CAM+d*dist;
        float shadow=clearSky ? 0. : surfaceShadow(p);
        vec3 surface=background*(1.-shadow);
        if (f.sun.w>.5 && abs(p.y)<.0005 && d.y<0.) surface=surface*(1.-.63*afterglow())+reflectedSky(p,d);
        background=surface;
        if (f.options.y>.5) {
            vec3 clear=airTransmission(dist,altitude(p),d.y);
            vec3 dome=texelFetch(lightMap,DOME_PROBE,0).rgb;
            vec3 rim=texelFetch(lightMap,RIM_PROBE,0).rgb;
            vec3 mist=mix(air,pathRadiance(air,d,dome,rim),smoothstep(.012,.29,luminance(clear)));
            background=mix(visibleAir(mist),surface,clear);
        }
    }
    vec4 c=clearSky ? vec4(0.,0.,0.,1.) : reconstructClouds(uv);
    if (z<=0. && f.options.x<.5) background=skyBackground(d,air,c.a,glow);
    if (clearSky) {
        imageStore(scene,id,vec4(background+glow,1.));
        return;
    }
    vec2 firstVeil=textureLod(distances,uv,0.).ga;
    // A diffuse altostratus deck softens the corona more than broken puffs.
    // The direct disk is still attenuated only by the integrated transmission.
    glow*=1.-.83*sat(firstVeil.y);
    float gate=z>0.?smoothstep(-.025,.025,dist-firstVeil.x):1.;
    vec3 result=mix(background,c.rgb+background*c.a,gate);
    result=cloudShafts(d,uv,dist,firstVeil.x,gate*(1.-c.a),result)+glow;
    if (f.weatherFX.y>0.) result+=discharge(d,dist,uv,c,firstVeil.x,gate);
    imageStore(scene,id,vec4(result,1.));
}
